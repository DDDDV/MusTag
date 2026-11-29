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
        private var releaseAction: (() -> Void)?
        init(_ release: @escaping () -> Void) { releaseAction = release }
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
        return Lease { [self] in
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
}

/// Claim a name with an exclusive filesystem operation so independent writers and
/// the Files app observe the volume's own case and Unicode equivalence rules.
enum LocalLibraryNames {
    static let wifiFolder = "WiFi Transfer"

    static func createFolder(named name: String, in root: URL, reserved: [String]) throws -> URL {
        let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames == true
        let occupied = Set(([wifiFolder] + reserved).map { caseSensitive ? $0 : $0.lowercased() })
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
