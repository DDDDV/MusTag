import Darwin
import Foundation

extension FileHandle {
    static func createTransferFile(at url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// A save hashes and copies the same recording several times within one
    /// synchronous operation. Drain Foundation's read/write buffers after each
    /// chunk, including inside a file coordinator's accessor.
    @discardableResult
    func streamAudioBytes(upTo limit: UInt64 = .max, checkingCancellation: Bool = true,
                          _ consume: (Data) throws -> Void) throws -> UInt64 {
        var consumed: UInt64 = 0
        while consumed < limit {
            if checkingCancellation { try Task.checkCancellation() }
            let size = Int(min(limit - consumed, 1_048_576))
            let count = try autoreleasepool {
                guard let chunk = try read(upToCount: size), !chunk.isEmpty else { return 0 }
                try consume(chunk)
                return chunk.count
            }
            if count == 0 { break }
            consumed += UInt64(count)
        }
        return consumed
    }
}
