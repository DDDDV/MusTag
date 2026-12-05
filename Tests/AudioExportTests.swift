import Foundation
import LinkPresentation
import UIKit
import XCTest
@testable import MusTag

final class AudioExportTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AudioExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testEligibilityHidesExportWheneverAnyTargetHasUnsavedChanges() {
        let folder = AudioFolder(url: root.appendingPathComponent("Album", isDirectory: true), persistentID: "folder-album")
        let emptyFolder = AudioFolder(url: root.appendingPathComponent("Empty", isDirectory: true), persistentID: "folder-empty")
        let saved = makeDocument(name: "01.flac", title: "Sunny", folderIDs: [folder.id])
        var draftText = makeDocument(name: "02.flac", title: "Old", folderIDs: [folder.id])
        draftText.draft.title = "New"
        var draftArtwork = makeDocument(name: "03.flac", title: "Cover", folderIDs: [])
        draftArtwork.draftArtwork = ArtworkReference(AudioArtwork(data: Data([1, 2, 3]), mimeType: "image/jpeg"))

        XCTAssertTrue(AudioExportEligibility.canExport(saved))
        XCTAssertFalse(AudioExportEligibility.canExport(draftText))
        XCTAssertFalse(AudioExportEligibility.canExport(draftArtwork))

        let cleanGroups = LibraryGroups(AudioLibrary(documents: [saved], folders: [folder, emptyFolder]))
        XCTAssertEqual(AudioExportEligibility.exportableDocuments(in: folder, groups: cleanGroups)?.map(\.id), [saved.id])
        XCTAssertNil(AudioExportEligibility.exportableDocuments(in: emptyFolder, groups: cleanGroups))

        let mixedGroups = LibraryGroups(AudioLibrary(documents: [saved, draftText], folders: [folder]))
        XCTAssertNil(AudioExportEligibility.exportableDocuments(in: folder, groups: mixedGroups))

        let allDocs = [saved, draftText, draftArtwork]
        XCTAssertEqual(AudioExportEligibility.exportableDocuments(for: [saved.id], in: allDocs)?.map(\.id), [saved.id])
        XCTAssertNil(AudioExportEligibility.exportableDocuments(for: [saved.id, draftText.id], in: allDocs))
        XCTAssertNil(AudioExportEligibility.exportableDocuments(for: [], in: allDocs))

