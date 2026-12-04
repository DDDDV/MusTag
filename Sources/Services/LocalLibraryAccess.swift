import Darwin
import Foundation

/// Process-wide coordination shared by the model, downloads and Wi-Fi receivers.
/// Network transfers retain a lease until their final local write has finished.
final class LocalLibraryAccess: @unchecked Sendable {
    static let shared = LocalLibraryAccess()
    private let lock = NSLock()
    private var readers: [String: Set<UUID>] = [:]
    private var deletions: [String: UUID] = [:]
    private var idleWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func exclusiveLeaseWhenIdle(_ root: URL) async -> Lease {
        while true {
            if let lease = try? acquire(root, deleting: true) { return lease }
            await waitUntilIdle(root)
        }
    }

    func waitUntilIdle(_ root: URL) async {
        let key = root.standardizedFileURL.resolvingSymlinksInPath().path
        await withCheckedContinuation { continuation in
            lock.lock()
            if readers[key] != nil || deletions[key] != nil {
                idleWaiters[key, default: []].append(continuation)
                lock.unlock()
            } else {
                lock.unlock()
                continuation.resume()
            }
        }
    }

    final class Lease: @unchecked Sendable {
        private let lock = NSLock()
        fileprivate let id: UUID
        private var releaseAction: (() -> Void)?
        fileprivate init(id: UUID, release: @escaping () -> Void) {
            self.id = id
            releaseAction = release
        }
        func release() {
            lock.lock()
            let action = releaseAction
            releaseAction = nil
            lock.unlock()
            action?()
        }
        deinit { release() }
    }

    func acquire(_ root: URL, deleting: Bool = false) throws -> Lease {
        let key = root.standardizedFileURL.resolvingSymlinksInPath().path
        let id = UUID()
        lock.lock()
        guard deletions[key] == nil, !deleting || readers[key] == nil else {
            lock.unlock()
            throw MusTagError.message(L10n.text(
                "Finish or cancel the current transfer or file operation before deleting. Close any open deletion confirmation before starting another operation.",
                "请先完成或取消正在进行的传输或文件操作，再删除。开始其他操作前，请关闭已打开的删除确认。"))
        }
        if deleting { deletions[key] = id }
        else { readers[key, default: []].insert(id) }
        lock.unlock()
        return Lease(id: id) { [self] in
            lock.lock()
            if deleting { if deletions[key] == id { deletions.removeValue(forKey: key) } }
            else {
                readers[key]?.remove(id)
                if readers[key]?.isEmpty == true { readers.removeValue(forKey: key) }
            }
            let waiters = readers[key] == nil && deletions[key] == nil ? idleWaiters.removeValue(forKey: key) : nil
            lock.unlock()
            waiters?.forEach { $0.resume() }
        }
    }

    func holdsExclusiveLease(_ lease: Lease, for root: URL) -> Bool {
        let key = root.standardizedFileURL.resolvingSymlinksInPath().path
        return lock.withLock { deletions[key] == lease.id }
    }
}

/// Claim a name with an exclusive filesystem operation so independent writers and
/// the Files app observe the volume's own case and Unicode equivalence rules.
enum LocalLibraryNames {
    static let wifiFolder = "WiFi Transfer"

