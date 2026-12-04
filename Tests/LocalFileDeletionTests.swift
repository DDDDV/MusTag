import Foundation
import XCTest
@testable import MusTag

final class LocalFileDeletionTests: XCTestCase {
    private var root: URL!
    private var state: URL { root.appendingPathComponent("State", isDirectory: true) }
    private var music: URL { state.appendingPathComponent("Music", isDirectory: true) }

    override func setUpWithError() throws {
        // Rebuild the URL like the app's Documents URL. temporaryDirectory can
        // retain NSURL's directory inference when appending a child path.
        root = URL(fileURLWithPath: FileManager.default.temporaryDirectory.path, isDirectory: true)
            .appendingPathComponent("LocalDeletionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testStorageCountsVisibleAudioSeparatelyAndNeverFollowsLinksIntoTrash() async throws {
        let visible = try file("Album/track.mp3", bytes: Data(repeating: 1, count: 101))
        _ = try file("notes.txt", bytes: Data(repeating: 2, count: 13))
        _ = try file(".unlisted.mp3", bytes: Data(repeating: 3, count: 7))
        let trash = try file(".Trash/Album/song.dsf", bytes: Data(repeating: 4, count: 709))
        let external = try file("other.m4a", bytes: Data(repeating: 5, count: 5))
        let link = music.appendingPathComponent(".Trash/link.m4a")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)

        let store = store()
        let before = await store.storageUsage()
        XCTAssertEqual(before.music, 106)
        XCTAssertEqual(before.otherVisibleFiles, 13)
        XCTAssertEqual(before.recentlyDeleted, 709)
        XCTAssertEqual(before.undo, 0)
        XCTAssertEqual(before.artwork, 0)
        let plan = try await store.prepareDeletion(urls: [visible, external])
        _ = try await store.deleteLocalFiles(plan)
        let after = await store.storageUsage()
        XCTAssertEqual(after.music, 0)
        XCTAssertEqual(after.recentlyDeleted, 709)
        XCTAssertEqual(try Data(contentsOf: trash), Data(repeating: 4, count: 709))
    }

    func testInaccessibleTrashDoesNotHideVisibleStorage() async throws {
        let data = try file("Music/track.mp3", bytes: Data(repeating: 2, count: 19))
        try FileManager.default.createSymbolicLink(at: music.appendingPathComponent(".Trash"),
                                                  withDestinationURL: data.deletingLastPathComponent())
        let store = store()
        let usage = await store.storageUsage()
        XCTAssertNil(usage.recentlyDeleted)
        XCTAssertEqual(usage.music, 19)
        let entries = try await store.localFiles(in: music)
        XCTAssertEqual(entries.map(\.name), ["Music"])
    }

    func testListRejectsExternalReplacementEvenWithIdenticalContents() async throws {
        let source = try audio("Source/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source])
        let doc = try XCTUnwrap(imported.documents.first)
        try await store.persistDocuments([doc])
        try FileManager.default.moveItem(at: doc.url, to: root.appendingPathComponent("retained.mp3"))
        try FileManager.default.copyItem(at: source, to: doc.url)

        do { _ = try await store.prepareDeletion(documentIDs: [doc.id])
            XCTFail("A different file object must be reimported before deletion from the list")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: doc.url), try Data(contentsOf: source))
        let browserPlan = try await store.prepareDeletion(urls: [doc.url])
        let result = try await store.deleteLocalFiles(browserPlan)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertFalse(exists(doc.url))
    }

