import CryptoKit
import Foundation

struct DownloadManifest: Codable {
    static let filename = "connection-downloads.json"
    var directories: [String: String] = [:]   // Connection UUID → directory name under Connections.
    var files: [String: String] = [:]         // Remote identity hash → library-relative file path.
}

/// Owns downloaded files permanently. No credentials and no writable remote API enter this layer.
actor LocalDownloadRepository {
    nonisolated let libraryDirectory: URL
    private let stateURL: URL
    // Multiple repositories can hold read leases and write to the same index.
    private static let manifestLock = NSLock()
    private let manager = FileManager.default

    init(libraryDirectory: URL = AudioFileStore.defaultLibraryDirectory, stateDirectory: URL? = nil) {
        self.libraryDirectory = libraryDirectory.standardizedFileURL
        let state = stateDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MusTag", isDirectory: true)
        stateURL = state.appendingPathComponent(DownloadManifest.filename)
    }

    func sourceDirectory(_ connection: RemoteConnection) throws -> URL {
        let lease = try LocalLibraryAccess.shared.acquire(libraryDirectory)
        defer { lease.release() }
        return try Self.manifestLock.withLock {
            var manifest = try loadManifest()
            return try sourceDirectory(connection, manifest: &manifest)
        }
    }

    private func sourceDirectory(_ connection: RemoteConnection, manifest: inout DownloadManifest) throws -> URL {
        let id = connection.id.uuidString
        if let name = manifest.directories[id] { return try directory(["Connections", name]) }

        let parent = try directory(["Connections"])
        let caseSensitive = try parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames == true
        let base = ConnectionPaths.component(connection.name)
        var name = base
        var suffix = 2
        while manifest.directories.values.contains(where: {
            caseSensitive ? $0 == name : $0.caseInsensitiveCompare(name) == .orderedSame
        }) {
            name = "\(base) (\(suffix))"
            suffix += 1
        }
        let url = try directory(["Connections", name])
        manifest.directories[id] = name
        try persistManifest(manifest)
        return url
    }

    func existingFile(connection: RemoteConnection, file: RemoteFile) throws -> URL? {
        try existingFile(in: loadManifest(), key: key(connection, file))
    }

    private func existingFile(in manifest: DownloadManifest, key: String) throws -> URL? {
        guard let path = manifest.files[key], let url = try? resolved(path),
              manager.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw invalidPath() }
        return url
    }

    func checkSpace(for expectedSize: Int64?) throws {
        try checkBatchSpace(totalSize: max(0, expectedSize ?? 0), largestFile: max(0, expectedSize ?? 0))
    }

    func checkBatchSpace(totalSize: Int64, largestFile: Int64, concurrentTemporarySize: Int64? = nil) throws {
        let lease = try LocalLibraryAccess.shared.acquire(libraryDirectory)
        defer { lease.release() }
        try rejectSymlink(libraryDirectory)
        try manager.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        let capacity = try libraryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        let required = try Self.requiredCapacity(totalSize: totalSize, largestFile: largestFile,
                                                 concurrentTemporarySize: concurrentTemporarySize)
        guard let capacity else { return }
        guard capacity >= required else { throw Self.insufficientSpace() }
    }

    nonisolated static func requiredCapacity(totalSize: Int64, largestFile: Int64,
                                             concurrentTemporarySize: Int64? = nil) throws -> Int64 {
        // HTTP downloads can temporarily hold both URLSession's file and our copy.
        // Reserve one extra copy per active transfer, plus room for local editing.
        var required: Int64 = 32 * 1_024 * 1_024
        for size in [totalSize, concurrentTemporarySize ?? largestFile, largestFile] {
            let (sum, overflow) = required.addingReportingOverflow(max(0, size))
            guard !overflow else { throw insufficientSpace() }
            required = sum
        }
        return required
    }

    nonisolated private static func insufficientSpace() -> MusTagError {
        .message(L10n.text("Not enough space for this download and local editing.", "本机空间不足，无法下载并保留编辑所需空间。"))
    }

    func accept(_ temporaryURL: URL, connection: RemoteConnection, file: RemoteFile,
                relativeComponents: [String]) throws -> URL {
        let lease = try LocalLibraryAccess.shared.acquire(libraryDirectory)
        defer { lease.release() }
        Self.manifestLock.lock()
        defer { Self.manifestLock.unlock() }
        try Task.checkCancellation()
        var manifest = try loadManifest()
        let fileKey = key(connection, file)
        if let existing = try existingFile(in: manifest, key: fileKey) { return existing }
        let components = relativeComponents.map(ConnectionPaths.component)
        guard let name = components.last, file.isSupportedAudio,
              let format = AudioFormats.format(forExtension: (name as NSString).pathExtension),
              format == AudioFormats.format(forExtension: temporaryURL.pathExtension) else { throw invalidPath() }
        try validateAudio(temporaryURL, expectedSize: file.size)
        let source = try sourceDirectory(connection, manifest: &manifest)
        let parent = try directory(["Connections", source.lastPathComponent] + components.dropLast())
        let destination = try unusedURL(in: parent, name: name)
        try Task.checkCancellation()
        try manager.moveItem(at: temporaryURL, to: destination)
        let relative = String(destination.path.dropFirst(libraryDirectory.path.count + 1))
        manifest.files[fileKey] = relative
        // A valid local audio file remains recoverable in Files if persisting the manifest fails.
        try persistManifest(manifest)
        return destination
    }

    func acceptWiFi(_ temporaryURL: URL, relativePath: String, expectedSize: Int64) throws -> URL {
        let lease = try LocalLibraryAccess.shared.acquire(libraryDirectory)
        defer { lease.release() }
        try Task.checkCancellation()
        let components = try ConnectionPaths.validateRelativePath(relativePath)
        guard let name = components.last,
              let format = AudioFormats.format(forExtension: (name as NSString).pathExtension),
              format == AudioFormats.format(forExtension: temporaryURL.pathExtension) else {
            throw MusTagError.message(AudioFormats.chooseFiles)
        }
        try validateAudio(temporaryURL, expectedSize: expectedSize)
        let parent = try directory(["WiFi"] + components.dropLast())
        let destination = try unusedURL(in: parent, name: name)
        try Task.checkCancellation()
        try manager.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    private func validateAudio(_ url: URL, expectedSize: Int64?) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        let size = Int64(values.fileSize ?? 0)
        guard size > 0, values.isRegularFile == true, values.isSymbolicLink != true,
              expectedSize == nil || expectedSize == size else {
            throw MusTagError.message(L10n.text("The download is incomplete. Retry this file.", "文件下载不完整，请重试。"))
        }
        _ = try NativeMetadataCodec().read(from: url)
        _ = try NativeAudio.payloadHash(url: url)
    }

    private func loadManifest() throws -> DownloadManifest {
        guard manager.fileExists(atPath: stateURL.path) else { return DownloadManifest() }
        return try JSONDecoder().decode(DownloadManifest.self, from: Data(contentsOf: stateURL))
    }

    private func persistManifest(_ manifest: DownloadManifest) throws {
        try manager.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: stateURL, options: .atomic)
    }

    private func key(_ connection: RemoteConnection, _ file: RemoteFile) -> String {
        let identity = [connection.id.uuidString, connection.kind.rawValue, connection.address,
                        connection.rootPath, connection.username, connection.domain, file.id]
        return SHA256.hash(data: Data(identity.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func directory(_ components: [String]) throws -> URL {
        try rejectSymlink(libraryDirectory)
        try manager.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        try rejectSymlink(libraryDirectory)
        var current = libraryDirectory
        for component in components {
            guard component == ConnectionPaths.component(component) else { throw invalidPath() }
            current.appendPathComponent(component, isDirectory: true)
            try rejectSymlink(current)
            if let attributes = try? manager.attributesOfItem(atPath: current.path) {
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw invalidPath() }
            } else {
                try manager.createDirectory(at: current, withIntermediateDirectories: false)
            }
            try rejectSymlink(current)
        }
        return current
    }

    private func resolved(_ relative: String) throws -> URL {
        let components = try ConnectionPaths.validateRelativePath(relative)
        try rejectSymlink(libraryDirectory)
        var url = libraryDirectory
        for component in components {
            url.appendPathComponent(component)
            try rejectSymlink(url)
        }
        return url
    }

    private func rejectSymlink(_ url: URL) throws {
        if let attributes = try? manager.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType == .typeSymbolicLink { throw invalidPath() }
        let root = libraryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let systemAlias = libraryDirectory.path.hasPrefix("/var/") || libraryDirectory.path.hasPrefix("/tmp/")
        guard root == libraryDirectory.path || (systemAlias && root == "/private" + libraryDirectory.path) else {
            throw invalidPath()
        }
        let actual = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard actual == root || actual.hasPrefix(root + "/") else { throw invalidPath() }
    }

    private func unusedURL(in directory: URL, name: String) throws -> URL {
        let safeName = ConnectionPaths.component(name)
        let ext = (safeName as NSString).pathExtension
        let stem = (safeName as NSString).deletingPathExtension
        var candidate = directory.appendingPathComponent(safeName)
        var suffix = 2
        while (try? manager.attributesOfItem(atPath: candidate.path)) != nil {
            candidate = directory.appendingPathComponent("\(stem) (\(suffix))").appendingPathExtension(ext)
            suffix += 1
        }
        return candidate
    }

    private func invalidPath() -> MusTagError {
        .message(L10n.text("The local destination is not a regular folder. Choose another location in Files.", "本地目标路径不是普通文件夹，请在“文件”中检查该位置。"))
    }
}

@MainActor
final class ConnectionDownloads: ObservableObject {
    static let maximumConcurrentDownloads = 3
    @Published private(set) var isRunning = false
    @Published private(set) var isScanning = false
    @Published private(set) var currentName = ""
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var receivedBytes: Int64 = 0
    @Published private(set) var expectedBytes: Int64?
    @Published private(set) var activeCount = 0
    @Published private(set) var failures: [String] = []
    @Published private(set) var summary: String?
    private var task: Task<Void, Never>?
    private var activeNames: [Int: String] = [:]
    private let repository: LocalDownloadRepository

    private struct DownloadItem: Sendable {
        let file: RemoteFile
        let relativePath: [String]

        func importRoot(for localFile: URL, source: URL, selectedDepth: Int) -> URL {
            guard relativePath.count > selectedDepth else { return localFile }
            let folder = relativePath.prefix(selectedDepth).reduce(source) {
                $0.appendingPathComponent(ConnectionPaths.component($1), isDirectory: true)
            }
            // A cached track may still live at its original path after a remote move.
            return localFile.pathComponents.starts(with: folder.pathComponents) ? folder : localFile
        }
    }

    private struct DownloadResult: Sendable {
        enum Outcome: Sendable {
            case saved(URL), failed(String), cancelled
        }
        let index: Int
        let outcome: Outcome
    }

    init(repository: LocalDownloadRepository = LocalDownloadRepository()) { self.repository = repository }

    func cancel() { task?.cancel() }

    func start(connection: RemoteConnection, provider: any RemoteFileProvider,
               entries: [RemoteFile], parentNames: [String]) {
        guard !isRunning else { return }
        let lease: LocalLibraryAccess.Lease
        do { lease = try LocalLibraryAccess.shared.acquire(repository.libraryDirectory) }
        catch { failures = [error.localizedDescription]; summary = error.localizedDescription; return }
        isRunning = true
        isScanning = true
        failures = []
        summary = nil
        completed = 0
        total = 0
        receivedBytes = 0
        expectedBytes = nil
        activeNames = [:]
        activeCount = 0
        task = Task { [self] in
            var importRoots = Set<URL>()
            var savedCount = 0
            defer {
                isRunning = false; isScanning = false; task = nil; currentName = ""
                activeNames = [:]; activeCount = 0
                lease.release()
                if !importRoots.isEmpty {
                    NotificationCenter.default.post(name: .musTagLocalFilesAdded, object: nil,
                                                    userInfo: ["urls": Array(importRoots)])
                }
            }
            do {
                var visited = Set<String>()
                var files: [DownloadItem] = []
                try await collect(entries, names: parentNames, provider: provider, visited: &visited, files: &files)
                isScanning = false
                total = files.count
                guard !files.isEmpty else {
                    summary = L10n.text("No \(AudioFormats.english) files found.", "没有找到 \(AudioFormats.chinese) 文件。")
                    return
                }
                let source = try await repository.sourceDirectory(connection)
                func record(_ localFile: URL, for item: DownloadItem) {
                    importRoots.insert(item.importRoot(for: localFile, source: source, selectedDepth: parentNames.count + 1))
                    savedCount += 1
                }
                var pending: [DownloadItem] = []
                for item in files {
                    try Task.checkCancellation()
                    if let existing = try await repository.existingFile(connection: connection, file: item.file) {
                        record(existing, for: item)
                    } else {
                        pending.append(item)
                    }
                }
                completed = savedCount
                let pendingSizes = pending.map { max(0, $0.file.size ?? 0) }
                try await repository.checkBatchSpace(
                    totalSize: DownloadProgressBuffer.sum(pendingSizes), largestFile: pendingSizes.max() ?? 0,
                    concurrentTemporarySize: DownloadProgressBuffer.sum(Array(pendingSizes.sorted(by: >)
                        .prefix(Self.maximumConcurrentDownloads))))
                let progress = DownloadProgressBuffer(expectedSizes: pending.map { $0.file.size })
                publishProgress(progress)
                // One timer for the batch; packet callbacks only update a locked buffer.
                let refreshTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(100)) }
                        catch { return }
                        self?.publishProgress(progress)
                    }
                }
                defer { refreshTask.cancel(); publishProgress(progress) }
                var stopped = false
                await withTaskGroup(of: DownloadResult.self) { group in
                    var nextIndex = 0
                    for (index, item) in pending.prefix(Self.maximumConcurrentDownloads).enumerated() {
                        guard group.addTaskUnlessCancelled(operation: { [repository] in
                            await Self.transfer(item, index: index, connection: connection, provider: provider,
                                                repository: repository, progress: progress)
                        }) else { break }
                        activeNames[index] = item.file.name
                        nextIndex += 1
                    }
                    publishActiveNames()
                    while let result = await group.next() {
                        activeNames[result.index] = nil
                        switch result.outcome {
                        case .saved(let local): record(local, for: pending[result.index]); completed += 1
                        case .failed(let message): failures.append(message); completed += 1
                        case .cancelled: stopped = true
                        }
                        if Task.isCancelled || stopped {
                            group.cancelAll()
                        } else if nextIndex < pending.count {
                            let index = nextIndex, item = pending[index]
                            if group.addTaskUnlessCancelled(operation: { [repository] in
                                await Self.transfer(item, index: index, connection: connection, provider: provider,
                                                    repository: repository, progress: progress)
                            }) {
                                activeNames[index] = item.file.name
                                nextIndex += 1
                            }
                        }
                        publishActiveNames()
                    }
                }
                // Drain all children before releasing the library lease, including on cancellation.
                try Task.checkCancellation()
                if stopped { throw CancellationError() }
                summary = L10n.text("\(savedCount) files ready locally. \(failures.count) errors. Edit on Home, or manage and delete in Connections → Local music folder.", "\(savedCount) 个文件已就绪，\(failures.count) 项失败。可在首页编辑，或前往“连接”→“本机音乐文件夹”管理和删除。")
            } catch is CancellationError {
                summary = L10n.text("Cancelled. Completed downloads were kept; select the same items to retry the rest.", "已取消。完成的文件已保留，重新选择相同项目可重试其余文件。")
            } catch {
                failures.append(error.localizedDescription)
                summary = L10n.text("Download stopped. Completed files were kept.", "下载已停止，已完成的文件已保留。")
            }
        }
    }

    nonisolated private static func transfer(_ item: DownloadItem, index: Int, connection: RemoteConnection,
                                             provider: any RemoteFileProvider, repository: LocalDownloadRepository,
                                             progress: DownloadProgressBuffer) async -> DownloadResult {
        let file = item.file
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("MusTag-download-" + UUID().uuidString)
            .appendingPathExtension((file.name as NSString).pathExtension)
        defer {
            progress.finish(index: index)
            try? FileManager.default.removeItem(at: temporary)
        }
        do {
            try Task.checkCancellation()
            try await repository.checkSpace(for: file.size)
            try await provider.download(file, to: temporary) { bytes, expected in
                progress.update(index: index, bytes: bytes, expected: expected)
            }
            let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
            progress.finish(index: index, completedBytes: size)
            try Task.checkCancellation()
            let local = try await repository.accept(temporary, connection: connection, file: file,
                                                    relativeComponents: item.relativePath)
            return DownloadResult(index: index, outcome: .saved(local))
        } catch is CancellationError {
            return DownloadResult(index: index, outcome: .cancelled)
        } catch {
            return DownloadResult(index: index, outcome: Task.isCancelled ? .cancelled
                : .failed(file.name + ": " + error.localizedDescription))
        }
    }

    private func publishActiveNames() {
        activeCount = activeNames.count
        currentName = activeNames.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
    }

    private func publishProgress(_ progress: DownloadProgressBuffer) {
        guard let latest = progress.takeLatest() else { return }
        if receivedBytes != latest.bytes { receivedBytes = latest.bytes }
        if expectedBytes != latest.expected { expectedBytes = latest.expected }
    }

    private func collect(_ entries: [RemoteFile], names: [String], provider: any RemoteFileProvider,
                         visited: inout Set<String>, files: inout [DownloadItem]) async throws {
        guard names.count < 128, visited.count < 100_000 else {
            throw MusTagError.message(L10n.text("Select a smaller folder to continue.", "目录过大或层级过深，请分批选择。"))
        }
        for entry in entries {
            try Task.checkCancellation()
            guard visited.insert(entry.id).inserted else { continue }
            if let reason = entry.unavailableReason { failures.append(entry.name + ": " + reason); continue }
            if entry.isDirectory {
                currentName = entry.name
                do {
                    let children = try await provider.listDirectory(path: entry.id)
                    try await collect(children, names: names + [entry.name], provider: provider, visited: &visited, files: &files)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if Task.isCancelled { throw CancellationError() }
                    failures.append(entry.name + ": " + error.localizedDescription)
                }
            } else if entry.isSupportedAudio {
                files.append(DownloadItem(file: entry, relativePath: names + [entry.name]))
            }
        }
    }
}

