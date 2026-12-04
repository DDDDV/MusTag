import Foundation

enum RemoteTransportError: LocalizedError, Equatable {
    case invalidAddress, invalidPath, invalidResponse, authentication, notFound
    case server(Int)
    var errorDescription: String? {
        switch self {
        case .invalidAddress: L10n.text("Enter a valid server address without embedded credentials.", "请输入有效的服务器地址，账号密码请单独填写。")
        case .invalidPath: L10n.text("The server returned an invalid file path.", "服务器文件路径无效。")
        case .invalidResponse: L10n.text("The server returned an invalid or incomplete response.", "服务器响应无效或不完整。")
        case .authentication: L10n.text("Authentication failed. Check the username and password.", "认证失败，请检查账号和密码。")
        case .notFound: L10n.text("The remote file or folder was not found.", "未找到远程文件或文件夹。")
        case .server(let code): L10n.text("Server error (\(code)).", "服务器错误（\(code)）。")
        }
    }
}

enum RemoteFilePaths {
    static func components(_ path: String) throws -> [String] {
        guard !path.contains("\\"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw RemoteTransportError.invalidPath
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else { throw RemoteTransportError.invalidPath }
        return parts
    }
    static func logical(_ path: String) throws -> String { "/" + (try components(path)).joined(separator: "/") }
    static func child(_ name: String, of parent: String) throws -> String {
        guard !name.isEmpty, try components(name) == [name] else { throw RemoteTransportError.invalidPath }
        return "/" + ((try components(parent)) + [name]).joined(separator: "/")
    }
    static func endpoint(_ address: String, defaultScheme: String, schemes: Set<String>) throws -> URL {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = trimmed.contains("://") ? trimmed : "\(defaultScheme)://\(trimmed)"
        guard let url = URL(string: input), let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true else { throw RemoteTransportError.invalidAddress }
        _ = try components(url.path)
        return url
    }
    static func host(_ url: URL) -> String {
        (url.host(percentEncoded: false) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    static func sorted(_ files: [RemoteFile]) -> [RemoteFile] {
        files.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// A failed transfer only removes its own staging file, never a pre-existing destination.
final class RemoteDownloadStage {
    let url: URL
    let handle: FileHandle
    private let destination: URL

    static func checkDestination(_ destination: URL) throws {
        guard destination.isFileURL else { throw RemoteTransportError.invalidPath }
        if (try? FileManager.default.attributesOfItem(atPath: destination.path)) != nil {
            throw CocoaError(.fileWriteFileExists)
        }
    }

    init(destination: URL) throws {
        try Self.checkDestination(destination)
        self.destination = destination
        url = destination.deletingLastPathComponent().appendingPathComponent(".mustag-download-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do { handle = try FileHandle(forWritingTo: url) }
        catch { try? FileManager.default.removeItem(at: url); throw error }
    }
    deinit { try? handle.close(); try? FileManager.default.removeItem(at: url) }
    func finish(checkCancellation: () throws -> Void = Task.checkCancellation) throws {
        try checkCancellation()
        try handle.synchronize()
        try handle.close()
        try checkCancellation()
        // moveItem refuses to overwrite a destination that appeared during the transfer.
        try FileManager.default.moveItem(at: url, to: destination)
    }

    /// URLSession has already written the file. Only a cross-volume transfer needs a staging copy.
    static func commitDownloadedFile(_ temporary: URL, to destination: URL, byteCount: Int64,
                                     checkCancellation: () throws -> Void = Task.checkCancellation) throws {
        try checkDestination(destination)
        let manager = FileManager.default
        let sourceVolume = try temporary.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let destinationVolume = try destination.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        try checkCancellation()
        // FileManager can perform a synchronous copy itself across volumes. Use
        // our cancellable staging copy in that case and publish only the finished file.
        if sourceVolume?.isEqual(destinationVolume) != false {
            do {
                try manager.moveItem(at: temporary, to: destination)
                return
            } catch let error as NSError {
                let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError ?? error
                guard cause.domain == NSPOSIXErrorDomain, cause.code == Int(EXDEV) else { throw error }
            }
        }
        let stage = try RemoteDownloadStage(destination: destination)
        let input = try FileHandle(forReadingFrom: temporary)
        defer { try? input.close() }
        var copied: Int64 = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try checkCancellation()
            try stage.handle.write(contentsOf: chunk)
            copied += Int64(chunk.count)
        }
        guard copied == byteCount else { throw RemoteTransportError.invalidResponse }
        try stage.finish(checkCancellation: checkCancellation)
    }
}

final class RemoteCancellationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [UUID: @Sendable () -> Void] = [:]
    private var cancelled = false
    func add(_ action: @escaping @Sendable () -> Void) -> UUID {
        lock.lock()
        let id = UUID(); let shouldCancel = cancelled
        if !shouldCancel { actions[id] = action }
        lock.unlock()
        if shouldCancel { action() }
        return id
    }
    func remove(_ id: UUID) { lock.lock(); actions[id] = nil; lock.unlock() }
    func cancelAll() {
        lock.lock(); cancelled = true; let pending = Array(actions.values); actions.removeAll(); lock.unlock()
        pending.forEach { $0() }
    }
}
