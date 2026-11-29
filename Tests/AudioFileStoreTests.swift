import UIKit
import UniformTypeIdentifiers
import Foundation
import XCTest
@testable import MusTag

final class AudioFileStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MusTagTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testStartupUsesLexicalPathsAndOperationsRevalidateOwnership() async throws {
        let state = root.appendingPathComponent("State")
        let store = makeStore()
        let album = store.libraryDirectory.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let song = try fixture(directory: album)
        var doc = try await firstDocument(song, store: store)
        let owned = doc.url
        doc.url = URL(fileURLWithPath: "/old-container/Music/song.mp3")
        doc.bookmark = Data([1, 2, 3])
        try await store.persistDocuments([doc])
        // A migrated library must not consult an unrelated import map.
        try Data("{broken".utf8).write(to: state.appendingPathComponent("imports.json"))
        let parent = owned.deletingLastPathComponent()
        let moved = root.appendingPathComponent("Outside")
        try FileManager.default.moveItem(at: parent, to: moved)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: moved)
        let library = try await store.loadLibrary()
        let loaded = try XCTUnwrap(library.documents.first)
        XCTAssertEqual(loaded.url, owned)
        XCTAssertNil(loaded.bookmark)
        XCTAssertNil(loaded.error, "Startup must not follow or inspect the audio file")
        do {
            _ = try await store.recognitionURL(loaded)
            XCTFail("Recognition must not read audio through a symlink")
        } catch { }
        for invalidPath in ["", "/absolute", "folder//name", "folder/", ".", "../song", "folder/./song", "song\0name"] {
            doc.libraryRelativePath = invalidPath
            try await store.persistDocuments([doc])
            do {
                _ = try await store.loadLibrary()
                XCTFail("Invalid relative path was accepted")
            } catch { }
        }
    }

    func testFailedInlineArrayMigrationKeepsIndexAndRetryPreservesDraftOnlyCover() async throws {
        let store = makeStore()
        let doc = try await firstDocument(fixture(), store: store)
        let original = AudioArtwork(data: Data("first cover".utf8), mimeType: "image/png")
        let draft = AudioArtwork(data: Data("pending cover".utf8), mimeType: "image/jpeg")
        let index = root.appendingPathComponent("State/documents.json")
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any])
        row["originalArtwork"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original))
        row["draftArtwork"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
        let legacy = try JSONSerialization.data(withJSONObject: [row])
        try legacy.write(to: index)
        let covers = root.appendingPathComponent("State/Artworks")
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        let conflicting = covers.appendingPathComponent(ArtworkReference(draft).digest)
        try Data("corrupt blob".utf8).write(to: conflicting)
        do {
            _ = try await store.loadLibrary()
            XCTFail("An unverified cover must never replace the inline bytes in the index")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: index), legacy)
        try FileManager.default.removeItem(at: conflicting)
        let migrated = try await store.loadLibrary()
        let loaded = try XCTUnwrap(migrated.documents.first)
        XCTAssertEqual(loaded.id, doc.id)
        let recoveredOriginal = try await store.readArtwork(XCTUnwrap(loaded.originalArtwork))
        let recoveredDraft = try await store.readArtwork(XCTUnwrap(loaded.draftArtwork))
        XCTAssertEqual(recoveredOriginal, original)
        XCTAssertEqual(recoveredDraft, draft)
        XCTAssertTrue(loaded.hasArtworkChanges)
    }

    func testFolderScanAndPickerTypesCoverEverySupportedExtension() async throws {
        let album = root.appendingPathComponent("Formats", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        for ext in AudioFormats.fileExtensions {
            let asset = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: ext == "aif" ? "aiff" : ext, subdirectory: "Fixtures"))
            try FileManager.default.copyItem(at: asset, to: album.appendingPathComponent("Track." + ext))
            XCTAssertTrue(AudioFormats.documentTypes.contains { $0.tags[.filenameExtension]?.contains(ext) == true }, ext)
        }
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"),
                                   libraryDirectory: root.appendingPathComponent("Music"))
        let result = try await store.importFiles(from: [album])
        XCTAssertEqual(Set(result.documents.map { $0.url.pathExtension }), Set(AudioFormats.fileExtensions))
        XCTAssertTrue(result.failures.isEmpty, result.failures.joined(separator: ", "))
    }

    func testDirectoryImportSkipsUnsupportedAndDoesNotDuplicatePaths() async throws {
        let album = root.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let song = try fixture("track.mp3", directory: album)
        try Data("not audio".utf8).write(to: album.appendingPathComponent("notes.txt"))
        let store = makeStore()
        let result = try await store.importFiles(from: [album, song])
        XCTAssertEqual(result.documents.count, 1)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.documents[0].original.title, "Original")
        XCTAssertFalse(result.documents[0].sourceHash.isEmpty)
        XCTAssertEqual(result.folders.first?.sourceURL, album.standardizedFileURL)
        XCTAssertEqual(result.folders.first?.url, store.libraryDirectory.appendingPathComponent("Album", isDirectory: true))
        XCTAssertEqual(result.documents[0].url.deletingLastPathComponent(), result.folders[0].url)
        XCTAssertEqual(result.documents[0].importFolderIDs, Set([result.folders[0].id]))
    }

    func testExplicitLocalRootRefreshKeepsTopLevelGroupsAndIgnoresHiddenEntries() async throws {
        let store = makeStore()
        let album = store.libraryDirectory.appendingPathComponent("Album", isDirectory: true)
        let trash = store.libraryDirectory.appendingPathComponent(".Trash", isDirectory: true)
        for folder in [album, trash] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try fixture(directory: folder)
        }
        _ = try fixture("Loose.mp3", directory: store.libraryDirectory)
        let result = try await store.importFiles(from: [store.libraryDirectory])
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.folders.map(\.name), ["Album"])
        XCTAssertEqual(Set(result.documents.compactMap(\.libraryRelativePath)), ["Loose.mp3", "Album/song.mp3"])
        XCTAssertNil(result.documents.first { $0.fileName == "Loose.mp3" }?.importFolderIDs)
    }

    func testIndividualFileImportDoesNotInferParentFolder() async throws {
        let album = root.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let song = try fixture(directory: album)
        let result = try await makeStore().importFiles(from: [song])
        XCTAssertEqual(result.documents.count, 1)
        XCTAssertTrue(result.folders.isEmpty)
        XCTAssertNil(result.documents[0].importFolderIDs)
        XCTAssertEqual(result.documents[0].libraryRelativePath, song.lastPathComponent)
    }

    func testReimporting600DownloadedFilesKeepsPersistedIdentitiesAndOrigins() async throws {
        let libraryDirectory = root.appendingPathComponent("Music", isDirectory: true)
        let downloadedFolder = libraryDirectory.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadedFolder, withIntermediateDirectories: true)
        let folder = AudioFolder(url: downloadedFolder, libraryRelativePath: "Album",
                                 persistentID: "downloaded-server")
        var documents: [AudioDocument] = []
        for index in 0..<600 {
            let url = try fixture("track-\(index).mp3", directory: downloadedFolder)
            let snapshot = try FixtureCodec().read(from: url)
            documents.append(AudioDocument(
                url: url, bookmark: nil, original: snapshot.tags, draft: snapshot.tags,
                duration: snapshot.duration, error: nil, sourceHash: try AudioFileStore.fileHash(url),
                importFolderIDs: [folder.id], sourceURL: root.appendingPathComponent("Source/track-\(index).mp3"),
                libraryRelativePath: "Album/track-\(index).mp3"
            ))
        }
        let store = makeStore(libraryDirectory: libraryDirectory)
        try await store.persistLibrary(AudioLibrary(documents: documents, folders: [folder]))
        let expected = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })

        let start = Date()
        let imported = try await store.importFiles(from: [downloadedFolder])
        print("600-file local reimport: \(Date().timeIntervalSince(start)) seconds")

        XCTAssertTrue(imported.failures.isEmpty)
        XCTAssertEqual(imported.documents.count, 600)
        XCTAssertEqual(imported.folders.map(\.id), [folder.id])
        XCTAssertEqual(Set(imported.documents.map(\.id)), Set(expected.keys))
        for document in imported.documents {
            XCTAssertEqual(document.sourceURL, expected[document.id]?.sourceURL)
            XCTAssertEqual(document.url, expected[document.id]?.url)
            XCTAssertEqual(document.importFolderIDs, [folder.id])
        }
        try assertNoTemporaryFiles()
    }

    func testImportUsesFirstPersistedIdentityWhenSourceAndLocalAliasesOverlap() async throws {
        let store = makeStore()
        let externalFolder = root.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: true)
        _ = try fixture(directory: externalFolder)
        let original = try await store.importFiles(from: [externalFolder])
        let document = try XCTUnwrap(original.documents.first)
        let folder = try XCTUnwrap(original.folders.first)
        var earlierDocument = document
        earlierDocument.id = UUID()
        earlierDocument.url = store.libraryDirectory.appendingPathComponent("Earlier/song.mp3")
        earlierDocument.libraryRelativePath = "Earlier/song.mp3"
        earlierDocument.sourceURL = document.url
        let earlierFolder = AudioFolder(url: store.libraryDirectory.appendingPathComponent("Earlier", isDirectory: true),
                                        sourceURL: folder.url, libraryRelativePath: "Earlier", persistentID: "earlier-folder")
        try await store.persistLibrary(AudioLibrary(documents: [earlierDocument, document],
                                                   folders: [earlierFolder, folder]))

        let imported = try await store.importFiles(from: [folder.url])

        XCTAssertTrue(imported.failures.isEmpty)
        XCTAssertEqual(imported.documents.map(\.id), [earlierDocument.id])
        XCTAssertEqual(imported.documents.first?.sourceURL, earlierDocument.sourceURL)
        XCTAssertEqual(imported.folders.map(\.id), [earlierFolder.id])
        XCTAssertEqual(imported.documents.first?.importFolderIDs, [earlierFolder.id])
    }

    func testMixedNestedAndSameNamedFoldersKeepDistinctOriginsWithoutDuplicateFiles() async throws {
        let firstAlbum = root.appendingPathComponent("First/Album", isDirectory: true)
        let disc = firstAlbum.appendingPathComponent("Disc 1", isDirectory: true)
        let otherAlbum = root.appendingPathComponent("Second/Album", isDirectory: true)
        for directory in [disc, otherAlbum] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let firstSong = try fixture("track.mp3", directory: firstAlbum)
        let nestedSong = try fixture("track.flac", directory: disc)
        let otherSong = try fixture("track.mp3", directory: otherAlbum)
        let looseSong = try fixture("loose.m4a")
        let result = try await makeStore().importFiles(from: [nestedSong, firstAlbum, disc, otherAlbum, firstAlbum, looseSong])

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.documents.count, 4)
        XCTAssertEqual(Set(result.folders.compactMap(\.libraryRelativePath)), ["Album", "Album/Disc 1", "Album (2)"])
        let firstID = AudioFolder(url: firstAlbum).id
        let discID = AudioFolder(url: disc).id
        let otherID = AudioFolder(url: otherAlbum).id
        XCTAssertNotEqual(firstID, otherID, "Folders with the same name must stay separate")
        let imported = Dictionary(uniqueKeysWithValues: result.documents.map { ($0.sourceURL!.standardizedFileURL, $0) })
        XCTAssertEqual(imported[firstSong.standardizedFileURL]?.importFolderIDs, Set([firstID]))
        XCTAssertEqual(imported[nestedSong.standardizedFileURL]?.importFolderIDs, Set([firstID, discID]))
        XCTAssertEqual(imported[otherSong.standardizedFileURL]?.importFolderIDs, Set([otherID]))
        XCTAssertNil(imported[looseSong.standardizedFileURL]?.importFolderIDs)
    }

    func testStandaloneImportsNumberNamesAndKeepEachEditedCopyAcrossRelaunch() async throws {
        let store = makeStore()
        let album = root.appendingPathComponent("Album")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let first = try fixture()
        let second = try fixture(directory: album)
        let originals = try await store.importFiles(from: [first, second])
        XCTAssertEqual(originals.documents.compactMap(\.libraryRelativePath), ["song.mp3", "song (2).mp3"])
        let reopened = makeStore()
        let repeated = try await reopened.importFiles(from: [second, first])
        XCTAssertEqual(repeated.documents.map(\.url), originals.documents.reversed().map(\.url))
        XCTAssertTrue(repeated.folders.isEmpty)
        XCTAssertEqual(AudioFileStore.defaultLibraryDirectory, FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    }

    func testEmptyFolderImportPersistsWithoutAudioDocuments() async throws {
        let folder = root.appendingPathComponent("Empty Album", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not audio".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let store = makeStore()
        let result = try await store.importFiles(from: [folder, folder])
        XCTAssertTrue(result.documents.isEmpty)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.folders.count, 1)
        try await store.persistLibrary(AudioLibrary(documents: result.documents, folders: result.folders))

        let loaded = try await makeStore().loadLibrary()
        XCTAssertTrue(loaded.documents.isEmpty)
        XCTAssertEqual(loaded.folders, result.folders)
    }

    func testFolderMembershipAndDraftSurviveRelaunchSaveAndRestore() async throws {
        let album = root.appendingPathComponent("Album", isDirectory: true)
        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        for folder in [album, empty] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let song = try fixture(directory: album)
        let originalBytes = try Data(contentsOf: song)
        let store = makeStore()
        let result = try await store.importFiles(from: [album, empty])
        var document = try XCTUnwrap(result.documents.first)
        document.draft.title = "Folder draft"
        let memberships = document.importFolderIDs
        try await store.persistLibrary(AudioLibrary(documents: [document], folders: result.folders))

        let relaunched = makeStore()
        var loaded = try await relaunched.loadLibrary()
        XCTAssertEqual(loaded.folders, result.folders)
        XCTAssertEqual(loaded.documents[0].importFolderIDs, memberships)
        XCTAssertEqual(loaded.documents[0].draft.title, "Folder draft")
        XCTAssertEqual(try Data(contentsOf: song), originalBytes)
        // Existing callers that update only documents must retain folder records too.
        try await relaunched.persistDocuments(loaded.documents)
        let (saved, backup) = try await relaunched.save(loaded.documents[0])
        XCTAssertEqual(saved.importFolderIDs, memberships)
        loaded = try await makeStore().loadLibrary()
        XCTAssertEqual(loaded.folders, result.folders)
        XCTAssertEqual(loaded.documents[0].importFolderIDs, memberships)
        XCTAssertFalse(loaded.documents[0].hasChanges)

        let restored = try await makeStore().restore(backup)
        XCTAssertEqual(restored.importFolderIDs, memberships)
        loaded = try await makeStore().loadLibrary()
        XCTAssertEqual(loaded.folders, result.folders)
        XCTAssertEqual(loaded.documents[0].importFolderIDs, memberships)
        XCTAssertEqual(try Data(contentsOf: song), originalBytes)
    }

    func testLegacyDocumentArrayLoadsAndMigratesWithoutInventingFolderOrigins() async throws {
        let song = try fixture()
        var document = try await firstDocument(song, store: makeStore())
        document.draft.title = "Legacy draft"
        document.url = song
        document.bookmark = nil
        document.sourceURL = nil
        document.libraryRelativePath = nil
        let indexURL = root.appendingPathComponent("State/documents.json")
        try JSONEncoder().encode([document]).write(to: indexURL)

        let store = makeStore()
        let loaded = try await store.loadLibrary()
        XCTAssertTrue(loaded.folders.isEmpty)
        XCTAssertEqual(loaded.documents.count, 1)
        XCTAssertEqual(loaded.documents[0].id, document.id)
        XCTAssertEqual(loaded.documents[0].draft.title, "Legacy draft")
        XCTAssertNil(loaded.documents[0].importFolderIDs)
        XCTAssertNotEqual(loaded.documents[0].url, song)
        XCTAssertEqual(loaded.documents[0].sourceURL, song)
        XCTAssertNotNil(loaded.documents[0].libraryRelativePath)
        try await store.persistLibrary(loaded)
        let migrated = try JSONDecoder().decode(AudioLibrary.self, from: Data(contentsOf: indexURL))
        XCTAssertEqual(migrated.documents[0].id, document.id)
        XCTAssertTrue(migrated.folders.isEmpty)
    }

    func testCoverOnlyDraftPersistsSavesAndRestores() async throws {
        let song = try fixture()
        let original = AudioArtwork(data: Data("original cover".utf8), mimeType: "image/png")
        let replacement = AudioArtwork(data: Data("new cover".utf8), mimeType: "image/jpeg")
        try FixtureCodec().writeArtwork(original, to: song)
        let bytes = try Data(contentsOf: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        XCTAssertEqual(document.originalArtwork, ArtworkReference(original))
        document.draftArtwork = try await store.storeArtwork(replacement)
        XCTAssertTrue(document.hasChanges)
        try await store.persistDocuments([document])
        let loaded = try await makeStore().loadDocuments()
        XCTAssertEqual(loaded[0].draftArtwork, ArtworkReference(replacement))
        XCTAssertEqual(try Data(contentsOf: song), bytes, "A persisted draft must not write the audio file")
        let (saved, backup) = try await store.save(loaded[0])
        XCTAssertFalse(saved.hasChanges)
        XCTAssertEqual(saved.originalArtwork, ArtworkReference(replacement))
        XCTAssertEqual(try FixtureCodec().read(from: saved.url).artwork, replacement)
        XCTAssertEqual(try Data(contentsOf: song), bytes)
        try assertMetadataBackup(backup)
        let restored = try await store.restore(backup)
        XCTAssertEqual(restored.draftArtwork, ArtworkReference(original))
        XCTAssertFalse(restored.hasChanges)
        XCTAssertEqual(try Data(contentsOf: song), bytes)
    }

    func testFailedCoverVerificationLeavesOriginalAndJournalUntouched() async throws {
        let song = try fixture()
        let bytes = try Data(contentsOf: song)
        let store = makeStore(codec: FixtureCodec(ignoreArtwork: true))
        var document = try await firstDocument(song, store: store)
        document.draftArtwork = try await store.storeArtwork(AudioArtwork(data: Data("cover".utf8), mimeType: "image/png"))
        do {
            _ = try await store.save(document)
            XCTFail("A writer dropping the requested cover must be rejected")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), bytes)
        XCTAssertEqual(try Data(contentsOf: document.url), bytes)
        let backups = try await store.backups()
        XCTAssertTrue(backups.isEmpty)
    }

    func testTextEditCannotSilentlyDropExistingCover() async throws {
        let song = try fixture()
        try FixtureCodec().writeArtwork(AudioArtwork(data: Data("cover".utf8), mimeType: "image/png"), to: song)
        let bytes = try Data(contentsOf: song)
        let store = makeStore(codec: FixtureCodec(dropArtworkOnTagWrite: true))
        var document = try await firstDocument(song, store: store)
        document.draft.title = "New title"
        do {
            _ = try await store.save(document)
            XCTFail("Text edits must preserve existing cover data")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), bytes)
        XCTAssertEqual(try Data(contentsOf: document.url), bytes)
    }

    func testLegacyLibraryLoadsEmbeddedArtworkWithoutLosingTextDraft() async throws {
        let song = try fixture()
        let artwork = AudioArtwork(data: Data("cover".utf8), mimeType: "image/png")
        try FixtureCodec().writeArtwork(artwork, to: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Pending text"
        document.originalArtwork = nil
        document.draftArtwork = nil
        document.artworkVersion = nil
        try await store.persistDocuments([document])
        let loaded = try await makeStore().loadDocuments()
        XCTAssertEqual(loaded[0].originalArtwork, ArtworkReference(artwork))
        XCTAssertEqual(loaded[0].draftArtwork, ArtworkReference(artwork))
        XCTAssertEqual(loaded[0].draft.title, "Pending text")
        XCTAssertFalse(loaded[0].hasArtworkChanges)
    }

    func testDelayedLegacyMigrationKeepsDownloadedCoverDraft() async throws {
        let song = try fixture()
        let original = AudioArtwork(data: Data("original".utf8), mimeType: "image/png")
        let downloaded = AudioArtwork(data: Data("downloaded".utf8), mimeType: "image/jpeg")
        try FixtureCodec().writeArtwork(original, to: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.originalArtwork = nil
        document.draftArtwork = try await store.storeArtwork(downloaded)
        document.artworkVersion = nil
        try await store.persistDocuments([document])
        let loaded = try await makeStore().loadDocuments()
        XCTAssertEqual(loaded[0].originalArtwork, ArtworkReference(original))
        XCTAssertEqual(loaded[0].draftArtwork, ArtworkReference(downloaded))
    }

    func testSavePreservesAudioAndBackupThenUndoRestoresExactOriginal() async throws {
        let song = try fixture()
        let originalBytes = try Data(contentsOf: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Corrected"
        document.draft.albumArtist = "Various Artists"
        document.originalScrapeStatus = .pending
        document.draftScrapeStatus = .matched
        let (saved, backup) = try await store.save(document)

        XCTAssertFalse(saved.hasChanges)
        XCTAssertEqual(saved.original.title, "Corrected")
        XCTAssertEqual(saved.originalScrapeStatus, .matched)
        XCTAssertTrue(saved.isScraped)
        XCTAssertEqual(backup.originalScrapeStatus, .pending)
        XCTAssertEqual(try FixtureCodec().read(from: saved.url).tags.albumArtist, "Various Artists")
        XCTAssertEqual(try Data(contentsOf: song), originalBytes, "Saving must not change the import source")
        XCTAssertEqual(try FixtureCodec.payload(saved.url), "audio samples remain identical")
        try assertMetadataBackup(backup)
        try assertNoTemporaryFiles()
        let records = try await store.backups()
        XCTAssertEqual(records.count, 1)
        let loaded = try await store.loadDocuments()
        XCTAssertEqual(loaded.first?.sourceHash, saved.sourceHash)
        XCTAssertEqual(loaded.first?.originalScrapeStatus, .matched)
        XCTAssertEqual(loaded.first?.draftScrapeStatus, .matched)

        let restored = try await store.restore(backup)
        XCTAssertEqual(try Data(contentsOf: song), originalBytes)
        XCTAssertEqual(restored.original.title, "Original")
        XCTAssertEqual(restored.effectiveOriginalScrapeStatus, .pending)
        XCTAssertFalse(restored.isScraped)
        let afterRestore = try await store.backups()
        XCTAssertTrue(afterRestore[0].restored)
        try assertNoTemporaryFiles()
    }

    func testSaveRefusesToOverwriteLocalCopyChangedByAnotherApp() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "My change"
        var external = document.original
        external.title = "Changed by another app"
        try FixtureCodec().write(external, to: document.url)
        let externalBytes = try Data(contentsOf: document.url)

        do {
            _ = try await store.save(document)
            XCTFail("Stale imports must not overwrite newer source files")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: document.url), externalBytes)
        let records = try await store.backups()
        XCTAssertTrue(records.isEmpty)
    }

    func testFailedPayloadVerificationNeverTouchesOriginal() async throws {
        let song = try fixture()
        let before = try Data(contentsOf: song)
        let store = makeStore(codec: FixtureCodec(corruptAudio: true))
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Requested edit"

        do {
            _ = try await store.save(document)
            XCTFail("A writer changing the audio payload must be rejected")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), before)
        XCTAssertEqual(try Data(contentsOf: document.url), before)
        let records = try await store.backups()
        XCTAssertTrue(records.isEmpty)
        let backups = root.appendingPathComponent("State/Backups")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)
        try assertNoTemporaryFiles()
    }

    func testFailedTagRoundTripNeverTouchesOriginal() async throws {
        let song = try fixture()
        let before = try Data(contentsOf: song)
        let store = makeStore(codec: FixtureCodec(ignoreTags: true))
        var document = try await firstDocument(song, store: store)
        document.draft.genre = "Jazz"
        do {
            _ = try await store.save(document)
            XCTFail("Dropped tags must be caught before replacing the source")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), before)
        XCTAssertEqual(try Data(contentsOf: document.url), before)
    }

    func testUndoRefusesToClobberLocalCopyChangedByAnotherApp() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "First edit"
        let (saved, backup) = try await store.save(document)
        var external = saved.original
        external.title = "New external edit"
        try FixtureCodec().write(external, to: saved.url)
        let beforeUndo = try Data(contentsOf: saved.url)
        do {
            _ = try await store.restore(backup)
            XCTFail("Undo must not overwrite a file edited elsewhere")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: saved.url), beforeUndo)
        let records = try await store.backups()
        XCTAssertFalse(records[0].restored)
    }

    func testUndoRequiresNewestVersionFirst() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "First edit"
        let (first, firstBackup) = try await store.save(document)
        var secondEdit = first
        secondEdit.draft.title = "Second edit"
        let (_, secondBackup) = try await store.save(secondEdit)
        do {
            _ = try await store.restore(firstBackup)
            XCTFail("Older undo must not jump across newer edits")
        } catch { }
        _ = try await store.restore(secondBackup)
        XCTAssertEqual(try FixtureCodec().read(from: document.url).tags.title, "First edit")
        _ = try await store.restore(firstBackup)
        XCTAssertEqual(try FixtureCodec().read(from: document.url).tags.title, "Original")
    }

    func testTamperedBackupIsNeverRestored() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Saved edit"
        let (_, backup) = try await store.save(document)
        let beforeUndo = try Data(contentsOf: document.url)
        try Data("damaged backup".utf8).write(to: backup.backupURL)
        do {
            _ = try await store.restore(backup)
            XCTFail("Corrupt backups must fail hash verification")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: document.url), beforeUndo)
    }

    func testRepeatedSaveBytesStillRequireNewestUndoFirst() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        doc.draft.title = "First edit"
        let (first, oldest) = try await store.save(doc)
        doc = first
        doc.draft.title = "Second edit"
        let (second, middle) = try await store.save(doc)
        doc = second
        doc.draft.title = "First edit"
        let (third, newest) = try await store.save(doc)
        XCTAssertEqual(third.sourceHash, first.sourceHash)
        // The current bytes match the oldest written hash and the middle original hash.
        for record in [oldest, middle] {
            let preview = try await store.previewRestore(record)
            XCTAssertEqual(preview.state, .newerSave)
            do { _ = try await store.restore(record); XCTFail("Undo skipped the newest save") }
            catch { XCTAssertEqual(error.localizedDescription, RestoreState.newerSave.message) }
        }
        XCTAssertEqual(try AudioFileStore.fileHash(doc.url), third.sourceHash)
        for record in [newest, middle, oldest] { _ = try await store.restore(record) }
        XCTAssertEqual(try AudioFileStore.fileHash(doc.url), oldest.originalHash)
    }

    func testDraftAndUndoJournalSurviveNewStoreInstance() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.album = "Album draft"
        try await store.persistDocuments([document])
        let relaunched = makeStore()
        let loaded = try await relaunched.loadDocuments()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].draft.album, "Album draft")
        XCTAssertEqual(loaded[0].original.album, "")
        let (_, backup) = try await relaunched.save(loaded[0])
        let anotherLaunch = makeStore()
        let records = try await anotherLaunch.backups()
        XCTAssertEqual(records.first?.id, backup.id)
        _ = try await anotherLaunch.restore(records[0])
        XCTAssertEqual(try FixtureCodec().read(from: song).tags.album, "")
    }

    func testMalformedJournalBlocksSavingInsteadOfDiscardingBackups() async throws {
        let song = try fixture()
        let before = try Data(contentsOf: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Edit"
        try Data("invalid json".utf8).write(to: root.appendingPathComponent("State/backups.json"))
        do {
            _ = try await store.save(document)
            XCTFail("A damaged undo journal must not be silently replaced")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), before)
        XCTAssertEqual(try Data(contentsOf: document.url), before)
    }

    func testBackupSurvivesRelocatedApplicationStorage() async throws {
        let song = try fixture()
        let before = try Data(contentsOf: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Saved edit"
        _ = try await store.save(document)
        let movedState = root.appendingPathComponent("RelocatedState")
        try FileManager.default.moveItem(at: root.appendingPathComponent("State"), to: movedState)
        let relaunched = AudioFileStore(codec: FixtureCodec(), storageDirectory: movedState,
                                       payloadHasher: { try FixtureCodec.payload($0) },
                                       payloadRanges: { try FixtureCodec.payloadRanges($0) })
        let backups = try await relaunched.backups()
        XCTAssertTrue(backups[0].backupURL.path.hasPrefix(movedState.path))
        let restored = try await relaunched.restore(backups[0])
        XCTAssertTrue(restored.url.path.hasPrefix(movedState.path))
        XCTAssertEqual(try Data(contentsOf: restored.url), before)
        let loaded = try await relaunched.loadDocuments()
        XCTAssertEqual(loaded.first?.url, restored.url)
        XCTAssertEqual(try Data(contentsOf: song), before)
    }

    func testCancelledImportKeepsCompletedDocuments() async throws {
        let first = try fixture("first.mp3")
        let second = try fixture("second.mp3")
        let store = makeStore(codec: FixtureCodec(cancelOnRead: true))
        let task = Task { try await store.importFiles(from: [first, second]) }
        let result = try await task.value
        XCTAssertEqual(result.documents.count, 1)
        XCTAssertEqual(result.documents[0].fileName, "first.mp3")
        XCTAssertFalse(result.failures.isEmpty)
    }

    func testMetadataBackupSizeDoesNotGrowWithAudioPayload() async throws {
        let store = makeStore()
        var backupSizes: [Int] = []
        for size in [4_096, 1_048_576] {
            let song = root.appendingPathComponent("audio-\(size).mp3")
            let payload = String(repeating: "A", count: size)
            var tags = AudioTags.empty
            tags.title = "Original"
            let original = try JSONEncoder().encode(FixtureAudio(tags: tags, payload: payload))
            try original.write(to: song)
            var document = try await firstDocument(song, store: store)
            document.draft.title = "Changed"
            let (_, backup) = try await store.save(document)
            let data = try Data(contentsOf: backup.backupURL)
            backupSizes.append(data.count)
            XCTAssertNil(data.range(of: Data(repeating: 65, count: 1_024)), "Audio must not be embedded in the metadata backup")
            XCTAssertLessThan(data.count, 2_048)
            _ = try await store.restore(backup)
            XCTAssertEqual(try Data(contentsOf: song), original)
        }
        XCTAssertLessThan(abs(backupSizes[1] - backupSizes[0]), 64,
                          "Only the encoded audio-length bookkeeping may change")
    }

    func testDamagedRowsDoNotHideOtherSavesOrAuthorizeUndo() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        let original = try Data(contentsOf: doc.url)
        doc.draft.title = "Saved edit"
        let (_, valid) = try await store.save(doc)
        let edited = try Data(contentsOf: doc.url)
        let journal = root.appendingPathComponent("State/backups.json")
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        var rows: [Any] = [entry, "unreadable row"]
        var damagedIDs: [UUID] = []
        for field in ["backupHash", "originalHash", "writtenHash"] {
            for value: Any? in [nil, NSNull(), 42, "invalid"] {
                var row = entry
                let id = UUID()
                row["id"] = id.uuidString
                let url = valid.backupURL.deletingLastPathComponent().appendingPathComponent(id.uuidString + ".mustagbackup")
                if field == "backupHash", value == nil {
                    // Even an exact copy of the original cannot substitute for a verified archive.
                    try original.write(to: url)
                } else {
                    try FileManager.default.copyItem(at: valid.backupURL, to: url)
                }
                row["backupURL"] = url.absoluteString
                row[field] = value
                damagedIDs.append(id)
                rows.append(row)
            }
        }
        var badPath = entry
        let pathID = UUID()
        let url = valid.backupURL.deletingLastPathComponent().appendingPathComponent(pathID.uuidString + ".mustagbackup")
        try FileManager.default.copyItem(at: valid.backupURL, to: url)
        badPath["backupURL"] = url.absoluteString
        badPath["id"] = pathID.uuidString
        badPath["libraryRelativePath"] = "../outside.mp3"
        damagedIDs.append(pathID)
        rows.append(badPath)
        var duplicate = entry
        let duplicateID = UUID()
        let duplicateURL = valid.backupURL.deletingLastPathComponent().appendingPathComponent(duplicateID.uuidString + ".mustagbackup")
        try FileManager.default.copyItem(at: valid.backupURL, to: duplicateURL)
        duplicate["id"] = duplicateID.uuidString
        duplicate["backupURL"] = duplicateURL.absoluteString
        damagedIDs.append(duplicateID)
        rows.append(["id": duplicateID.uuidString])
        rows.append(duplicate)
        let bytes = try JSONSerialization.data(withJSONObject: rows)
        try bytes.write(to: journal)

        let records = try await store.backups()
        XCTAssertEqual(Set(records.map(\.id)), Set(damagedIDs + [valid.id]))
        for record in records where damagedIDs.contains(record.id) {
            do { _ = try await store.previewRestore(record); XCTFail("Invalid record offered a preview") }
            catch { XCTAssertTrue(error is MusTagError) }
            do { _ = try await store.restore(record); XCTFail("Invalid record authorized a write") }
            catch { XCTAssertTrue(error is MusTagError) }
        }
        XCTAssertEqual(try Data(contentsOf: doc.url), edited)
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
        let restored = try await store.restore(valid)
        XCTAssertEqual(try Data(contentsOf: restored.url), original)
        let updated = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? NSArray)
        XCTAssertEqual(updated.count, rows.count)
        XCTAssertEqual(updated.subarray(with: NSRange(location: 1, length: rows.count - 1)) as NSArray,
                       Array(rows.dropFirst()) as NSArray)
        try assertNoTemporaryFiles()
    }

    func testMatchingHashCannotAuthorizeInvalidBackupFormat() async throws {
        let store = makeStore()
        let source = try fixture()
        var doc = try await firstDocument(source, store: store)
        doc.draft.title = "Saved edit"
        let (saved, valid) = try await store.save(doc)
        let edited = try Data(contentsOf: saved.url)
        let journal = root.appendingPathComponent("State/backups.json")
        for data in [try Data(contentsOf: source), Data("invalid package".utf8)] {
            try data.write(to: valid.backupURL)
            var invalid = valid
            invalid.backupHash = try AudioFileStore.fileHash(valid.backupURL)
            let bytes = try JSONEncoder().encode([invalid])
            try bytes.write(to: journal)
            let records = try await store.backups()
            XCTAssertEqual(records.map(\.id), [valid.id])
            let message = L10n.text("The metadata backup or audio layout is invalid. Nothing was changed.",
                                    "元数据备份或音频结构无效，未修改任何文件。")
            do { _ = try await store.previewRestore(valid); XCTFail("Invalid package offered a preview") }
            catch { XCTAssertEqual(error.localizedDescription, message) }
            do { _ = try await store.restore(valid); XCTFail("Invalid package authorized a write") }
            catch { XCTAssertEqual(error.localizedDescription, message) }
            XCTAssertEqual(try Data(contentsOf: saved.url), edited)
            XCTAssertEqual(try Data(contentsOf: journal), bytes)
        }
        try assertNoTemporaryFiles()
    }

    func testMetadataBackupCannotRestoreWhenAudioFileIsMissing() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Saved edit"
        let (_, backup) = try await store.save(document)
        try FileManager.default.removeItem(at: document.url)
        do {
            _ = try await store.restore(backup)
            XCTFail("Metadata alone cannot reconstruct a missing audio payload")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: document.url.path))
        let records = try await store.backups()
        XCTAssertFalse(records[0].restored)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.backupURL.path))
    }

    func testImportedSourceCanChangeWithoutChangingOrBlockingLocalSave() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        XCTAssertNotEqual(document.url, song)
        XCTAssertTrue(document.url.path.hasPrefix(store.libraryDirectory.path + "/"))
        XCTAssertEqual(document.sourceURL, song)
        var external = document.original
        external.title = "Changed at source"
        try FixtureCodec().write(external, to: song)
        let sourceBytes = try Data(contentsOf: song)
        document.draft.title = "Edited locally"
        let (saved, backup) = try await store.save(document)
        XCTAssertEqual(try FixtureCodec().read(from: saved.url).tags.title, "Edited locally")
        XCTAssertEqual(try Data(contentsOf: song), sourceBytes)
        let restored = try await store.restore(backup)
        XCTAssertEqual(restored.original.title, "Original")
        XCTAssertEqual(try Data(contentsOf: song), sourceBytes)
    }

    func testReimportAfterRemovingIndexKeepsEditedCopyInsteadOfOverwritingIt() async throws {
        let song = try fixture()
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "Keep my edit"
        let (saved, _) = try await store.save(document)
        let savedBytes = try Data(contentsOf: saved.url)
        var external = document.original
        external.title = "New source version"
        try FixtureCodec().write(external, to: song)
        try await store.persistDocuments([])

        let reimported = try await firstDocument(song, store: makeStore())
        XCTAssertEqual(reimported.url, saved.url)
        XCTAssertEqual(reimported.original.title, "Keep my edit")
        XCTAssertEqual(try Data(contentsOf: reimported.url), savedBytes)
        XCTAssertEqual(try FixtureCodec().read(from: song).tags.title, "New source version")
    }

    func testDownloadedFileAlreadyInLibraryIsImportedWithoutAnotherCopy() async throws {
        let store = makeStore()
        let downloads = store.libraryDirectory.appendingPathComponent("Downloads/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let song = try fixture(directory: downloads)
        var document = try await firstDocument(song, store: store)
        XCTAssertEqual(document.url, song)
        XCTAssertEqual(document.libraryRelativePath, "Downloads/Album/song.mp3")
        document.draft.title = "Local download edit"
        let (saved, _) = try await store.save(document)
        XCTAssertEqual(saved.url, song)
        XCTAssertEqual(try FixtureCodec().read(from: song).tags.title, "Local download edit")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.libraryDirectory.path), ["Downloads"])
    }

    func testLegacyExternalLibraryMigratesIDsDraftsAndFolderTreeBeforeSaving() async throws {
        let album = root.appendingPathComponent("Old Album", isDirectory: true)
        let disc = album.appendingPathComponent("Disc 2", isDirectory: true)
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        let source = try fixture(directory: disc)
        let sourceBytes = try Data(contentsOf: source)
        let snapshot = try FixtureCodec().read(from: source)
        let folder = AudioFolder(url: album)
        var old = AudioDocument(url: source, bookmark: nil, original: snapshot.tags, draft: snapshot.tags,
                                duration: snapshot.duration, error: nil, sourceHash: try AudioFileStore.fileHash(source),
                                importFolderIDs: [folder.id])
        old.draft.title = "Pending legacy draft"
        old.originalScrapeStatus = .pending
        old.draftScrapeStatus = .matched
        let store = makeStore()
        try await store.persistLibrary(AudioLibrary(documents: [old], folders: [folder]))

        let library = try await makeStore().loadLibrary()
        let local = try XCTUnwrap(library.documents.first)
        let localFolder = try XCTUnwrap(library.folders.first)
        XCTAssertEqual(local.id, old.id)
        XCTAssertEqual(local.draft, old.draft)
        XCTAssertEqual(local.originalScrapeStatus, old.originalScrapeStatus)
        XCTAssertEqual(local.draftScrapeStatus, old.draftScrapeStatus)
        XCTAssertEqual(local.importFolderIDs, old.importFolderIDs)
        XCTAssertEqual(localFolder.id, folder.id)
        XCTAssertEqual(local.url, localFolder.url.appendingPathComponent("Disc 2/song.mp3"))
        XCTAssertEqual(local.sourceURL, source)
        XCTAssertNil(local.error)
        _ = try await store.save(local)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        let loadedAgain = try await makeStore().loadLibrary()
        XCTAssertEqual(loadedAgain.documents.first?.url, local.url)
        XCTAssertEqual(loadedAgain.documents.first?.original.title, "Pending legacy draft")
    }

    func testSaveRejectsExternalRemoteAndEscapingRelativeURLs() async throws {
        let song = try fixture()
        let sourceBytes = try Data(contentsOf: song)
        let store = makeStore()
        let original = try await firstDocument(song, store: store)
        for target in [song, URL(string: "https://example.invalid/song.mp3")!,
                       store.libraryDirectory.appendingPathComponent("../outside.mp3")] {
            var forged = original
            forged.url = target
            forged.bookmark = nil
            forged.libraryRelativePath = nil
            forged.draft.title = "Must not save"
            do {
                _ = try await store.save(forged)
                XCTFail("Saving outside the owned library must fail")
            } catch { }
        }
        var escaped = original
        escaped.libraryRelativePath = "../song.mp3"
        escaped.draft.title = "Must not save"
        do {
            _ = try await store.save(escaped)
            XCTFail("Relative paths cannot escape the library")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: song), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: original.url), sourceBytes)
        let backups = try await store.backups()
        XCTAssertTrue(backups.isEmpty)
    }

    func testSaveAndRestoreRejectLibraryDirectoryReplacedBySymlink() async throws {
        let song = try fixture()
        let sourceBytes = try Data(contentsOf: song)
        let store = makeStore()
        var document = try await firstDocument(song, store: store)
        document.draft.title = "First save"
        let (saved, backup) = try await store.save(document)
        let localParent = saved.url.deletingLastPathComponent()
        let outside = root.appendingPathComponent("Outside Library", isDirectory: true)
        try FileManager.default.moveItem(at: localParent, to: outside)
        try FileManager.default.createSymbolicLink(at: localParent, withDestinationURL: outside)
        let outsideFile = outside.appendingPathComponent(saved.fileName)
        let outsideBytes = try Data(contentsOf: outsideFile)
        var next = saved
        next.draft.title = "Must not write through link"
        do {
            _ = try await store.save(next)
            XCTFail("Save must reject a symlink in the local path")
        } catch { }
        do {
            _ = try await store.restore(backup)
            XCTFail("Restore must reject a symlink in the local path")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: outsideFile), outsideBytes)
        XCTAssertEqual(try Data(contentsOf: song), sourceBytes)
    }

    func testMissingLegacySourceRetriesMigrationWithoutLosingDraft() async throws {
        let source = try fixture()
        let bytes = try Data(contentsOf: source)
        let snapshot = try FixtureCodec().read(from: source)
        var old = AudioDocument(url: source, bookmark: nil, original: snapshot.tags, draft: snapshot.tags,
                                duration: snapshot.duration, error: nil, sourceHash: try AudioFileStore.fileHash(source))
        old.draft.title = "Keep through failed migration"
        try await makeStore().persistDocuments([old])
        try FileManager.default.removeItem(at: source)
        for _ in 0..<2 {
            let loaded = try await makeStore().loadDocuments()
            XCTAssertEqual(loaded[0].id, old.id)
            XCTAssertEqual(loaded[0].url, source)
            XCTAssertNil(loaded[0].libraryRelativePath)
            XCTAssertEqual(loaded[0].draft, old.draft)
            XCTAssertNotNil(loaded[0].error)
        }
        try bytes.write(to: source)
        let loaded = try await makeStore().loadDocuments()
        XCTAssertEqual(loaded[0].id, old.id)
        XCTAssertEqual(loaded[0].draft, old.draft)
        XCTAssertNotEqual(loaded[0].url, source)
        XCTAssertNotNil(loaded[0].libraryRelativePath)
        XCTAssertNil(loaded[0].error)
    }

    func testReimportingRelocatedLocalFolderKeepsFolderAndDocumentIdentities() async throws {
        let album = root.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        _ = try fixture(directory: album)
        let store = makeStore()
        let imported = try await store.importFiles(from: [album])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let moved = root.appendingPathComponent("RelocatedState", isDirectory: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent("State"), to: moved)
        let relaunched = AudioFileStore(codec: FixtureCodec(), storageDirectory: moved,
                                       payloadHasher: { try FixtureCodec.payload($0) },
                                       payloadRanges: { try FixtureCodec.payloadRanges($0) })
        let loaded = try await relaunched.loadLibrary()
        let reimported = try await relaunched.importFiles(from: [loaded.folders[0].url])
        XCTAssertTrue(reimported.failures.isEmpty)
        XCTAssertEqual(reimported.folders[0].id, imported.folders[0].id)
        XCTAssertEqual(reimported.documents[0].id, imported.documents[0].id)
        XCTAssertEqual(reimported.documents[0].importFolderIDs, imported.documents[0].importFolderIDs)
        XCTAssertEqual(reimported.documents[0].sourceURL, imported.documents[0].sourceURL)
    }

    func testRelaunchedStoreRejectsSymlinkAboveLibraryRoot() async throws {
        let source = try fixture()
        let library = root.appendingPathComponent("Container/Music", isDirectory: true)
        let store = makeStore(libraryDirectory: library)
        var document = try await firstDocument(source, store: store)
        document.draft.title = "Saved locally"
        let (saved, backup) = try await store.save(document)
        let outsideContainer = root.appendingPathComponent("Outside Container", isDirectory: true)
        try FileManager.default.moveItem(at: library.deletingLastPathComponent(), to: outsideContainer)
        try FileManager.default.createSymbolicLink(at: library.deletingLastPathComponent(), withDestinationURL: outsideContainer)
        let outsideFile = outsideContainer.appendingPathComponent("Music").appendingPathComponent(saved.libraryRelativePath!)
        let bytes = try Data(contentsOf: outsideFile)
        let relaunched = makeStore(libraryDirectory: library)
        var next = saved
        next.draft.title = "Must not save outside"
        do {
            _ = try await relaunched.save(next)
            XCTFail("A new store must not trust a redirected ancestor")
        } catch { }
        do {
            _ = try await relaunched.restore(backup)
            XCTFail("Restoration must reject a redirected ancestor")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: outsideFile), bytes)
    }

    func testPreviewUsesVerifiedTagsAndReadsWithoutMutatingTheLibrary() async throws {
        let store = makeStore()
        let source = try fixture()
        let original = AudioArtwork(data: Data("original".utf8), mimeType: "image/png")
        let replacement = AudioArtwork(data: Data("replacement".utf8), mimeType: "image/png")
        try FixtureCodec().writeArtwork(original, to: source)
        var doc = try await firstDocument(source, store: store)
        let sourceTags = doc.original
        doc.original.title = "Stale library metadata"
        doc.draft.title = "Saved title"
        doc.draft.artist = ""
        doc.draft.genre = "Jazz"
        doc.draftArtwork = try await store.storeArtwork(replacement)
        let (saved, backup) = try await store.save(doc)
        let records = try await store.backups()
        XCTAssertEqual(records.first?.originalTags, sourceTags)
        XCTAssertEqual(records.first?.writtenTags, saved.original)
        // If the preview used storeArtwork the removed original blob would reappear.
        let covers = root.appendingPathComponent("State/Artworks")
        try FileManager.default.removeItem(at: covers.appendingPathComponent(ArtworkReference(original).digest))
        let observed = [source, saved.url, backup.backupURL, root.appendingPathComponent("State/documents.json"),
                        root.appendingPathComponent("State/backups.json")]
        let bytes = try observed.map { try Data(contentsOf: $0) }
        let blobs = try FileManager.default.contentsOfDirectory(atPath: covers.path)
        let preview = try await store.previewRestore(backup)
        XCTAssertEqual(preview.state, .ready)
        XCTAssertEqual(preview.currentCover, replacement)
        XCTAssertEqual(preview.restoredCover, original)
        XCTAssertEqual(preview.fields, [
            TagFieldDiff(field: .title, before: "Saved title", after: "Original"),
            TagFieldDiff(field: .artist, before: "", after: "Original Artist"),
            TagFieldDiff(field: .genre, before: "Jazz", after: "")
        ])
        XCTAssertEqual(preview.fields.map(\.kind), [.modified, .added, .cleared])
        let cancelling = makeStore(codec: FixtureCodec(cancelOnRead: true))
        let task = Task { try await cancelling.previewRestore(backup) }
        do { _ = try await task.value; XCTFail("Cancelled previews must not publish") }
        catch is CancellationError { }
        XCTAssertEqual(try observed.map { try Data(contentsOf: $0) }, bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: covers.path), blobs)
        try assertNoTemporaryFiles()
    }

    func testPreviewBlocksUnsafeRestoresAndRecognizesAnAlreadyOriginalFile() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        let original = try Data(contentsOf: doc.url)
        doc.draft.title = "First"
        let (saved, first) = try await store.save(doc)
        doc = saved
        doc.draft.title = "Second"
        let (_, second) = try await store.save(doc)
        let outOfOrder = try await store.previewRestore(first)
        XCTAssertEqual(outOfOrder.state, .newerSave)
        XCTAssertFalse(outOfOrder.state.canRestore)
        XCTAssertEqual(outOfOrder.fields.first?.before, "First")
        try Data("External change".utf8).write(to: doc.url)
        let external = try await store.previewRestore(first)
        XCTAssertEqual(external.state, .externallyChanged)
        XCTAssertFalse(external.state.canRestore)
        XCTAssertEqual(try Data(contentsOf: doc.url), Data("External change".utf8))
        try original.write(to: doc.url)
        let identical = try await store.previewRestore(first)
        XCTAssertEqual(identical.state, .alreadyOriginal)
        XCTAssertTrue(identical.fields.isEmpty)
        _ = try await store.restore(first)
        do { _ = try await store.previewRestore(first); XCTFail("Already restored") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.text("This backup has already been restored.", "此备份已恢复。")) }
        try FileManager.default.removeItem(at: doc.url)
        do { _ = try await store.previewRestore(second); XCTFail("Missing audio") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.text("The local audio file is missing.", "本地音频文件已缺失。")) }
        try Data("corrupt".utf8).write(to: second.backupURL)
        do { _ = try await store.previewRestore(second); XCTFail("Corrupt backup") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.text("The backup is missing or failed verification.", "备份文件缺失或校验失败。")) }
        try assertNoTemporaryFiles()
    }

    func testPreviewChecksReconstructionAndConfirmRevalidatesTheLiveFile() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        doc.draft.album = "Saved album"
        let (_, backup) = try await store.save(doc)
        let state = root.appendingPathComponent("State")
        let journal = state.appendingPathComponent("backups.json")
        let originalJournal = try Data(contentsOf: journal)
        var invalid = backup
        invalid.originalHash = String(repeating: "0", count: 64)
        try JSONEncoder().encode([invalid]).write(to: journal)
        do { _ = try await store.previewRestore(backup); XCTFail("Restored bytes must match originalHash") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.text("The restored copy failed verification.", "恢复副本校验失败。")) }
        try originalJournal.write(to: journal)

        let badPayload = AudioFileStore(codec: FixtureCodec(), storageDirectory: state,
                                        payloadHasher: { $0.lastPathComponent },
                                        payloadRanges: { try FixtureCodec.payloadRanges($0) })
        do { _ = try await badPayload.previewRestore(backup); XCTFail("Payload mismatch must block preview") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.text("Audio verification failed.", "音频数据校验失败。")) }

        let preview = try await store.previewRestore(backup)
        XCTAssertTrue(preview.state.canRestore)
        let changed = Data("Changed while the confirmation sheet was open".utf8)
        try changed.write(to: doc.url)
        do { _ = try await store.restore(backup); XCTFail("Preview must not authorize a stale write") }
        catch { XCTAssertEqual(error.localizedDescription, RestoreState.externallyChanged.message) }
        XCTAssertEqual(try Data(contentsOf: doc.url), changed)
        XCTAssertEqual(try Data(contentsOf: journal), originalJournal)
        try assertNoTemporaryFiles()
    }

    func testPreviewExplainsByteOnlyChanges() async throws {
        let store = makeStore()
        let source = try fixture()
        var padded = try Data(contentsOf: source)
        padded.append(0x20)
        try padded.write(to: source)
        var doc = try await firstDocument(source, store: store)
        // A stale library snapshot triggers a tag write that only removes JSON padding.
        doc.original.title = "Stale title"
        let (saved, record) = try await store.save(doc)
        XCTAssertNotEqual(try Data(contentsOf: saved.url), padded)
        let preview = try await store.previewRestore(record)
        XCTAssertTrue(preview.onlyByteChanges)
        XCTAssertTrue(preview.fields.isEmpty)
        _ = try await store.restore(record)
        XCTAssertEqual(try Data(contentsOf: saved.url), padded)
        let (_, renamedRecord) = try await store.save(doc, policy: .title)
        let renamedPreview = try await store.previewRestore(renamedRecord)
        XCTAssertTrue(renamedPreview.fields.isEmpty)
        XCTAssertFalse(renamedPreview.onlyByteChanges)
        XCTAssertEqual(renamedPreview.filename, FilenameDiff(before: "Original.mp3", after: doc.fileName))
        try assertNoTemporaryFiles()
    }

    private func assertNoTemporaryFiles(file: StaticString = #filePath, line: UInt = #line) throws {
        let staging = root.appendingPathComponent("State/Staging")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty,
                      "Safe-write audio copies must not persist after the operation", file: file, line: line)
    }

    private func assertMetadataBackup(_ backup: BackupRecord, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try AudioFileStore.fileHash(backup.backupURL), backup.backupHash, file: file, line: line)
        XCTAssertEqual(backup.backupURL.pathExtension, "mustagbackup", file: file, line: line)
        let data = try Data(contentsOf: backup.backupURL)
        XCTAssertNil(data.range(of: Data("audio samples remain identical".utf8)), file: file, line: line)
        _ = try AudioMetadataBackup(data: data)
    }

    func testFilenameRulesSanitizeComponentsAndBudgetWholeCharacters() throws {
        var tags = AudioTags(title: "  ...Mr. Brightside?/  \n Live: \\ * \" < > | ... ", artist: "  周杰伦 ", trackNumber: "3/12")
        XCTAssertNil(SaveFilenamePolicy.keepOriginal.stem(for: tags))
        XCTAssertEqual(SaveFilenamePolicy.title.stem(for: tags), "Mr. Brightside Live")
        XCTAssertEqual(SaveFilenamePolicy.artistTitle.stem(for: tags), "周杰伦 - Mr. Brightside Live")
        XCTAssertEqual(SaveFilenamePolicy.trackTitle.stem(for: tags), "03 - Mr. Brightside Live")
        tags.artist = "\n "
        XCTAssertEqual(SaveFilenamePolicy.artistTitle.stem(for: tags), "Mr. Brightside Live")
        for invalid in ["", "0", "-1", "/12", "3x/12"] {
            tags.trackNumber = invalid
            XCTAssertEqual(SaveFilenamePolicy.trackTitle.stem(for: tags), "Mr. Brightside Live")
        }
        tags.title = "...?*/\u{0000}.."
        XCTAssertNil(SaveFilenamePolicy.title.stem(for: tags))
        tags.title = "Mr. Brightside"
        XCTAssertEqual(PlannedFilename.build(stem: tags.title, ext: "FLAC", number: 1)?.name, "Mr. Brightside.FLAC")
        let cluster = "👩🏽‍🎤"
        tags.title = String(repeating: cluster, count: 100)
        let stem = try XCTUnwrap(SaveFilenamePolicy.title.stem(for: tags))
        XCTAssertEqual(stem, tags.title)
        let name = try XCTUnwrap(PlannedFilename.build(stem: stem, ext: "flac", number: 99)).name
        XCTAssertEqual(name, String(repeating: cluster, count: (255 - " (99).flac".utf8.count) / cluster.utf8.count) + " (99).flac")
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
    }

    func testOnlyAChangedUsableTitleCanRename() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        XCTAssertNil(FilenameRenameInput(doc))
        doc.draftArtwork = try await store.storeArtwork(AudioArtwork(data: Data([1]), mimeType: "image/png"))
        XCTAssertNil(FilenameRenameInput(doc))
        doc.draft.album = "Updated"
        XCTAssertNil(FilenameRenameInput(doc))
        doc.draft.title = " \n"
        XCTAssertNil(FilenameRenameInput(doc))
        doc.draft.title = "???"
        let (saved, record) = try await store.save(doc, policy: .artistTitle)
        XCTAssertNil(record.renamedFilename)
        XCTAssertEqual(saved.url, doc.url)
        XCTAssertEqual(saved.original.title, "???")
    }

    func testBatchPreviewAndSaveRespectDirectoryOccupantsAndReleasedNames() async throws {
        let store = makeStore()
        var first = try await firstDocument(fixture("First.mp3"), store: store)
        var second = try await firstDocument(fixture("Second.mp3"), store: store)
        var third = try await firstDocument(fixture("Third.mp3"), store: store)
        first.draft.title = "Song"
        second.draft.title = "Song"
        third.draft.title = "First"
        let occupied = first.url.deletingLastPathComponent().appendingPathComponent("Song.mp3")
        try Data("occupied".utf8).write(to: occupied)
        let docs = [first, second, third]
        let plan = try await store.plannedFilenames(docs.compactMap(FilenameRenameInput.init), policy: .title)
        XCTAssertEqual(docs.map { plan[$0.id]?.name }, ["Song (2).mp3", "Song (3).mp3", "First.mp3"])
        let withoutFirst = try await store.plannedFilenames([second, third].compactMap(FilenameRenameInput.init), policy: .title)
        XCTAssertEqual(withoutFirst[second.id]?.name, "Song (2).mp3")
        XCTAssertEqual(withoutFirst[third.id]?.name, "First (2).mp3")
        for doc in docs {
            let (saved, _) = try await store.save(doc, policy: .title, confirmedName: plan[doc.id])
            XCTAssertEqual(saved.fileName, plan[doc.id]?.name)
        }
        XCTAssertEqual(try Data(contentsOf: occupied), Data("occupied".utf8))
    }

    func testSaveRechecksANameClaimedAfterPreview() async throws {
        let store = makeStore()
        let external = try fixture()
        var doc = try await firstDocument(external, store: store)
        doc.draft.title = "Concert"
        let input = try XCTUnwrap(FilenameRenameInput(doc))
        let plan = try await store.plannedFilenames([input], policy: .title)
        let name = try XCTUnwrap(plan[doc.id])
        let occupied = doc.url.deletingLastPathComponent().appendingPathComponent(name.name)
        let bytes = try Data(contentsOf: external)
        try FileManager.default.createSymbolicLink(at: occupied, withDestinationURL: external)

        let (saved, record) = try await store.save(doc, policy: .title, confirmedName: name)
        XCTAssertEqual(saved.fileName, "Concert (2).mp3")
        XCTAssertEqual(record.writtenPath, saved.libraryRelativePath)
        let persisted = try await store.loadDocuments()
        XCTAssertEqual(persisted.first?.url, saved.url)
        XCTAssertTrue(try occupied.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        XCTAssertEqual(try Data(contentsOf: external), bytes)
    }

    func testLargeFileVerificationReleasesChunksBetweenReads() throws {
        let file = root.appendingPathComponent("track.m4a")
        let restored = root.appendingPathComponent("restored.m4a")
        // A size-zero mdat box extends to EOF. A sparse payload exercises the
        // same streaming paths as a large recording without bundling an asset.
        try (Data(repeating: 0, count: 4) + Data("mdat".utf8)).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 96 * 1024 * 1024)
        try handle.close()
        let ranges = try NativeAudio.payloadRanges(url: file)
        let backup = try AudioMetadataBackup.capture(from: file, audioRanges: ranges)

        func footprint() throws -> Int64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { throw NSError(domain: NSMachErrorDomain, code: Int(status)) }
            return Int64(info.phys_footprint)
        }
        // Save performs several passes synchronously in a single actor call.
        try autoreleasepool {
            let before = try footprint()
            let hash = try AudioFileStore.fileHash(file)
            _ = try NativeAudio.payloadHash(url: file)
            try backup.restore(from: file, audioRanges: ranges, to: restored)
            XCTAssertEqual(try AudioFileStore.fileHash(restored), hash)
            let retained = try footprint() - before
            print("Large-file verification retained \(retained / 1_048_576) MiB")
            XCTAssertLessThan(retained, 48 * 1_048_576)
        }
    }

    #if targetEnvironment(simulator)
    func testTmpAliasLibrarySupportsRenameCaseChangeAndUndo() async throws {
        try await checkRenameCaseChangeAndUndo(in: URL(fileURLWithPath: "/tmp", isDirectory: true))
    }
    #endif

    func testVarAliasLibrarySupportsRenameCaseChangeAndUndo() async throws {
        #if targetEnvironment(simulator)
        // The simulator container is under /Users. Exercise Darwin's /var alias directly.
        let base = URL(fileURLWithPath: "/var/tmp", isDirectory: true)
        #else
        let base = FileManager.default.temporaryDirectory
        #endif
        try await checkRenameCaseChangeAndUndo(in: base)
    }

    private func checkRenameCaseChangeAndUndo(in base: URL) async throws {
        let library = base.appendingPathComponent("MusTagTests-\(UUID().uuidString)", isDirectory: true)
        let album = library.appendingPathComponent("Collection/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let store = makeStore(libraryDirectory: library)
        var doc = try await firstDocument(fixture("Track01.mp3", directory: album), store: store)
        let original = try Data(contentsOf: doc.url)

        doc.draft.title = "Song"
        let (saved, first) = try await store.save(doc, policy: .title)
        XCTAssertNil(saved.error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: album.path), ["Song.mp3"])
        var edit = saved
        edit.draft.title = "SONG"
        let (uppercased, second) = try await store.save(edit, policy: .title)
        XCTAssertNil(uppercased.error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: album.path), ["SONG.mp3"])

        let restoredCase = try await store.restore(second)
        XCTAssertEqual(restoredCase.url, saved.url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: album.path), ["Song.mp3"])
        let restored = try await store.restore(first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: album.path), ["Track01.mp3"])
        XCTAssertEqual(try Data(contentsOf: restored.url), original)
    }

    func testRenameAndUndoRejectReplacedIntermediateLibraryDirectory() async throws {
        let store = makeStore()
        let collection = store.libraryDirectory.appendingPathComponent("Collection", isDirectory: true)
        let album = collection.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        var doc = try await firstDocument(fixture(directory: album), store: store)
        doc.draft.title = "First save"
        let (saved, record) = try await store.save(doc, policy: .title)
        XCTAssertEqual(saved.fileName, "First save.mp3")
        let bytes = try Data(contentsOf: saved.url)

        // Even redirecting to another directory *inside* the library is forbidden.
        let moved = store.libraryDirectory.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: collection, to: moved)
        try FileManager.default.createSymbolicLink(at: collection, withDestinationURL: moved)
        var edit = saved
        edit.draft.title = "Second save"
        do {
            _ = try await store.save(edit, policy: .title)
            XCTFail("Save must reject the linked ancestor")
        } catch { }
        do {
            _ = try await store.restore(record)
            XCTFail("Undo must reject the linked ancestor")
        } catch { }
        let movedAlbum = moved.appendingPathComponent("Album")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: movedAlbum.path), [saved.fileName])
        XCTAssertEqual(try Data(contentsOf: movedAlbum.appendingPathComponent(saved.fileName)), bytes)
    }

    func testCaseOnlyRenameAndUndoUseExactDirectorySpelling() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture("hello.mp3"), store: store)
        doc.draft.title = "Hello"
        let (saved, backup) = try await store.save(doc, policy: .title)
        let parent = saved.url.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), ["Hello.mp3"])
        let restored = try await store.restore(backup)
        XCTAssertEqual(restored.url, doc.url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), ["hello.mp3"])
    }

    func testRenameChainRestoresNamesBytesAndImportIdentity() async throws {
        let store = makeStore()
        let external = try fixture("Track01.mp3")
        var doc = try await firstDocument(external, store: store)
        let bytes = try Data(contentsOf: external)
        let mapURL = root.appendingPathComponent("State/imports.json")
        func mappedPath() throws -> String? {
            let maps = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: mapURL))
            return maps["files"]?[external.standardizedFileURL.absoluteString]
        }
        doc.draft.title = "SongA"
        let (first, a) = try await store.save(doc, policy: .title)
        var edit = first
        edit.draft.title = "SongB"
        let (second, b) = try await store.save(edit, policy: .title)
        XCTAssertEqual([first.fileName, second.fileName], ["SongA.mp3", "SongB.mp3"])
        XCTAssertEqual(try mappedPath(), second.libraryRelativePath)
        let reimported = try await firstDocument(external, store: store)
        XCTAssertEqual(reimported.id, doc.id)
        XCTAssertEqual(reimported.url, second.url)
        let records = try await store.backups()
        let missing = await store.missingBackupAudio(in: records)
        XCTAssertTrue(missing.isEmpty)
        let blocked = try await store.previewRestore(a)
        XCTAssertEqual(blocked.state, .newerSave)
        let preview = try await store.previewRestore(b)
        XCTAssertEqual(preview.filename, FilenameDiff(before: "SongB.mp3", after: "SongA.mp3"))
        let step = try await store.restore(b)
        XCTAssertEqual(step.url, first.url)
        XCTAssertEqual(try AudioFileStore.fileHash(step.url), a.writtenHash)
        let restored = try await store.restore(a)
        XCTAssertEqual(restored.url, doc.url)
        XCTAssertEqual(try Data(contentsOf: restored.url), bytes)
        XCTAssertEqual(try Data(contentsOf: external), bytes)
        XCTAssertEqual(try mappedPath(), doc.libraryRelativePath)
        let history = try await store.backups()
        let missingAfterUndo = await store.missingBackupAudio(in: history)
        XCTAssertTrue(missingAfterUndo.isEmpty)
        let again = try await firstDocument(external, store: store)
        XCTAssertEqual(again.id, doc.id)
        XCTAssertEqual(again.url, doc.url)
        let library = try await store.loadDocuments()
        XCTAssertEqual(library.map(\.url), [doc.url])
    }

    func testJournaledRenameInterruptedBeforeClaimingAnOccupiedTarget() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        doc.draft.title = "Planned"
        // The verified write happened at the old name; synthesize the pending intent.
        let (_, record) = try await store.save(doc)
        var pending = record
        let claimed = doc.url.deletingLastPathComponent().appendingPathComponent("Planned.mp3")
        pending.writtenLibraryRelativePath = "Planned.mp3"
        pending.renamePending = true
        try JSONEncoder().encode([pending]).write(to: root.appendingPathComponent("State/backups.json"))
        try Data("Other file".utf8).write(to: claimed)
        let preview = try await store.previewRestore(pending)
        XCTAssertEqual(preview.state, .ready)
        XCTAssertNil(preview.filename)
        let restored = try await store.restore(pending)
        XCTAssertEqual(restored.url, doc.url)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), record.originalHash)
        XCTAssertEqual(try Data(contentsOf: claimed), Data("Other file".utf8))
        let history = try await store.backups()
        XCTAssertNil(history.first?.renamedFilename)
    }

    func testOccupiedOriginalNameBlocksUndoAndPreservesBothFiles() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        doc.draft.title = "New name"
        let (saved, backup) = try await store.save(doc, policy: .title)
        let other = Data("Another file".utf8)
        try other.write(to: doc.url)
        let preview = try await store.previewRestore(backup)
        XCTAssertEqual(preview.state, .destinationOccupied)
        do { _ = try await store.restore(backup); XCTFail("Occupied destination") }
        catch { XCTAssertEqual(error.localizedDescription, RestoreState.destinationOccupied.message) }
        XCTAssertEqual(try Data(contentsOf: doc.url), other)
        XCTAssertEqual(try AudioFileStore.fileHash(saved.url), backup.writtenHash)
    }

    func testUndoResumesBetweenReplaceAndRenameAndAcceptsLegacyJournal() async throws {
        let store = makeStore()
        var doc = try await firstDocument(fixture(), store: store)
        doc.draft.title = "Moved"
        let (saved, backup) = try await store.save(doc, policy: .title)
        try FileManager.default.moveItem(at: saved.url, to: doc.url)
        let relaunched = makeStore()
        let preview = try await relaunched.previewRestore(backup)
        XCTAssertEqual(preview.state, .ready)
        XCTAssertNil(preview.filename)
        let missing = await relaunched.missingBackupAudio(in: [backup])
        XCTAssertTrue(missing.isEmpty)
        var restored = try await relaunched.restore(backup)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), backup.originalHash)
        restored.draft.album = "Legacy"
        let (_, legacy) = try await relaunched.save(restored)
        let journal = root.appendingPathComponent("State/backups.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [[String: Any]])
        rows[1].removeValue(forKey: "writtenLibraryRelativePath")
        try JSONSerialization.data(withJSONObject: rows).write(to: journal)
        let old = try await store.restore(legacy)
        XCTAssertEqual(old.url, doc.url)
        XCTAssertEqual(try AudioFileStore.fileHash(old.url), backup.originalHash)
    }

    private func makeStore(codec: FixtureCodec = FixtureCodec(), libraryDirectory: URL? = nil) -> AudioFileStore {
        AudioFileStore(codec: codec, storageDirectory: root.appendingPathComponent("State"),
                       libraryDirectory: libraryDirectory,
                       payloadHasher: { try FixtureCodec.payload($0) },
                       payloadRanges: { try FixtureCodec.payloadRanges($0) })
    }

    private func firstDocument(_ url: URL, store: AudioFileStore) async throws -> AudioDocument {
        let result = try await store.importFiles(from: [url])
        return try XCTUnwrap(result.documents.first, result.failures.joined(separator: "; "))
    }

    private func fixture(_ name: String = "song.mp3", directory: URL? = nil) throws -> URL {
        let file = (directory ?? root!).appendingPathComponent(name)
        var tags = AudioTags.empty
        tags.title = "Original"
        tags.artist = "Original Artist"
        let data = try JSONEncoder().encode(FixtureAudio(tags: tags, payload: "audio samples remain identical"))
        try data.write(to: file)
        return file
    }
}