    static func createFolder(named name: String, in root: URL, reserved: [String]) throws -> URL {
        let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames == true
        let occupied = Set(([wifiFolder, ".Trash"] + reserved).map { caseSensitive ? $0 : $0.lowercased() })
        return try claim(name, in: root, directory: true) { url in
            let candidate = url.lastPathComponent
            if occupied.contains(caseSensitive ? candidate : candidate.lowercased()) {
                throw CocoaError(.fileWriteFileExists)
            }
            guard mkdir(url.path, 0o755) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    static func claim(_ name: String, in parent: URL, directory: Bool = false, write: (URL) throws -> Void) throws -> URL {
        let ext = directory ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var number = 1
        while true {
            let candidate = number == 1 ? name : "\(stem) (\(number))" + suffix
            let url = parent.appendingPathComponent(candidate, isDirectory: directory)
            do {
                try write(url)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            } catch let error as POSIXError where error.code == .EEXIST {
                number += 1
            }
        }
    }
}

/// Walk regular files relative to already-open directories. The callback may use
/// the parent descriptor only for the duration of that call.
enum LocalFileTree {
    /// Expand Foundation's two Darwin aliases so every other path component
    /// can be opened without following a link, including a swapped ancestor.
    static func openReadOnly(_ url: URL, flags: Int32) -> Int32 {
        let first = url.pathComponents.dropFirst().first
        let path = first == "var" || first == "tmp" ? "/private" + url.path : url.path
        return open(path, O_RDONLY | flags | O_NOFOLLOW_ANY | O_CLOEXEC)
    }

    static func walk(_ directory: Int32, includeHidden: Bool = true,
                     visit: (Int32, String, stat, String) throws -> Void) throws {
        func scan(_ parent: Int32, path: String) throws {
            try forEachEntry(in: parent) { name, info in
                if !includeHidden && (name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0) { return }
                let relative = path.isEmpty ? name : path + "/" + name
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    try withChildDirectory(in: parent, name: name, expected: info) { child in
                        try scan(child, path: relative)
                    }
                case S_IFREG: try visit(parent, name, info, relative)
                default: break
                }
            }
        }
        try scan(directory, path: "")
    }

    static func forEachEntry(in parent: Int32, _ visit: (String, stat) throws -> Void) throws {
        let copy = openat(parent, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { throw posixError() }
        guard let stream = fdopendir(copy) else {
            let error = posixError()
            close(copy)
            throw error
        }
        defer { closedir(stream) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw posixError() }
                return
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { buffer in
                String(validatingUTF8: buffer.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            guard let name else { throw POSIXError(.EILSEQ) }
            if name == "." || name == ".." { continue }
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw posixError()
            }
            try visit(name, info)
        }
    }

    static func withChildDirectory(in parent: Int32, name: String, expected: stat,
                                   _ visit: (Int32) throws -> Void) throws {
        let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw posixError() }
        defer { close(child) }
        var opened = stat()
        guard fstat(child, &opened) == 0 else { throw posixError() }
        guard opened.st_dev == expected.st_dev, opened.st_ino == expected.st_ino else { throw POSIXError(.ESTALE) }
        try visit(child)
    }

    static func removeContents(in parent: Int32, matching: (String, stat) throws -> Bool) throws {
        // readdir does not promise a stable cursor while entries are unlinked.
        var entries: [(String, stat)] = []
        try forEachEntry(in: parent) { name, info in
            if try matching(name, info) { entries.append((name, info)) }
        }
        for (name, info) in entries {
            try Task.checkCancellation()
            try removeEntry(in: parent, name: name, expected: info)
        }
    }

    static func removeEntry(in parent: Int32, name: String, expected: stat) throws {
        let isDirectory = expected.st_mode & S_IFMT == S_IFDIR
        if isDirectory {
            try withChildDirectory(in: parent, name: name, expected: expected) { child in
                try removeContents(in: child) { _, info in
                    guard info.st_dev == expected.st_dev else { throw POSIXError(.EXDEV) }
                    return true
                }
            }
        }
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw posixError()
        }
        guard current.st_dev == expected.st_dev, current.st_ino == expected.st_ino,
              (current.st_mode & S_IFMT) == (expected.st_mode & S_IFMT) else { throw POSIXError(.ESTALE) }
        if !isDirectory, !LocalFileIdentity(expected).matches(LocalFileIdentity(current), isDirectory: false) {
            throw POSIXError(.ESTALE)
        }
        if unlinkat(parent, name, isDirectory ? AT_REMOVEDIR : 0) != 0, errno != ENOENT { throw posixError() }
    }

    static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
