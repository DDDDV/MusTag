import CryptoKit
import Darwin
import Foundation

/// Imports sources as permanent local copies. External source files are read only.
/// Only owned library files can be replaced, after staging and backup verification.
actor AudioFileStore {
    typealias PayloadHasher = @Sendable (URL) throws -> String
    typealias PayloadRanges = @Sendable (URL) throws -> [AudioPayloadRange]

    private let codec: any AudioMetadataCodec
    private let payloadHasher: PayloadHasher
    private let payloadRanges: PayloadRanges
    private let storageDirectory: URL
    private let temporaryDirectory: URL
    nonisolated let libraryDirectory: URL
    nonisolated static var defaultLibraryDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    nonisolated static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MusTag", isDirectory: true)
    }
    private let manager = FileManager.default

    init(
        codec: any AudioMetadataCodec,
        storageDirectory: URL? = nil,
        libraryDirectory: URL? = nil,
        temporaryDirectory: URL? = nil,
        payloadHasher: @escaping PayloadHasher = { try NativeAudio.payloadHash(url: $0) },
        payloadRanges: @escaping PayloadRanges = { try NativeAudio.payloadRanges(url: $0) }
    ) {
        self.codec = codec
        self.payloadHasher = payloadHasher
        self.payloadRanges = payloadRanges
        self.storageDirectory = (storageDirectory ?? Self.defaultStorageDirectory).standardizedFileURL
        self.libraryDirectory = (libraryDirectory ?? storageDirectory?.appendingPathComponent("Music", isDirectory: true)
            ?? Self.defaultLibraryDirectory).standardizedFileURL
        self.temporaryDirectory = (temporaryDirectory ?? storageDirectory?.appendingPathComponent("tmp", isDirectory: true)
            ?? FileManager.default.temporaryDirectory).standardizedFileURL
    }

    private var artworkDirectory: URL { storageDirectory.appendingPathComponent("Artworks", isDirectory: true) }
    private var lyricsDirectory: URL { storageDirectory.appendingPathComponent("Lyrics", isDirectory: true) }
    private var documentsURL: URL { storageDirectory.appendingPathComponent("documents.json") }
    private var journalURL: URL { storageDirectory.appendingPathComponent("backups.json") }
    private var backupDirectory: URL { storageDirectory.appendingPathComponent("Backups", isDirectory: true) }
    private var stagingDirectory: URL { storageDirectory.appendingPathComponent("Staging", isDirectory: true) }
    private var importsURL: URL { storageDirectory.appendingPathComponent("imports.json") }
    private var deletionURL: URL { storageDirectory.appendingPathComponent("pending-deletion.json") }
    private var downloadsURL: URL { storageDirectory.appendingPathComponent(DownloadManifest.filename) }

    struct ImportLocations: Codable, Equatable {
        var files: [String: String] = [:]
        var folders: [String: String] = [:]

        static func read(from state: URL) throws -> Self {
            let url = state.appendingPathComponent("imports.json")
            do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
        }
    }

    /// Decode the library once per batch, and normalize each persisted identity once.
    /// The lowest matching position preserves the former `first(where:)` behavior
    /// when an old library contains overlapping source and local identities.
    private struct ImportLibraryIndex {
        private enum Key: Hashable {
            case relativePath(String), localURL(URL), sourceURL(URL)
            case localFolder([String]), sourceFolder([String])
        }

        private let library: AudioLibrary
        private var documents: [Key: Int] = [:]
        private var folders: [Key: Int] = [:]

        init(_ library: AudioLibrary) {
            self.library = library
            for (index, document) in library.documents.enumerated() {
                let url = document.url.standardizedFileURL
                var keys: [Key] = [.localURL(url)]
                if let path = document.libraryRelativePath { keys.append(.relativePath(path)) }
                if let source = document.sourceURL { keys.append(.sourceURL(source.standardizedFileURL)) }
                for key in keys where documents[key] == nil { documents[key] = index }
            }
            for (index, folder) in library.folders.enumerated() {
                var keys: [Key] = []
                if folder.url.isFileURL { keys.append(.localFolder(AudioFileStore.filePathComponents(folder.url))) }
                if let path = folder.libraryRelativePath { keys.append(.relativePath(path)) }
                if let source = folder.sourceURL, source.isFileURL {
                    keys.append(.sourceFolder(AudioFileStore.filePathComponents(source)))
                }
                for key in keys where folders[key] == nil { folders[key] = index }
            }
        }

        func document(relativePath: String, local: URL, source: URL) -> AudioDocument? {
            let source = source.standardizedFileURL
            let keys: [Key] = [.relativePath(relativePath), .localURL(local.standardizedFileURL),
                               .sourceURL(source)]
            guard let index = keys.compactMap({ documents[$0] }).min() else { return nil }
            return library.documents[index]
        }

        func folder(relativePath: String, local: URL, source: URL) -> AudioFolder? {
            let sourcePath = AudioFileStore.filePathComponents(source)
            let keys: [Key] = [.relativePath(relativePath), .localFolder(AudioFileStore.filePathComponents(local)),
                               .sourceFolder(sourcePath), .localFolder(sourcePath)]
            guard let index = keys.compactMap({ folders[$0] }).min() else { return nil }
            return library.folders[index]
        }
    }

    struct FileProgress: Sendable {
        let url: URL
        var completed = 0
    }
    typealias ProgressHandler = @Sendable (FileProgress) -> Void

    func importFiles(from urls: [URL], progress: ProgressHandler? = nil) throws -> ImportResult {
        try prepareStorage()
        var documents: [AudioDocument] = []
        var failures: [String] = []
        var folders: [AudioFolder] = []
        var seen: [String: Int] = [:]
        var storedCovers = Set<String>()
        var storedLyrics = Set<String>()
        let library = try readLibrary()
        let libraryIndex = ImportLibraryIndex(library)
        var locations = try readImportLocations(library: library)

        // An explicit refresh of Documents uses the same home groups as individual
        // imports. The library root itself is never a selectable audio folder.
        let selections = try urls.flatMap { url -> [URL] in
            guard Self.sameFileLocation(url, libraryDirectory) else { return [url] }
            return try localFiles(in: libraryDirectory, checkFolderContents: false)
                .filter { $0.isDirectory || AudioFormats.supports($0.url.pathExtension) }
                .map(\.url)
        }
        // Plan containing folders first so mixed file/folder selections keep their tree.
        let roots = selections.enumerated().map { index, url in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return (url: url, directory: directory, order: index)
        }.sorted { lhs, rhs in
            if lhs.directory != rhs.directory { return lhs.directory }
            if lhs.directory, lhs.url.pathComponents.count != rhs.url.pathComponents.count {
                return lhs.url.pathComponents.count < rhs.url.pathComponents.count
            }
            return lhs.order < rhs.order
        }.map(\.url)

        do {
            for root in roots {
                try Task.checkCancellation()
                let accessing = root.startAccessingSecurityScopedResource()
                defer { if accessing { root.stopAccessingSecurityScopedResource() } }

                do {
                    guard root.isFileURL else { throw localImportRequired() }
                    let resource = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if resource.isSymbolicLink == true {
                        throw message("Symbolic links are not imported.", "不导入符号链接。")
                    }
                    if resource.isDirectory == true {
                        guard let enumerator = manager.enumerator(
                            at: root,
                            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                            options: [.skipsHiddenFiles, .skipsPackageDescendants],
                            errorHandler: { url, error in
                                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                                return true
                            }
                        ) else {
                            throw message("This folder could not be read. Reconnect the drive and select it again.",
                                          "无法读取此文件夹。请重新连接存储位置并再次选择。")
                        }
                        let folder = try localFolder(for: root, locations: &locations, libraryIndex: libraryIndex)
                        if !folders.contains(where: { $0.id == folder.id }) { folders.append(folder) }

                        for case let file as URL in enumerator {
                            try Task.checkCancellation()
                            do {
                                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                                if values.isDirectory == true {
                                    _ = try localFolder(for: file, locations: &locations, libraryIndex: libraryIndex)
                                    continue
                                }
                                guard values.isRegularFile == true,
                                      AudioFormats.supports(file.pathExtension) else { continue }
                                progress?(FileProgress(url: file))
                                try importOne(file, folderID: folder.id, locations: &locations, libraryIndex: libraryIndex,
                                              storedCovers: &storedCovers, storedLyrics: &storedLyrics, seen: &seen, documents: &documents)
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                failures.append("\(file.lastPathComponent): \(error.localizedDescription)")
                            }
                        }
                    } else {
                        guard AudioFormats.supports(root.pathExtension) else {
                            throw MusTagError.message(AudioFormats.chooseFiles)
                        }
                        progress?(FileProgress(url: root))
                        try importOne(root, locations: &locations, libraryIndex: libraryIndex, storedCovers: &storedCovers, storedLyrics: &storedLyrics, seen: &seen, documents: &documents)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failures.append("\(root.lastPathComponent): \(error.localizedDescription)")
                }
            }
        } catch is CancellationError {
            guard !documents.isEmpty || !folders.isEmpty else { throw CancellationError() }
            failures.append(L10n.text("Import stopped. Items already imported were kept.", "导入已停止，已导入的项目已保留。"))
        }
        return ImportResult(documents: documents, failures: failures, folders: folders)
    }

    private func filenameDirectory(at parent: URL) throws -> FilenameDirectory {
        let directory = try validatedLibraryURL(parent)
        let sensitive = try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        return FilenameDirectory(names: try manager.contentsOfDirectory(atPath: directory.path), caseSensitive: sensitive == true)
    }

    func plannedFilenames(_ inputs: [FilenameRenameInput], policy: SaveFilenamePolicy) throws -> [UUID: PlannedFilename] {
        var directories: [URL: FilenameDirectory] = [:]
        var result: [UUID: PlannedFilename] = [:]
        for input in inputs {
            try Task.checkCancellation()
            guard let stem = policy.stem(for: input.tags) else { continue }
            let source = try validatedLibraryURL(input.url, requireRegularFile: true)
            let parent = source.deletingLastPathComponent()
            if directories[parent] == nil { directories[parent] = try filenameDirectory(at: parent) }
            result[input.id] = directories[parent]?.plan(source: source, stem: stem)
        }
        return result
    }

    func save(_ document: AudioDocument, policy: SaveFilenamePolicy = .keepOriginal,
              confirmedName: PlannedFilename? = nil) throws -> (AudioDocument, BackupRecord) {
        try prepareStorage()
        try Task.checkCancellation()
        guard document.hasChanges else {
            throw message("There are no changes to save.", "没有需要保存的修改。")
        }
        guard !document.sourceHash.isEmpty else {
            throw message("Select this file again before saving so its original can be verified.",
                          "请重新选择此文件，以便核对原文件后再保存。")
        }

        let source = try ownedURL(for: document)
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let workspace = try makeWorkspace()
        defer { try? manager.removeItem(at: workspace) }
        let staged = workspace.appendingPathComponent("edited").appendingPathExtension(source.pathExtension)
        try coordinatedCopy(from: source, to: staged)
        let originalHash = try Self.fileHash(staged)
        guard originalHash == document.sourceHash else { throw sourceChanged() }

        try ensureAvailableSpace(for: staged)
        let originalPayload = try payloadHasher(staged)
        let originalSnapshot = try codec.read(from: staged)
        let backupID = UUID()
        let backupURL = backupDirectory.appendingPathComponent(backupID.uuidString)
            .appendingPathExtension("mustagbackup")
        var journaled = false
        defer { if !journaled { try? manager.removeItem(at: backupURL) } }
        let metadataBackup = try AudioMetadataBackup.capture(from: staged, audioRanges: payloadRanges(staged))
        let backupData = try metadataBackup.encodedData()
        try backupData.write(to: backupURL, options: .atomic)
        try synchronizeFile(backupURL)
        let backupHash = SHA256.hash(data: backupData).map { String(format: "%02x", $0) }.joined()
        guard try Self.fileHash(backupURL) == backupHash else {
            throw message("The backup failed verification. The original was not changed.", "备份校验失败，原文件未修改。")
        }

        try Task.checkCancellation()
        if document.original != document.draft {
            try codec.write(document.draft, to: staged)
        }
        let expectedArtwork: AudioArtwork?
        if document.hasArtworkChanges {
            guard let reference = document.draftArtwork else {
                throw message("Choose a cover before saving.", "请先选择要保存的封面。")
            }
            let artwork = try readArtwork(reference)
            try codec.writeArtwork(artwork, to: staged)
            expectedArtwork = artwork
        } else { expectedArtwork = originalSnapshot.artwork }
        let expectedLyrics: AudioLyrics?
        if document.hasLyricsChanges {
            let lyrics = try document.draftLyrics.map(readLyrics)
            try codec.writeLyrics(lyrics, to: staged)
            expectedLyrics = lyrics
        } else { expectedLyrics = originalSnapshot.lyrics }
        let verified = try codec.read(from: staged)
        guard tagsEquivalent(verified.tags, document.draft) else {
            throw message("This file format did not preserve the requested tags. The original was not changed.",
                          "此格式未能完整保存所需标签，原文件未修改。")
        }
        guard try payloadHasher(staged) == originalPayload else {
            throw message("Audio verification failed. The original was not changed.",
                          "音频数据校验失败，原文件未修改。")
        }
        guard verified.artwork == expectedArtwork else {
            throw message("Cover art verification failed. The original was not changed.",
                          "封面校验失败，原文件未修改。")
        }
        // Clearing one ID3 language can reveal another embedded translation on reread.
        let revealedTranslation = document.hasLyricsChanges && expectedLyrics == nil
            && originalSnapshot.id3LyricsLanguage != nil && verified.id3LyricsLanguage != nil
            && verified.id3LyricsLanguage != originalSnapshot.id3LyricsLanguage
        guard revealedTranslation || verified.lyrics == expectedLyrics else {
            throw message("Lyrics verification failed. The original was not changed.",
                          "歌词校验失败，原文件未修改。")
        }
        if document.hasLyricsChanges, !revealedTranslation, codec is NativeMetadataCodec,
           let format = AudioFormats.format(forExtension: source.pathExtension),
           [.mp3, .wav, .aiff, .dsf].contains(format),
           verified.hasID3v2SyncedLyricsFrame != (expectedLyrics?.kind == .synced) {
            throw message("Synchronized lyrics verification failed. The original was not changed.",
                          "同步歌词帧校验失败，原文件未修改。")
        }
        let verifiedCover = try verified.artwork.map(storeArtwork)
        let verifiedLyrics = try verified.lyrics.map(storeLyrics)
        let writtenHash = try Self.fileHash(staged)
        // Prove the persisted metadata and the edited file's audio can reproduce
        // the exact original, including fields the editor does not expose.
        // This verification copy is temporary and never enters Backups.
        let verificationCopy = workspace.appendingPathComponent("verify-original")
        do {
            defer { try? manager.removeItem(at: verificationCopy) }
            let persistedBackup = try AudioMetadataBackup(data: Data(contentsOf: backupURL))
            try persistedBackup.restore(from: staged, audioRanges: payloadRanges(staged), to: verificationCopy)
            guard try Self.fileHash(verificationCopy) == originalHash else {
                throw message("The metadata backup could not restore the original. Nothing was changed.",
                              "元数据备份无法准确恢复原文件，未修改任何文件。")
            }
        }
        var target = source
        if let input = FilenameRenameInput(document), let stem = policy.stem(for: input.tags) {
            let parent = source.deletingLastPathComponent()
            var directory = try filenameDirectory(at: parent)
            if let planned = directory.plan(source: source, stem: stem, preferredNumber: confirmedName?.number ?? 1) {
                let candidate = parent.appendingPathComponent(planned.name, isDirectory: false)
                if try !destinationOccupied(candidate, byOtherThan: source) {
                    target = try validatedLibraryURL(candidate)
                }
            }
        }
        let renaming = !Self.sameFileLocation(target, source)
        var backup = BackupRecord(
            id: backupID, documentID: document.id, originalURL: source, backupURL: backupURL,
            originalHash: originalHash, writtenHash: writtenHash,
            originalShazamAttribution: document.originalShazamAttribution,
            originalScrapeStatus: document.effectiveOriginalScrapeStatus, backupHash: backupHash,
            originalFileSize: metadataBackup.originalFileSize,
            writtenFileSize: try deletionIdentity(at: staged).map { UInt64($0.identity.size) },
            libraryRelativePath: try relativeLibraryPath(source),
            writtenLibraryRelativePath: renaming ? try relativeLibraryPath(target) : nil,
            renamePending: renaming ? true : nil,
            originalTags: originalSnapshot.tags, writtenTags: verified.tags,
            originalLyrics: originalSnapshot.lyrics.map(LyricsReference.init), writtenLyrics: verifiedLyrics
        )
        try writeJournalRecord(backup)
        journaled = true

        // Cancellation after the journal is durable but before the replace is safe.
        try Task.checkCancellation()
        try coordinatedReplace(source, with: staged, expectedHash: originalHash, resultHash: writtenHash)

        var renameWarning: String?
        if let writtenPath = backup.writtenLibraryRelativePath, let oldPath = backup.libraryRelativePath {
            do {
                renameWarning = try moveAndRemap(source, to: target, expectedHash: writtenHash,
                                                 fromPath: oldPath, toPath: writtenPath)
            } catch {
                // The verified tag write succeeded. Keep the original name if a
                // competing writer claimed the target between planning and moving.
                target = source
                backup.writtenLibraryRelativePath = nil
                renameWarning = L10n.text("Tags saved. The file kept its original name.", "标签已保存，文件保留了原名。")
            }
            backup.renamePending = nil
        }
        backup.committedFileID = try? deletionIdentity(at: target)?.identity.objectID
        do { try writeJournalRecord(backup, replacing: true) }
        catch {
            // The pre-replacement journal remains usable at either verified path.
            renameWarning = L10n.text("Tags saved. The undo record could not be finalized.",
                                      "标签已保存，撤销记录未能完成更新。")
        }
        var updated = document
        updated.url = target
        updated.libraryRelativePath = backup.writtenPath
        updated.original = verified.tags
        updated.draft = verified.tags
        updated.originalArtwork = verifiedCover
        updated.draftArtwork = verifiedCover
        updated.draftArtworkSource = nil
        updated.lyricsIndexed = true
        updated.originalLyrics = verifiedLyrics
        updated.draftLyrics = verifiedLyrics
        updated.originalShazamAttribution = document.draftShazamAttribution
        updated.originalScrapeStatus = document.effectiveScrapeStatus
        updated.draftScrapeStatus = document.effectiveScrapeStatus
        updated.duration = verified.duration
        updated.sourceHash = writtenHash
        updated.localFileID = backup.committedFileID
        updated.error = renameWarning
        // A failed library-index write must not conceal a successful audio-file write.
        do { try updatePersistedDocument(updated) } catch {
            updated.error = L10n.text(
                "Saved with a backup, but the library list could not be updated. Reimport this file before editing again.",
                "文件已保存并保留备份，但列表状态保存失败。再次编辑前请重新导入此文件。"
            )
        }
        return (updated, backup)
    }

    func backups() throws -> [BackupRecord] {
        try readJournal().sorted { $0.createdAt > $1.createdAt }
    }

    /// Walking the journal backwards resolves a whole batch of chains in one pass.
    /// A restored row is history, and cannot be a successor for a pending undo.
    private func latestSaves(_ journal: [BackupRecord], onSuccessor: ((UUID, UUID) -> Void)? = nil) -> [UUID: BackupRecord] {
        struct FileVersion: Hashable {
            let path: String
            let hash: String
        }
        var next: [UUID: [String: BackupRecord]] = [:]
        var reimported: [FileVersion: BackupRecord] = [:]
        var latest: [UUID: BackupRecord] = [:]
        let ordered = journal.sorted { $0.createdAt > $1.createdAt }
        for row in ordered {
            guard let before = row.libraryRelativePath, let after = row.writtenPath else { continue }
            let path = row.restored ? before : after
            let version = FileVersion(path: path, hash: row.restored ? row.originalHash : row.writtenHash)
            let successor = next[row.documentID]?[path] ?? reimported[version]
            latest[row.id] = successor.flatMap { latest[$0.id] } ?? row
            if let successor { onSuccessor?(row.id, successor.id) }
            if !row.restored {
                next[row.documentID, default: [:]][before] = row
                // Re-import after list removal allocates a new document ID.
                // Link across IDs only when both the original path and full bytes match.
                reimported[FileVersion(path: before, hash: row.originalHash)] = row
            }
        }
        // Undoing A → B after B → C also moves the audio for the already
        // restored second record. Walk restored links back to that earlier owner.
        var previous: [UUID: [String: BackupRecord]] = [:]
        for row in ordered.reversed() {
            guard let before = row.libraryRelativePath, let after = row.writtenPath else { continue }
            if row.restored, latest[row.id]?.id == row.id, let earlier = previous[row.documentID]?[before] {
                latest[row.id] = earlier
            }
            previous[row.documentID, default: [:]][after] = latest[row.id]
        }
        return latest
    }

    private func restorePaths(_ backup: BackupRecord) throws -> (before: URL, after: URL) {
        guard let before = backup.libraryRelativePath, let after = backup.writtenPath else { throw invalidUndoRecord() }
        let original = try lexicalURL(before)
        let written = try lexicalURL(after)
        guard Self.sameFileLocation(original.deletingLastPathComponent(), written.deletingLastPathComponent()),
              original.pathExtension == written.pathExtension else { throw invalidUndoRecord() }
        return (original, written)
    }

    private func restoreSource(_ backup: BackupRecord) throws -> URL {
        let paths = try restorePaths(backup)
        let preferred = backup.restored ? paths.before : paths.after
        if backup.renamePending == true, !Self.sameFileLocation(paths.before, preferred),
           let original = try? validatedLibraryURL(paths.before, requireRegularFile: true),
           let names = try? manager.contentsOfDirectory(atPath: original.deletingLastPathComponent().path),
           names.contains(original.lastPathComponent) {
            let hash = try Self.fileHash(original)
            if hash == backup.originalHash || hash == backup.writtenHash {
                // An interrupted save may never have claimed the destination. A
                // different file or a link can now legitimately occupy that name.
                let written = try? validatedLibraryURL(preferred, requireRegularFile: true)
                if try !names.contains(preferred.lastPathComponent) || written.map({ try Self.fileHash($0) }) != backup.writtenHash {
                    return original
                }
            }
        }
        do {
            let source = try validatedLibraryURL(preferred, requireRegularFile: true)
            // A case-only move may still be pending. Use the spelling actually on disk.
            if !Self.sameFileLocation(paths.before, paths.after),
               paths.before.lastPathComponent.caseInsensitiveCompare(paths.after.lastPathComponent) == .orderedSame {
                let names = try manager.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
                if !names.contains(source.lastPathComponent), names.contains(paths.before.lastPathComponent) {
                    return try validatedLibraryURL(paths.before, requireRegularFile: true)
                }
            }
            return source
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            // Both a journaled save and an interrupted undo can leave the file at
            // its original name. Accept that fallback only after verifying its bytes.
            if !Self.sameFileLocation(paths.before, preferred), let source = try? validatedLibraryURL(paths.before, requireRegularFile: true) {
                let hash = try Self.fileHash(source)
                if hash == backup.writtenHash || hash == backup.originalHash { return source }
            }
            throw message("The local audio file is missing.", "本地音频文件已缺失。")
        }
    }

    private func invalidUndoRecord() -> MusTagError {
        message("This save record is incomplete or damaged. Its changes cannot be undone.",
                "这条保存记录不完整或已损坏，无法撤销此次修改。")
    }

    private func verifiedBackup(_ id: UUID, in journal: [BackupRecord]) throws -> (BackupRecord, AudioMetadataBackup) {
        try Task.checkCancellation()
        guard let backup = journal.first(where: { $0.id == id }) else {
            throw message("This backup could not be found.", "找不到此备份。")
        }
        guard !backup.restored else {
            throw message("This backup has already been restored.", "此备份已恢复。")
        }
        guard SHA256.isDigest(backup.backupHash), SHA256.isDigest(backup.originalHash),
              SHA256.isDigest(backup.writtenHash),
              backup.backupURL.lastPathComponent == id.uuidString + ".mustagbackup" else {
            throw invalidUndoRecord()
        }
        guard let url = try? validatedOwnedURL(backup.backupURL, root: storageDirectory, requireRegularFile: true),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == backup.backupHash else {
            throw message("The backup is missing or failed verification.", "备份文件缺失或校验失败。")
        }
        return (backup, try AudioMetadataBackup(data: data))
    }

    private func stageOriginal(_ backup: BackupRecord, archive: AudioMetadataBackup,
                               current: URL, original: URL) throws -> AudioSnapshot {
        try Task.checkCancellation()
        try ensureAvailableSpace(for: current)
        try archive.restore(from: current, audioRanges: payloadRanges(current), to: original)
        guard try payloadHasher(original) == payloadHasher(current) else {
            throw message("Audio verification failed.", "音频数据校验失败。")
        }
        guard try Self.fileHash(original) == backup.originalHash else {
            throw message("The restored copy failed verification.", "恢复副本校验失败。")
        }
        try Task.checkCancellation()
        let snapshot = try codec.read(from: original)
        try Task.checkCancellation()
        return snapshot
    }

    // Keep hashing, codec reads, reconstruction and the final consumer inside the lifetime
    // of one coordinated input copy. Only the restore consumer can replace the owned file.
    private func withRestoreCopies<T>(_ backup: BackupRecord, journal: [BackupRecord],
                                      read: (URL, URL, URL, RestoreState) throws -> T) throws -> T {
        try Task.checkCancellation()
        let paths = try restorePaths(backup)
        let latest = latestSaves(journal)[backup.id] ?? backup
        let source = try restoreSource(latest)
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let workspace = try makeWorkspace()
        defer { try? manager.removeItem(at: workspace) }
        let current = workspace.appendingPathComponent("current").appendingPathExtension(source.pathExtension)
        let original = workspace.appendingPathComponent("original").appendingPathExtension(source.pathExtension)
        try coordinatedCopy(from: source, to: current)
        let hash = try Self.fileHash(current)
        // A later edit can write exactly the same bytes as an earlier save.
        let newerSave = journal.contains {
            !$0.restored && $0.createdAt > backup.createdAt && $0.writtenHash == hash &&
                ($0.documentID == backup.documentID || $0.originalURL == source ||
                 ($0.libraryRelativePath != nil && $0.libraryRelativePath == backup.libraryRelativePath))
        }
        let state: RestoreState
        if newerSave || (latest.id != backup.id && latest.writtenPath != backup.writtenPath) {
            state = .newerSave
        } else if !Self.sameFileLocation(source, paths.before), try destinationOccupied(paths.before, byOtherThan: source) {
            state = .destinationOccupied
        } else if hash == backup.originalHash {
            state = .alreadyOriginal
        } else if hash == backup.writtenHash {
            state = .ready
        } else {
            state = .externallyChanged
        }
        try Task.checkCancellation()
        return try read(source, current, original, state)
    }

    func previewRestore(_ requested: BackupRecord) throws -> RestorePreview {
        try Task.checkCancellation()
        let journal = try readJournal()
        let (backup, archive) = try verifiedBackup(requested.id, in: journal)
        return try withRestoreCopies(backup, journal: journal) { source, current, original, state in
            let originalName = backup.originalURL.lastPathComponent
            let change = backup.renamedFilename == nil || source.lastPathComponent == originalName ? nil :
                FilenameDiff(before: source.lastPathComponent, after: originalName)
            guard state.canRestore else {
                return RestorePreview(state: state, before: backup.writtenTags, after: backup.originalTags,
                                      recordedBeforeLyrics: backup.writtenLyrics, recordedAfterLyrics: backup.originalLyrics,
                                      filename: change)
            }
            let before = try codec.read(from: current)
            let after = try stageOriginal(backup, archive: archive, current: current, original: original)
            return RestorePreview(state: state, before: before.tags, after: after.tags,
                                  currentCover: before.artwork, restoredCover: after.artwork,
                                  currentLyrics: before.lyrics, restoredLyrics: after.lyrics, filename: change)
        }
    }

    func restore(_ requestedBackup: BackupRecord) throws -> AudioDocument {
        try prepareStorage()
        try Task.checkCancellation()
        let journal = try readJournal()
        let (backup, archive) = try verifiedBackup(requestedBackup.id, in: journal)
        let paths = try restorePaths(backup)
        let destination = paths.before
        let (snapshot, restoredCover, restoredLyrics, mappingWarning, pendingAtOriginal) = try withRestoreCopies(backup, journal: journal) {
            source, current, original, state in
            guard state.canRestore else { throw MusTagError.message(state.message) }
            let snapshot = try stageOriginal(backup, archive: archive, current: current, original: original)
            let cover = try snapshot.artwork.map(storeArtwork)
            let lyrics = try snapshot.lyrics.map(storeLyrics)
            let atOriginal = Self.sameFileLocation(source, destination)
            var warning: String?
            if let from = backup.writtenLibraryRelativePath, let to = backup.libraryRelativePath,
               try !atOriginal || !destinationOccupied(paths.after, byOtherThan: source) {
                // Claim the old name exclusively before changing any bytes. If
                // interrupted here, restoreSource can resume at the original path.
                warning = try moveAndRemap(source, to: destination,
                                           expectedHash: state == .ready ? backup.writtenHash : backup.originalHash,
                                           fromPath: from, toPath: to)
            }
            if state == .ready {
                try coordinatedReplace(destination, with: original, expectedHash: backup.writtenHash, resultHash: backup.originalHash,
                                       checkingCancellation: atOriginal)
            }
            return (snapshot, cover, lyrics, warning, backup.renamePending == true && atOriginal)
        }
        let source = destination
        // Equal-to-original also covers a save cancelled before replacement, or a
        // successful restore interrupted before the journal update.
        var restored = backup
        restored.originalURL = source
        restored.restored = true
        restored.renamePending = nil
        restored.committedFileID = try? deletionIdentity(at: source)?.identity.objectID
        if pendingAtOriginal { restored.writtenLibraryRelativePath = nil }
        try writeJournalRecord(restored, replacing: true)
        // Each archive belongs to its UUID alone. Rename chains use the journal's
        // paths and hashes, never the archive of an already-restored record.
        var warning = mappingWarning
        do { try removeRestoredArchive(backup) }
        catch {
            let cleanup = L10n.text("Restored. The backup will be cleaned up on a later launch.",
                                    "已恢复，未释放的备份将在下次启动时重新清理。")
            warning = [warning, cleanup].compactMap { $0 }.joined(separator: " ")
        }
        var document = AudioDocument(
            id: backup.documentID, url: source,
            original: snapshot.tags, draft: snapshot.tags, duration: snapshot.duration,
            error: warning, sourceHash: backup.originalHash,
            originalArtwork: restoredCover, draftArtwork: restoredCover,
            originalLyrics: restoredLyrics, draftLyrics: restoredLyrics
        )
        document.localFileID = restored.committedFileID
        document.originalShazamAttribution = backup.originalShazamAttribution
        document.draftShazamAttribution = backup.originalShazamAttribution
        let scrapeStatus = backup.originalScrapeStatus
            ?? (backup.originalShazamAttribution != nil ? ScrapeStatus.matched : .pending)
        document.originalScrapeStatus = scrapeStatus
        document.draftScrapeStatus = scrapeStatus
        document.libraryRelativePath = try relativeLibraryPath(source)
        do {
            let existing = try readLibrary().documents.first {
                $0.id == document.id || $0.url.standardizedFileURL == document.url.standardizedFileURL
            }
            document.importFolderIDs = existing?.importFolderIDs
            document.sourceURL = existing?.sourceURL
            try updatePersistedDocument(document)
        } catch {
            document.error = L10n.text(
                "Restored, but the library list could not be updated. Reimport this file before editing again.",
                "文件已恢复，但列表状态保存失败。再次编辑前请重新导入此文件。"
            )
        }
        return document
    }

    func loadDocuments() throws -> [AudioDocument] {
        try loadLibrary().documents
    }

    struct StartupSnapshot {
        fileprivate let data: Data?
        let directory: LibraryDirectory?
    }

    func startupSnapshot() throws -> StartupSnapshot {
        try prepareForLoad()
        guard let data = try indexData() else { return StartupSnapshot(data: nil, directory: nil) }
        var directory = try LibraryIndex.directory(in: data)
        for index in directory.folders.indices {
            let old = directory.folders[index]
            guard let path = old.libraryRelativePath, !path.isEmpty else { throw localImportRequired() }
            directory.folders[index].url = try lexicalURL(path, directory: true)
        }
        return StartupSnapshot(data: data, directory: directory)
    }

    private func prepareForLoad() throws {
        _ = try validatedLibraryURL(libraryDirectory)
        if !manager.fileExists(atPath: storageDirectory.path) {
            try prepareStorage()
        }
        try recoverPendingDeletion()
    }

    func loadLibrary() throws -> AudioLibrary {
        try prepareForLoad()
        return try loadLibrary(from: StartupSnapshot(data: indexData(), directory: nil))
    }

    func loadLibrary(from snapshot: StartupSnapshot) throws -> AudioLibrary {
        guard let data = snapshot.data else { return AudioLibrary(documents: [], folders: []) }
        var library = try decodeLibrary(data)
        let legacy = LibraryIndex.isLegacyDirectoryIndex(data)
        var migrated = legacy
        // A container UUID may change across installs. Only stored relative
        // paths have authority in the Documents root. Never infer a path from a source URL.
        for index in library.folders.indices {
            guard let path = library.folders[index].libraryRelativePath, !path.isEmpty else { throw localImportRequired() }
            library.folders[index].url = try lexicalURL(path, directory: true)
            if legacy, let item = try? deletionIdentity(at: library.folders[index].url), item.isDirectory {
                library.folders[index].localFileID = item.identity.objectID
            }
        }
        for index in library.documents.indices {
            guard let path = library.documents[index].libraryRelativePath else { throw localImportRequired() }
            library.documents[index].url = try lexicalURL(path)
            if let message = library.documents[index].error, LegacyRecognitionCleanup.isObsoleteNotice(message) {
                library.documents[index].error = nil
                migrated = true
            }
            guard library.documents[index].lyricsIndexed != true else { continue }
            do {
                try indexOriginalLyrics(&library.documents[index])
                migrated = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Other tracks remain usable. Retry this row on the next load.
                library.documents[index].error = error.localizedDescription
            }
        }
        if migrated {
            // A caller may have retained the startup snapshot across another store operation.
            guard try indexData() == data else { return try loadLibrary() }
            try writeLibrary(library)
        }
        return library
    }

    private func indexOriginalLyrics(_ document: inout AudioDocument) throws {
        if document.originalLyrics == nil {
            let source = try ownedURL(for: document)
            let workspace = try makeWorkspace()
            defer { try? manager.removeItem(at: workspace) }
            let copy = workspace.appendingPathComponent(source.lastPathComponent)
            guard let before = try deletionIdentity(at: source), !before.isDirectory,
                  document.localFileID == nil || document.localFileID == before.identity.objectID else { throw sourceChanged() }
            try coordinatedCopy(from: source, to: copy)
            guard try Self.fileHash(copy) == document.sourceHash else { throw sourceChanged() }
            guard let after = try deletionIdentity(at: source), before.identity == after.identity else { throw sourceChanged() }
            let reference = try codec.read(from: copy).lyrics.map(storeLyrics)
            if document.draftLyrics == nil { document.draftLyrics = reference }
            document.originalLyrics = reference
            document.localFileID = before.identity.objectID
        }
        document.lyricsIndexed = true
    }

    func persistDocuments(_ documents: [AudioDocument]) throws {
        try prepareStorage()
        var library = try readLibrary()
        library.documents = documents
        try persistLibrary(library)
    }

    func persistLibrary(_ library: AudioLibrary, collectArtwork: Bool = true) throws {
        try prepareStorage()
        try writeLibrary(library)
        if collectArtwork {
            collectUnusedArtwork(in: library)
            collectUnusedLyrics(in: library)
        }
    }

    // Finder and iTunes share Documents with Files. Only list unindexed audio, never
    // infer which app delivered it or import files while the computer is still writing.
    func pendingSharedAudio(in documents: [AudioDocument]) throws -> [LocalFileEntry] {
        try prepareStorage()
        let indexed = Set(documents.compactMap(\.libraryRelativePath))
        let directory = LocalFileTree.openReadOnly(libraryDirectory, flags: O_DIRECTORY)
        guard directory >= 0 else { throw LocalFileTree.posixError() }
        defer { close(directory) }
        var items: [LocalFileEntry] = []
        try LocalFileTree.walk(directory, includeHidden: false) { _, name, info, path in
            guard !indexed.contains(path), AudioFormats.supports((name as NSString).pathExtension) else { return }
            items.append(LocalFileEntry(relativePath: path, url: libraryDirectory.appendingPathComponent(path),
                                        isDirectory: false, fileSize: info.st_size, containsExportableFile: true))
        }
        return items.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    func localFiles(in directory: URL, checkFolderContents: Bool = true) throws -> [LocalFileEntry] {
        try prepareStorage()
        let directory = try validatedLibraryURL(directory)
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw localImportRequired() }
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).compactMap { url in
            // Do not expose links as navigable folders or deletable files.
            let attributes = try manager.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeDirectory else { return nil }
            let validated = try validatedLibraryURL(url)
            return LocalFileEntry(relativePath: try relativeLibraryPath(validated), url: validated,
                                  isDirectory: type == .typeDirectory,
                                  fileSize: type == .typeRegular ? (attributes[.size] as? NSNumber)?.int64Value ?? 0 : 0,
                                  containsExportableFile: type == .typeRegular || !checkFolderContents
                                      || Self.containsExportableFile(in: validated))
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func containsExportableFile(in directory: URL) -> Bool {
        enum Found: Error { case file }
        let fd = LocalFileTree.openReadOnly(directory, flags: O_DIRECTORY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        do { try LocalFileTree.walk(fd, includeHidden: false) { _, _, _, _ in throw Found.file } }
        catch Found.file { return true }
        catch { return false }
        return false
    }

    struct Reconciliation {
        var library: AudioLibrary
        var removedFiles = 0
        var removedFolders = 0
        var removedDrafts = 0
        var historyWarning: String?
        var changed: Bool { removedFiles > 0 || removedFolders > 0 }
    }

    /// The caller holds the exclusive library lease. Only probe indexed locations:
    /// Files may contain new music or renamed files that the user hasn't imported.
    func reconcileExternalRemovals(in library: AudioLibrary) throws -> Reconciliation {
        _ = try validatedLibraryURL(libraryDirectory)
        let root = open(libraryDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if root < 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { if root >= 0 { close(root) } }
        var types: [String: mode_t] = [:]
        func type(at path: String) throws -> mode_t {
            if let cached = types[path] { return cached }
            let kind = try indexedItemType(at: path, root: root)
            types[path] = kind
            return kind
        }

        var result = Reconciliation(library: library)
        var previouslyOccupied = Set<String>(), stillOccupied = Set<String>()
        result.library.documents = try library.documents.filter { document in
            let ids = document.importFolderIDs ?? []
            previouslyOccupied.formUnion(ids)
            if let path = localRecordPath(document.url, relativePath: document.libraryRelativePath),
               try type(at: path) != S_IFREG {
                result.removedFiles += 1
                if document.hasChanges { result.removedDrafts += 1 }
                return false
            }
            stillOccupied.formUnion(ids)
            return true
        }
        let emptied = previouslyOccupied.subtracting(stillOccupied)
        var removedIDs = Set<String>()
        result.library.folders = try library.folders.filter { folder in
            guard let path = localRecordPath(folder.url, relativePath: folder.libraryRelativePath) else { return true }
            if try type(at: path) != S_IFDIR || emptied.contains(folder.id) {
                removedIDs.insert(folder.id)
                return false
            }
            return true
        }
        result.removedFolders = removedIDs.count
        if !removedIDs.isEmpty {
            for index in result.library.documents.indices {
                result.library.documents[index].importFolderIDs?.subtract(removedIDs)
            }
        }

        // Prune even when a file had previously been removed from the home list.
        var imports = try readStoredImportLocations()
        let oldImports = imports
        imports.files = try imports.files.filter { try type(at: $0.value) == S_IFREG }
        imports.folders = try imports.folders.filter { try type(at: $0.value) == S_IFDIR }
        if imports != oldImports { try writeJSON(imports, to: importsURL) }
        try DownloadManifest.lock.withLock {
            var downloads = try readDownloadLocations()
            let previous = downloads
            downloads.files = try downloads.files.filter { try type(at: $0.value) == S_IFREG }
            downloads.directories = try downloads.directories.filter { try type(at: $0.value) == S_IFDIR }
            if downloads != previous { try writeJSON(downloads, to: downloadsURL) }
        }
        if result.changed { try persistLibrary(result.library) }
        // Preserve audio and history independently if a journal or the Files trash is unreadable.
        do { try maintainBackupHistory() }
        catch { result.historyWarning = error.localizedDescription }
        return result
    }

    private func indexedItemType(at path: String, root: Int32) throws -> mode_t {
        if path.isEmpty { return root >= 0 ? S_IFDIR : 0 }
        return try indexedItemStat(at: path, root: root).map { $0.st_mode & S_IFMT } ?? 0
    }

    private func indexedItemStat(at path: String, root: Int32) throws -> stat? {
        guard root >= 0, let components = Self.relativeComponents(path), let name = components.last else { return nil }
        var parent = root
        defer { if parent != root { close(parent) } }
        // Pin each parent by descriptor. A directory replaced by a link between
        // two probes cannot redirect a descendant lookup outside the library.
        func missingOrThrow(_ error: Int32) throws -> stat? {
            if error == ENOENT || error == ENOTDIR || error == ELOOP { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        for component in components.dropLast() {
            let child = openat(parent, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard child >= 0 else { return try missingOrThrow(errno) }
            if parent != root { close(parent) }
            parent = child
        }
        var info = stat()
        guard fstatat(parent, String(name), &info, AT_SYMLINK_NOFOLLOW) == 0 else { return try missingOrThrow(errno) }
        return info
    }

    func missingBackupAudio(in records: [BackupRecord]) -> Set<UUID> {
        let latest = latestSaves(records)
        var available: [UUID: Bool] = [:]
        var simplePaths: [String: Bool] = [:]
        var missing = Set<UUID>()
        for backup in records {
            guard let end = latest[backup.id], let path = end.writtenPath else { continue }
            if available[end.id] == nil {
                if end.renamedFilename == nil {
                    if simplePaths[path] == nil {
                        simplePaths[path] = (try? validatedLibraryURL(lexicalURL(path), requireRegularFile: true)) != nil
                    }
                    available[end.id] = simplePaths[path]
                } else {
                    available[end.id] = (try? restoreSource(end)) != nil
                }
            }
            if available[end.id] == false { missing.insert(backup.id) }
        }
        return missing
    }

    func prepareDeletion(urls: [URL] = [], documentIDs: Set<UUID> = [], folderIDs: Set<String> = [],
                         progress: ProgressHandler? = nil) throws -> LocalDeletionPlan {
        try prepareStorage()
        try recoverPendingDeletion()
        let library = try readLibrary()
        let knownFolders = Set(library.folders.compactMap { localRecordPath($0.url, relativePath: $0.libraryRelativePath) })
        let songs = library.documents.filter { documentIDs.contains($0.id) }
        let folders = library.folders.filter { folderIDs.contains($0.id) }
        guard Set(songs.map(\.id)) == documentIDs, Set(folders.map(\.id)) == folderIDs else { throw indexMismatch() }

        func indexedPath(_ path: String?, directory: Bool) throws -> URL {
            guard let path, !path.isEmpty else { throw indexMismatch() }
            return try libraryURL(relativePath: path, directory: directory)
        }
        let selected = try songs.map { try indexedPath($0.libraryRelativePath, directory: false) }
            + folders.map { try indexedPath($0.libraryRelativePath, directory: true) }
        let caseSensitive = try libraryDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        func key(_ path: String) -> String { caseSensitive == true ? path : path.lowercased() }
        let checkedRoots = Set(try selected.map { key(try relativeLibraryPath($0)) })
        let indexedSongs = selected.isEmpty ? [:] : Dictionary(grouping: library.documents) { $0.libraryRelativePath.map(key) }
        let indexedFolders = selected.isEmpty ? [:] : Dictionary(grouping: library.folders) { $0.libraryRelativePath.map(key) }
        let libraryPath = Self.filePathComponents(libraryDirectory)
        let targets = try (urls + selected).map { url in
            let local = try validatedLibraryURL(url)
            return (url: local, path: Self.filePathComponents(local))
        }.sorted { $0.path.count < $1.path.count }
        var roots: [(url: URL, path: [String])] = []
        for target in targets {
            guard target.path != libraryPath else { throw deletionError() }
            if roots.contains(where: { target.path.starts(with: $0.path) }) { continue }
            roots.append(target)
        }
        guard !roots.isEmpty else { throw deletionError() }
        var entries: [LocalDeletionEntry] = []
        func snapshot(_ url: URL, insideListSelection: Bool = false) throws {
            try Task.checkCancellation()
            progress?(FileProgress(url: url))
            let local = try validatedLibraryURL(url)
            let path = try relativeLibraryPath(local)
            guard !path.isEmpty else { throw deletionError() }
            guard let item = try deletionIdentity(at: local) else {
                entries.append(LocalDeletionEntry(relativePath: path,
                                                  isDirectory: knownFolders.contains(path) || url.hasDirectoryPath,
                                                  identity: nil))
                return
            }
            var entry = LocalDeletionEntry(relativePath: path, isDirectory: item.isDirectory, identity: item.identity)
            let pathKey = key(path)
            let checked = insideListSelection || checkedRoots.contains(pathKey)
            if checked, let folders = indexedFolders[pathKey] {
                guard item.isDirectory, folders.allSatisfy({ $0.localFileID == item.identity.objectID }) else {
                    throw indexMismatch()
                }
            }
            if checked, let songs = indexedSongs[pathKey], let expected = songs.first?.sourceHash {
                guard !item.isDirectory, SHA256.isDigest(expected),
                      songs.allSatisfy({ $0.localFileID == item.identity.objectID && $0.sourceHash == expected }) else {
                    throw indexMismatch()
                }
                entry.expectedHash = expected
            }
            entries.append(entry)
            if item.isDirectory {
                for child in try manager.contentsOfDirectory(at: local, includingPropertiesForKeys: nil) {
                    try snapshot(child, insideListSelection: checked)
                }
            }
        }
        for root in roots { try snapshot(root.url) }
        guard let identity = try deletionIdentity(at: libraryDirectory), identity.isDirectory else { throw deletionError() }
        if !selected.isEmpty {
            let folders = Dictionary(uniqueKeysWithValues: entries.filter(\.isDirectory).map { ($0.relativePath, $0) })
            for entry in entries where entry.expectedHash != nil {
                try checkOrDeleteSnapshot(entry, rootIdentity: identity.identity, directories: folders, deleting: false)
            }
        }
        return LocalDeletionPlan(roots: roots.map(\.url), rootIdentity: identity.identity, entries: entries)
    }

    func deleteLocalFiles(_ plan: LocalDeletionPlan, progress: ProgressHandler? = nil) throws -> LocalDeletionResult {
        try prepareStorage()
        try recoverPendingDeletion()
        try validateDeletionPlan(plan)
        // Decode all affected indexes before deleting bytes. Corrupt metadata
        // must not turn an otherwise harmless request into an untracked delete.
        _ = try readLibrary()
        _ = try readStoredImportLocations()
        _ = try readDownloadLocations()
        _ = try readJournal(forCleanup: true)
        try writeJSON(plan, to: deletionURL)
        return try executeDeletion(plan, progress: progress)
    }

    private func recoverPendingDeletion() throws {
        var info = stat()
        guard lstat(deletionURL.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        _ = try validatedOwnedURL(deletionURL, root: storageDirectory, requireRegularFile: true)
        let plan = try JSONDecoder().decode(LocalDeletionPlan.self, from: Data(contentsOf: deletionURL))
        _ = try executeDeletion(plan)
    }

    private func validateDeletionPlan(_ plan: LocalDeletionPlan) throws {
        guard !plan.entries.isEmpty,
              Set(plan.entries.map(\.relativePath)).count == plan.entries.count,
              let root = try deletionIdentity(at: libraryDirectory), root.isDirectory,
              plan.rootIdentity.matches(root.identity, isDirectory: true) else { throw deletionError() }
        for entry in plan.entries {
            guard !entry.relativePath.isEmpty else { throw deletionError() }
            _ = try libraryURL(relativePath: entry.relativePath, directory: entry.isDirectory)
        }
    }

    private func executeDeletion(_ plan: LocalDeletionPlan, progress: ProgressHandler? = nil) throws -> LocalDeletionResult {
        try validateDeletionPlan(plan)
        var library = try readLibrary()
        var locations = try readStoredImportLocations()
        var downloads = try readDownloadLocations()
        var deleted = Set<String>()
        var unlinkedFiles = Set<LocalFileObjectID>()
        var deletedDirectories = Set<String>()
        var deletedFileCount = 0
        var deletedFolderCount = 0
        var failures: [String] = []
        let directorySnapshots = Dictionary(uniqueKeysWithValues: plan.entries.filter(\.isDirectory).map { ($0.relativePath, $0) })
        // Children go first, and rmdir below removes only empty directories.
        // Newly added files therefore survive without being covered by this plan.
        let entries = plan.entries.sorted {
            let left = $0.relativePath.split(separator: "/").count
            let right = $1.relativePath.split(separator: "/").count
            if left != right { return left > right }
            return !$0.isDirectory && $1.isDirectory
        }
        for entry in entries {
            progress?(FileProgress(url: libraryDirectory.appendingPathComponent(entry.relativePath), completed: deleted.count))
            do {
                let removedLastLink = try coordinatedDelete(entry, rootIdentity: plan.rootIdentity, directories: directorySnapshots)
                if removedLastLink, let id = entry.identity?.objectID { unlinkedFiles.insert(id) }
                deleted.insert(entry.relativePath)
                if entry.isDirectory { deletedDirectories.insert(entry.relativePath); deletedFolderCount += 1 }
                else { deletedFileCount += 1 }
            } catch {
                failures.append(entry.relativePath + ": " + error.localizedDescription)
            }
        }
        func wasDeleted(_ path: String) -> Bool {
            deleted.contains(path) || deletedDirectories.contains { path.hasPrefix($0 + "/") }
        }
        library.documents.removeAll { document in
            localRecordPath(document.url, relativePath: document.libraryRelativePath).map(wasDeleted) ?? false
        }
        let removedFolderIDs = Set(library.folders.filter { folder in
            localRecordPath(folder.url, relativePath: folder.libraryRelativePath).map(wasDeleted) ?? false
        }.map(\.id))
        library.folders.removeAll { removedFolderIDs.contains($0.id) }
        for index in library.documents.indices {
            library.documents[index].importFolderIDs?.subtract(removedFolderIDs)
        }
        locations.files = locations.files.filter { !wasDeleted($0.value) }
        locations.folders = locations.folders.filter { !wasDeleted($0.value) }
        downloads.files = downloads.files.filter { !wasDeleted($0.value) }
        downloads.directories = downloads.directories.filter { !wasDeleted($0.value) }
        // The intent remains durable until every index is updated. Replaying
        // absent files after a crash is safe and completes these writes.
        try writeLibrary(library)
        try writeJSON(locations, to: importsURL)
        try writeJSON(downloads, to: downloadsURL)
        let deletedFiles = entries.filter { !$0.isDirectory && deleted.contains($0.relativePath) }
        try maintainBackupHistory(deletedFiles: deletedFiles, unlinkedFiles: unlinkedFiles)
        try manager.removeItem(at: deletionURL)
        collectUnusedArtwork(in: library)
        return LocalDeletionResult(library: library, deletedPaths: deleted,
                                   deletedFileCount: deletedFileCount, deletedFolderCount: deletedFolderCount,
                                   failures: failures)
    }

    private func readStoredImportLocations() throws -> ImportLocations {
        guard manager.fileExists(atPath: importsURL.path) else { return ImportLocations() }
        _ = try validatedOwnedURL(importsURL, root: storageDirectory, requireRegularFile: true)
        return try ImportLocations.read(from: storageDirectory)
    }

    private func readDownloadLocations() throws -> DownloadManifest {
        guard manager.fileExists(atPath: downloadsURL.path) else { return DownloadManifest() }
        _ = try validatedOwnedURL(downloadsURL, root: storageDirectory, requireRegularFile: true)
        return try JSONDecoder().decode(DownloadManifest.self, from: Data(contentsOf: downloadsURL))
    }

    private func localRecordPath(_ url: URL, relativePath: String?) -> String? {
        if let relativePath { return relativePath }
        guard isLibraryLocation(url) else { return nil }
        return Self.filePathComponents(url).dropFirst(Self.filePathComponents(libraryDirectory).count).joined(separator: "/")
    }

    private func deletionIdentity(at url: URL) throws -> (identity: LocalFileIdentity, isDirectory: Bool)? {
        var information = stat()
        guard lstat(url.path, &information) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let type = information.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { throw deletionError() }
        return (LocalFileIdentity(information), type == S_IFDIR)
    }

    private func coordinatedDelete(_ entry: LocalDeletionEntry, rootIdentity: LocalFileIdentity,
                                   directories: [String: LocalDeletionEntry]) throws -> Bool {
        let url = try libraryURL(relativePath: entry.relativePath, directory: entry.isDirectory)
        // A disappeared folder/file is a successful cleanup, but a replaced
        // ancestor must not redirect the request into a different tree.
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { coordinated in
            result = Result {
                guard Self.sameFileLocation(coordinated, url) else { throw deletionError() }
                return try checkOrDeleteSnapshot(entry, rootIdentity: rootIdentity, directories: directories, deleting: true)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw deletionError() }
        return try result.get()
    }

    @discardableResult
    private func checkOrDeleteSnapshot(_ entry: LocalDeletionEntry, rootIdentity: LocalFileIdentity,
                                       directories: [String: LocalDeletionEntry], deleting: Bool) throws -> Bool {
        _ = try validatedLibraryURL(libraryDirectory)
        var descriptor = open(libraryDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(descriptor) }
        var rootInfo = stat()
        guard fstat(descriptor, &rootInfo) == 0,
              rootIdentity.matches(LocalFileIdentity(rootInfo), isDirectory: true) else { throw deletionError() }
        let parts = entry.relativePath.split(separator: "/").map(String.init)
        var parentPath = ""
        for part in parts.dropLast() {
            let next = openat(descriptor, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else {
                if errno == ENOENT { return false }
                if errno == ENOTDIR || errno == ELOOP { throw deletionChanged() }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            close(descriptor)
            descriptor = next
            parentPath += parentPath.isEmpty ? part : "/" + part
            if let snapshot = directories[parentPath] {
                var information = stat()
                guard fstat(descriptor, &information) == 0, let previous = snapshot.identity,
                      previous.matches(LocalFileIdentity(information), isDirectory: true) else { throw deletionChanged() }
            }
        }
        guard let name = parts.last else { throw deletionError() }
        var information = stat()
        guard fstatat(descriptor, name, &information, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let expectedType = entry.isDirectory ? S_IFDIR : S_IFREG
        guard information.st_mode & S_IFMT == expectedType, let previous = entry.identity,
              previous.matches(LocalFileIdentity(information), isDirectory: entry.isDirectory) else { throw deletionChanged() }
        if entry.expectedHash != nil {
            try verifyDeletionContents(at: descriptor, name: name, entry: entry)
        }
        guard deleting else { return false }
        guard unlinkat(descriptor, name, entry.isDirectory ? AT_REMOVEDIR : 0) == 0 else {
            if errno == ENOENT { return false }
            if errno == ENOTEMPTY { throw deletionChanged() }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return !entry.isDirectory && information.st_nlink == 1
    }

    // Use the open file both for hashing and identity checks. Recheck the
    // directory entry after reading, while the writer still holds file coordination.
    private func verifyDeletionContents(at parent: Int32, name: String, entry: LocalDeletionEntry) throws {
        guard let expected = entry.expectedHash, let identity = entry.identity else { throw indexMismatch() }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw indexMismatch() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              identity.matches(LocalFileIdentity(info), isDirectory: false),
              try Self.fileHash(file, checkingCancellation: true) == expected,
              fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
              identity.matches(LocalFileIdentity(info), isDirectory: false) else { throw indexMismatch() }
    }

    private func indexMismatch() -> MusTagError {
        message("The item on disk no longer matches the library entry. Reimport it to review the current file before deleting.",
                "磁盘项目与资料库记录不一致。请重新导入并核对当前文件后再删除。")
    }

    private func deletionError() -> MusTagError {
        message("Only regular files and folders inside the MusTag folder can be deleted. Symbolic links are not supported.",
                "只能删除 MusTag 资料库内的普通文件和文件夹，不支持符号链接。")
    }

    private func deletionChanged() -> MusTagError {
        message("This item changed after the deletion preview. Review it again before deleting.",
                "此项目在删除预览后发生了变化，请重新确认后删除。")
    }

    private func importOne(_ source: URL, folderID: String? = nil, locations: inout ImportLocations,
                           libraryIndex: ImportLibraryIndex,
                           storedCovers: inout Set<String>, storedLyrics: inout Set<String>,
                           seen: inout [String: Int], documents: inout [AudioDocument]) throws {
        guard source.isFileURL else { throw localImportRequired() }
        let identity = source.standardizedFileURL.absoluteString
        if let index = seen[identity] {
            if let folderID {
                documents[index].importFolderIDs = (documents[index].importFolderIDs ?? []).union([folderID])
            }
            return
        }
        let mapped: URL?
        if isLibraryLocation(source) {
            mapped = try validatedLibraryURL(source, requireRegularFile: true)
        } else {
            mapped = try locations.files[identity].map { try libraryURL(relativePath: $0) }
        }
        if let mapped, let index = seen[mapped.standardizedFileURL.absoluteString] {
            if let folderID {
                documents[index].importFolderIDs = (documents[index].importFolderIDs ?? []).union([folderID])
            }
            seen[identity] = index
            return
        }
        let workspace = try makeWorkspace()
        defer { try? manager.removeItem(at: workspace) }
        let staged = workspace.appendingPathComponent("original").appendingPathExtension(source.pathExtension)
        let existing = mapped.flatMap { manager.fileExists(atPath: $0.path) ? $0 : nil }
        let input = try existing.map { try validatedLibraryURL($0, requireRegularFile: true) } ?? source
        let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw localImportRequired() }
        try ensureAvailableSpace(for: input)
        try coordinatedCopy(from: input, to: staged)
        try Task.checkCancellation()
        let hash = try Self.fileHash(staged)
        let snapshot = try codec.read(from: staged)
        let local: URL
        if let existing {
            local = existing
        } else {
            let parent: URL
            if let mapped { parent = mapped.deletingLastPathComponent() }
            else if folderID != nil {
                parent = try mappedFolder(for: source.deletingLastPathComponent(), locations: locations) ?? libraryDirectory
            } else { parent = libraryDirectory }
            _ = try validatedLibraryURL(parent)
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            _ = try validatedLibraryURL(parent)
            local = try LocalLibraryNames.claim(mapped?.lastPathComponent ?? source.lastPathComponent, in: parent) {
                try manager.moveItem(at: staged, to: $0)
            }
            try synchronizeFile(local)
        }
        let relativePath = try relativeLibraryPath(local)
        if !isLibraryLocation(source), locations.files[identity] != relativePath {
            locations.files[identity] = relativePath
            try writeJSON(locations, to: importsURL)
        }
        let previous = libraryIndex.document(relativePath: relativePath, local: local, source: source)
        let cover = try snapshot.artwork.map { try storeArtwork($0, verified: &storedCovers) }
        let lyrics = try snapshot.lyrics.map { try storeLyrics($0, verified: &storedLyrics) }
        documents.append(AudioDocument(
            id: previous?.id ?? UUID(),
            url: local,
            original: snapshot.tags, draft: snapshot.tags, duration: snapshot.duration,
            error: nil, sourceHash: hash, localFileID: try deletionIdentity(at: local)?.identity.objectID,
            originalArtwork: cover, draftArtwork: cover,
            originalLyrics: lyrics, draftLyrics: lyrics,
            importFolderIDs: folderID.map { Set([$0]) },
            sourceURL: isLibraryLocation(source) ? previous?.sourceURL : source.standardizedFileURL,
            libraryRelativePath: relativePath
        ))
        seen[identity] = documents.count - 1
        seen[local.standardizedFileURL.absoluteString] = documents.count - 1
    }

    /// The startup caller holds this lease across deletion recovery, library
    /// reconciliation and collection. Never sweep a workspace owned by another task.
    func sweepInterruptedFiles(holding lease: LocalLibraryAccess.Lease,
                               temporaryFilesPredating cutoff: Date? = AudioFileStore.processStart) throws {
        guard LocalLibraryAccess.shared.holdsExclusiveLease(lease, for: libraryDirectory) else {
            throw POSIXError(.EBUSY)
        }
        let library = try readLibrary()
        let retained = Set(library.documents.flatMap { [$0.originalArtwork?.digest, $0.draftArtwork?.digest].compactMap { $0 } })
        let retainedLyrics = Set(library.documents.flatMap { [$0.originalLyrics?.digest, $0.draftLyrics?.digest].compactMap { $0 } })
        try sweepDirectory(stagingDirectory, root: storageDirectory) { _, _ in true }
        try sweepDirectory(artworkDirectory, root: storageDirectory) { name, info in
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            return !retained.contains(name)
        }
        try sweepDirectory(lyricsDirectory, root: storageDirectory) { name, info in
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            return !retainedLyrics.contains(name)
        }
        guard let cutoff else {
            throw message("Could not determine when this session started. Temporary downloads were kept.",
                          "无法确定本次启动时间，已保留临时下载文件。")
        }
        if Self.sameFileLocation(storageDirectory, Self.defaultStorageDirectory) {
            try sweepDirectory(storageDirectory, root: storageDirectory) { name, info in
                isUnregisteredSupportFile(name, info: info, predating: cutoff)
            }
        }
        try sweepDirectory(temporaryDirectory, root: temporaryDirectory, protectingFilesSince: cutoff) { name, info in
            guard Self.wasCreatedBefore(info, cutoff) else { return false }
            return Self.isInterruptedTemporaryItem(name, type: info.st_mode & S_IFMT)
        }
    }

    /// The private app-support root is shared with the server configuration
    /// writer. Keep its atomic auxiliaries from this process and all directories.
    func isUnregisteredSupportFile(_ name: String, info: stat, predating cutoff: Date) -> Bool {
        guard info.st_mode & S_IFMT == S_IFREG, Self.wasCreatedBefore(info, cutoff) else { return false }
        let durable = [documentsURL, journalURL, importsURL, deletionURL, downloadsURL].map(\.lastPathComponent)
        return !(durable + [ConnectionStore.filename]).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    // The first sweep may run well after launch if a transfer owns the library.
    // SDK requests (including directory listings) can also create CFNetwork files.
    // Use the actual process birth time, never the start time of the sweep.
    static let processStart: Date? = {
        var keys = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.size
        guard sysctl(&keys, 4, &info, &length, nil, 0) == 0, length == MemoryLayout<kinfo_proc>.size else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    private static func wasCreatedBefore(_ info: stat, _ cutoff: Date) -> Bool {
        // ctime also protects a file renamed or touched by this process.
        [info.st_birthtimespec, info.st_ctimespec, info.st_mtimespec].allSatisfy {
            $0.tv_sec > 0 && Double($0.tv_sec) + Double($0.tv_nsec) / 1_000_000_000 < cutoff.timeIntervalSince1970
        }
    }

    private static func isInterruptedTemporaryItem(_ name: String, type: mode_t) -> Bool {
        func uuid(after prefix: String, in stem: String) -> Bool {
            stem.hasPrefix(prefix) && UUID(uuidString: String(stem.dropFirst(prefix.count))) != nil
        }
        // Foundation uses a six-character mkstemp suffix for both on iOS.
        func generatedName(_ stem: String, prefix: String) -> Bool {
            guard stem.hasPrefix(prefix) else { return false }
            let suffix = stem.dropFirst(prefix.count).utf8
            return suffix.count == 6 && suffix.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        }
        if type == S_IFDIR {
            return uuid(after: "MusTag-recognition-", in: name) || uuid(after: "MusTag-export-", in: name) || generatedName(name, prefix: "NSIRD_MusTag_")
        }
        guard type == S_IFREG else { return false }
        if uuid(after: "MusTag-WebDAV-", in: name) || uuid(after: ".mustag-download-", in: name) { return true }
        let file = name as NSString
        let stem = file.deletingPathExtension
        if file.pathExtension == "tmp" && generatedName(stem, prefix: "CFNetworkDownload_") { return true }
        return AudioFormats.supports(file.pathExtension)
            && (uuid(after: "MusTag-download-", in: stem) || uuid(after: "MusTag-wifi-", in: stem))
    }

    private func sweepDirectory(_ directory: URL, root: URL, protectingFilesSince cutoff: Date? = nil,
                                matching: (String, stat) -> Bool) throws {
        _ = try validatedOwnedURL(directory, root: root)
        let path = Self.filePathComponents(directory), library = Self.filePathComponents(libraryDirectory)
        guard !path.starts(with: library), !library.starts(with: path) else { throw localImportRequired() }
        let fd = LocalFileTree.openReadOnly(directory, flags: O_DIRECTORY)
        guard fd >= 0 else {
            if errno == ENOENT { return }
            throw LocalFileTree.posixError()
        }
        defer { close(fd) }
        try LocalFileTree.removeContents(in: fd) { name, info in
            guard matching(name, info) else { return false }
            guard let cutoff, info.st_mode & S_IFMT == S_IFDIR else { return true }
            // Editing an existing child can leave the parent directory's times
            // unchanged. Retain a whole temporary operation if any file is new.
            var predatesLaunch = true
            try LocalFileTree.withChildDirectory(in: fd, name: name, expected: info) { child in
                try LocalFileTree.walk(child) { _, _, file, _ in
                    if !Self.wasCreatedBefore(file, cutoff) { predatesLaunch = false }
                }
            }
            return predatesLaunch
        }
    }

    private func prepareStorage() throws {
        _ = try validatedLibraryURL(libraryDirectory)
        for directory in [storageDirectory, backupDirectory, stagingDirectory] {
            _ = try validatedOwnedURL(directory, root: storageDirectory)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = try validatedOwnedURL(directory, root: storageDirectory)
        }
        try manager.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        _ = try validatedLibraryURL(libraryDirectory)
        var root = storageDirectory
        if try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
        }
    }

    private func localFolder(for source: URL, locations: inout ImportLocations,
                             libraryIndex: ImportLibraryIndex) throws -> AudioFolder {
        guard source.isFileURL else { throw localImportRequired() }
        let identity = source.standardizedFileURL.absoluteString
        let local: URL
        if isLibraryLocation(source) {
            local = try validatedLibraryURL(source)
        } else if let mapped = try mappedFolder(for: source, locations: locations) {
            local = mapped
        } else {
            local = try DownloadManifest.lock.withLock {
                let reserved = Array(try readDownloadLocations().directories.values) + locations.folders.values
                return try LocalLibraryNames.createFolder(named: source.lastPathComponent, in: libraryDirectory, reserved: reserved)
            }
        }
        try manager.createDirectory(at: local, withIntermediateDirectories: true)
        _ = try validatedLibraryURL(local)
        let relativePath = try relativeLibraryPath(local)
        if !isLibraryLocation(source), locations.folders[identity] != relativePath {
            locations.folders[identity] = relativePath
            try writeJSON(locations, to: importsURL)
        }
        let previous = libraryIndex.folder(relativePath: relativePath, local: local, source: source)
        return AudioFolder(url: local,
                           sourceURL: isLibraryLocation(source) ? previous?.sourceURL : source.standardizedFileURL,
                           libraryRelativePath: relativePath, persistentID: previous?.id ?? identity,
                           localFileID: try deletionIdentity(at: local)?.identity.objectID)
    }

    private func mappedFolder(for source: URL, locations: ImportLocations) throws -> URL? {
        let sourceComponents = Self.filePathComponents(source)
        let matching = locations.folders.compactMap { key, value -> (Int, String)? in
            guard let original = URL(string: key), original.isFileURL else { return nil }
            let components = Self.filePathComponents(original)
            guard sourceComponents.starts(with: components) else { return nil }
            return (components.count, value)
        }.max { $0.0 < $1.0 }
        guard let (depth, path) = matching else { return nil }
        var result = try libraryURL(relativePath: path, directory: true)
        for component in sourceComponents.dropFirst(depth) {
            result.appendPathComponent(component, isDirectory: true)
        }
        return try validatedLibraryURL(result)
    }

    private func readImportLocations(library: AudioLibrary) throws -> ImportLocations {
        var locations = try readStoredImportLocations()
        for document in library.documents {
            if let source = document.sourceURL, source.isFileURL, let path = document.libraryRelativePath {
                locations.files[source.standardizedFileURL.absoluteString] = path
            }
        }
        for folder in library.folders {
            if let source = folder.sourceURL, source.isFileURL, let path = folder.libraryRelativePath {
                locations.folders[source.standardizedFileURL.absoluteString] = path
            }
        }
        return locations
    }

    private func isLibraryLocation(_ url: URL) -> Bool {
        url.isFileURL && Self.filePathComponents(url).starts(with: Self.filePathComponents(libraryDirectory))
    }

    // Compare locations without consulting the leaf's type or resolving symlinks.
    // Only the two Darwin system aliases are interchangeable.
    private static func filePathComponents(_ url: URL) -> [String] {
        var components = url.standardized.pathComponents
        if components.starts(with: ["/", "private", "var"]) || components.starts(with: ["/", "private", "tmp"]) {
            components.remove(at: 1)
        }
        return components
    }

    static func sameFileLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.isFileURL && rhs.isFileURL && lhs.host == rhs.host
            && !lhs.pathComponents.contains("..") && !rhs.pathComponents.contains("..")
            && filePathComponents(lhs) == filePathComponents(rhs)
    }

    private static func relativeComponents(_ path: String) -> [Substring]? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            return nil
        }
        return components
    }

    private func lexicalURL(_ relativePath: String, directory: Bool = false) throws -> URL {
        if relativePath.isEmpty, directory { return libraryDirectory }
        guard Self.relativeComponents(relativePath) != nil else { throw localImportRequired() }
        return libraryDirectory.appendingPathComponent(relativePath, isDirectory: directory)
    }

    private func libraryURL(relativePath: String, directory: Bool = false) throws -> URL {
        try validatedLibraryURL(lexicalURL(relativePath, directory: relativePath.isEmpty || directory))
    }

    private func relativeLibraryPath(_ url: URL) throws -> String {
        let local = try validatedLibraryURL(url)
        return Self.filePathComponents(local).dropFirst(Self.filePathComponents(libraryDirectory).count).joined(separator: "/")
    }

    private func ownedURL(for document: AudioDocument) throws -> URL {
        guard let path = document.libraryRelativePath else { throw localImportRequired() }
        return try validatedLibraryURL(lexicalURL(path), requireRegularFile: true)
    }

    func recognitionURL(_ document: AudioDocument) throws -> URL {
        try ownedURL(for: document)
    }

    struct VerifiedExportFile: Equatable, Sendable {
        let documentID: UUID?
        let url: URL
        let fileSize: Int64

        init(documentID: UUID? = nil, url: URL, fileSize: Int64) {
            self.documentID = documentID
            self.url = url
            self.fileSize = fileSize
        }
    }

    struct ExportVerificationResult: Equatable, Sendable {
        var copies: AudioExportCopies?
        var files: [VerifiedExportFile] = []
        var missing: [String] = []
    }

    /// Validates `libraryDirectory` once per export batch and reuses `O_NOFOLLOW`
    /// directory descriptors so verifying hundreds of files in the same folder
    /// avoids repeated `resolvingSymlinksInPath()` and per-component `lstat`.
    private final class ExportLibraryCursor {
        private static let maxCachedDirectories = 32
        private let root: URL
        private let rootPath: [String]
        private let rootFD: Int32
        private var directoryFDs: [String: Int32] = [:]

        init?(libraryDirectory: URL) {
            let rootPath = AudioFileStore.filePathComponents(libraryDirectory)
            guard AudioFileStore.filePathComponents(libraryDirectory.resolvingSymlinksInPath()) == rootPath else {
                return nil
            }
            let fd = LocalFileTree.openReadOnly(libraryDirectory, flags: O_DIRECTORY)
            guard fd >= 0 else { return nil }
            self.root = libraryDirectory
            self.rootPath = rootPath
            self.rootFD = fd
        }

        deinit {
            for fd in directoryFDs.values { close(fd) }
            close(rootFD)
        }

        private func relativeComponents(for url: URL) -> [String]? {
            guard url.isFileURL, url.host == root.host, !url.pathComponents.contains("..") else { return nil }
            let path = AudioFileStore.filePathComponents(url)
            guard path.starts(with: rootPath) else { return nil }
            return Array(path.dropFirst(rootPath.count))
        }

        private func openParentDirectory(segments: ArraySlice<String>, transientFDs: inout [Int32]) -> Int32? {
            guard !segments.isEmpty else { return rootFD }
            if segments.count == 1, let only = segments.first, let cached = directoryFDs[only] {
                return cached
            }
            let fullKey = segments.count == 1 ? segments.first! : segments.joined(separator: "/")
            if let cached = directoryFDs[fullKey] { return cached }
            if directoryFDs.count + segments.count > Self.maxCachedDirectories {
                for fd in directoryFDs.values { close(fd) }
                directoryFDs.removeAll(keepingCapacity: true)
            }
            var currentFD = rootFD
            var key = ""
            for segment in segments {
                key = key.isEmpty ? segment : key + "/" + segment
                if let cached = directoryFDs[key] {
                    currentFD = cached
                } else {
                    let nextFD = openat(currentFD, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard nextFD >= 0 else { return nil }
                    if directoryFDs.count < Self.maxCachedDirectories {
                        directoryFDs[key] = nextFD
                    } else {
                        transientFDs.append(nextFD)
                    }
                    currentFD = nextFD
                }
            }
            return currentFD
        }

        func withEntry<T>(
            at url: URL,
            body: (_ normalized: URL, _ suffix: [String], _ parentFD: Int32, _ name: String?, _ info: stat) throws -> T
        ) rethrows -> T? {
            guard let suffix = relativeComponents(for: url) else { return nil }
            let normalized = url.standardizedFileURL
            if suffix.isEmpty {
                var info = stat()
                guard fstat(rootFD, &info) == 0 else { return nil }
                return try body(normalized, suffix, rootFD, nil, info)
            }
            return try withChild(components: suffix) { parent, name, info in
                try body(normalized, suffix, parent, name, info)
            }
        }

        // Indexed documents already carry a relative path. Validate it directly
        // instead of building an absolute URL and normalizing it back to components.
        func withDocument<T>(
            path: String,
            body: (Int32, String, stat) throws -> T
        ) rethrows -> T? {
            // Each component must be a single POSIX name even with combining characters.
            guard let parts = AudioFileStore.relativeComponents(path),
                  parts.allSatisfy({ !$0.utf8.contains(UInt8(ascii: "/")) }) else { return nil }
            return try withChild(components: parts.map(String.init), body: body)
        }

        private func withChild<T>(
            components suffix: [String],
            body: (Int32, String, stat) throws -> T
        ) rethrows -> T? {
            guard let top = suffix.first, top.caseInsensitiveCompare(".Trash") != .orderedSame else { return nil }
            var transientFDs: [Int32] = []
            defer { for fd in transientFDs { close(fd) } }
            guard let parentFD = openParentDirectory(segments: suffix.dropLast(), transientFDs: &transientFDs),
                  let leaf = suffix.last else { return nil }
            var info = stat()
            guard fstatat(parentFD, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            return try body(parentFD, leaf, info)
        }
    }

    func verifiedExportFiles(for documents: [AudioDocument]) -> ExportVerificationResult {
        var result = ExportVerificationResult()
        guard !documents.isEmpty else { return result }
        guard let cursor = ExportLibraryCursor(libraryDirectory: libraryDirectory) else {
            result.missing = documents.map(\.fileName)
            return result
        }
        guard let copies = try? AudioExportCopies(in: temporaryDirectory) else {
            result.missing = documents.map(\.fileName)
            return result
        }
        result.copies = copies
        result.files.reserveCapacity(documents.count)
        var seen = Set<String>()
        for document in documents {
            if Task.isCancelled { break }
            guard let path = document.libraryRelativePath else {
                result.missing.append(document.fileName)
                continue
            }
            if !seen.insert(path).inserted { continue }
            let verified = try? cursor.withDocument(path: path) { parentFD, name, info -> VerifiedExportFile in
                guard info.st_mode & S_IFMT == S_IFREG,
                      document.localFileID == nil || document.localFileID == LocalFileObjectID(info),
                      SHA256.isDigest(document.sourceHash) else { throw sourceChanged() }
                let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { throw LocalFileTree.posixError() }
                defer { close(fd) }
                var opened = stat()
                guard fstat(fd, &opened) == 0, LocalFileIdentity(info) == LocalFileIdentity(opened) else { throw sourceChanged() }

                var copy = copies.directory.appendingPathComponent(name, isDirectory: false)
                if manager.fileExists(atPath: copy.path) {
                    let folder = copies.directory.appendingPathComponent(document.id.uuidString, isDirectory: true)
                    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                    copy = folder.appendingPathComponent(name, isDirectory: false)
                }
                if fclonefileat(fd, AT_FDCWD, copy.path, 0) != 0 {
                    let out = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                    guard out >= 0 else { throw LocalFileTree.posixError() }
                    defer { close(out) }
                    guard fcopyfile(fd, out, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw LocalFileTree.posixError() }
                }
                guard try Self.fileHash(copy) == document.sourceHash else { throw sourceChanged() }
                return VerifiedExportFile(documentID: document.id, url: copy, fileSize: Int64(opened.st_size))
            }
            if let verified { result.files.append(verified) }
            else { result.missing.append(document.fileName) }
        }
        return result
    }

    func verifiedExportFiles(for urls: [URL], expandDirectories: Bool = false) -> ExportVerificationResult {
        var result = ExportVerificationResult()
        guard !urls.isEmpty else { return result }
        guard let cursor = ExportLibraryCursor(libraryDirectory: libraryDirectory) else {
            result.missing = urls.map(\.lastPathComponent)
            return result
        }
        var seen = Set<String>()
        for rawURL in urls {
            let handled: Bool = cursor.withEntry(at: rawURL) { normalized, suffix, parentFD, name, info in
                let mode = info.st_mode & S_IFMT
                if mode == S_IFREG {
                    if seen.insert(normalized.path).inserted {
                        result.files.append(VerifiedExportFile(url: normalized, fileSize: Int64(info.st_size)))
                    }
                    return true
                }
                guard mode == S_IFDIR, expandDirectories else { return false }
                let dirFD: Int32
                if let name {
                    dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                } else {
                    dirFD = openat(parentFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard dirFD >= 0 else { return false }
                defer { close(dirFD) }
                var opened = stat()
                guard fstat(dirFD, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                    return false
                }
                var collected: [(relative: String, file: VerifiedExportFile)] = []
                do {
                    // `LocalFileTree.walk` opens every subdirectory with O_DIRECTORY | O_NOFOLLOW
                    // and stats entries with AT_SYMLINK_NOFOLLOW, skipping symlinks and hidden files.
                    try LocalFileTree.walk(dirFD, includeHidden: false) { _, _, childInfo, relative in
                        if suffix.isEmpty,
                           let first = relative.split(separator: "/").first,
                           String(first).caseInsensitiveCompare(".Trash") == .orderedSame {
                            return
                        }
                        let child = normalized.appendingPathComponent(relative, isDirectory: false).standardizedFileURL
                        collected.append((relative, VerifiedExportFile(url: child, fileSize: Int64(childInfo.st_size))))
                    }
                } catch {
                    return false
                }
                collected.sort { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
                for entry in collected where seen.insert(entry.file.url.path).inserted {
                    result.files.append(entry.file)
                }
                return true
            } ?? false
            if !handled {
                result.missing.append(rawURL.lastPathComponent)
            }
        }
        return result
    }

    /// Check both lexical containment and every component below the trusted root.
    /// A library subfolder replaced by a symlink must never redirect a save.
    private func validatedLibraryURL(_ url: URL, requireRegularFile: Bool = false) throws -> URL {
        let root = Self.filePathComponents(libraryDirectory)
        let path = Self.filePathComponents(url)
        if path.starts(with: root), let top = path.dropFirst(root.count).first,
           top.caseInsensitiveCompare(".Trash") == .orderedSame { throw localImportRequired() }
        return try validatedOwnedURL(url, root: libraryDirectory, requireRegularFile: requireRegularFile)
    }

    private func validatedOwnedURL(_ url: URL, root: URL, requireRegularFile: Bool = false) throws -> URL {
        let rootPath = Self.filePathComponents(root)
        let path = Self.filePathComponents(url)
        guard url.isFileURL, url.host == root.host, !url.pathComponents.contains(".."), path.starts(with: rootPath) else {
            throw localImportRequired()
        }
        // iOS and macOS expose these system aliases. Other changes in the root's
        // ancestry are not trusted: a redirected parent must not redefine ownership.
        let resolvedRoot = root.resolvingSymlinksInPath()
        guard Self.filePathComponents(resolvedRoot) == rootPath else {
            throw localImportRequired()
        }
        let normalized = url.standardizedFileURL
        var current = root
        let suffix = path.dropFirst(rootPath.count)
        for component in [""] + Array(suffix) {
            if !component.isEmpty { current.appendPathComponent(component) }
            if let attributes = try? manager.attributesOfItem(atPath: current.path),
               attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw localImportRequired()
            }
        }
        guard Self.filePathComponents(normalized.resolvingSymlinksInPath()).starts(with: rootPath) else {
            throw localImportRequired()
        }
        if requireRegularFile {
            let attributes = try manager.attributesOfItem(atPath: normalized.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw localImportRequired() }
        }
        return normalized
    }

    private func localImportRequired() -> MusTagError {
        message("Only files copied into the MusTag local library can be edited or restored. Import this file again; the source will not be changed.",
                "只能编辑或恢复已复制到 MusTag 本地资料库的文件。请重新导入；来源文件不会被修改。")
    }

    private func makeWorkspace() throws -> URL {
        let url = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        _ = try validatedOwnedURL(url, root: storageDirectory)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        _ = try validatedOwnedURL(url, root: storageDirectory)
        return url
    }

    private func ensureAvailableSpace(for file: URL) throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let volume = try storageDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = volume.volumeAvailableCapacityForImportantUsage,
           available < Int64(size) * 2 + 8 * 1_024 * 1_024 {
            throw message("Not enough device storage to safely stage this operation.", "设备空间不足，无法安全暂存文件以完成操作。")
        }
    }

    private func coordinatedCopy(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var operationError: Error?
        var accessed = false
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinated in
            accessed = true
            do { try manager.copyItem(at: coordinated, to: destination) }
            catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        guard accessed else { throw message("The file provider did not return this file.", "文件提供器未返回此文件。") }
    }

    private func destinationOccupied(_ destination: URL, byOtherThan source: URL) throws -> Bool {
        let parent = try validatedLibraryURL(destination.deletingLastPathComponent())
        var info = stat()
        guard lstat(destination.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Two hard links can have the same inode and still be distinct entries.
        return try manager.contentsOfDirectory(atPath: parent.path).contains(destination.lastPathComponent)
            || source.lastPathComponent.caseInsensitiveCompare(destination.lastPathComponent) != .orderedSame
    }

    private func moveAndRemap(_ source: URL, to target: URL, expectedHash: String,
                              fromPath: String, toPath: String) throws -> String? {
        try DownloadManifest.lock.withLock {
            // Resolve every affected identity before moving its file. Download
            // acceptance shares this lock through its own lookup, move and commit.
            var imports = try readStoredImportLocations()
            var downloads = try readDownloadLocations()
            if !Self.sameFileLocation(source, target) { try coordinatedRename(source, to: target, expectedHash: expectedHash) }
            var failed = false
            if imports.files.values.contains(fromPath) {
                imports.files = imports.files.mapValues { $0 == fromPath ? toPath : $0 }
                do { try writeJSON(imports, to: importsURL) } catch { failed = true }
            }
            if downloads.files.values.contains(fromPath) {
                downloads.files = downloads.files.mapValues { $0 == fromPath ? toPath : $0 }
                do { try writeJSON(downloads, to: downloadsURL) } catch { failed = true }
            }
            return failed ? L10n.text("The file was renamed, but its import or download location could not be updated.",
                                      "文件已重命名，但导入或下载位置记录更新失败。") : nil
        }
    }

    private func coordinatedRename(_ source: URL, to target: URL, expectedHash: String) throws {
        let parent = source.deletingLastPathComponent()
        guard Self.sameFileLocation(parent, target.deletingLastPathComponent()) else { throw localImportRequired() }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: target, options: .forReplacing, error: &coordinationError) { from, to in
            result = Result {
                // A coordinator can return the existing spelling of a case-only target.
                let caseOnly = source.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame
                guard Self.sameFileLocation(from, source),
                      Self.sameFileLocation(to, target) || (caseOnly && Self.sameFileLocation(to, source)) else {
                    throw sourceChanged()
                }
                _ = try validatedLibraryURL(source, requireRegularFile: true)
                guard try !destinationOccupied(target, byOtherThan: source) else {
                    throw MusTagError.message(RestoreState.destinationOccupied.message)
                }
                _ = try validatedLibraryURL(target)
                let fd = LocalFileTree.openReadOnly(parent, flags: O_DIRECTORY)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                defer { close(fd) }
                let sourceFD = openat(fd, source.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard sourceFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let handle = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
                defer { try? handle.close() }
                var before = stat(), after = stat()
                guard fstat(sourceFD, &before) == 0,
                      before.st_mode & S_IFMT == S_IFREG,
                      try Self.fileHash(handle, checkingCancellation: false) == expectedHash,
                      fstatat(fd, source.lastPathComponent, &after, AT_SYMLINK_NOFOLLOW) == 0,
                      LocalFileIdentity(before) == LocalFileIdentity(after) else { throw sourceChanged() }
                coordinator.item(at: source, willMoveTo: target)
                // APFS supports case-only changes with RENAME_EXCL in a single
                // syscall. No temporary filename or overwrite window is needed.
                guard renameatx_np(fd, source.lastPathComponent, fd, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST { throw MusTagError.message(RestoreState.destinationOccupied.message) }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                coordinator.item(at: source, didMoveTo: target)
            }
        }
        if let result { return try result.get() }
        throw coordinationError ?? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
    }

    private func coordinatedReplace(_ destination: URL, with staged: URL, expectedHash: String, resultHash: String,
                                    checkingCancellation: Bool = true) throws {
        _ = try validatedLibraryURL(destination, requireRegularFile: true)
        var coordinationError: NSError?
        var operationError: Error?
        var accessed = false
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { coordinated in
            accessed = true
            do {
                _ = try validatedLibraryURL(coordinated, requireRegularFile: true)
                if checkingCancellation { try Task.checkCancellation() }
                guard try Self.fileHash(coordinated, checkingCancellation: checkingCancellation) == expectedHash else { throw sourceChanged() }
                // Ask Foundation for a safe-save location on the destination's
                // volume. A grant for one document need not authorize arbitrary
                // sibling files in its parent directory (especially providers).
                let replacementDirectory = try manager.url(
                    for: .itemReplacementDirectory,
                    in: .userDomainMask,
                    appropriateFor: coordinated,
                    create: true
                )
                let replacementAccess = replacementDirectory.startAccessingSecurityScopedResource()
                defer {
                    try? manager.removeItem(at: replacementDirectory)
                    if replacementAccess { replacementDirectory.stopAccessingSecurityScopedResource() }
                }
                let replacement = replacementDirectory.appendingPathComponent(coordinated.lastPathComponent)
                try manager.copyItem(at: staged, to: replacement)
                guard try Self.fileHash(replacement, checkingCancellation: checkingCancellation) == resultHash else {
                    throw message("The temporary write failed verification. The original was not changed.",
                                  "临时写入校验失败，原文件未修改。")
                }
                try synchronizeFile(replacement)
                // Check again after copying: a network provider may take minutes.
                guard try Self.fileHash(coordinated, checkingCancellation: checkingCancellation) == expectedHash else { throw sourceChanged() }
                if checkingCancellation { try Task.checkCancellation() }
                _ = try validatedLibraryURL(coordinated, requireRegularFile: true)
                _ = try manager.replaceItemAt(coordinated, withItemAt: replacement, backupItemName: nil, options: [])
                // Once replacement starts, finish verification even when the user
                // cancels the surrounding batch. The next file can be cancelled.
                guard try Self.fileHash(coordinated, checkingCancellation: false) == resultHash else {
                    throw message("Write-back verification failed. The undo record is still on this device.",
                                  "写回校验失败，本机仍保留此次保存的撤销记录。")
                }
            } catch {
                // A provider can report an error after completing the replace.
                if (try? Self.fileHash(coordinated, checkingCancellation: false)) != resultHash { operationError = error }
            }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        guard accessed else { throw message("The file provider did not allow this write.", "文件提供器未允许此次写入。") }
    }

    // Decode rows independently so a malformed entry cannot hide other saves.
    // Keep identifiable damaged entries visible, with no authority to restore.
    private struct JournalRow: Decodable {
        let record: BackupRecord?
        let id: UUID?

        private enum CodingKeys: CodingKey { case id }

        private struct Identity: Decodable {
            let id: UUID
            let documentID: UUID
            let originalURL: URL
            let backupURL: URL
            let createdAt: Date
            let libraryRelativePath: String?
            let restored: Bool?
        }

        init(from decoder: Decoder) throws {
            if let valid = try? BackupRecord(from: decoder) {
                record = valid
            } else if let row = try? Identity(from: decoder) {
                record = BackupRecord(id: row.id, documentID: row.documentID, originalURL: row.originalURL,
                                      backupURL: row.backupURL, createdAt: row.createdAt,
                                      originalHash: "", writtenHash: "", restored: row.restored ?? false, backupHash: "",
                                      libraryRelativePath: row.libraryRelativePath)
            } else {
                record = nil
            }
            // An unreadable row can still make another row's identity ambiguous.
            if let record { id = record.id } else {
                id = try? decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .id)
            }
        }
    }

    private func readJournal(forCleanup: Bool = false) throws -> [BackupRecord] {
        _ = try validatedOwnedURL(journalURL, root: storageDirectory)
        let data: Data
        do { data = try Data(contentsOf: journalURL) }
        catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) { return [] }
        let rows = try JSONDecoder().decode([JournalRow].self, from: data)
        var seen = Set<UUID>()
        let ambiguous = Set(rows.compactMap { row -> UUID? in
            guard let id = row.id, !seen.insert(id).inserted else { return nil }
            return id
        })
        if forCleanup {
            guard ambiguous.isEmpty, rows.allSatisfy({ row in
                guard let record = row.record else { return false }
                return SHA256.isDigest(record.backupHash) && SHA256.isDigest(record.originalHash)
                    && SHA256.isDigest(record.writtenHash)
                    && record.backupURL.lastPathComponent == record.id.uuidString + ".mustagbackup"
                    && (try? restorePaths(record)) != nil
            }) else { throw invalidUndoRecord() }
        }
        // Rebase paths to the current container. An invalid relative path remains
        // invalid and is rejected by restoreSource before touching an audio file.
        return rows.compactMap { row in
            guard var record = row.record, seen.remove(record.id) != nil else { return nil }
            if ambiguous.contains(record.id) { record.backupHash = "" }
            record.backupURL = backupDirectory.appendingPathComponent(record.backupURL.lastPathComponent, isDirectory: false)
            if let path = record.libraryRelativePath, let url = try? lexicalURL(path) { record.originalURL = url }
            return record
        }
    }

    /// The caller holds the exclusive library lease. Restored rows are display-only:
    /// latestSaves never adds a restored row as the successor of a pending record.
    func cleanBackupHistory(clearAll: Bool = false) throws {
        try prepareStorage()
        if clearAll {
            // Explicit confirmation also permits discarding a journal which cannot be decoded.
            try writeJSON([BackupRecord](), to: journalURL)
            try synchronizeDirectory(storageDirectory)
            try collectBackupFiles(keeping: [])
        } else {
            try maintainBackupHistory(removeRestoredRows: true)
        }
    }

    private func maintainBackupHistory(removeRestoredRows: Bool = false, deletedFiles: [LocalDeletionEntry]? = nil,
                                       unlinkedFiles: Set<LocalFileObjectID> = []) throws {
        let records = try readJournal(forCleanup: true)
        var successors: [UUID: UUID] = [:]
        let latest = latestSaves(records) { earlier, later in successors[earlier] = later }
        let missing: Set<UUID>
        if let deletedFiles {
            let paths = Set(deletedFiles.map(\.relativePath))
            let identities = Set(deletedFiles.compactMap { $0.identity?.objectID })
            var confirmed = Set<UUID>()
            var uncertain: [UUID: BackupRecord] = [:]
            for end in latest.values {
                if let id = end.committedFileID, unlinkedFiles.contains(id) {
                    confirmed.insert(end.id)
                } else if end.committedFileID.map(identities.contains) == true
                            || (end.restored ? end.libraryRelativePath : end.writtenPath).map(paths.contains) == true
                            || (end.renamePending == true && end.libraryRelativePath.map(paths.contains) == true) {
                    uncertain[end.id] = end
                }
            }
            // Missing during replay, an externally replaced pathname or an additional
            // hard link can leave the original in Recently Deleted. If that location
            // cannot be checked, keep the uncertain histories for the next reconciliation.
            missing = confirmed.union((try? unavailableBackupEndpoints(uncertain)) ?? [])
        } else {
            do { missing = try unavailableBackupEndpoints(latest) }
            catch {
                // Even if Recently Deleted is inaccessible, a valid journal
                // still proves which archives were never published or already restored.
                let registered = Set(records.filter { !$0.restored }.map { $0.backupURL.lastPathComponent })
                try collectBackupFiles(keeping: registered)
                throw error
            }
        }
        var kept = records.filter { row in
            if removeRestoredRows && row.restored { return false }
            return !missing.contains(latest[row.id]?.id ?? row.id)
        }
        // A user-requested cleanup can check archive bytes. Routine reconciliation
        // avoids hashing every potentially large cover archive on each foreground.
        let invalid = removeRestoredRows ? try invalidArchiveIDs(in: kept) : []
        if !invalid.isEmpty {
            var required = Set(kept.filter { !invalid.contains($0.id) }.map(\.id))
            for row in kept.sorted(by: { $0.createdAt < $1.createdAt }) where required.contains(row.id) {
                if let successor = successors[row.id] { required.insert(successor) }
            }
            kept.removeAll { invalid.contains($0.id) && !required.contains($0.id) }
        }
        if kept.count != records.count {
            try writeJSON(kept, to: journalURL)
            try synchronizeDirectory(storageDirectory)
        }
        // A crash here leaves only unreferenced archives. The next sweep retries.
        try collectBackupFiles(keeping: Set(kept.filter { !$0.restored && !invalid.contains($0.id) }.map { $0.backupURL.lastPathComponent }))
    }

    /// An absent path may mean the Files app moved the file to Recently Deleted
    /// or renamed it. A single read-only pass resolves all uncertain endpoints.
    /// Any permission or traversal failure stops the sweep before changing the journal.
    private func unavailableBackupEndpoints(_ latest: [UUID: BackupRecord]) throws -> Set<UUID> {
        guard !latest.isEmpty else { return [] }
        _ = try validatedLibraryURL(libraryDirectory)
        let root = LocalFileTree.openReadOnly(libraryDirectory, flags: O_DIRECTORY)
        guard root >= 0 else { throw LocalFileTree.posixError() }
        defer { close(root) }
        var seen = Set<UUID>()
        var absent = Set<UUID>()
        var candidatesByID: [LocalFileObjectID: Set<UUID>] = [:]
        var candidatesByHash: [String: Set<UUID>] = [:]
        var sizes = Set<UInt64>()
        var hasUnknownSize = false
        for end in latest.values where seen.insert(end.id).inserted {
            guard let preferred = end.restored ? end.libraryRelativePath : end.writtenPath else { throw invalidUndoRecord() }
            if let expected = end.committedFileID,
               let info = try indexedItemStat(at: preferred, root: root),
               info.st_mode & S_IFMT == S_IFREG, expected == LocalFileObjectID(info) { continue }
            absent.insert(end.id)
            if let objectID = end.committedFileID { candidatesByID[objectID, default: []].insert(end.id) }
            for (hash, size) in [(end.writtenHash, end.writtenFileSize), (end.originalHash, end.originalFileSize)] {
                candidatesByHash[hash, default: []].insert(end.id)
                if let size { sizes.insert(size) } else { hasUnknownSize = true }
            }
        }
        guard !candidatesByHash.isEmpty else { return absent }
        try LocalFileTree.walk(root) { parent, name, info, _ in
            if let matches = candidatesByID[LocalFileObjectID(info)] { absent.subtract(matches) }
            guard !absent.isEmpty, info.st_size >= 0, hasUnknownSize || sizes.contains(UInt64(info.st_size)) else { return }
            try Task.checkCancellation()
            let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            let identity = LocalFileIdentity(info)
            var current = stat()
            guard fstat(fd, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
                  identity.matches(LocalFileIdentity(current), isDirectory: false) else { throw deletionChanged() }
            let hash = try Self.fileHash(handle, checkingCancellation: true)
            guard fstat(fd, &current) == 0, identity.matches(LocalFileIdentity(current), isDirectory: false) else {
                throw deletionChanged()
            }
            if let matches = candidatesByHash[hash] { absent.subtract(matches) }
        }
        return absent
    }

    private func invalidArchiveIDs(in records: [BackupRecord]) throws -> Set<UUID> {
        let dir = LocalFileTree.openReadOnly(backupDirectory, flags: O_DIRECTORY)
        guard dir >= 0 else { throw LocalFileTree.posixError() }
        defer { close(dir) }
        var invalid = Set<UUID>()
        for row in records {
            let name = row.backupURL.lastPathComponent
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { invalid.insert(row.id); continue }
                throw LocalFileTree.posixError()
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalidUndoRecord() }
            if try Self.fileHash(handle, checkingCancellation: true) != row.backupHash { invalid.insert(row.id) }
        }
        return invalid
    }

    private func collectBackupFiles(keeping: Set<String>) throws {
        try sweepDirectory(backupDirectory, root: storageDirectory) { name, _ in !keeping.contains(name) }
    }

    private func removeRestoredArchive(_ backup: BackupRecord) throws {
        try sweepDirectory(backupDirectory, root: storageDirectory) { name, _ in name == backup.backupURL.lastPathComponent }
    }

    // Update only the requested row. Preserve even unreadable rows on the next save or undo.
    private func writeJournalRecord(_ record: BackupRecord, replacing: Bool = false) throws {
        _ = try validatedOwnedURL(journalURL, root: storageDirectory)
        var rows: [Any] = []
        if manager.fileExists(atPath: journalURL.path) {
            guard let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [Any]
            else { throw invalidUndoRecord() }
            rows = existing
        }
        let entry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record))
        if replacing {
            guard let index = rows.firstIndex(where: {
                guard let id = ($0 as? [String: Any])?["id"] as? String else { return false }
                return UUID(uuidString: id) == record.id
            }) else { throw invalidUndoRecord() }
            rows[index] = entry
        } else {
            rows.append(entry)
        }
        try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys).write(to: journalURL, options: .atomic)
        try synchronizeFile(journalURL)
        try synchronizeDirectory(storageDirectory)
    }

    private func indexData() throws -> Data? {
        _ = try validatedOwnedURL(documentsURL, root: storageDirectory)
        do { return try Data(contentsOf: documentsURL, options: .alwaysMapped) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func readLibrary() throws -> AudioLibrary {
        guard let data = try indexData() else { return AudioLibrary(documents: [], folders: []) }
        return try decodeLibrary(data)
    }

    private func decodeLibrary(_ data: Data) throws -> AudioLibrary {
        try LibraryIndex.validateVersion(data)
        return try JSONDecoder().decode(AudioLibrary.self, from: data)
    }

    private func writeLibrary(_ library: AudioLibrary) throws {
        _ = try validatedOwnedURL(documentsURL, root: storageDirectory)
        if let existing = try indexData() { try LibraryIndex.validateVersion(existing) }
        try LibraryIndex.encode(library).write(to: documentsURL, options: .atomic)
        try synchronizeFile(documentsURL)
        // Make the index rename durable before collecting blobs referenced by
        // the previous generation.
        try synchronizeDirectory(storageDirectory)
    }

    func storeArtwork(_ artwork: AudioArtwork) throws -> ArtworkReference {
        var verified = Set<String>()
        return try storeArtwork(artwork, verified: &verified)
    }

    private func storeArtwork(_ artwork: AudioArtwork, verified: inout Set<String>) throws -> ArtworkReference {
        let ref = ArtworkReference(artwork)
        if verified.contains(ref.digest) { return ref }
        let url = artworkDirectory.appendingPathComponent(ref.digest)
        _ = try validatedOwnedURL(url, root: storageDirectory)
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
            try synchronizeDirectory(storageDirectory)
            // A blob's final name is published only after its bytes are durable.
            let temporary = artworkDirectory.appendingPathComponent(UUID().uuidString + ".tmp")
            defer { try? manager.removeItem(at: temporary) }
            try artwork.data.write(to: temporary, options: .withoutOverwriting)
            try synchronizeFile(temporary)
            do { try manager.moveItem(at: temporary, to: url) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                // A simultaneous import published the same digest. Verify it below.
            }
        }
        try synchronizeDirectory(artworkDirectory)
        // Verify each distinct cover once before the index can refer to it.
        _ = try readArtwork(ref)
        verified.insert(ref.digest)
        return ref
    }

    func readArtwork(_ reference: ArtworkReference) throws -> AudioArtwork {
        guard SHA256.isDigest(reference.digest) else { throw artworkError() }
        let url = try validatedOwnedURL(artworkDirectory.appendingPathComponent(reference.digest),
                                        root: storageDirectory, requireRegularFile: true)
        let artwork = AudioArtwork(data: try Data(contentsOf: url, options: .mappedIfSafe), mimeType: reference.mimeType)
        guard artwork.data.count == reference.byteCount, ArtworkReference(artwork) == reference else { throw artworkError() }
        return artwork
    }

    private func artworkError() -> MusTagError {
        message("Stored cover artwork failed verification.", "已存储的封面未通过校验。")
    }

    // Run only after a complete, durable snapshot and outside in-flight import
    // or recognition work. Backup packages carry their own original metadata.
    func collectUnusedArtworkFromDisk() {
        guard let data = try? indexData(),
              let library = try? decodeLibrary(data) else { return }
        collectUnusedArtwork(in: library)
        collectUnusedLyrics(in: library)
    }

    func storeLyrics(_ lyrics: AudioLyrics) throws -> LyricsReference {
        var verified = Set<String>()
        return try storeLyrics(lyrics, verified: &verified)
    }

    private func storeLyrics(_ lyrics: AudioLyrics, verified: inout Set<String>) throws -> LyricsReference {
        let ref = LyricsReference(lyrics)
        if verified.contains(ref.digest) { return ref }
        let url = lyricsDirectory.appendingPathComponent(ref.digest)
        _ = try validatedOwnedURL(url, root: storageDirectory)
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: lyricsDirectory, withIntermediateDirectories: true)
            try synchronizeDirectory(storageDirectory)
            let temporary = lyricsDirectory.appendingPathComponent(UUID().uuidString + ".tmp")
            defer { try? manager.removeItem(at: temporary) }
            try Data(lyrics.text.utf8).write(to: temporary, options: .withoutOverwriting)
            try synchronizeFile(temporary)
            do { try manager.moveItem(at: temporary, to: url) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                // A simultaneous import published the same digest. Verify it below.
            }
        }
        try synchronizeDirectory(lyricsDirectory)
        _ = try readLyrics(ref)
        verified.insert(ref.digest)
        return ref
    }

    func readLyrics(_ reference: LyricsReference) throws -> AudioLyrics {
        guard SHA256.isDigest(reference.digest) else { throw lyricsError() }
        let url = try validatedOwnedURL(lyricsDirectory.appendingPathComponent(reference.digest),
                                        root: storageDirectory, requireRegularFile: true)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == reference.byteCount,
              let text = String(data: data, encoding: .utf8),
              let lyrics = AudioLyrics(text: text),
              LyricsReference(lyrics) == reference else { throw lyricsError() }
        return lyrics
    }

    private func lyricsError() -> MusTagError {
        message("Stored lyrics failed verification.", "已存储的歌词未通过校验。")
    }

    private func collectUnusedLyrics(in library: AudioLibrary) {
        guard (try? validatedOwnedURL(lyricsDirectory, root: storageDirectory)) != nil,
              let files = try? manager.contentsOfDirectory(atPath: lyricsDirectory.path) else { return }
        var retained = Set<String>()
        for doc in library.documents {
            if let ref = doc.originalLyrics { retained.insert(ref.digest) }
            if let ref = doc.draftLyrics { retained.insert(ref.digest) }
        }
        let directory = open(lyricsDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return }
        defer { close(directory) }
        for name in files where !retained.contains(name) && SHA256.isDigest(name) {
            var info = stat()
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG {
                _ = unlinkat(directory, name, 0)
            }
        }
    }

    private func collectUnusedArtwork(in library: AudioLibrary) {
        guard (try? validatedOwnedURL(artworkDirectory, root: storageDirectory)) != nil,
              let files = try? manager.contentsOfDirectory(atPath: artworkDirectory.path) else { return }
        var retained = Set<String>()
        for doc in library.documents {
            if let ref = doc.originalArtwork { retained.insert(ref.digest) }
            if let ref = doc.draftArtwork { retained.insert(ref.digest) }
        }
        let directory = open(artworkDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return }
        defer { close(directory) }
        for name in files where !retained.contains(name) && SHA256.isDigest(name) {
            var info = stat()
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG {
                _ = unlinkat(directory, name, 0)
            }
        }
    }

    private func updatePersistedDocument(_ document: AudioDocument) throws {
        var library = try readLibrary()
        if let index = library.documents.firstIndex(where: { $0.id == document.id }) {
            library.documents[index] = document
        } else {
            library.documents.append(document)
        }
        try writeLibrary(library)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        _ = try validatedOwnedURL(url, root: storageDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        try synchronizeFile(url)
    }

    private func synchronizeDirectory(_ url: URL) throws {
        let directory = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(directory) }
        if fsync(directory) != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    private func synchronizeFile(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private func sourceChanged() -> MusTagError {
        message("This file changed since it was imported. Select it again before saving.",
                "此文件在导入后发生了变化，请重新选择后再保存。")
    }

    private func message(_ english: String, _ chinese: String) -> MusTagError {
        .message(L10n.text(english, chinese))
    }

    private func tagsEquivalent(_ lhs: AudioTags, _ rhs: AudioTags) -> Bool {
        var lhs = lhs, rhs = rhs
        // Numeric MP4 atoms canonicalize leading zeros (e.g. 01/12 -> 1/12).
        for keyPath in [\AudioTags.trackNumber, \AudioTags.discNumber] {
            lhs[keyPath: keyPath] = canonicalNumber(lhs[keyPath: keyPath])
            rhs[keyPath: keyPath] = canonicalNumber(rhs[keyPath: keyPath])
        }
        return lhs == rhs
    }

    private func canonicalNumber(_ value: String) -> String {
        value.split(separator: "/", omittingEmptySubsequences: false)
            .map { Int($0).map(String.init) ?? String($0) }.joined(separator: "/")
    }

    static func fileHash(_ url: URL, checkingCancellation: Bool = true) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try fileHash(handle, checkingCancellation: checkingCancellation)
    }

    // Batch exports format 32 bytes per file. Reuse the lowercase hex pairs.
    private static let hexPairs = (0...255).map { String(format: "%02x", $0) }

    private static func fileHash(_ handle: FileHandle, checkingCancellation: Bool) throws -> String {
        var hasher = SHA256()
        try handle.streamAudioBytes(checkingCancellation: checkingCancellation) { hasher.update(data: $0) }
        return hasher.finalize().map { hexPairs[Int($0)] }.joined()
    }
}

struct StorageUsage: Equatable, Sendable {
    var music: Int64?
    var otherVisibleFiles: Int64?
    var undo: Int64?
    var artwork: Int64?
    var lyrics: Int64?
    var recentlyDeleted: Int64?
}

extension AudioFileStore {
    /// A missing directory is empty. An unreadable directory is unknown.
    /// Each category is measured independently so a protected trash directory
    /// never prevents browsing or measuring the rest of Documents.
    func storageUsage() -> StorageUsage {
        var usage = StorageUsage()
        if let root = try? validatedLibraryURL(libraryDirectory) {
            let fd = LocalFileTree.openReadOnly(root, flags: O_DIRECTORY)
            if fd >= 0 {
                defer { close(fd) }
                usage.recentlyDeleted = try? Self.directoryBytes(".Trash", in: fd)
                var music: Int64 = 0
                var other: Int64 = 0
                do {
                    try LocalFileTree.walk(fd, includeHidden: false) { _, name, info, _ in
                        if AudioFormats.supports((name as NSString).pathExtension) { music += info.st_size }
                        else { other += info.st_size }
                    }
                    usage.music = music
                    usage.otherVisibleFiles = other
                } catch { /* Leave unavailable categories unset. */ }
            }
        }
        if let root = try? validatedOwnedURL(storageDirectory, root: storageDirectory) {
            let fd = LocalFileTree.openReadOnly(root, flags: O_DIRECTORY)
            if fd >= 0 {
                defer { close(fd) }
                usage.artwork = try? Self.directoryBytes("Artworks", in: fd)
                usage.lyrics = try? Self.directoryBytes("Lyrics", in: fd)
                usage.undo = try? Self.directoryBytes("Backups", in: fd) + Self.regularBytes("backups.json", in: fd)
            }
        }
        return usage
    }

    func recentlyDeletedBytes() -> Int64? {
        guard let root = try? validatedLibraryURL(libraryDirectory) else { return nil }
        let fd = LocalFileTree.openReadOnly(root, flags: O_DIRECTORY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return try? Self.directoryBytes(".Trash", in: fd)
    }

    private static func directoryBytes(_ name: String, in parent: Int32) throws -> Int64 {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return 0 }
            throw LocalFileTree.posixError()
        }
        defer { close(fd) }
        var bytes: Int64 = 0
        try LocalFileTree.walk(fd) { _, _, info, _ in bytes += info.st_size }
        return bytes
    }

    private static func regularBytes(_ name: String, in parent: Int32) throws -> Int64 {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return 0 }
            throw LocalFileTree.posixError()
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        return info.st_size
    }
}