private struct FixtureAudio: Codable {
    var tags: AudioTags
    var payload: String
    var artwork: AudioArtwork? = nil
}

private struct FixtureCodec: AudioMetadataCodec {
    var corruptAudio = false
    var ignoreTags = false
    var cancelOnRead = false
    var ignoreArtwork = false
    var dropArtworkOnTagWrite = false

    func read(from url: URL) throws -> AudioSnapshot {
        let file = try JSONDecoder().decode(FixtureAudio.self, from: Data(contentsOf: url))
        if cancelOnRead { withUnsafeCurrentTask { $0?.cancel() } }
        return AudioSnapshot(tags: file.tags, duration: 180, artwork: file.artwork)
    }

    func write(_ tags: AudioTags, to url: URL) throws {
        var file = try JSONDecoder().decode(FixtureAudio.self, from: Data(contentsOf: url))
        if !ignoreTags { file.tags = tags }
        if corruptAudio { file.payload = "corrupted audio" }
        if dropArtworkOnTagWrite { file.artwork = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(file).write(to: url, options: .atomic)
    }

    func writeArtwork(_ artwork: AudioArtwork, to url: URL) throws {
        var file = try JSONDecoder().decode(FixtureAudio.self, from: Data(contentsOf: url))
        if !ignoreArtwork { file.artwork = artwork }
        try JSONEncoder().encode(file).write(to: url, options: .atomic)
    }

    static func payload(_ url: URL) throws -> String {
        try JSONDecoder().decode(FixtureAudio.self, from: Data(contentsOf: url)).payload
    }

    static func payloadRanges(_ url: URL) throws -> [AudioPayloadRange] {
        let data = try Data(contentsOf: url)
        let payload = try JSONDecoder().decode(FixtureAudio.self, from: data).payload
        let marker = Data("\"payload\":".utf8)
        let encoded = try JSONEncoder().encode(payload)
        let range = try XCTUnwrap(data.range(of: marker + encoded))
        return [(offset: UInt64(range.lowerBound + marker.count + 1), length: UInt64(encoded.count - 2))]
    }
}

// Assemble and inspect the disk representation independently of TagLib.
private enum RawID3 {
    static func integer(_ n: Int, width: Int, littleEndian: Bool = false) -> Data {
        let bytes = (0..<width).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) }
        return Data(littleEndian ? bytes : bytes.reversed())
    }

    static func frame(_ id: String, _ value: String, flags: [UInt8] = [0, 0], utf16: Bool = false) -> Data {
        let body = utf16 ? Data([1, 0xfe, 0xff]) + value.data(using: .utf16BigEndian)! : Data([0]) + Data(value.utf8)
        let header = id.count == 3 ? integer(body.count, width: 3) : integer(body.count, width: 4) + Data(flags)
        return Data(id.utf8) + header + body
    }

    static func seed(_ url: URL, frames: [Data], version: UInt8 = 3) throws {
        let body = frames.reduce(into: Data()) { $0.append($1) } + Data(repeating: 0, count: 16)
        let size = [21, 14, 7, 0].map { UInt8((body.count >> $0) & 0x7f) }
        let tag = Data([73, 68, 51, version, 0, 0] + size) + body
        var bytes = try Data(contentsOf: url)
        switch url.pathExtension {
        case "mp3":
            bytes.insert(contentsOf: tag, at: 0)
        case "dsf":
            bytes.replaceSubrange(20..<28, with: integer(bytes.count, width: 8, littleEndian: true))
            bytes.append(tag)
            bytes.replaceSubrange(12..<20, with: integer(bytes.count, width: 8, littleEndian: true))
        case "wav", "aiff":
            let little = url.pathExtension == "wav"
            bytes.append(Data("ID3 ".utf8) + integer(tag.count, width: 4, littleEndian: little) + tag)
            if !tag.count.isMultiple(of: 2) { bytes.append(0) }
            bytes.replaceSubrange(4..<8, with: integer(bytes.count - 8, width: 4, littleEndian: little))
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
        try bytes.write(to: url)
    }

    static func dateFrames(at url: URL) throws -> [String: [Data]] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let start: Int
        switch url.pathExtension {
        case "mp3": start = 0
        case "dsf": start = data[20..<28].reversed().reduce(0) { $0 << 8 | Int($1) }
        default:
            let marker = Data("ID3".utf8) + Data([3, 0, 0])
            start = try XCTUnwrap(data.range(of: marker)?.lowerBound)
        }
        XCTAssertEqual(data[start..<(start + 6)], Data([73, 68, 51, 3, 0, 0]))
        let end = start + 10 + data[(start + 6)..<(start + 10)].reduce(0) { $0 << 7 | Int($1) }
        guard end <= data.count else { throw CocoaError(.fileReadCorruptFile) }
        var offset = start + 10
        var frames: [String: [Data]] = [:]
        while offset + 10 <= end, data[offset] != 0 {
            let id = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let length = data[(offset + 4)..<(offset + 8)].reduce(0) { $0 << 8 | Int($1) }
            let next = offset + 10 + length
            guard next <= end else { throw CocoaError(.fileReadCorruptFile) }
            if ["TYER", "TDAT", "TIME", "TDRC"].contains(id) {
                frames[id, default: []].append(data.subdata(in: offset..<next))
            }
            offset = next
        }
        return frames
    }

    static func assertDate(_ year: String, dayMonth: String?, at url: URL) throws {
        let frames = try dateFrames(at: url)
        var expected = ["TYER": year]
        expected["TDAT"] = dayMonth
        XCTAssertEqual(Set(frames.keys), Set(expected.keys))
        for (id, value) in expected {
            XCTAssertEqual(frames[id]?.count, 1)
            let raw = try XCTUnwrap(frames[id]?.first)
            XCTAssertEqual(raw[8..<10], Data([0, 0]))
            let encoding: String.Encoding = raw[10] == 1 ? .utf16 : .isoLatin1
            XCTAssertEqual(String(data: raw.dropFirst(11), encoding: encoding), value, id)
        }
    }
}