    func testListRejectsReplacedFolderAndChecksIndexedDescendants() async throws {
        let source = try audio("Source/Album/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source.deletingLastPathComponent()])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let indexedFolder = try XCTUnwrap(imported.folders.first)
        let folder = indexedFolder.url
        let song = try XCTUnwrap(imported.documents.first).url
        let handle = try FileHandle(forWritingTo: song)
        try handle.write(contentsOf: Data([0x42]))
        try handle.close()
        do { _ = try await store.prepareDeletion(folderIDs: [indexedFolder.id])
            XCTFail("A changed child must block its containing folder's preview")
        } catch { }
        XCTAssertTrue(exists(song))
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("old-album"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("notes.txt")
        try Data("unrelated".utf8).write(to: note)
        do { _ = try await store.prepareDeletion(folderIDs: [indexedFolder.id])
            XCTFail("A new directory with the same path cannot inherit the old folder's delete authority")
        } catch { }
        XCTAssertTrue(exists(note))
    }

    func testConfirmationRechecksExpectedHashEvenWhenStatAndLengthMatch() async throws {
        let source = try audio("Source/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source])
        let doc = try XCTUnwrap(imported.documents.first)
        try await store.persistDocuments([doc])
        let plan = try await store.prepareDeletion(documentIDs: [doc.id])
        // Use a whole second after creation: APFS may also move the birth time
        // when setting an mtime earlier than creation.
        let stamp = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 60).rounded())
        func setTime() throws {
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: doc.url.path)
        }
        try setTime()
        let timedPlan = try await store.prepareDeletion(documentIDs: [doc.id])
        XCTAssertEqual(plan.entries.first?.expectedHash, doc.sourceHash)
        let file = try FileHandle(forWritingTo: doc.url)
        try file.write(contentsOf: Data([0x42]))
        try file.close()
        try setTime()
        let result = try await store.deleteLocalFiles(timedPlan)
        XCTAssertEqual(result.deletedFileCount, 0)
        XCTAssertFalse(result.failures.isEmpty)
        XCTAssertTrue(exists(doc.url))
    }

    func testDirectAndReplayedDeletionNeverTouchesSystemTrash() async throws {
        let store = store()
        let hidden = try file(".Trash/album/file.mp3")
        for url in [hidden, hidden.deletingLastPathComponent(), music.appendingPathComponent(".Trash")] {
            do { _ = try await store.prepareDeletion(urls: [url]); XCTFail("Trash must be read-only") } catch { }
        }
        let visible = try file("visible.mp3")
        let plan = try await store.prepareDeletion(urls: [visible])
        var forged = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        var entries = try XCTUnwrap(forged["entries"] as? [[String: Any]])
        entries[0]["relativePath"] = ".Trash/album/file.mp3"
        forged["entries"] = entries
        try JSONSerialization.data(withJSONObject: forged).write(to: state.appendingPathComponent("pending-deletion.json"))
        do { _ = try await store.startupSnapshot(); XCTFail("Unsafe pending intent must fail closed") } catch { }
        XCTAssertTrue(exists(hidden))
        XCTAssertTrue(exists(visible))
    }

    func testMixedFolderAndFilePreviewDeduplicatesDescendantsAndCountsEveryFile() async throws {
        let parent = music.appendingPathComponent("Album", isDirectory: true)
        let nested = parent.appendingPathComponent("Disc", isDirectory: true)
        let empty = parent.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let song = try file("Album/Disc/song.mp3", bytes: Data(repeating: 1, count: 20))
        _ = try file("Album/.notes", bytes: Data(repeating: 2, count: 3))
        let loose = try file("loose.txt", bytes: Data(repeating: 3, count: 7))

        let plan = try await store().prepareDeletion(urls: [song, nested, parent, parent, loose])

        XCTAssertEqual(plan.roots.count, 2)
        XCTAssertEqual(plan.fileCount, 3)
        XCTAssertEqual(plan.folderCount, 3)
        XCTAssertEqual(plan.totalBytes, 30)
    }