        XCTAssertEqual(
            AudioExportEligibility.exportableDocuments(forOrderedIDs: [draftText.id, saved.id, saved.id, UUID()], in: allDocs).map(\.id),
            [saved.id]
        )
    }

    func testShareMetadataAndUTIResolutionCoverAllSupportedFormats() {
        for ext in AudioFormats.fileExtensions {
            let url = root.appendingPathComponent("track.\(ext)")
            let uti = AudioExportUTI.resolvedUTI(for: url)
            XCTAssertNotNil(uti, "Expected resolved UTI for .\(ext)")
            XCTAssertNotEqual(uti, "public.data", "Expected audio-specific UTI for .\(ext)")
        }

        let doc = makeDocument(name: "03 - Sunny.flac", title: "Sunny", artist: "Jay", album: "Ye Hui Mei")
        let item = AudioExportItem(document: doc, fileSize: 2048)
        XCTAssertEqual(item.displayTitle, "Sunny")
        XCTAssertEqual(item.shareHeadline, "Sunny · Jay")
        XCTAssertEqual(item.formatLabel, "FLAC")
        XCTAssertTrue(item.fileSummary.hasPrefix("FLAC · "))

        let untitled = AudioExportItem(localURL: root.appendingPathComponent("raw.dsf"), fileSize: 4096)
        XCTAssertEqual(untitled.displayTitle, "raw.dsf")
        XCTAssertEqual(untitled.shareHeadline, "raw.dsf")
        XCTAssertEqual(untitled.formatLabel, "DSF")

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let image = renderer.image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let metadata = AudioShareActivityItemSource.makeLinkMetadata(for: item, thumbnail: image)
        XCTAssertEqual(metadata.originalURL, item.url)
        XCTAssertEqual(metadata.url, item.url)
        XCTAssertEqual(metadata.title, "Sunny · Jay")
        XCTAssertNotNil(metadata.iconProvider)
        XCTAssertNotNil(metadata.imageProvider)

        let source = AudioShareActivityItemSource(item: item, thumbnail: image)
        XCTAssertEqual(source.activityViewControllerPlaceholderItem(UIActivityViewController(activityItems: [], applicationActivities: nil)) as? URL, item.url)
        XCTAssertEqual(source.activityViewController(UIActivityViewController(activityItems: [], applicationActivities: nil), itemForActivityType: nil) as? URL, item.url)
        XCTAssertEqual(source.activityViewController(UIActivityViewController(activityItems: [], applicationActivities: nil), subjectForActivityType: nil), "Sunny · Jay")
    }

    func testFileStoreVerifiesOwnedFilesExpandsDirectoriesAndRejectsSymlinks() async throws {
        let state = root.appendingPathComponent("State", isDirectory: true)
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let album = try directory("Album")
        _ = try audio("Track B", in: album)
        let disc2 = try directory("Album/Disc 2")
        _ = try audio("Track A", in: disc2)
        let imported = try await store.importFiles(from: [album])
        XCTAssertEqual(imported.documents.count, 2)

        let verifiedDocs = await store.verifiedExportFiles(for: imported.documents)
        XCTAssertTrue(verifiedDocs.missing.isEmpty)
        XCTAssertEqual(verifiedDocs.files.count, 2)
        XCTAssertTrue(verifiedDocs.files.allSatisfy { $0.fileSize > 0 && $0.documentID != nil })

        // Hidden files and symlinks inside an owned folder must not be exported.
        let ownedFolder = try XCTUnwrap(imported.folders.first?.url)
        let hidden = ownedFolder.appendingPathComponent(".DS_Store")
        try Data([0x01]).write(to: hidden)
        let outside = root.appendingPathComponent("outside.m4a")
        try Data([0x02]).write(to: outside)
        let symlink = ownedFolder.appendingPathComponent("link.m4a")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)

        let expanded = await store.verifiedExportFiles(for: [ownedFolder], expandDirectories: true)
        XCTAssertTrue(expanded.missing.isEmpty)
        XCTAssertEqual(expanded.files.map { $0.url.lastPathComponent }, ["Track A.m4a", "Track B.m4a"])

        let rejected = await store.verifiedExportFiles(for: [outside, symlink], expandDirectories: false)
        XCTAssertTrue(rejected.files.isEmpty)
        XCTAssertEqual(rejected.missing.count, 2)

        // Removing a real owned file reports it as missing.
        try FileManager.default.removeItem(at: imported.documents[0].url)
        let afterRemoval = await store.verifiedExportFiles(for: imported.documents)
        XCTAssertEqual(afterRemoval.missing, [imported.documents[0].fileName])
        XCTAssertEqual(afterRemoval.files.count, 1)
    }

    @MainActor
    func testSaveSummaryPrunesEditedAndRemovedTracksAndCoordinatesWithExportLifecycle() async throws {
        let model = await loadedModel()
        let first = try audio("First", in: root)
        let second = try audio("Second", in: root)
        model.importFiles([first, second])
        try await waitUntilIdle(model)
        XCTAssertEqual(model.documents.count, 2)

        let id1 = model.documents[0].id
        let id2 = model.documents[1].id

        var tags1 = model.documents[0].draft
        tags1.title = "Saved One"
        model.updateDraft(tags1, for: id1)

        var tags2 = model.documents[1].draft
        tags2.title = "Saved Two"
        model.updateDraft(tags2, for: id2)

        // Unsaved drafts must not start export requests.
        model.requestOpenInOtherApp(documentID: id1)
        model.requestShare(documentIDs: [id1, id2])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.activeExportRequest)
        XCTAssertTrue(model.hasUnsavedDraft(at: model.documents[0].url, isDirectory: false))

        // Saving both populates 5A summary for 2 tracks.
        model.save([id1, id2])
        try await waitUntilIdle(model)
        XCTAssertEqual(model.saveSummary?.savedIDs, [id1, id2])
        XCTAssertFalse(model.hasUnsavedDraft(at: model.documents[0].url, isDirectory: false))

        let downloads = ConnectionDownloads()
        let multiState = ActiveTaskBannerState.current(model: model, downloads: downloads)
        XCTAssertEqual(multiState?.status, .saved(2))
        XCTAssertTrue(multiState?.canShareSaved == true)
        XCTAssertFalse(multiState?.isSingleSaved == true)

        // Editing one track immediately prunes it from the 5A summary.
        var reedited = try XCTUnwrap(model.document(id2)).draft
        reedited.title = "Dirty Again"
        model.updateDraft(reedited, for: id2)
        XCTAssertEqual(model.saveSummary?.savedIDs, [id1])

        let singleState = ActiveTaskBannerState.current(model: model, downloads: downloads)
        XCTAssertEqual(singleState?.status, .saved(1))
        XCTAssertTrue(singleState?.isSingleSaved == true)
        XCTAssertEqual(singleState?.savedFileName, "Saved One")

        // Open-in from 5A creates an active request, falls back cleanly to Share, and dismisses 5A only on completion.
        model.openSavedDocumentInOtherApp()
        let openRequest = try await waitForExportRequest(model)
        XCTAssertEqual(openRequest.kind, .openInOtherApp)
        XCTAssertTrue(openRequest.dismissesSaveSummaryOnComplete)
        XCTAssertEqual(openRequest.items.map(\.displayTitle), ["Saved One"])
        XCTAssertGreaterThan(openRequest.items[0].fileSize ?? 0, 0)

        model.handleOpenInUnavailable(for: openRequest)
        XCTAssertNil(model.activeExportRequest)
        let fallback = try XCTUnwrap(model.exportFallback)
        XCTAssertEqual(fallback.item.displayTitle, "Saved One")
        XCTAssertTrue(fallback.dismissesSaveSummaryOnComplete)

        model.fallbackToShare(fallback)
        XCTAssertNil(model.exportFallback)
        let shareRequest = try XCTUnwrap(model.activeExportRequest)
        XCTAssertEqual(shareRequest.kind, .share)
        XCTAssertTrue(shareRequest.dismissesSaveSummaryOnComplete)

        // Cancelling share preserves 5A summary; completing share dismisses it.
        model.completeExport(requestID: shareRequest.id, completed: false)
        XCTAssertNil(model.activeExportRequest)
        XCTAssertNotNil(model.saveSummary)

        model.shareSavedDocuments()
        let retryShare = try await waitForExportRequest(model)
        model.completeExport(requestID: retryShare.id, completed: true)
        XCTAssertNil(model.saveSummary)

        await flushScheduledPersistence(model)
    }

    @MainActor
    func testExternallyDeletedFileReportsNoticeInsteadOfExporting() async throws {
        let model = await loadedModel()
        let song = try audio("Vanishing", in: root)
        model.importFiles([song])
        try await waitUntilIdle(model)
        let doc = try XCTUnwrap(model.documents.first)

        try FileManager.default.removeItem(at: doc.url)
        model.requestShare(documentIDs: [doc.id])

        let deadline = Date().addingTimeInterval(3)
        while model.notice == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(model.activeExportRequest)
        XCTAssertNotNil(model.notice)
        await flushScheduledPersistence(model)
    }

    // MARK: - Helpers

    private func makeDocument(name: String, title: String, artist: String = "", album: String = "",
                              folderIDs: Set<String> = []) -> AudioDocument {
        let tags = AudioTags(title: title, artist: artist, album: album)
        return AudioDocument(
            url: root.appendingPathComponent(name),
            original: tags,
            draft: tags,
            duration: 180,
            importFolderIDs: folderIDs
        )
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
    private func loadedModel() async -> AppModel {
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let model = AppModel(fileStore: store)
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
            XCTFail("Operation did not complete before deadline")
            throw URLError(.timedOut)
        }
    }

    @MainActor
    private func waitForExportRequest(_ model: AppModel) async throws -> AudioExportRequest {
        let deadline = Date().addingTimeInterval(3)
        while model.activeExportRequest == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try XCTUnwrap(model.activeExportRequest)
    }

    @MainActor
    private func flushScheduledPersistence(_ model: AppModel) async {
        try? await Task.sleep(for: .milliseconds(400))
        await model.persistNow()
    }
}