extension AudioFileStoreTests {
    func testTrackTitleSaveAndUndoForAPE() async throws {
        let source = try ProcessInfo.processInfo.environment["MUSTAG_APE_SAVE_SAMPLE"]
            .map { URL(fileURLWithPath: $0) } ?? sample("ape")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        var document = try await firstDocument(source, store: store)
        let original = document.url
        let originalHash = document.sourceHash
        let payloadHash = try NativeAudio.payloadHash(url: original)
        document.draft.title = "演出录音"
        document.draft.trackNumber = "1"

        let plan = try await store.plannedFilenames([try XCTUnwrap(FilenameRenameInput(document))], policy: .trackTitle)
        let filename = try XCTUnwrap(plan[document.id])
        XCTAssertEqual(filename.name, "01 - 演出录音.ape")
        let (saved, record) = try await store.save(document, policy: .trackTitle, confirmedName: filename)
        XCTAssertEqual(saved.fileName, filename.name)
        XCTAssertEqual(try NativeMetadataCodec().read(from: saved.url).tags, document.draft)
        XCTAssertEqual(try NativeAudio.payloadHash(url: saved.url), payloadHash)
        let restored = try await store.restore(record)
        XCTAssertEqual(restored.url, original)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), originalHash)
    }

    private func sample(_ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: ext, subdirectory: "Fixtures"))
    }

    private func dateTestCover() throws -> AudioArtwork {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.purple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return AudioArtwork(data: try XCTUnwrap(image.pngData()), mimeType: "image/png")
    }

    func testFullDateAndCoverSaveAndUndoInEveryFormat() async throws {
        for format in AudioFormats.allCases {
            let source = try sample(format.rawValue)
            let copy = root.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            if format == .dsf {
                try RawID3.seed(copy, frames: [RawID3.frame("TYER", "2014"), RawID3.frame("TDAT", "0925")])
            }
            try await checkDateSaveAndUndo(copy, in: root)
        }
    }

    private func checkDateSaveAndUndo(_ source: URL, in directory: URL) async throws {
        let codec = NativeMetadataCodec()
        let originalHash = try AudioFileStore.fileHash(source)
        let payload = try NativeAudio.payloadHash(url: source)
        let state = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: state) }
        let store = AudioFileStore(codec: codec, storageDirectory: state)
        var document = try await firstDocument(source, store: store)
        let cover = try dateTestCover()
        let edition = AppleMusicSongMetadata(id: "123", title: "", artist: "", releaseDateText: "2014-09-25")
        document.draft.year = MusicRecognitionService.appleMusicTags(edition).year
        document.draftArtwork = try await store.storeArtwork(cover)
        let (saved, backup) = try await store.save(document)
        let snapshot = try codec.read(from: saved.url)
        XCTAssertEqual(snapshot.tags.year, "2014-09-25", source.lastPathComponent)
        XCTAssertEqual(snapshot.artwork, cover)
        XCTAssertEqual(try NativeAudio.payloadHash(url: saved.url), payload)
        if source.pathExtension == "dsf" { try RawID3.assertDate("2014", dayMonth: "2509", at: saved.url) }
        let restored = try await store.restore(backup)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), originalHash)
    }

    func testRawV23DatesSurviveUnrelatedEditsAndExplicitReplacements() throws {
        for ext in ["mp3", "dsf", "wav", "aiff"] {
            for dayMonth in ["1709", "0925", "0903", "0825", "0919"] {
                let source = root.appendingPathComponent("\(dayMonth).\(ext)")
                try FileManager.default.copyItem(at: sample(ext), to: source)
                var frames = [RawID3.frame("TYER", "2014"),
                              RawID3.frame("TDAT", dayMonth, utf16: dayMonth == "1709")]
                if dayMonth == "1709" { frames.append(RawID3.frame("TIME", "1205")) }
                try RawID3.seed(source, frames: frames)
                // TagLib exposes the TDRC time separator as a space in its DATE property.
                let expected = "2014-" + dayMonth.suffix(2) + "-" + dayMonth.prefix(2) + (dayMonth == "1709" ? " 12:05" : "")
                XCTAssertEqual(try NativeMetadataCodec().read(from: source).tags.year, expected)
                try checkDateEdits(source, in: root, edits: [.title, .cover, .titleAndCover, .fullDate, .year])
            }
        }
    }

    private enum Edit { case title, cover, titleAndCover, fullDate, year }

    private func checkDateEdits(_ source: URL, in directory: URL, edits: [Edit]) throws {
        let codec = NativeMetadataCodec()
        let payload = try NativeAudio.payloadHash(url: source)
        let originalFrames = try RawID3.dateFrames(at: source)
        XCTAssertEqual(originalFrames["TYER"]?.count, 1)
        XCTAssertEqual(originalFrames["TDAT"]?.count, 1)
        let cover = try dateTestCover()
        for edit in edits {
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
            try FileManager.default.copyItem(at: source, to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var tags = try codec.read(from: url).tags
            switch edit {
            case .title, .titleAndCover: tags.title = "Edited title"
            case .year: tags.year = "2001"
            case .fullDate: tags.year = "2014-09-25"
            case .cover: break
            }
            if edit != .cover { try codec.write(tags, to: url) }
            if edit == .cover || edit == .titleAndCover { try codec.writeArtwork(cover, to: url) }
            let snapshot = try codec.read(from: url)
            XCTAssertEqual(snapshot.tags, tags)
            if edit == .cover || edit == .titleAndCover { XCTAssertEqual(snapshot.artwork, cover) }
            switch edit {
            case .year: try RawID3.assertDate("2001", dayMonth: nil, at: url)
            case .fullDate: try RawID3.assertDate("2014", dayMonth: "2509", at: url)
            default: XCTAssertEqual(try RawID3.dateFrames(at: url), originalFrames)
            }
            XCTAssertEqual(try NativeAudio.payloadHash(url: url), payload)
        }
    }

    func testUnsafeRawFramesBlockBothWritersWithoutChangingAnyBytes() throws {
        let year = RawID3.frame("TYER", "2014"), date = RawID3.frame("TDAT", "1709"), time = RawID3.frame("TIME", "1205")
        var cases: [(String, [Data])] = [
            ("TDAT", [date]), ("TIME", [year, time]), ("TDAT", [year, date, date]),
            ("TYER", [year, year, date]), ("TIME", [year, date, time, time]),
            ("TDAT", [year, RawID3.frame("TDAT", "17")]), ("TIME", [year, date, RawID3.frame("TIME", "12")]),
            ("TDAT", [RawID3.frame("TDRC", "2014-09-17"), date]),
            ("TDRC", [RawID3.frame("TDRC", "2014"), date]),
            ("ZZZZ", [RawID3.frame("ZZZZ", "private", flags: [0x80, 0])])
        ]
        for flags: [UInt8] in [[0x80, 0], [0x20, 0], [0, 1]] {
            cases.append(("TDAT", [year, RawID3.frame("TDAT", "1709", flags: flags)]))
            cases.append(("TIME", [year, date, RawID3.frame("TIME", "1205", flags: flags)]))
        }
        for id in ["TSIZ", "TRDA", "EQUA", "RVAD", "ASPI", "EQU2", "RVA2", "SEEK", "SIGN",
                   "TDRL", "TDTG", "TMOO", "TPRO", "TSST", "XYZ", "TDA", "TIM"] {
            cases.append((id, [RawID3.frame(id, "abcd")]))
        }
        let cover = try dateTestCover()
        for (id, frames) in cases {
            let url = root.appendingPathComponent(UUID().uuidString + ".mp3")
            try FileManager.default.copyItem(at: sample("mp3"), to: url)
            try RawID3.seed(url, frames: frames, version: id.count == 3 ? 2 : 3)
            let original = try AudioFileStore.fileHash(url)
            let codec = NativeMetadataCodec()
            XCTAssertThrowsError(try codec.write(AudioTags(title: "New title"), to: url), id) {
                XCTAssertTrue($0.localizedDescription.contains(id), $0.localizedDescription)
            }
            XCTAssertEqual(try AudioFileStore.fileHash(url), original, id)
            XCTAssertThrowsError(try codec.writeArtwork(cover, to: url), id) {
                XCTAssertTrue($0.localizedDescription.contains(id), $0.localizedDescription)
            }
            XCTAssertEqual(try AudioFileStore.fileHash(url), original, id)
        }
    }

    func testExternalDSFSamplesPreserveRawDatesAndUndoExactly() async throws {
        guard let path = ProcessInfo.processInfo.environment["MUSTAG_DSF_SAMPLES"] else {
            throw XCTSkip("Set TEST_RUNNER_MUSTAG_DSF_SAMPLES to the extracted DSF sample directory.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let sources = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "dsf" }
        XCTAssertEqual(sources.count, 4)
        let work = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        for source in sources {
            try checkDateEdits(source, in: work, edits: [.title, .cover])
            try await checkDateSaveAndUndo(source, in: work)
        }
    }

}
