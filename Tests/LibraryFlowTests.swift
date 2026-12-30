import Combine
import Foundation
import UIKit
import XCTest
@testable import MusTag

final class LibraryFlowTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryFlowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testSettingsWebPagesUseLocalizedRoutes() {
        for (page, path) in [(MusTagWebPage.privacy, "privacy"), (.terms, "terms"), (.support, "support")] {
            XCTAssertEqual(page.url(isChinese: true).absoluteString, "https://mustag.pages.dev/\(path)")
            XCTAssertEqual(page.url(isChinese: false).absoluteString, "https://mustag.pages.dev/en/\(path)")
        }
    }

    @MainActor
    func testSettingsFeedbackEmailIncludesInstalledAppAndSystemVersions() throws {
        let url = try XCTUnwrap(AppInfo.feedbackURL)
        let mail = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(mail.scheme, "mailto")
        XCTAssertEqual(mail.path, "support@netmusicapp.com")
        let fields = try XCTUnwrap(mail.queryItems)
        XCTAssertEqual(fields.map(\.name), ["subject", "body"])
        XCTAssertEqual(fields.first?.value, L10n.text("MusTag issue report", "MusTag 问题反馈"))

        let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let build = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let device = UIDevice.current
        let body = try XCTUnwrap(fields.last?.value)
        XCTAssertTrue(body.hasPrefix(L10n.text("Describe the problem:", "问题描述：") + "\r\n\r\n"))
        XCTAssertTrue(body.hasSuffix("MusTag \(version) (\(build))\r\n\(device.systemName) \(device.systemVersion)"))
    }

    @MainActor
    func testOnboardingSymbolsAreAvailable() throws {
        for step in GuideStep.allCases {
            let image = try XCTUnwrap(UIImage(systemName: step.symbol), step.symbol)
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertGreaterThan(image.size.height, 0)
        }
    }

    @MainActor
    func testOnboardingOnlyOnFreshLibraryAndOnceAfterCompletion() async throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let first = AppModel(fileStore: store, preferences: preferences)
        XCTAssertFalse(first.showingOnboarding)
        await first.load()
        XCTAssertTrue(first.showingOnboarding)
        first.finishOnboarding()
        XCTAssertFalse(first.showingOnboarding)
        let relaunch = AppModel(fileStore: store, preferences: preferences)
        await relaunch.load()
        XCTAssertFalse(relaunch.showingOnboarding)

        preferences.removePersistentDomain(forName: suite)
        let freshInstall = AppModel(fileStore: store, preferences: preferences)
        await freshInstall.load()
        XCTAssertTrue(freshInstall.showingOnboarding)
        try await store.persistLibrary(AudioLibrary(documents: [], folders: []))
        let emptied = AppModel(fileStore: store, preferences: preferences)
        await emptied.load()
        XCTAssertFalse(emptied.showingOnboarding)
    }

    func testLibrarySearchMatchesDraftTagsAndPathsAcrossFolders() async throws {
        let track = AudioDocument(url: root.appendingPathComponent("Live/Disc 2/01.flac"),
                                  original: AudioTags(title: "Old title"),
                                  draft: AudioTags(title: "晴天", artist: "周杰伦", album: "Café", albumArtist: "ＪＡＹ",
                                                   year: "2003", trackNumber: "1/10", discNumber: "2/3", genre: "流行"),
                                  duration: 180, importFolderIDs: ["live", "disc"], libraryRelativePath: "Live/Disc 2/01.flac")
        let other = AudioDocument(url: root.appendingPathComponent("Live.mp3"), original: .empty, draft: .empty, duration: 60)
        let library = [other, track]
        for query in ["晴天 周杰伦", "  CAFE  jay\n流行 ", "2003 1/10 2/3", "disc 01.FLAC", "live 周"] {
            let matches = try await library.matchingTracks(query)
            XCTAssertEqual(matches.map(\.id), [track.id], query)
        }
        for query in ["Live", "  \n"] {
            let matches = try await library.matchingTracks(query)
            XCTAssertEqual(matches.map(\.id), [other.id, track.id], query)
        }
        for query in ["Old title", "晴天 mp3", "天周"] {
            let matches = try await library.matchingTracks(query)
            XCTAssertTrue(matches.isEmpty, query)
        }
    }

    @MainActor
    func testNewLibraryBecomesReadyOnlyAfterInitialLoad() async {
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let model = AppModel(fileStore: store)

        XCTAssertEqual(model.libraryLoadState, .loading,
                       "An unread library must not be presented as an empty library")
        await model.load()

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertTrue(model.folders.isEmpty)
        XCTAssertNil(model.notice)
    }

    @MainActor
    func testColdStartPublishesReadyAfterRestoringFilesFoldersAndDrafts() async throws {
        let album = try directory("Saved Album")
        _ = try audio("Saved Song", in: album)
        let empty = try directory("Saved Empty Folder")
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [album, empty])
        var document = try XCTUnwrap(imported.documents.first)
        document.draft.title = "My unsaved title"
        try await store.persistLibrary(AudioLibrary(documents: [document], folders: imported.folders))
        let originalIndex = try Data(contentsOf: state.appendingPathComponent("documents.json"))
        let model = AppModel(fileStore: store)
        var readyPublications = 0
        let observation = model.$libraryLoadState.sink { loadState in
            guard loadState == .ready else { return }
            readyPublications += 1
            XCTAssertEqual(model.documents.map(\.id), [document.id])
            XCTAssertEqual(model.documents.first?.draft, document.draft)
            XCTAssertEqual(model.folders, imported.folders,
                           "All folder records must be restored before revealing the home page")
        }
        defer { observation.cancel() }

        XCTAssertEqual(model.libraryLoadState, .loading)
        await model.persistNow()
        XCTAssertEqual(try Data(contentsOf: state.appendingPathComponent("documents.json")), originalIndex)
        await model.load()

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertEqual(readyPublications, 1)
        XCTAssertEqual(model.documents.first?.draft.title, "My unsaved title")
        let emptyFolder = try XCTUnwrap(model.folders.first { $0.name == "Saved Empty Folder" })
        XCTAssertTrue(model.documents(in: emptyFolder).isEmpty)
        await model.load()
        XCTAssertEqual(readyPublications, 1, "Repeated view tasks must not reload an already restored library")
    }

    @MainActor
    func testCorruptDetailsAfterValidDirectoryCanRetryWithoutOverwritingTheIndex() async throws {
        let album = try directory("Saved")
        _ = try audio("First", in: album)
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [album])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let url = state.appendingPathComponent("documents.json")
        let original = try Data(contentsOf: url)
        let newline = try XCTUnwrap(original.firstIndex(of: 10))
        let damaged = original.prefix(through: newline) + Data("\"documents\":[".utf8)
        try damaged.write(to: url, options: .atomic)
        let model = AppModel(fileStore: store)
        var stages: [LibraryLoadState] = []
        let observation = model.$libraryLoadState.sink { stages.append($0) }
        defer { observation.cancel() }
        await model.load()
        XCTAssertFalse(stages.contains(.directory), "Publish only verified directory counts")
        guard case .failed = model.libraryLoadState else { return XCTFail("Expected retryable failure") }
        XCTAssertFalse(stages.contains(.ready))
        await model.persistNow()
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try original.write(to: url, options: .atomic)
        await model.load()
        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertEqual(model.documents.map(\.id), imported.documents.map(\.id))
    }

    @MainActor
    func testFailedStartupPreservesUnreadIndexAndCanRetry() async throws {
        let song = try audio("Saved Song", in: root)
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [song])
        let document = try XCTUnwrap(imported.documents.first)
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let index = state.appendingPathComponent("documents.json")
        let validIndex = try Data(contentsOf: index)
        let unreadableIndex = Data("{incomplete library".utf8)
        try unreadableIndex.write(to: index, options: .atomic)
        let model = AppModel(fileStore: store)

        await model.load()

        guard case .failed(let message) = model.libraryLoadState else {
            return XCTFail("A failed read must show a retryable error instead of the empty welcome page")
        }
        XCTAssertFalse(message.isEmpty)
        await model.persistNow()
        XCTAssertEqual(try Data(contentsOf: index), unreadableIndex,
                       "Scene persistence after a failed startup must not replace unread user data")

        try validIndex.write(to: index, options: .atomic)
        await model.load()

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertEqual(model.documents.map(\.id), [document.id])
        XCTAssertNil(model.notice)
    }

    @MainActor
    func testQueuedLocalImportsWaitForSuccessfulStartupRetryAndKeepRestoredDraft() async throws {
        let song = try audio("Saved Song", in: root)
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [song])
        var document = try XCTUnwrap(imported.documents.first)
        document.draft.title = "Keep my pending edit"
        try await store.persistLibrary(AudioLibrary(documents: [document], folders: []))
        let index = state.appendingPathComponent("documents.json")
        let validIndex = try Data(contentsOf: index)
        let unreadableIndex = Data("{incomplete library".utf8)
        try unreadableIndex.write(to: index, options: .atomic)
        let downloaded = try audio("Downloaded Song", in: store.libraryDirectory)
        let model = AppModel(fileStore: store)

        model.enqueueLocalImports([downloaded])
        XCTAssertTrue(model.isImportingLocalFiles)
        XCTAssertFalse(model.isWorking, "A local download must wait for the existing library to be restored")
        XCTAssertTrue(model.documents.isEmpty)
        await model.load()

        guard case .failed = model.libraryLoadState else {
            return XCTFail("The unreadable library should keep the pending import queued")
        }
        XCTAssertFalse(model.isWorking)
        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertEqual(try Data(contentsOf: index), unreadableIndex)
        XCTAssertTrue(model.isImportingLocalFiles)

        try validIndex.write(to: index, options: .atomic)
        await model.load()
        try await waitUntilIdle(model)

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertNil(model.notice)
        XCTAssertEqual(Set(model.documents.map(\.fileName)), [song.lastPathComponent, downloaded.lastPathComponent])
        XCTAssertFalse(model.isImportingLocalFiles)
        XCTAssertEqual(model.document(document.id)?.draft, document.draft)
        let restored = try await store.loadLibrary()
        XCTAssertEqual(Set(restored.documents.map(\.id)), Set(model.documents.map(\.id)))
        XCTAssertEqual(restored.documents.first { $0.id == document.id }?.draft, document.draft)
    }

    @MainActor
    func testUnreadableBackupsDoNotPreventLibraryStartupOrDraftPersistence() async throws {
        let song = try audio("Saved Song", in: root)
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [song])
        let document = try XCTUnwrap(imported.documents.first)
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: imported.folders))
        let journal = state.appendingPathComponent("backups.json")
        let unreadableJournal = Data("{incomplete backup journal".utf8)
        try unreadableJournal.write(to: journal, options: .atomic)
        let model = AppModel(fileStore: store)

        await model.load()

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertEqual(model.documents.map(\.id), [document.id])
        XCTAssertNotNil(model.notice)
        var draft = document.draft
        draft.title = "Keep this edit despite the backup warning"
        model.updateDraft(draft, for: document.id)
        await flushScheduledPersistence(model)

        let restored = try await store.loadLibrary()
        XCTAssertEqual(restored.documents.first?.draft, draft)
        XCTAssertEqual(try Data(contentsOf: journal), unreadableJournal,
                       "A failed backup read must leave the backup index available for recovery")
    }

    @MainActor
    func test600DownloadedFilesPublishOnceAndKeepMainActorResponsiveOnImportAndRefresh() async throws {
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let downloaded = store.libraryDirectory.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: downloaded, withIntermediateDirectories: true)
        for index in 0..<600 { _ = try audio("Track-\(index)", in: downloaded) }
        let model = AppModel(fileStore: store)
        await model.load()
        var publications = 0
        let observation = model.$documents.dropFirst().sink { _ in publications += 1 }
        defer { observation.cancel() }

        var originalIDs: Set<UUID> = []
        var editedID: UUID?
        for pass in 0..<2 {
            publications = 0
            let start = ProcessInfo.processInfo.systemUptime
            var lastTick = start
            var longestGap = 0.0
            var ticks = 0
            // Same entry point used by the local-files-added download notification.
            model.enqueueLocalImports([downloaded])
            while model.isWorking, ProcessInfo.processInfo.systemUptime - start < 60 {
                try await Task.sleep(for: .milliseconds(10))
                let now = ProcessInfo.processInfo.systemUptime
                longestGap = max(longestGap, now - lastTick)
                lastTick = now
                ticks += 1
            }
            print("600-file model import pass \(pass + 1): \(ProcessInfo.processInfo.systemUptime - start)s; maximum main-actor heartbeat gap \(longestGap * 1_000)ms; \(publications) document publications")
            XCTAssertFalse(model.isWorking)
            XCTAssertEqual(model.documents.count, 600)
            XCTAssertEqual(publications, 1, "A batch must publish its library once, not once per file")
            XCTAssertGreaterThan(ticks, 1)
            XCTAssertLessThan(longestGap, 0.25, "Bulk import must keep the main actor available for interaction")
            if pass == 0 {
                XCTAssertNil(model.notice)
                originalIDs = Set(model.documents.map(\.id))
                let document = try XCTUnwrap(model.documents.first)
                editedID = document.id
                var draft = document.draft
                draft.title = "Keep my draft through a 600-file refresh"
                model.updateDraft(draft, for: document.id)
            } else {
                XCTAssertEqual(Set(model.documents.map(\.id)), originalIDs)
                XCTAssertEqual(model.document(try XCTUnwrap(editedID))?.draft.title,
                               "Keep my draft through a 600-file refresh")
            }
        }
        let reloaded = await loadedModel()
        XCTAssertEqual(Set(reloaded.documents.map(\.id)), originalIDs)
        XCTAssertEqual(reloaded.document(try XCTUnwrap(editedID))?.draft.title,
                       "Keep my draft through a 600-file refresh")
    }

    func testImportMergeUsesEarliestMatchAndReplacesStaleAliasesWithinBatch() {
        func document(_ name: String, source: URL? = nil) -> AudioDocument {
            AudioDocument(url: root.appendingPathComponent(name),
                          original: .empty, draft: .empty, duration: 1, error: nil, sourceURL: source)
        }
        let source = root.appendingPathComponent("external.mp3")
        let first = document("old.mp3", source: source)
        let second = document("second.mp3")
        var incoming = document("moved.mp3", source: source)
        incoming.id = second.id
        let reusedOldPath = document("old.mp3")
        var latest = document("moved.mp3")
        latest.original.title = "Newest metadata"
        latest.draft = latest.original

        let merged = LibraryImportMerge(ImportResult(documents: [incoming, reusedOldPath, latest], failures: []),
                                        into: AudioLibrary(documents: [first, second], folders: []))

        XCTAssertEqual(merged.library.documents.map(\.id), [first.id, second.id, reusedOldPath.id])
        XCTAssertEqual(merged.library.documents[0].original.title, "Newest metadata")
        XCTAssertEqual(merged.library.documents[0].url, latest.url)
        XCTAssertEqual(merged.library.documents[1].url, second.url)
        XCTAssertEqual(merged.refreshedIDs, [first.id])
    }

    func testImportMergeRetainsOtherDocumentsSharingAnOldAlias() {
        let url = root.appendingPathComponent("shared.mp3")
        let first = AudioDocument(url: url, original: .empty, draft: .empty, duration: 1, error: nil)
        var second = first
        second.id = UUID()
        var moved = first
        moved.url = root.appendingPathComponent("moved.mp3")
        var refreshedSecond = second
        refreshedSecond.id = UUID()
        refreshedSecond.original.artist = "Refreshed second file"
        refreshedSecond.draft = refreshedSecond.original

        let merged = LibraryImportMerge(ImportResult(documents: [moved, refreshedSecond], failures: []),
                                        into: AudioLibrary(documents: [first, second], folders: []))

        XCTAssertEqual(merged.library.documents.map(\.id), [first.id, second.id])
        XCTAssertEqual(merged.library.documents[1].original.artist, "Refreshed second file")
        XCTAssertEqual(merged.refreshedIDs, [first.id, second.id])
    }

    func testImportMergeRebasesDraftAndRetainsCoverAttributionAndFolderMembership() {
        let cover = AudioArtwork(data: Data([1, 2, 3]), mimeType: "image/jpeg")
        let attribution = ShazamAttribution(title: "Recognized title", artist: "Recognized artist")
        var existing = AudioDocument(url: root.appendingPathComponent("song.mp3"),
                                     original: AudioTags(title: "Original", artist: "Original artist"),
                                     draft: AudioTags(title: "My pending title", artist: "Original artist"),
                                     duration: 1, error: nil, sourceHash: "same",
                                     draftArtwork: ArtworkReference(cover), importFolderIDs: ["old-folder"],
                                     originalShazamAttribution: attribution, draftShazamAttribution: attribution)
        for hash in ["same", "changed"] {
            var incoming = existing
            incoming.id = UUID()
            incoming.original.artist = "Updated file artist"
            incoming.draft = incoming.original
            incoming.sourceHash = hash
            incoming.draftArtwork = nil
            incoming.originalShazamAttribution = nil
            incoming.draftShazamAttribution = nil
            incoming.importFolderIDs = ["new-folder"]
            let merged = LibraryImportMerge(ImportResult(documents: [incoming], failures: []),
                                            into: AudioLibrary(documents: [existing], folders: []))
            let refreshed = merged.library.documents[0]
            XCTAssertEqual(refreshed.id, existing.id)
            XCTAssertEqual(refreshed.draft.title, existing.draft.title)
            XCTAssertEqual(refreshed.draft.artist, incoming.original.artist)
            XCTAssertEqual(refreshed.draftArtwork, ArtworkReference(cover))
            XCTAssertEqual(refreshed.importFolderIDs, ["old-folder", "new-folder"])
            XCTAssertEqual(refreshed.draftShazamAttribution, attribution)
            XCTAssertEqual(refreshed.originalShazamAttribution, hash == "same" ? attribution : nil)
            XCTAssertTrue(refreshed.isScraped, "Rebasing a legacy recognized draft must keep its matched classification")
            XCTAssertEqual(refreshed.effectiveOriginalScrapeStatus, hash == "same" ? .matched : .pending)
            XCTAssertEqual(merged.refreshedDrafts, 1)
        }
        // An unchanged file must not be reported as a retained pending draft.
        existing.draft = existing.original
        existing.draftArtwork = existing.originalArtwork
        let merged = LibraryImportMerge(ImportResult(documents: [existing], failures: []),
                                        into: AudioLibrary(documents: [existing], folders: []))
        XCTAssertEqual(merged.refreshedDrafts, 0)
    }

    func testScrapeStatusDecodesLegacyDocumentsAndExplicitFailureOverridesAttribution() throws {
        let attribution = ShazamAttribution(title: "Recognized title", artist: "Recognized artist")
        var document = AudioDocument(url: root.appendingPathComponent("song.mp3"),
                                     original: AudioTags(title: "Existing title", artist: "Existing artist"),
                                     draft: AudioTags(title: "Existing title", artist: "Existing artist"),
                                     duration: 1, error: nil)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let unprocessed = try decoder.decode(AudioDocument.self, from: encoder.encode(document))
        XCTAssertNil(unprocessed.originalScrapeStatus)
        XCTAssertNil(unprocessed.draftScrapeStatus)
        XCTAssertFalse(unprocessed.isScraped, "Existing tags alone do not prove a successful scrape")

        document.originalShazamAttribution = attribution
        document.draftShazamAttribution = attribution
        let legacy = try decoder.decode(AudioDocument.self, from: encoder.encode(document))
        XCTAssertNil(legacy.originalScrapeStatus)
        XCTAssertNil(legacy.draftScrapeStatus)
        XCTAssertEqual(legacy.effectiveOriginalScrapeStatus, .matched)
        XCTAssertTrue(legacy.isScraped, "Legacy Shazam results must remain in the matched group")

        document.draftScrapeStatus = .failed
        let failed = try decoder.decode(AudioDocument.self, from: encoder.encode(document))
        XCTAssertEqual(failed.effectiveScrapeStatus, .failed)
        XCTAssertFalse(failed.isScraped, "A failed retry must override a retained older attribution")
    }

    func testCompleteMetadataJoinsScrapedGroupWithoutInventingScrapeHistory() {
        let tags = AudioTags(title: "Title", artist: "Artist", album: "Album", albumArtist: "Album artist",
                             year: "2024", trackNumber: "3", discNumber: "1", genre: "Pop")
        let cover = AudioArtwork(data: Data([1, 2, 3]), mimeType: "image/jpeg")
        var document = AudioDocument(url: root.appendingPathComponent("complete.mp3"),
                                     original: tags, draft: tags, duration: 1, error: nil,
                                     originalArtwork: ArtworkReference(cover), draftArtwork: ArtworkReference(cover))
        XCTAssertTrue(document.hasCompleteMetadata)
        XCTAssertTrue(document.isScrapedOrComplete)
        XCTAssertFalse(document.isScraped, "A complete imported file does not need a scraping history")
        XCTAssertNil(document.draftScrapeStatus)

        document.draftScrapeStatus = .failed
        XCTAssertTrue(document.isScrapedOrComplete, "A failed lookup must not make complete metadata incomplete")
        for field in TagField.allCases {
            document.draft = tags
            field.set(" \n\t ", in: &document.draft)
            XCTAssertFalse(document.hasCompleteMetadata, field.rawValue)
            XCTAssertFalse(document.isScrapedOrComplete, field.rawValue)
        }
        document.draft = tags
        document.draftScrapeStatus = nil
        document.draftArtwork = nil
        XCTAssertFalse(document.hasCompleteMetadata)
        XCTAssertFalse(document.isScrapedOrComplete)
        document.draftArtwork = ArtworkReference(AudioArtwork(data: Data(), mimeType: "image/jpeg"))
        XCTAssertFalse(document.hasCompleteMetadata, "An empty artwork payload is not a cover")

        document.draft = .empty
        document.draftScrapeStatus = .matched
        XCTAssertFalse(document.hasCompleteMetadata)
        XCTAssertTrue(document.isScrapedOrComplete, "Accepted matches keep their existing group even when provider fields are missing")
    }

    func testScrapeScopeIncludesTracksByCompletenessOrAll() {
        let tags = AudioTags(title: "Title", artist: "Artist", album: "Album", albumArtist: "Album artist",
                             year: "2024", trackNumber: "3", discNumber: "1", genre: "Pop")
        let cover = AudioArtwork(data: Data([1, 2, 3]), mimeType: "image/jpeg")
        var document = AudioDocument(url: root.appendingPathComponent("complete.mp3"),
                                     original: tags, draft: tags, duration: 1, error: nil,
                                     originalArtwork: ArtworkReference(cover), draftArtwork: ArtworkReference(cover))
        XCTAssertFalse(ScrapeScope.missingOnly.includes(document))
        XCTAssertTrue(ScrapeScope.all.includes(document))

        document.draftScrapeStatus = .matched
        XCTAssertFalse(ScrapeScope.missingOnly.includes(document))
        XCTAssertTrue(ScrapeScope.all.includes(document))

        for field in TagField.allCases {
            document.draft = tags
            field.set("  ", in: &document.draft)
            XCTAssertTrue(ScrapeScope.missingOnly.includes(document),
                          "Even matched tracks missing \(field.rawValue) must be included under missingOnly")
            XCTAssertTrue(ScrapeScope.all.includes(document), field.rawValue)
        }

        document.draft = tags
        document.draftArtwork = nil
        XCTAssertTrue(ScrapeScope.missingOnly.includes(document))
        XCTAssertTrue(ScrapeScope.all.includes(document))
    }

    @MainActor
    func testCompleteImportedAudioStaysInCompletedGroupAfterRestartAndReimport() async throws {
        let source = try audio("Already tagged", in: root)
        let codec = NativeMetadataCodec()
        let tags = AudioTags(title: "Already tagged", artist: "Artist", album: "Album", albumArtist: "Album artist",
                             year: "2024", trackNumber: "3", discNumber: "1", genre: "Pop")
        try codec.write(tags, to: source)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try codec.writeArtwork(AudioArtwork(data: try XCTUnwrap(image.pngData()), mimeType: "image/png"), to: source)
        let originalBytes = try Data(contentsOf: source)
        let model = await loadedModel()
        model.importFiles([source])
        try await waitUntilIdle(model)
        let imported = try XCTUnwrap(model.documents.first)
        XCTAssertTrue(imported.isScrapedOrComplete)
        XCTAssertFalse(imported.hasChanges)

        let reopened = await loadedModel()
        for refresh in [false, true] {
            if refresh {
                reopened.importFiles([source])
                try await waitUntilIdle(reopened)
            }
            XCTAssertEqual(reopened.documents.count, 1)
            let document = try XCTUnwrap(reopened.document(imported.id))
            XCTAssertTrue(document.hasCompleteMetadata)
            XCTAssertTrue(document.isScrapedOrComplete)
            XCTAssertFalse(document.isScraped)
            XCTAssertNil(document.originalScrapeStatus)
            XCTAssertNil(document.draftScrapeStatus)
            XCTAssertFalse(document.hasChanges)
            XCTAssertEqual(try Data(contentsOf: document.url), originalBytes)
            XCTAssertTrue(reopened.backupRecords.isEmpty)
        }
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
    }

    func testImportMergeRetainsScrapeStateForUnchangedFilesAndRebasedDrafts() {
        var existing = AudioDocument(url: root.appendingPathComponent("song.mp3"),
                                     original: AudioTags(title: "Original"), draft: AudioTags(title: "Original"),
                                     duration: 1, error: nil, sourceHash: "original",
                                     originalScrapeStatus: .matched, draftScrapeStatus: .failed)
        var incoming = existing
        incoming.id = UUID()
        incoming.originalScrapeStatus = nil
        incoming.draftScrapeStatus = nil
        func merged() -> AudioDocument {
            LibraryImportMerge(ImportResult(documents: [incoming], failures: []),
                               into: AudioLibrary(documents: [existing], folders: [])).library.documents[0]
        }
        let unchanged = merged()
        XCTAssertEqual(unchanged.effectiveOriginalScrapeStatus, .matched)
        XCTAssertEqual(unchanged.effectiveScrapeStatus, .failed)

        incoming.sourceHash = "externally changed"
        let replaced = merged()
        XCTAssertEqual(replaced.effectiveOriginalScrapeStatus, .pending)
        XCTAssertEqual(replaced.effectiveScrapeStatus, .pending,
                       "A changed file without pending edits must not inherit stale recognition state")

        existing.draft.title = "My pending title"
        let rebased = merged()
        XCTAssertEqual(rebased.draft.title, existing.draft.title)
        XCTAssertEqual(rebased.effectiveOriginalScrapeStatus, .pending)
        XCTAssertEqual(rebased.effectiveScrapeStatus, .failed,
                       "A retained draft must retain the result of its last recognition attempt")
    }

    @MainActor
    func testConnectionDownloadsImportOnlySelectedAlbumsAndStandaloneFiles() async throws {
        let state = root.appendingPathComponent("State")
        let model = await loadedModel()
        let repository = LocalDownloadRepository(libraryDirectory: model.localLibraryDirectory, stateDirectory: state)
        let connection = RemoteConnection(kind: .feiniu, name: "飞牛音乐", address: "", username: "")
        let downloads = ConnectionDownloads(repository: repository)
        let album = RemoteFile(id: "album", name: "专辑", isDirectory: true)
        let disc = RemoteFile(id: "disc", name: "Disc 2", isDirectory: true)
        let otherAlbum = RemoteFile(id: "other", name: "演出", isDirectory: true)
        let tracks = (1...4).map { RemoteFile(id: String($0), name: "Track\($0).m4a", isDirectory: false) }
        let fixture = try audio("Fixture", in: root)
        let provider = ConnectionDownloadTestProvider(bytes: try Data(contentsOf: fixture),
            directory: [album.id: [disc], disc.id: [tracks[0]], otherAlbum.id: [tracks[1]]])
        let library = model.localLibraryDirectory
        _ = try audio("Unselected", in: library)
        let artist = RemoteFile(id: "/deep/artist", name: "艺术家", isDirectory: true)
        var importBatches: [Set<URL>] = []
        let observer = NotificationCenter.default.publisher(for: .musTagLocalFilesAdded).sink { notification in
            guard let urls = notification.userInfo?["urls"] as? [URL] else { return }
            guard let batchID = notification.userInfo?["batchID"] as? UUID else { return XCTFail("Missing download batch ID") }
            importBatches.append(Set(urls))
            model.enqueueLocalImports(urls, downloadBatchID: batchID)
            XCTAssertTrue(model.isImportingLocalFiles)
            XCTAssertTrue(model.isImportingDownload(batchID))
        }
        defer { observer.cancel() }
        func download(_ entries: [RemoteFile], under parent: RemoteFile?) async throws {
            let id = try XCTUnwrap(downloads.start(connection: connection, provider: provider, entries: entries, parent: parent))
            let deadline = Date().addingTimeInterval(5)
            while downloads.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            if model.isImportingDownload(id) {
                let banner = ActiveTaskBannerState.current(model: model, downloads: downloads)
                XCTAssertEqual(banner?.status, .working(.importing))
                XCTAssertNil(banner?.progress)
            }
            XCTAssertFalse(downloads.isRunning)
            XCTAssertTrue(downloads.failures.isEmpty)
            try await waitUntilIdle(model)
            XCTAssertFalse(model.isImportingLocalFiles)
            XCTAssertFalse(model.isImportingDownload(id))
            XCTAssertEqual(downloads.completedBatch?.id, id)
            XCTAssertEqual(ActiveTaskBannerState.current(model: model, downloads: downloads)?.status,
                           .ready(try XCTUnwrap(downloads.completedBatch).savedCount))
        }

        try await download([album], under: artist)
        try await download([tracks[2]], under: artist)
        try await download([tracks[3]], under: nil)
        try await download([otherAlbum, tracks[2]], under: artist)
        try await download([tracks[1]], under: otherAlbum)
        let albumURL = library.appendingPathComponent(album.name, isDirectory: true)
        let otherURL = library.appendingPathComponent(otherAlbum.name, isDirectory: true)
        let artistURL = library.appendingPathComponent(artist.name, isDirectory: true)
        XCTAssertEqual(importBatches, [[albumURL], [artistURL], [library.appendingPathComponent(tracks[3].name)],
                                       [otherURL, artistURL], [otherURL]])
        let reloaded = await loadedModel()
        XCTAssertEqual(Set(reloaded.folders.map(\.name)), [album.name, otherAlbum.name, artist.name])
        for (url, track) in [(albumURL, tracks[0]), (otherURL, tracks[1]), (artistURL, tracks[2])] {
            let folder = try XCTUnwrap(reloaded.folders.first { $0.url == url })
            let members = reloaded.documents(in: folder)
            XCTAssertEqual(members.map(\.fileName), [track.name])
            XCTAssertEqual(members.first?.importFolderIDs, [folder.id])
        }
        XCTAssertEqual(reloaded.documents.first { $0.fileName == tracks[0].name }?.libraryRelativePath, "专辑/Disc 2/Track1.m4a")
        XCTAssertEqual(reloaded.standaloneDocuments.map(\.fileName), [tracks[3].name])
        XCTAssertEqual(reloaded.documents.count, tracks.count)
    }

    @MainActor
    func testCloudPickerImportsFilesAndFolderAndKeepsIndependentLocalCopies() async throws {
        let model = await loadedModel()
        let store = ConnectionStore(directory: root)
        let cloud = try directory("Cloud")
        let album = try directory("Cloud/Album")
        let files = try [audio("One", in: cloud), audio("Two", in: cloud)]
        let track = try audio("Three", in: directory("Cloud/Album/Disc 1"))
        let originals = try (files + [track]).map { try Data(contentsOf: $0) }
        var cancellations = 0
        func picker(_ mode: AudioPickerMode, iCloud: Bool = true) -> AudioDocumentPicker {
            AudioDocumentPicker(request: AudioPickerRequest(mode: mode, iCloud: iCloud), store: store,
                                onPick: model.importFiles, onCancel: { cancellations += 1 })
        }
        let filePicker = picker(.files)
        let fileDelegate = filePicker.makeCoordinator()
        let filesUI = filePicker.makePicker(delegate: fileDelegate)
        XCTAssertTrue(filesUI.allowsMultipleSelection)
        XCTAssertNil(filesUI.directoryURL)
        fileDelegate.documentPicker(filesUI, didPickDocumentsAt: files)
        try await waitUntilIdle(model)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.standaloneDocuments.count, 2)

        let folderPicker = picker(.folder)
        let folderDelegate = folderPicker.makeCoordinator()
        let folderUI = folderPicker.makePicker(delegate: folderDelegate)
        XCTAssertFalse(folderUI.allowsMultipleSelection)
        XCTAssertEqual(folderUI.directoryURL, cloud)
        folderDelegate.documentPicker(folderUI, didPickDocumentsAt: [album])
        try await waitUntilIdle(model)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.documents(in: try XCTUnwrap(model.folders.first)).first?.libraryRelativePath,
                       "Album/Disc 1/Three.m4a")
        let next = filePicker.makePicker(delegate: fileDelegate)
        XCTAssertEqual(next.directoryURL, album)
        fileDelegate.documentPickerWasCancelled(next)
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(store.iCloudPickerDirectory, album)
        XCTAssertNil(picker(.files, iCloud: false).makePicker(delegate: fileDelegate).directoryURL)
        XCTAssertNil(ConnectionStore(directory: root).iCloudPickerDirectory)

        XCTAssertEqual(try (files + [track]).map { try Data(contentsOf: $0) }, originals)
        try FileManager.default.moveItem(at: cloud, to: root.appendingPathComponent("Cloud offline"))
        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.documents.count, 3)
        for document in reloaded.documents {
            XCTAssertTrue(document.url.path.hasPrefix(reloaded.localLibraryDirectory.path + "/"))
            XCTAssertTrue(originals.contains(try Data(contentsOf: document.url)))
        }
    }

    @MainActor
    func testUSBFileSharingOnlyOffersUnindexedAudioAndImportsInPlace() async throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool, true)
        let model = await loadedModel()
        let fm = FileManager.default
        let folder = model.localLibraryDirectory.appendingPathComponent("Album", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let song = try audio("New", in: model.localLibraryDirectory)
        let second = try audio("More", in: folder)
        _ = try audio(".hidden", in: folder)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("Link.m4a"), withDestinationURL: song)
        try Data([1,2,3]).write(to: folder.appendingPathComponent("notes.txt"))
        let existing = try audio("Existing", in: model.localLibraryDirectory)
        model.importFiles([existing])
        try await waitUntilIdle(model)
        let items = try await model.pendingSharedAudio()
        XCTAssertEqual(items.map(\.relativePath), ["Album/More.m4a", "New.m4a"])
        XCTAssertEqual(model.documents.count, 1)
        model.enqueueLocalImports([song])
        try await waitUntilIdle(model)
        XCTAssertEqual(model.documents.last?.url, song)
        let pending = try await model.pendingSharedAudio()
        XCTAssertEqual(pending.map(\.url), [second])
        model.enqueueLocalImports(pending.map(\.url))
        try await waitUntilIdle(model)
        let reloaded = await loadedModel()
        XCTAssertEqual(Set(reloaded.documents.map(\.url)), [song, second, existing])
        let empty = try await reloaded.pendingSharedAudio()
        XCTAssertTrue(empty.isEmpty)
    }

    @MainActor
    func testMixedImportsAndEmptyFoldersRemainGroupedAfterReload() async throws {
        let album = try directory("Album")
        let disc = try directory("Album/Disc 2")
        let empty = try directory("Empty")
        let direct = try audio("Single", in: root)
        let first = try audio("First", in: album)
        let nested = try audio("Second", in: disc)
        let model = await loadedModel()

        model.importFiles([direct, album, empty])
        try await waitUntilIdle(model)

        XCTAssertNil(model.notice)
        XCTAssertEqual(model.standaloneDocuments.map(\.fileName), [direct.lastPathComponent])
        XCTAssertEqual(model.folders.count, 2)
        let importedAlbum = try XCTUnwrap(model.folders.first { $0.name == "Album" })
        let importedEmpty = try XCTUnwrap(model.folders.first { $0.name == "Empty" })
        XCTAssertEqual(Set(model.documents(in: importedAlbum).map(\.fileName)),
                       [first.lastPathComponent, nested.lastPathComponent])
        XCTAssertTrue(model.documents(in: importedEmpty).isEmpty)

        let reloaded = await loadedModel()
        XCTAssertNil(reloaded.notice)
        XCTAssertEqual(reloaded.folders, model.folders)
        XCTAssertEqual(Set(reloaded.documents.map(\.id)), Set(model.documents.map(\.id)))
        XCTAssertEqual(reloaded.standaloneDocuments.map(\.fileName), [direct.lastPathComponent])
        XCTAssertEqual(reloaded.documents(in: importedAlbum).count, 2)
        XCTAssertTrue(reloaded.documents(in: importedEmpty).isEmpty)
    }

    @MainActor
    func testReimportingFolderAndIndividualFileKeepsDraftAndMembership() async throws {
        let album = try directory("Album")
        let song = try audio("Song", in: album)
        let model = await loadedModel()
        model.importFiles([album])
        try await waitUntilIdle(model)
        let original = try XCTUnwrap(model.documents.first)
        let folder = try XCTUnwrap(model.folders.first)
        var edited = original.draft
        edited.title = "My pending title"

        // Reimporting an externally changed source must keep the existing local copy and draft.
        var external = original.original
        external.artist = "External artist"
        try NativeMetadataCodec().write(external, to: song)
        model.updateDraft(edited, for: original.id)
        model.importFiles([song])
        try await waitUntilIdle(model)
        model.importFiles([album])
        try await waitUntilIdle(model)

        XCTAssertEqual(model.documents.count, 1)
        XCTAssertEqual(model.folders.count, 1)
        XCTAssertTrue(model.standaloneDocuments.isEmpty)
        let refreshed = try XCTUnwrap(model.documents(in: folder).first)
        XCTAssertEqual(refreshed.id, original.id)
        XCTAssertEqual(refreshed.importFolderIDs, [folder.id])
        XCTAssertEqual(refreshed.draft.title, "My pending title")
        XCTAssertEqual(refreshed.original.title, original.original.title)
        XCTAssertEqual(refreshed.draft.artist, original.original.artist)
        XCTAssertEqual(refreshed.url, original.url)
        XCTAssertEqual(try NativeMetadataCodec().read(from: song).tags, external,
                       "Refreshing a draft must not write it to the source file")

        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.documents(in: folder).first?.draft, refreshed.draft)
        XCTAssertEqual(reloaded.documents.first?.id, original.id)
    }

    @MainActor
    func testRemovingOverlappingFolderPreservesOtherMembershipAndOriginalFiles() async throws {
        let album = try directory("Album")
        let disc = try directory("Album/Disc 2")
        let empty = try directory("Empty")
        let direct = try audio("Single", in: root)
        let first = try audio("First", in: album)
        let shared = try audio("Shared", in: disc)
        let originalBytes = try Data(contentsOf: shared)
        let model = await loadedModel()
        model.importFiles([direct, album, disc, empty])
        try await waitUntilIdle(model)
        let parentFolder = try XCTUnwrap(model.folders.first { $0.name == "Album" })
        let childFolder = try XCTUnwrap(model.folders.first { $0.name == "Disc 2" })
        let sharedID = try XCTUnwrap(model.documents(in: childFolder).first?.id)

        model.removeFolder(parentFolder)
        await flushScheduledPersistence(model)

        XCTAssertEqual(model.documents.count, 2)
        XCTAssertEqual(model.documents(in: childFolder).map(\.id), [sharedID])
        XCTAssertEqual(model.document(sharedID)?.importFolderIDs, [childFolder.id])
        XCTAssertEqual(model.standaloneDocuments.map(\.fileName), [direct.lastPathComponent])
        XCTAssertEqual(Set(model.folders.map(\.name)), ["Disc 2", "Empty"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: shared), originalBytes)

        let reloaded = await loadedModel()
        XCTAssertEqual(Set(reloaded.folders.map(\.name)), ["Disc 2", "Empty"])
        XCTAssertEqual(reloaded.documents(in: childFolder).map(\.id), [sharedID])
        model.removeFolder(childFolder)
        await flushScheduledPersistence(model)
        XCTAssertEqual(model.documents.map(\.fileName), [direct.lastPathComponent])
        XCTAssertEqual(model.folders.map(\.name), ["Empty"])
        XCTAssertEqual(try Data(contentsOf: shared), originalBytes)
    }

    @MainActor
    func testFreeEditingBlocksBatchActionsAndBackupRestoreUntilConfirmed() async throws {
        let pro = ProStore(client: nil)
        let model = await loadedModel(pro: pro)
        model.importFiles(try ["First", "Second"].map { try audio($0, in: root) })
        try await waitUntilIdle(model)
        let ids = Set(model.documents.map(\.id))
        XCTAssertEqual(ids.count, 2)
        let first = try XCTUnwrap(model.documents.first)
        let original = try Data(contentsOf: first.url)
        model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(pro.requestedFeature, .batchEdit)
        XCTAssertFalse(model.isWorking)
        XCTAssertNil(model.matchBatch)
        pro.requestedFeature = nil
        model.fetchLyrics(ids, respectScrapeScope: true)
        XCTAssertEqual(pro.requestedFeature, .batchEdit)
        XCTAssertFalse(model.isWorking)
        model.requestShare(documentIDs: Array(ids))
        XCTAssertEqual(pro.requestedFeature, .batchShare)
        XCTAssertNil(model.activeExportRequest)
        for id in ids {
            model.updateDraft(AudioTags(title: "Edit"), for: id)
        }
        XCTAssertFalse(model.save(ids))
        XCTAssertEqual(pro.requestedFeature, .batchSave)
        XCTAssertFalse(model.save([first.id], policy: .artistTitle))
        XCTAssertEqual(pro.requestedFeature, .rename)
        XCTAssertTrue(model.backupRecords.isEmpty)
        XCTAssertEqual(try Data(contentsOf: first.url), original)
        XCTAssertEqual(model.changedDocuments.count, 2)

        pro.requestedFeature = nil
        XCTAssertTrue(model.save([first.id]))
        try await waitUntilIdle(model)
        XCTAssertNil(pro.requestedFeature)
        XCTAssertEqual(model.changedDocuments.count, 1)
        let backup = try XCTUnwrap(model.backupRecords.first)
        let saved = try Data(contentsOf: first.url)
        XCTAssertNotEqual(saved, original)
        let preview = try await model.previewRestore(backup)
        XCTAssertTrue(preview.state.canRestore)
        XCTAssertFalse(model.restore(backup))
        XCTAssertEqual(pro.requestedFeature, .restore)
        XCTAssertEqual(try Data(contentsOf: first.url), saved)
        pro.apply(true)
        XCTAssertFalse(model.isWorking, "Unlocking must not restore a file without confirmation")
        XCTAssertTrue(model.restore(backup))
        try await waitUntilIdle(model)
        XCTAssertEqual(try Data(contentsOf: first.url), original)
    }

    @MainActor
    func testRefundSuppressesStoredAndExplicitRenameWithoutLosingThePreference() async throws {
        let suite = "ProRename-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let pro = ProStore.unlockedForTests
        let model = AppModel(pro: pro, fileStore: store, preferences: defaults)
        await model.load()
        model.saveFilenamePolicy = .title
        model.importFiles([try audio("First", in: root)])
        try await waitUntilIdle(model)
        let first = try XCTUnwrap(model.documents.first)
        model.updateDraft(AudioTags(title: "Concert"), for: first.id)
        let plan = try await model.plannedFilenames(model.documents.compactMap(FilenameRenameInput.init), policy: .title)
        XCTAssertNotNil(plan[first.id])
        pro.apply(false)
        XCTAssertEqual(model.saveFilenamePolicy, .keepOriginal)
        model.saveFilenamePolicy = .trackTitle
        XCTAssertEqual(pro.requestedFeature, .rename)
        XCTAssertFalse(model.save([first.id], policy: .title, confirmedNames: plan))
        XCTAssertTrue(model.save([first.id]))
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(first.id)?.fileName, first.fileName)
        XCTAssertEqual(model.document(first.id)?.original.title, "Concert")
        pro.apply(true)
        XCTAssertEqual(model.saveFilenamePolicy, .title)
    }

    @MainActor
    func testReviewSavesConfirmedNamesAndKeepsSkippedFilename() async throws {
        let model = await loadedModel(pro: .unlockedForTests)
        let urls = try ["First", "Second"].map { try audio($0, in: root) }
        model.importFiles(urls)
        try await waitUntilIdle(model)
        for doc in model.documents {
            var draft = doc.draft
            draft.title = "Concert"
            model.updateDraft(draft, for: doc.id)
        }
        let docs = model.documents
        let selected = try XCTUnwrap(docs.first)
        let skipped = try XCTUnwrap(docs.last)
        let plan = try await model.plannedFilenames([selected].compactMap(FilenameRenameInput.init), policy: .title)
        let target = try XCTUnwrap(plan[selected.id])
        let snapshot = ReviewSnapshot(documents: docs, targetIDs: docs.map(\.id))
        XCTAssertEqual(snapshot.filteredItems(filter: .all, query: target.name, excludedIDs: [], filenames: plan).map(\.id), [selected.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .all, query: skipped.fileName, excludedIDs: [], filenames: plan).map(\.id), [skipped.id])
        let revision = model.localFilesRevision
        model.save(Set(docs.map(\.id)), policy: .title, keepNames: [skipped.id], confirmedNames: plan)
        try await waitUntilIdle(model)
        XCTAssertGreaterThan(model.localFilesRevision, revision)
        XCTAssertEqual(model.document(selected.id)?.fileName, target.name)
        XCTAssertEqual(model.document(skipped.id)?.fileName, skipped.fileName)
        XCTAssertEqual(model.document(skipped.id)?.original.title, "Concert")
    }

    @MainActor
    func testReviewRenamesTracksWithUnchangedTitleWhenOtherFieldsChange() async throws {
        let model = await loadedModel(pro: .unlockedForTests)
        let firstURL = try audio("20-Nocturne", in: root)
        let secondURL = try audio("48-Snow", in: root)
        let matchingURL = try audio("Maple", in: root)
        let codec = NativeMetadataCodec()
        try codec.write(AudioTags(title: "夜曲", artist: "周杰伦"), to: firstURL)
        try codec.write(AudioTags(title: "发如雪", artist: "周杰伦"), to: secondURL)
        try codec.write(AudioTags(title: "Maple", artist: "周杰伦"), to: matchingURL)
        model.importFiles([firstURL, secondURL, matchingURL])
        try await waitUntilIdle(model)

        let first = try XCTUnwrap(model.documents.first { $0.fileName == "20-Nocturne.m4a" })
        let second = try XCTUnwrap(model.documents.first { $0.fileName == "48-Snow.m4a" })
        let matching = try XCTUnwrap(model.documents.first { $0.fileName == "Maple.m4a" })

        var firstDraft = first.draft
        firstDraft.genre = "Mandopop"
        model.updateDraft(firstDraft, for: first.id)

        var secondDraft = second.draft
        secondDraft.title = "发如雪 (Live)"
        model.updateDraft(secondDraft, for: second.id)

        var matchingDraft = matching.draft
        matchingDraft.genre = "Mandopop"
        model.updateDraft(matchingDraft, for: matching.id)

        let snapshot = ReviewSnapshot(documents: model.documents, targetIDs: [first.id, second.id, matching.id])
        let inputs = snapshot.items.compactMap(\.renameInput)
        XCTAssertEqual(inputs.count, 3)

        let plan = try await model.plannedFilenames(inputs, policy: .title)
        XCTAssertEqual(plan[first.id]?.name, "夜曲.m4a")
        XCTAssertEqual(plan[second.id]?.name, "发如雪 (Live).m4a")
        XCTAssertNil(plan[matching.id])

        model.save(Set([first.id, second.id, matching.id]), policy: .title, confirmedNames: plan)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(first.id)?.fileName, "夜曲.m4a")
        XCTAssertEqual(model.document(second.id)?.fileName, "发如雪 (Live).m4a")
        XCTAssertEqual(model.document(matching.id)?.fileName, "Maple.m4a")
    }

    @MainActor
    func testImmediateRestoreAfterRemovingFolderReturnsVisibleStandaloneFile() async throws {
        let album = try directory("Album")
        let song = try audio("Song", in: album)
        let originalBytes = try Data(contentsOf: song)
        let model = await loadedModel(pro: .unlockedForTests)
        model.importFiles([album])
        try await waitUntilIdle(model)
        let document = try XCTUnwrap(model.documents.first)
        let folder = try XCTUnwrap(model.folders.first)
        var edited = document.draft
        edited.title = "Saved title"
        model.updateDraft(edited, for: document.id)
        model.save([document.id])
        try await waitUntilIdle(model)
        XCTAssertNil(model.notice)
        let backup = try XCTUnwrap(model.backupRecords.first)
        XCTAssertNotEqual(try Data(contentsOf: document.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: song), originalBytes)

        // Restore starts before the removed folder has reached the debounced index.
        model.removeFolder(folder)
        model.restore(backup)
        try await waitUntilIdle(model)

        XCTAssertNil(model.notice)
        XCTAssertTrue(model.folders.isEmpty)
        XCTAssertEqual(model.standaloneDocuments.map(\.id), [document.id])
        XCTAssertEqual(try Data(contentsOf: song), originalBytes)
        XCTAssertEqual(try Data(contentsOf: document.url), originalBytes)
        let reloaded = await loadedModel()
        XCTAssertTrue(reloaded.folders.isEmpty)
        XCTAssertEqual(reloaded.standaloneDocuments.map(\.id), [document.id])
    }

    @MainActor
    func testColdStartReconcilesMissingSongAndPreservesUndoHistory() async throws {
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let source = try audio("Song", in: root)
        let imported = try await store.importFiles(from: [source])
        var doc = try XCTUnwrap(imported.documents.first)
        doc.draft.title = "Saved"
        let (saved, backup) = try await store.save(doc)
        var draft = saved
        let cover = try await store.storeArtwork(AudioArtwork(data: Data([1, 2, 3]), mimeType: "image/jpeg"))
        draft.draftArtwork = cover
        try await store.persistDocuments([draft])
        let coverURL = state.appendingPathComponent("Artworks/" + cover.digest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: coverURL.path))
        let journal = state.appendingPathComponent("backups.json")
        let originalJournal = try Data(contentsOf: journal)
        try FileManager.default.moveItem(at: saved.url, to: store.libraryDirectory.appendingPathComponent("Renamed.m4a"))

        let model = AppModel(fileStore: store)
        model.checkForExternalRemovals()
        await model.load()

        XCTAssertEqual(model.libraryLoadState, .ready)
        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertEqual(model.localFilesRevision, 1)
        XCTAssertTrue(try XCTUnwrap(model.notice).contains(L10n.text("draft", "草稿")))
        XCTAssertEqual(model.missingBackupAudioIDs, [backup.id])
        XCTAssertEqual(try Data(contentsOf: journal), originalJournal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coverURL.path))
        let locations = try AudioFileStore.ImportLocations.read(from: state)
        XCTAssertTrue(locations.files.isEmpty)
        let reopened = await loadedModel()
        XCTAssertTrue(reopened.documents.isEmpty)
        XCTAssertNil(reopened.notice)
        reopened.importFiles([source])
        try await waitUntilIdle(reopened)
        XCTAssertEqual(reopened.documents.first?.url, saved.url)
        XCTAssertNotEqual(reopened.documents.first?.id, saved.id)
    }

    @MainActor
    func testForegroundDefersForTransferThenPrunesMissingAndEmptiedFolders() async throws {
        let state = root.appendingPathComponent("State")
        let model = await loadedModel()
        let repository = LocalDownloadRepository(libraryDirectory: model.localLibraryDirectory, stateDirectory: state)
        let connection = RemoteConnection(kind: .webDAV, name: "Server", address: "", username: "")
        let remote = RemoteFile(id: "/deep/album", name: "Album", isDirectory: true)
        let song = RemoteFile(id: "track", name: "Track.m4a", isDirectory: false)
        let downloaded = try await repository.accept(audio("Stage", in: root), connection: connection, file: song, topFolder: remote)
        let wifi = try await repository.acceptWiFi(audio("WiFiStage", in: root), relativePath: "Disc/WiFi.m4a",
                                                   expectedSize: Int64(Data(contentsOf: downloaded).count))
        let wifiRoot = model.localLibraryDirectory.appendingPathComponent("WiFi Transfer", isDirectory: true)
        let imported = try directory("Imported")
        _ = try audio("Import", in: imported)
        let empty = try directory("Intentionally Empty")
        model.importFiles([downloaded.deletingLastPathComponent(), wifiRoot, imported, empty])
        try await waitUntilIdle(model)
        let doc = try XCTUnwrap(model.documents.first { $0.fileName == song.name })
        var tags = doc.original
        tags.title = "Draft title"
        let candidate = MetadataCandidate(id: "candidate", tags: tags, detail: "")
        model.candidates[doc.id] = [candidate]
        model.useCandidate(candidate, for: doc.id)
        try await waitUntilIdle(model)
        XCTAssertNotNil(model.appliedCandidates[doc.id])
        let revision = model.localFilesRevision
        let transfer = try LocalLibraryAccess.shared.acquire(model.localLibraryDirectory)
        defer { transfer.release() }
        try FileManager.default.removeItem(at: downloaded.deletingLastPathComponent())
        try FileManager.default.removeItem(at: wifi)
        let localImport = try XCTUnwrap(model.folders.first { $0.sourceURL == imported })
        try FileManager.default.removeItem(at: localImport.url)
        // Ancestor links can point at valid audio outside Documents.
        try FileManager.default.createSymbolicLink(at: localImport.url, withDestinationURL: imported)
        model.checkForExternalRemovals()
        model.checkForExternalRemovals()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.documents.count, 3)
        XCTAssertEqual(model.localFilesRevision, revision)
        transfer.release()
        let deadline = Date().addingTimeInterval(5)
        while model.localFilesRevision == revision, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await waitUntilIdle(model)
        XCTAssertEqual(model.localFilesRevision, revision + 1)
        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertEqual(model.folders.map(\.name), [empty.lastPathComponent])
        XCTAssertNil(model.candidates[doc.id])
        XCTAssertNil(model.appliedCandidates[doc.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: wifiRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: imported.appendingPathComponent("Import.m4a").path))
        let manifest = try JSONDecoder().decode(DownloadManifest.self, from: Data(contentsOf: state.appendingPathComponent(DownloadManifest.filename)))
        XCTAssertTrue(manifest.files.isEmpty)
        XCTAssertTrue(manifest.directories.isEmpty)
        let locations = try AudioFileStore.ImportLocations.read(from: state)
        XCTAssertTrue(locations.files.isEmpty)
        XCTAssertEqual(Array(locations.folders.values), [empty.lastPathComponent])
        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.folders, model.folders)
        XCTAssertNil(reloaded.notice)
        let redownloaded = try await repository.accept(audio("Retry", in: root), connection: connection, file: song, topFolder: remote)
        XCTAssertEqual(redownloaded, downloaded)
    }

    @MainActor
    func testForegroundCheckWaitsForDeletionConfirmationAndKeepsOtherDrafts() async throws {
        let model = await loadedModel()
        model.importFiles([try audio("Missing", in: root), try audio("Kept", in: root)])
        try await waitUntilIdle(model)
        let lost = try XCTUnwrap(model.documents.first { $0.fileName == "Missing.m4a" })
        let kept = try XCTUnwrap(model.documents.first { $0.fileName == "Kept.m4a" })
        var tags = kept.original
        tags.title = "Still pending"
        model.updateDraft(tags, for: kept.id)
        model.prepareDeletion(documentIDs: [kept.id])
        try await waitForDeletionPlan(model)
        try FileManager.default.removeItem(at: lost.url)
        model.checkForExternalRemovals()
        XCTAssertEqual(model.documents.count, 2)
        model.cancelDeletion()
        let deadline = Date().addingTimeInterval(5)
        while model.documents.count == 2, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await waitUntilIdle(model)
        XCTAssertEqual(model.documents.map(\.id), [kept.id])
        XCTAssertEqual(model.documents.first?.draft, tags)
        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.documents.first?.draft, tags)
    }

    @MainActor
    func testCancellingLocalDeletionPreservesFileDraftAndLibraryAcrossRelaunch() async throws {
        let source = try audio("Keep", in: root)
        let model = await loadedModel()
        model.importFiles([source])
        try await waitUntilIdle(model)
        let document = try XCTUnwrap(model.documents.first)
        var draft = document.draft
        draft.title = "Keep my unsaved title"
        model.updateDraft(draft, for: document.id)
        let originalBytes = try Data(contentsOf: document.url)

        model.prepareDeletion(documentIDs: [document.id])
        try await waitForDeletionPlan(model)
        XCTAssertEqual(model.deletionPlan?.fileCount, 1)
        model.cancelDeletion()
        await flushScheduledPersistence(model)

        XCTAssertNil(model.deletionPlan)
        XCTAssertEqual(try Data(contentsOf: document.url), originalBytes)
        XCTAssertEqual(model.document(document.id)?.draft, draft)
        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.document(document.id)?.draft, draft)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor
    func testListDeletionRefusesChangedAudioAndShowsReimportHint() async throws {
        let model = await loadedModel()
        let source = try audio("Safety", in: root)
        model.importFiles([source])
        try await waitUntilIdle(model)
        let doc = try XCTUnwrap(model.documents.first)
        let replaced = Data("Edited outside the app".utf8)
        try replaced.write(to: doc.url, options: .atomic)
        model.prepareDeletion(documentIDs: [doc.id])
        try await waitUntilIdle(model)
        XCTAssertNil(model.deletionPlan)
        XCTAssertEqual(model.notice, L10n.text(
            "The item on disk no longer matches the library entry. Reimport it to review the current file before deleting.",
            "磁盘项目与资料库记录不一致。请重新导入并核对当前文件后再删除。"))
        XCTAssertEqual(try Data(contentsOf: doc.url), replaced)
    }

    @MainActor
    func testBatchLocalDeletionRemovesSelectedFilesAndPreservesOtherPendingDraft() async throws {
        let first = try audio("First", in: root)
        let second = try audio("Second", in: root)
        let keep = try audio("Keep", in: root)
        let model = await loadedModel()
        model.importFiles([first, second, keep])
        try await waitUntilIdle(model)
        let survivor = try XCTUnwrap(model.documents.first { $0.fileName == keep.lastPathComponent })
        let removed = model.documents.filter { $0.id != survivor.id }
        var draft = survivor.draft
        draft.artist = "Unsaved survivor"
        model.updateDraft(draft, for: survivor.id)

        model.prepareDeletion(documentIDs: Set(removed.map(\.id)))
        try await waitForDeletionPlan(model)
        XCTAssertEqual(model.deletionPlan?.fileCount, 2)
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertEqual(model.documents.map(\.id), [survivor.id])
        XCTAssertEqual(model.documents.first?.draft, draft)
        for document in removed {
            XCTAssertFalse(FileManager.default.fileExists(atPath: document.url.path))
        }
        for source in [first, second, keep] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "Sources must remain unchanged")
        }
        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.documents.map(\.id), [survivor.id])
        XCTAssertEqual(reloaded.documents.first?.draft, draft)
        reloaded.importFiles([first])
        try await waitUntilIdle(reloaded)
        XCTAssertEqual(reloaded.documents.count, 2, "Deleted files must be importable again")
        XCTAssertEqual(reloaded.document(survivor.id)?.draft, draft)
        let importedAgain = try XCTUnwrap(reloaded.documents.first { $0.fileName == first.lastPathComponent })
        XCTAssertFalse(removed.map(\.id).contains(importedAgain.id))
        XCTAssertFalse(importedAgain.hasChanges)
    }

    @MainActor
    func testMixedBatchDeletionRemovesNestedAndEmptyFoldersWithoutDeletingSources() async throws {
        let album = try directory("Album")
        let disc = try directory("Album/Disc 2")
        let empty = try directory("Empty")
        let other = try directory("Other")
        let direct = try audio("Single", in: root)
        let first = try audio("First", in: album)
        let nested = try audio("Nested", in: disc)
        let keep = try audio("Keep", in: other)
        let model = await loadedModel()
        model.importFiles([direct, album, disc, empty, other])
        try await waitUntilIdle(model)
        let selectedFolders = model.folders.filter { $0.name != "Other" }
        XCTAssertEqual(selectedFolders.count, 3)
        let directDocument = try XCTUnwrap(model.documents.first { $0.fileName == direct.lastPathComponent })
        let survivingDocument = try XCTUnwrap(model.documents.first { $0.fileName == keep.lastPathComponent })
        let parent = try XCTUnwrap(selectedFolders.first { $0.name == "Album" })
        let unlistedFile = parent.url.appendingPathComponent("Notes.txt")
        try Data("A local file not indexed in the music list".utf8).write(to: unlistedFile)

        model.prepareDeletion(documentIDs: [directDocument.id], folderIDs: Set(selectedFolders.map(\.id)))
        try await waitForDeletionPlan(model)
        XCTAssertEqual(model.deletionPlan?.fileCount, 4, "Nested folder selections must be deduplicated")
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertEqual(model.documents.map(\.id), [survivingDocument.id])
        XCTAssertEqual(model.folders.map(\.name), ["Other"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directDocument.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unlistedFile.path))
        for folder in selectedFolders { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.path)) }
        for source in [direct, first, nested, keep] { XCTAssertTrue(FileManager.default.fileExists(atPath: source.path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: empty.path))

        let reloaded = await loadedModel()
        XCTAssertEqual(reloaded.documents.map(\.id), [survivingDocument.id])
        XCTAssertEqual(reloaded.folders.map(\.name), ["Other"])
    }

    @MainActor
    func testDeletingSharedFileRemovesAllFolderReferencesButKeepsFolders() async throws {
        let parent = try directory("Album")
        let child = try directory("Album/Disc 2")
        _ = try audio("Shared", in: child)
        let model = await loadedModel()
        model.importFiles([parent, child])
        try await waitUntilIdle(model)
        let document = try XCTUnwrap(model.documents.first)
        XCTAssertEqual(document.importFolderIDs?.count, 2)
        let folderIDs = Set(model.folders.map(\.id))

        model.prepareDeletion(documentIDs: [document.id])
        try await waitForDeletionPlan(model)
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertEqual(Set(model.folders.map(\.id)), folderIDs)
        for folder in model.folders { XCTAssertTrue(model.documents(in: folder).isEmpty) }
        let reloaded = await loadedModel()
        XCTAssertTrue(reloaded.documents.isEmpty)
        XCTAssertEqual(Set(reloaded.folders.map(\.id)), folderIDs)
    }

    @MainActor
    func testActualLocalBrowserCanDeleteAFileAlreadyRemovedFromLibrary() async throws {
        let source = try audio("Hidden local copy", in: root)
        let model = await loadedModel()
        model.importFiles([source])
        try await waitUntilIdle(model)
        let document = try XCTUnwrap(model.documents.first)
        model.remove([document.id])
        await flushScheduledPersistence(model)
        XCTAssertTrue(model.documents.isEmpty)
        let localEntries = try await model.localFiles(in: document.url.deletingLastPathComponent())
        XCTAssertTrue(localEntries.contains { $0.url == document.url })

        model.prepareDeletion(urls: [document.url])
        try await waitForDeletionPlan(model)
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertFalse(FileManager.default.fileExists(atPath: document.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        model.enqueueLocalImports([model.localLibraryDirectory])
        try await waitUntilIdle(model)
        XCTAssertTrue(model.documents.isEmpty, "Refreshing must not restore a deleted local file")
        let reloaded = await loadedModel()
        XCTAssertTrue(reloaded.documents.isEmpty)
    }

    @MainActor
    func testDeletingSavedSongReclaimsHistoryAndItsArchive() async throws {
        let source = try audio("Saved song", in: root)
        let model = await loadedModel()
        model.importFiles([source])
        try await waitUntilIdle(model)
        let document = try XCTUnwrap(model.documents.first)
        var draft = document.draft
        draft.title = "Saved before deletion"
        model.updateDraft(draft, for: document.id)
        model.save([document.id])
        try await waitUntilIdle(model)
        let backup = try XCTUnwrap(model.backupRecords.first)

        model.prepareDeletion(documentIDs: [document.id])
        try await waitForDeletionPlan(model)
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertTrue(model.backupRecords.isEmpty)
        XCTAssertTrue(model.missingBackupAudioIDs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.backupURL.path))
        let reloaded = await loadedModel()
        XCTAssertTrue(reloaded.backupRecords.isEmpty)
        XCTAssertTrue(reloaded.missingBackupAudioIDs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor
    func testQueuedImportForDeletedFolderCannotRecreateItsDirectoryOrListEntry() async throws {
        let model = await loadedModel()
        let download = model.localLibraryDirectory.appendingPathComponent("Downloaded Album", isDirectory: true)
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)
        _ = try audio("Downloaded song", in: download)
        model.enqueueLocalImports([download])
        try await waitUntilIdle(model)
        let folder = try XCTUnwrap(model.folders.first)
        model.prepareDeletion(folderIDs: [folder.id])
        try await waitForDeletionPlan(model)

        // Model the delayed notification from a completed transfer while its
        // deletion confirmation is still open.
        XCTAssertFalse(model.isImportingLocalFiles)
        model.enqueueLocalImports([download])
        XCTAssertTrue(model.isImportingLocalFiles)
        XCTAssertEqual(model.documents.count, 1)
        model.confirmDeletion()
        try await waitUntilIdle(model)

        XCTAssertFalse(model.isImportingLocalFiles)
        XCTAssertTrue(model.documents.isEmpty)
        XCTAssertTrue(model.folders.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
        let reloaded = await loadedModel()
        XCTAssertTrue(reloaded.documents.isEmpty)
        XCTAssertTrue(reloaded.folders.isEmpty)
    }

    @MainActor
    func testQueuedDownloadImportFailuresAndCancellationStayWithTheirBatch() async throws {
        let model = AppModel(fileStore: AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State")))
        let good = try audio("Good", in: root)
        let missing = root.appendingPathComponent("Missing.mp3")
        let first = UUID(), second = UUID()
        var failures: [UUID: [String]] = [:]
        model.enqueueLocalImports([missing], downloadBatchID: first) { errors, cancelled in
            XCTAssertFalse(cancelled)
            failures[first] = errors
        }
        model.enqueueLocalImports([good], downloadBatchID: second) { errors, cancelled in
            XCTAssertFalse(cancelled)
            failures[second] = errors
        }
        XCTAssertTrue(model.isImportingDownload(first))
        XCTAssertTrue(model.isImportingDownload(second))
        await model.load()
        try await waitUntilIdle(model)
        XCTAssertEqual(try XCTUnwrap(failures[first]).count, 1)
        XCTAssertTrue(try XCTUnwrap(failures[first]?.first).contains(missing.lastPathComponent))
        XCTAssertEqual(failures[second], [])
        XCTAssertEqual(model.documents.map(\.fileName), [good.lastPathComponent])
        XCTAssertFalse(model.isImportingDownload(first))
        XCTAssertFalse(model.isImportingDownload(second))

        var cancelled: Bool?
        model.enqueueLocalImports([good], downloadBatchID: UUID()) { _, stopped in cancelled = stopped }
        model.cancelOperation()
        try await waitUntilIdle(model)
        XCTAssertEqual(cancelled, true)
    }

    @MainActor
    func testQueuedImportsStayActiveThroughBothWritesAndResetIfBeginIsBlocked() async throws {
        let model = await loadedModel()
        let one = try audio("One", in: root)
        let two = try audio("Two", in: root)
        var states: [Bool] = []
        let observation = model.$isImportingLocalFiles.removeDuplicates().sink { states.append($0) }
        defer { observation.cancel() }
        model.enqueueLocalImports([one])
        model.enqueueLocalImports([two])
        try await waitUntilIdle(model)
        XCTAssertEqual(states, [false, true, false])
        XCTAssertEqual(model.documents.count, 2)

        let deletion = try LocalLibraryAccess.shared.acquire(model.localLibraryDirectory, deleting: true)
        defer { deletion.release() }
        let batchID = UUID()
        model.enqueueLocalImports([one], downloadBatchID: batchID)
        XCTAssertFalse(model.isWorking)
        XCTAssertFalse(model.isImportingLocalFiles)
        XCTAssertFalse(model.isImportingDownload(batchID))
        XCTAssertNotNil(model.notice)
    }

    @MainActor
    private func waitForDeletionPlan(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.isPreparingDeletion, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard model.deletionPlan != nil else {
            XCTFail("Deletion preview did not become available: \(model.notice ?? "no error")")
            throw URLError(.timedOut)
        }
    }

    private func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func audio(_ name: String, in directory: URL) throws -> URL {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        let url = directory.appendingPathComponent(name).appendingPathExtension("m4a")
        try FileManager.default.copyItem(at: fixture, to: url)
        return url
    }

    @MainActor
    private func loadedModel(pro: ProStore? = nil) async -> AppModel {
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let model = AppModel(pro: pro, fileStore: store)
        await model.load()
        return model
    }

    @MainActor
    private func waitUntilIdle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.isWorking, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !model.isWorking else {
            model.cancelOperation()
            XCTFail("The import did not complete before the deadline")
            throw URLError(.timedOut)
        }
    }

    @MainActor
    private func flushScheduledPersistence(_ model: AppModel) async {
        // Let the 300 ms draft debounce finish before removing this test's storage.
        try? await Task.sleep(for: .milliseconds(400))
        await model.persistNow()
    }
}