    func testBatchFoldersDeleteNestedHiddenUnsupportedAndEmptyContents() async throws {
        let first = music.appendingPathComponent("One", isDirectory: true)
        let second = music.appendingPathComponent("Two", isDirectory: true)
        let empty = second.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        _ = try file("One/song.mp3")
        _ = try file("One/Disc/.artwork")
        _ = try file("Two/readme.txt")
        let kept = try file("Keep/song.mp3")
        let store = store()

        let plan = try await store.prepareDeletion(urls: [first, second, empty])
        let result = try await store.deleteLocalFiles(plan)

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.deletedFileCount, 3)
        XCTAssertEqual(result.deletedFolderCount, 4)
        XCTAssertFalse(exists(first))
        XCTAssertFalse(exists(second))
        XCTAssertTrue(exists(kept))
        XCTAssertFalse(exists(state.appendingPathComponent("pending-deletion.json")))
    }

    func testDeletesNestedConnectionTreeAndEmptyFolder() async throws {
        let connection = music.appendingPathComponent("WebDAV", isDirectory: true)
        let song = try file("WebDAV/files/mp3/track.mp3")
        let empty = music.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let store = store()

        let plan = try await store.prepareDeletion(urls: [connection, empty])
        let result = try await store.deleteLocalFiles(plan)

        XCTAssertEqual(result.deletedFileCount, 1)
        XCTAssertFalse(exists(song))
        XCTAssertEqual(result.failures, [])
        XCTAssertEqual(result.deletedFolderCount, 4)
        XCTAssertFalse(exists(connection))
        XCTAssertFalse(exists(empty))
        XCTAssertTrue(exists(connection.deletingLastPathComponent()))
    }

    func testDeletingConnectionDirectoriesReleasesNamesForRedownload() async throws {
        let repository = LocalDownloadRepository(libraryDirectory: music, stateDirectory: state)
        let first = RemoteConnection(kind: .feiniu, name: "飞牛音乐", address: "", username: "")
        var second = first
        second.id = UUID()
        let track = RemoteFile(id: "song", name: "Song.mp3", isDirectory: false)
        let album = RemoteFile(id: "album", name: "Album", isDirectory: true)
        let base = try await repository.accept(audio("base.mp3"), connection: first, file: track, topFolder: album)
            .deletingLastPathComponent()
        let local = try await repository.accept(audio("first.mp3"), connection: second, file: track,
                                                topFolder: album)
        let numbered = local.deletingLastPathComponent()
        XCTAssertEqual(base.lastPathComponent, "Album")
        XCTAssertEqual(numbered.lastPathComponent, "Album (2)")

        let store = store()
        let firstPlan = try await store.prepareDeletion(urls: [base])
        let firstResult = try await store.deleteLocalFiles(firstPlan)
        XCTAssertTrue(firstResult.failures.isEmpty)
        let kept = try await repository.existingFile(connection: second, file: track)?.deletingLastPathComponent()
        XCTAssertEqual(kept, numbered)

        let secondPlan = try await store.prepareDeletion(urls: [numbered])
        let secondResult = try await store.deleteLocalFiles(secondPlan)
        XCTAssertTrue(secondResult.failures.isEmpty)
        let redownloaded = try await repository.accept(audio("retry.mp3"), connection: second, file: track,
                                                       topFolder: album)
        XCTAssertEqual(redownloaded, base.appendingPathComponent(track.name))
        XCTAssertFalse(exists(numbered))
    }

    func testCoordinatedFileLocationAcceptsDirectoryHintsAndSystemAliases() throws {
        for prefix in ["/var", "/tmp"] {
            let path = prefix + "/Music/Album"
            let expected = URL(fileURLWithPath: path, isDirectory: true)
            let alias = NSURL(fileURLWithPath: "/private" + path, isDirectory: false) as URL
            XCTAssertTrue(AudioFileStore.sameFileLocation(alias, expected))
            XCTAssertTrue(AudioFileStore.sameFileLocation(expected, alias))
            XCTAssertFalse(AudioFileStore.sameFileLocation(alias.appendingPathComponent("child"), expected))
            XCTAssertFalse(AudioFileStore.sameFileLocation(URL(fileURLWithPath: prefix + "/Other/Album"), expected))
            let remote = try XCTUnwrap(URL(string: "https://example.invalid" + path))
            XCTAssertFalse(AudioFileStore.sameFileLocation(remote, expected))
            let traversal = URL(fileURLWithPath: prefix + "/Music/link/../Album", isDirectory: true)
            XCTAssertFalse(AudioFileStore.sameFileLocation(traversal, expected))
        }
        XCTAssertFalse(AudioFileStore.sameFileLocation(URL(fileURLWithPath: "/private/etc/Music"),
                                                       URL(fileURLWithPath: "/etc/Music")))
    }

    func testDeletesAllAliasesAndGroupsButPreservesSourceAndOtherFiles() async throws {
        let source = try audio("Source/song.mp3")
        let other = try audio("Source/other.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source, other])
        var song = try XCTUnwrap(imported.documents.first { $0.fileName == "song.mp3" })
        let kept = try XCTUnwrap(imported.documents.first { $0.fileName == "other.mp3" })
        let one = AudioFolder(url: music.appendingPathComponent("Group1", isDirectory: true), libraryRelativePath: "Group1")
        let two = AudioFolder(url: music.appendingPathComponent("Group2", isDirectory: true), libraryRelativePath: "Group2")
        song.importFolderIDs = [one.id, two.id]
        song.draft.title = "Unwritten draft"
        var alias = song
        alias.id = UUID()
        try await store.persistLibrary(AudioLibrary(documents: [song, alias, kept], folders: [one, two]))

        let plan = try await store.prepareDeletion(urls: [song.url, alias.url])
        let result = try await store.deleteLocalFiles(plan)
        let reloaded = try await self.store().loadLibrary()

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.deletedFileCount, 1)
        XCTAssertEqual(result.library.documents.map(\.id), [kept.id])
        XCTAssertEqual(reloaded.documents.map(\.id), [kept.id])
        XCTAssertTrue(exists(source))
        XCTAssertTrue(exists(other))
        XCTAssertTrue(exists(kept.url))
        XCTAssertFalse(exists(song.url))
    }

    func testFolderDeletionRemovesAllNestedIndexesAndAllowsFreshImport() async throws {
        let source = try audio("External/Album/Disc/song.mp3")
        let album = source.deletingLastPathComponent().deletingLastPathComponent()
        let store = store()
        let imported = try await store.importFiles(from: [album, source.deletingLastPathComponent()])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let parent = try XCTUnwrap(imported.folders.first { $0.name == "Album" })
        let song = try XCTUnwrap(imported.documents.first)
        let downloadsURL = state.appendingPathComponent(DownloadManifest.filename)
        try json(DownloadManifest(files: ["remote-one": song.libraryRelativePath!, "remote-two": song.libraryRelativePath!,
                                          "keep": "Other/song.mp3"]), to: downloadsURL)

        let plan = try await store.prepareDeletion(urls: [parent.url])
        let result = try await store.deleteLocalFiles(plan)

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(result.library.documents.isEmpty)
        XCTAssertTrue(result.library.folders.isEmpty)
        let downloads = try JSONDecoder().decode(DownloadManifest.self, from: Data(contentsOf: downloadsURL))
        XCTAssertEqual(downloads.files, ["keep": "Other/song.mp3"])
        let locations = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: state.appendingPathComponent("imports.json")))
        XCTAssertTrue(locations["files"]?.isEmpty == true)
        XCTAssertTrue(locations["folders"]?.isEmpty == true)
        XCTAssertTrue(exists(source))
        let repeated = try await store.importFiles(from: [album])
        XCTAssertEqual(repeated.documents.count, 1)
        XCTAssertTrue(repeated.failures.isEmpty)
        XCTAssertNotEqual(repeated.documents.first?.id, song.id)
        XCTAssertTrue(exists(try XCTUnwrap(repeated.documents.first).url))
    }

    func testFileReplacedAfterPreviewIsKeptAndOtherSelectionStillDeletes() async throws {
        let replaced = try file("replaced.mp3")
        let other = try file("other.mp3")
        let store = store()
        let plan = try await store.prepareDeletion(urls: [replaced, other])
        let replacement = Data("different contents".utf8)
        try replacement.write(to: replaced, options: .atomic)

        let result = try await store.deleteLocalFiles(plan)

        XCTAssertEqual(result.deletedFileCount, 1)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(try Data(contentsOf: replaced), replacement)
        XCTAssertFalse(exists(other))
    }

    func testNewFileAddedAfterFolderPreviewSurvivesAndFolderIsKept() async throws {
        let original = try file("Album/song.mp3")
        let folder = original.deletingLastPathComponent()
        let store = store()
        let plan = try await store.prepareDeletion(urls: [folder])
        let added = try file("Album/new.mp3")

        let result = try await store.deleteLocalFiles(plan)

        XCTAssertEqual(result.deletedFileCount, 1)
        XCTAssertEqual(result.deletedFolderCount, 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertFalse(exists(original))
        XCTAssertTrue(exists(folder))
        XCTAssertTrue(exists(added))
    }

    func testReplacedFolderDoesNotRedirectConfirmedDeletion() async throws {
        let original = try file("Album/song.mp3")
        let folder = original.deletingLastPathComponent()
        let store = store()
        let plan = try await store.prepareDeletion(urls: [folder])
        let moved = music.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let replacement = try file("Album/song.mp3", bytes: Data("new song".utf8))

        let result = try await store.deleteLocalFiles(plan)

        XCTAssertEqual(result.deletedFileCount, 0)
        XCTAssertEqual(result.deletedFolderCount, 0)
        XCTAssertEqual(result.failures.count, 2)
        XCTAssertTrue(exists(replacement))
        XCTAssertTrue(exists(moved.appendingPathComponent("song.mp3")))
    }

    func testAlreadyMissingFileCleansStaleLibraryRecord() async throws {
        let source = try audio("source.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: []))
        let local = try XCTUnwrap(imported.documents.first).url
        try FileManager.default.removeItem(at: local)

        let plan = try await store.prepareDeletion(urls: [local])
        let result = try await store.deleteLocalFiles(plan)

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(result.library.documents.isEmpty)
        XCTAssertTrue(exists(source))
    }

    func testAlreadyMissingFolderCleansNestedRecords() async throws {
        let source = try audio("External/Album/Disc/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source.deletingLastPathComponent().deletingLastPathComponent()])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let folder = try XCTUnwrap(imported.folders.first).url
        try FileManager.default.removeItem(at: folder)

        let plan = try await store.prepareDeletion(urls: [folder])
        let result = try await store.deleteLocalFiles(plan)

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(result.library.documents.isEmpty)
        XCTAssertTrue(result.library.folders.isEmpty)
    }

    func testFolderRemovedAfterPreviewCleansNestedRecords() async throws {
        let source = try audio("External/Album/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source.deletingLastPathComponent()])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let folder = try XCTUnwrap(imported.folders.first).url
        let plan = try await store.prepareDeletion(urls: [folder])
        try FileManager.default.removeItem(at: folder)

        let result = try await store.deleteLocalFiles(plan)

        XCTAssertEqual(result.failures, [])
        XCTAssertTrue(result.library.folders.isEmpty)
        XCTAssertTrue(result.library.documents.isEmpty)
        XCTAssertFalse(exists(folder))
        XCTAssertTrue(exists(source))
    }

    func testFolderReplacedByRegularFileReportsChange() async throws {
        let song = try file("Album/track.mp3")
        let folder = song.deletingLastPathComponent()
        let store = store()
        let plan = try await store.prepareDeletion(urls: [folder])
        try FileManager.default.removeItem(at: folder)
        let bytes = Data("replacement".utf8)
        let replacement = try file("Album", bytes: bytes)

        let result = try await store.deleteLocalFiles(plan)

        let changed = L10n.text("This item changed after the deletion preview. Review it again before deleting.",
                                "此项目在删除预览后发生了变化，请重新确认后删除。")
        XCTAssertEqual(result.failures, ["Album/track.mp3: " + changed, "Album: " + changed])
        XCTAssertTrue(result.deletedPaths.isEmpty)
        XCTAssertEqual(try Data(contentsOf: replacement), bytes)
    }

    func testFolderReplacedBySymlinkPreservesLinkAndDestination() async throws {
        let folder = music.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let external = try audio("External/song.mp3")
        let store = store()
        let plan = try await store.prepareDeletion(urls: [folder])
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: external.deletingLastPathComponent())

        do {
            _ = try await store.deleteLocalFiles(plan)
            XCTFail("The plan must reject the replacement symlink")
        } catch is MusTagError { }
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: folder.path))
        XCTAssertTrue(exists(external))
    }

    func testPendingDeletionReplaysAfterFilesDeletedBeforeIndexesWereWritten() async throws {
        let source = try audio("External/Album/Disc/song.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source.deletingLastPathComponent().deletingLastPathComponent()])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let folder = try XCTUnwrap(imported.folders.first).url
        let local = try XCTUnwrap(imported.documents.first).url
        let plan = try await store.prepareDeletion(urls: [folder])
        try json(plan, to: state.appendingPathComponent("pending-deletion.json"))
        try FileManager.default.removeItem(at: local)

        let startup = try await self.store().startupSnapshot()
        XCTAssertFalse(exists(state.appendingPathComponent("pending-deletion.json")),
                       "The deletion must finish before any directory summary becomes visible")
        XCTAssertEqual(startup.directory?.standalone.files, 0)
        XCTAssertEqual(startup.directory?.folders, [])
        let reloaded = try await self.store().loadLibrary()

        XCTAssertTrue(reloaded.documents.isEmpty)
        XCTAssertTrue(reloaded.folders.isEmpty)
        XCTAssertFalse(exists(folder))
        XCTAssertFalse(exists(state.appendingPathComponent("pending-deletion.json")))
        XCTAssertTrue(exists(source))
    }

    func testCorruptIndexPreventsDeletingAnyFile() async throws {
        let song = try file("song.mp3")
        let store = store()
        let plan = try await store.prepareDeletion(urls: [song])
        try Data("broken index".utf8).write(to: state.appendingPathComponent(DownloadManifest.filename))

        do {
            _ = try await store.deleteLocalFiles(plan)
            XCTFail("Corrupt indexes must prevent physical deletion")
        } catch { }

        XCTAssertTrue(exists(song))
        XCTAssertFalse(exists(state.appendingPathComponent("pending-deletion.json")))
    }

    func testRootOutsideAndSymlinkAreRejectedWithoutChangingSource() async throws {
        let external = try audio("External/song.mp3")
        let link = music.appendingPathComponent("link.mp3")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        let linkedDirectory = music.appendingPathComponent("linked-folder", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: external.deletingLastPathComponent())
        let store = store()

        let rootWithoutSlash = URL(fileURLWithPath: music.path, isDirectory: false)
        for target in [music, rootWithoutSlash, external, link, linkedDirectory, linkedDirectory.appendingPathComponent("song.mp3")] {
            do {
                _ = try await store.prepareDeletion(urls: [target])
                XCTFail("Unsafe target must be rejected: \(target)")
            } catch { }
        }
        XCTAssertTrue(exists(external))
    }

    func testSymlinkInsertedAfterPreviewNeverDeletesExternalFile() async throws {
        let local = try file("Album/song.mp3")
        let external = try audio("External/song.mp3")
        let folder = local.deletingLastPathComponent()
        let store = store()
        let plan = try await store.prepareDeletion(urls: [local])
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: external.deletingLastPathComponent())

        do {
            _ = try await store.deleteLocalFiles(plan)
            XCTFail("Replaced symlink parent must be rejected")
        } catch { }
        XCTAssertTrue(exists(external))
    }

    func testBrowserIncludesUnindexedFilesAndEmptyFoldersButExcludesLinks() async throws {
        let song = try file("unlisted.mp3")
        let notes = try file("notes.txt")
        _ = try file(".Trash/hidden.mp3")
        _ = try file(".index")
        let folder = music.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: music.appendingPathComponent("link"), withDestinationURL: song)

        let entries = try await store().localFiles(in: music)

        XCTAssertEqual(Set(entries.map(\.url)), [song, notes, folder])
        XCTAssertTrue(entries.first?.isDirectory == true)
        XCTAssertEqual(entries.first?.name, "Empty")
    }

    func testPhysicalDeletionPrunesJournalAndMetadataBackup() async throws {
        let source = try audio("source.mp3")
        let store = store()
        let imported = try await store.importFiles(from: [source])
        var document = try XCTUnwrap(imported.documents.first)
        document.draft.title = "Saved edit"
        let (saved, backup) = try await store.save(document)
        let before = await store.missingBackupAudio(in: [backup]).isEmpty
        XCTAssertTrue(before)
        let plan = try await store.prepareDeletion(urls: [saved.url])
        let result = try await store.deleteLocalFiles(plan)
        let backups = try await store.backups()

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(backups.isEmpty)
        XCTAssertFalse(exists(backup.backupURL))
        XCTAssertTrue(exists(source))
    }

    func testRecentlyDeletedRetainsUndoUntilExternalPermanentDeletionEvenWhenUnlisted() async throws {
        let store = store()
        let imported = try await store.importFiles(from: [audio("source.mp3")])
        var document = try XCTUnwrap(imported.documents.first)
        document.draft.title = "First edit"
        let (saved, backup) = try await store.save(document, policy: .title)
        try await store.persistDocuments([])
        let empty = try await store.loadLibrary()
        let trash = music.appendingPathComponent(".Trash/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appendingPathComponent("deduplicated-name.mp3")
        try FileManager.default.moveItem(at: saved.url, to: trashed)
        XCTAssertEqual(backup.writtenFileSize, UInt64(try Data(contentsOf: trashed).count))
        let kept = try await store.reconcileExternalRemovals(in: empty)
        XCTAssertNil(kept.historyWarning)
        try await store.cleanBackupHistory()
        XCTAssertTrue(exists(backup.backupURL))
        XCTAssertTrue(exists(trashed))
        try FileManager.default.moveItem(at: trashed, to: saved.url)
        let preview = try await store.previewRestore(backup)
        XCTAssertTrue(preview.state.canRestore)
        try FileManager.default.removeItem(at: saved.url)
        let cleaned = try await store.reconcileExternalRemovals(in: empty)
        XCTAssertNil(cleaned.historyWarning)
        let history = try await store.backups()
        XCTAssertTrue(history.isEmpty)
        XCTAssertFalse(exists(backup.backupURL))
    }

    func testReimportAfterRemovingFromListPreservesUndoAcrossNewDocumentIDAndRename() async throws {
        let store = store()
        let imported = try await store.importFiles(from: [audio("source.mp3")])
        var first = try XCTUnwrap(imported.documents.first)
        first.draft.title = "First name"
        let (saved, oldBackup) = try await store.save(first, policy: .title)
        try await store.persistDocuments([])
        let reimport = try await store.importFiles(from: [saved.url])
        var second = try XCTUnwrap(reimport.documents.first)
        XCTAssertNotEqual(first.id, second.id)
        second.draft.title = "New name"
        let (renamed, newBackup) = try await store.save(second, policy: .title)
        try await store.cleanBackupHistory()
        XCTAssertTrue(exists(renamed.url))
        XCTAssertTrue(exists(oldBackup.backupURL))
        _ = try await store.restore(newBackup)
        try await store.cleanBackupHistory()
        let restored = try await store.restore(oldBackup)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), oldBackup.originalHash)
    }

    func testExternalInPlaceEditKeepsHistoryButBlocksRestore() async throws {
        let store = store()
        let imported = try await store.importFiles(from: [audio("source.mp3")])
        var doc = try XCTUnwrap(imported.documents.first)
        doc.draft.title = "Saved title"
        let (saved, record) = try await store.save(doc)
        let fd = try FileHandle(forWritingTo: saved.url)
        try fd.seekToEnd()
        try fd.write(contentsOf: Data([0x20]))
        try fd.close()
        let library = try await store.loadLibrary()
        let checked = try await store.reconcileExternalRemovals(in: library)
        XCTAssertNil(checked.historyWarning)
        try await store.cleanBackupHistory()
        let history = try await store.backups()
        XCTAssertEqual(history.map(\.id), [record.id])
        XCTAssertTrue(exists(record.backupURL))
        let preview = try await store.previewRestore(record)
        XCTAssertEqual(preview.state, .externallyChanged)

        // Recognition must survive moving this modified inode under a new name,
        // even though neither its SHA-256 nor its size matches a saved version.
        let trash = music.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appendingPathComponent("renamed.mp3")
        try FileManager.default.moveItem(at: saved.url, to: moved)
        let movedResult = try await store.reconcileExternalRemovals(in: library)
        XCTAssertNil(movedResult.historyWarning)
        try await store.cleanBackupHistory()
        XCTAssertTrue(exists(record.backupURL))
        XCTAssertTrue(exists(moved))
        try FileManager.default.removeItem(at: moved)
        let removed = try await store.reconcileExternalRemovals(in: movedResult.library)
        XCTAssertNil(removed.historyWarning)
        XCTAssertFalse(exists(record.backupURL))
    }

    func testRemovingSameNamedReplacementLeavesTrashedOriginalsUndoable() async throws {
        let store = store()
        let source = try audio("source.mp3")
        let imported = try await store.importFiles(from: [source])
        var doc = try XCTUnwrap(imported.documents.first)
        doc.draft.title = "Saved edit"
        let (saved, backup) = try await store.save(doc)
        let trash = music.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appendingPathComponent("original.mp3")
        try FileManager.default.moveItem(at: saved.url, to: moved)
        // Even byte-for-byte identical copies have separate on-disk identities.
        // Removing this copy must not expire the original's 30-day recovery window.
        try FileManager.default.copyItem(at: moved, to: saved.url)
        let plan = try await store.prepareDeletion(urls: [saved.url]) // disk browser selection
        let deletion = try await store.deleteLocalFiles(plan)
        XCTAssertTrue(deletion.failures.isEmpty)
        XCTAssertTrue(exists(backup.backupURL))
        XCTAssertTrue(exists(moved))
        // A same-name replacement without a matching song anywhere is now a stale history.
        try FileManager.default.removeItem(at: moved)
        try Data("Another file".utf8).write(to: saved.url)
        let checked = try await store.reconcileExternalRemovals(in: deletion.library)
        XCTAssertNil(checked.historyWarning)
        let history = try await store.backups()
        XCTAssertTrue(history.isEmpty)
        XCTAssertFalse(exists(backup.backupURL))
        XCTAssertEqual(try Data(contentsOf: saved.url), Data("Another file".utf8))
    }

    func testManualCleanupReclaimsDamagedArchivesAndRetainsRenameDependencies() async throws {
        let store = store()
        let imported = try await store.importFiles(from: [audio("source.mp3")])
        var doc = try XCTUnwrap(imported.documents.first)
        doc.draft.title = "First"
        let (first, a) = try await store.save(doc, policy: .title)
        doc = first
        doc.draft.title = "Second"
        let (second, b) = try await store.save(doc, policy: .title)
        doc = second
        doc.draft.title = "Third"
        let (last, c) = try await store.save(doc, policy: .title)
        try Data("Corrupted archive".utf8).write(to: b.backupURL)
        try await store.cleanBackupHistory()
        let linked = try await store.backups()
        XCTAssertEqual(Set(linked.map(\.id)), [a.id, b.id, c.id])
        XCTAssertTrue(exists(a.backupURL))
        XCTAssertFalse(exists(b.backupURL))
        XCTAssertTrue(exists(c.backupURL))
        let step = try await store.restore(c)
        XCTAssertEqual(step.url, second.url)
        try FileManager.default.removeItem(at: a.backupURL)
        try await store.cleanBackupHistory()
        let empty = try await store.backups()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(exists(step.url))
        XCTAssertFalse(exists(last.url))
    }

    func testCorruptJournalProtectsArchivesUntilExplicitClearAndNeverDeletesAudio() async throws {
        let store = store()
        let imported = try await store.importFiles(from: [audio("source.mp3")])
        var document = try XCTUnwrap(imported.documents.first)
        document.draft.title = "Edit"
        let (saved, record) = try await store.save(document)
        let journal = state.appendingPathComponent("backups.json")
        let corrupted = Data("[{\"partial\":true}]".utf8)
        try corrupted.write(to: journal, options: .atomic)
        do {
            try await store.cleanBackupHistory()
            XCTFail("Partial journals must protect all archives")
        } catch {}
        XCTAssertTrue(exists(record.backupURL))
        XCTAssertEqual(try Data(contentsOf: journal), corrupted)
        try await store.cleanBackupHistory(clearAll: true)
        let history = try await store.backups()
        XCTAssertTrue(history.isEmpty)
        XCTAssertFalse(exists(record.backupURL))
        XCTAssertEqual(try AudioFileStore.fileHash(saved.url), record.writtenHash)
    }

    private func store() -> AudioFileStore {
        AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state, libraryDirectory: music)
    }

    private func file(_ path: String, bytes: Data = Data("local file".utf8)) throws -> URL {
        let url = music.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    private func audio(_ path: String) throws -> URL {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let destination = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func json<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