/// Each batch owns its buffer. Completed transfers reject late callbacks, even
/// when another active file has the same name. Packet updates stay O(1).
private final class DownloadProgressBuffer: @unchecked Sendable {
    struct Value: Sendable {
        let bytes: Int64
        let expected: Int64?
    }
    private struct Transfer {
        var bytes: Int64 = 0
        var expected: Int64?
        var finished = false
    }

    private let lock = NSLock()
    private var transfers: [Transfer]
    private var dirty = true

    init(expectedSizes: [Int64?]) {
        transfers = expectedSizes.map { Transfer(expected: $0.flatMap { $0 >= 0 ? $0 : nil }) }
    }

    func update(index: Int, bytes: Int64, expected: Int64?) {
        lock.lock()
        defer { lock.unlock() }
        guard !transfers[index].finished else { return }
        transfers[index].bytes = max(0, bytes)
        // A missing Content-Length must not discard a known directory-listing size.
        if let expected, expected >= 0 { transfers[index].expected = expected }
        dirty = true
    }

    func finish(index: Int, completedBytes: Int64? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard !transfers[index].finished else { return }
        if let completedBytes {
            transfers[index].bytes = completedBytes
            transfers[index].expected = completedBytes
        }
        transfers[index].finished = true
        dirty = true
    }

    func takeLatest() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard dirty else { return nil }
        dirty = false
        let expected = transfers.compactMap(\.expected)
        return Value(bytes: Self.sum(transfers.map(\.bytes)),
                     expected: expected.count == transfers.count ? Self.sum(expected) : nil)
    }

    static func sum(_ values: [Int64]) -> Int64 {
        values.reduce(0) { total, value in
            let (sum, overflow) = total.addingReportingOverflow(max(0, value))
            return overflow ? Int64.max : sum
        }
    }
}
