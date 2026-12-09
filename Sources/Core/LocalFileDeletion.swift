import Foundation

struct LocalFileEntry: Identifiable, Sendable {
    let relativePath: String
    let url: URL
    let isDirectory: Bool
    let fileSize: Int64
    let containsExportableFile: Bool
    var id: String { relativePath }
    var name: String { url.lastPathComponent }
}

/// A confirmation describes a fixed snapshot, never permission to recursively
/// delete whatever happens to occupy a folder when the user confirms later.
struct LocalDeletionPlan: Identifiable, Codable, Sendable {
    var id = UUID()
    let roots: [URL]
    let rootIdentity: LocalFileIdentity
    let entries: [LocalDeletionEntry]
    var fileCount: Int { entries.filter { !$0.isDirectory }.count }
    var folderCount: Int { entries.filter(\.isDirectory).count }
    var totalBytes: Int64 { entries.filter { !$0.isDirectory }.reduce(0) { $0 + ($1.identity?.size ?? 0) } }
}

struct LocalDeletionEntry: Codable, Sendable {
    let relativePath: String
    let isDirectory: Bool
    let identity: LocalFileIdentity?
    var expectedHash: String? = nil
}

struct LocalFileObjectID: Codable, Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanoseconds: Int64

    init(_ info: stat) {
        device = UInt64(bitPattern: Int64(info.st_dev))
        inode = UInt64(info.st_ino)
        birthSeconds = Int64(info.st_birthtimespec.tv_sec)
        birthNanoseconds = Int64(info.st_birthtimespec.tv_nsec)
    }
}

struct LocalFileIdentity: Codable, Equatable, Sendable {
    let objectID: LocalFileObjectID
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init(_ information: stat) {
        objectID = LocalFileObjectID(information)
        size = Int64(information.st_size)
        modifiedSeconds = Int64(information.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(information.st_mtimespec.tv_nsec)
    }

    func matches(_ other: LocalFileIdentity, isDirectory: Bool) -> Bool {
        objectID == other.objectID
            && (isDirectory || (size == other.size && modifiedSeconds == other.modifiedSeconds
                               && modifiedNanoseconds == other.modifiedNanoseconds))
    }
}

struct LocalDeletionResult: Sendable {
    let library: AudioLibrary
    let deletedPaths: Set<String>
    let deletedFileCount: Int
    let deletedFolderCount: Int
    let failures: [String]
}
