import UniformTypeIdentifiers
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
    func testFreeSharingCountsFilesAfterResolvingFoldersAndDuplicates() async throws {
        let model = await loadedModel()
        let album = try directory("Album")
        _ = try audio("First", in: album)
        _ = try audio("Second", in: album)
        model.importFiles([album])
        try await waitUntilIdle(model)
        let folder = try XCTUnwrap(model.folders.first)
        model.requestShare(localURLs: [folder.url])
        let deadline = Date().addingTimeInterval(3)
        while model.pro.requestedFeature == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.pro.requestedFeature, .batchShare)
        XCTAssertNil(model.activeExportRequest)
        model.pro.requestedFeature = nil
        let id = try XCTUnwrap(model.documents.first?.id)
        model.requestShare(documentIDs: [id, id])
        let request = try await waitForExportRequest(model)
        XCTAssertEqual(request.items.count, 1)
        XCTAssertNil(model.pro.requestedFeature)
    }

    @MainActor
    func testSaveSummaryPrunesEditedAndRemovedTracksAndCoordinatesWithExportLifecycle() async throws {
        let model = await loadedModel(pro: .unlockedForTests)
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

    func testShareSheetBuilderSwitchesToLazySourcesForLargeBatches() throws {
        let single = AudioExportItem(document: makeDocument(name: "01.m4a", title: "Track 1", artist: "Artist"))
        let singleRequest = AudioExportRequest(kind: .share, items: [single])
        let singleItems = AudioShareSheetBuilder.makeActivityItems(for: singleRequest, thumbnail: nil)
        XCTAssertEqual(singleItems.count, 1)
        XCTAssertTrue(singleItems[0] is AudioShareActivityItemSource)
        XCTAssertFalse(AudioShareSheetBuilder.excludedActivityTypes(for: 1).contains(.message))
        XCTAssertTrue(AudioShareSheetBuilder.excludedActivityTypes(for: 1).contains(.print))

        let smallCount = AudioShareSheetBuilder.lazyBatchThreshold
        let smallExportItems = (0..<smallCount).map { index in
            AudioExportItem(document: makeDocument(name: String(format: "%02d.flac", index + 1), title: "Track \(index + 1)"))
        }
        let smallRequest = AudioExportRequest(kind: .share, items: smallExportItems, collectionTitle: "EP")
        let smallActivityItems = AudioShareSheetBuilder.makeActivityItems(for: smallRequest, thumbnail: nil)
        XCTAssertEqual(smallActivityItems.count, smallCount)
        XCTAssertEqual(smallActivityItems.compactMap { $0 as? URL }, smallExportItems.map(\.url))
        XCTAssertFalse(AudioShareSheetBuilder.excludedActivityTypes(for: smallCount).contains(.message))

        let largeCount = 500
        let extensions = ["m4a", "flac", "mp3", "ape", "dsf"]
        let largeExportItems = (0..<largeCount).map { index in
            let ext = extensions[index % extensions.count]
            return AudioExportItem(document: makeDocument(name: String(format: "%03d.%@", index + 1, ext), title: "Song \(index + 1)"))
        }
        let largeRequest = AudioExportRequest(kind: .share, items: largeExportItems, collectionTitle: "BigAlbum")
        let largeActivityItems = AudioShareSheetBuilder.makeActivityItems(for: largeRequest, thumbnail: nil)
        XCTAssertEqual(largeActivityItems.count, largeCount)
        XCTAssertTrue(AudioShareSheetBuilder.excludedActivityTypes(for: largeCount).contains(.message))

        let dummyVC = UIActivityViewController(activityItems: [], applicationActivities: nil)
        let sources = try XCTUnwrap(largeActivityItems as? [AudioBatchShareItemSource])
        XCTAssertEqual(sources.count, largeCount)

        // Placeholders must not expose file URLs (which trigger ShareSheet's synchronous per-URL main-thread probes).
        for (index, source) in sources.enumerated() {
            XCTAssertTrue(source.activityViewControllerPlaceholderItem(dummyVC) is Data)
            XCTAssertEqual(source.activityViewController(dummyVC, itemForActivityType: .airDrop) as? URL, largeExportItems[index].url)
            let expectedUTI = AudioExportUTI.resolvedUTI(for: largeExportItems[index].url)
            XCTAssertEqual(source.activityViewController(dummyVC, dataTypeIdentifierForActivityType: nil), expectedUTI)
            if index == 0 {
                let metadata = try XCTUnwrap(source.activityViewControllerLinkMetadata(dummyVC))
                XCTAssertEqual(metadata.title, largeRequest.shareSummaryTitle)
                XCTAssertTrue(metadata.title?.contains("BigAlbum") == true)
                XCTAssertTrue(metadata.title?.contains("500") == true)
                XCTAssertNotNil(metadata.iconProvider)
            } else {
                XCTAssertNil(source.activityViewControllerLinkMetadata(dummyVC))
            }
        }

        // Mixed non-audio files in local browser use generic "files" summary instead of "audio files".
        let mixedItems = [
            AudioExportItem(localURL: root.appendingPathComponent("track.flac")),
            AudioExportItem(localURL: root.appendingPathComponent("notes.txt"))
        ]
        let mixedRequest = AudioExportRequest(kind: .share, items: mixedItems, collectionTitle: "Mixed")
        XCTAssertTrue(mixedRequest.shareSummaryTitle.contains("Mixed"))
        XCTAssertTrue(mixedRequest.shareSummaryTitle.contains("2"))
        XCTAssertEqual(AudioExportUTI.resolvedShareUTIs(for: [AudioExportItem(localURL: root.appendingPathComponent("README"))]), ["public.data"])
    }

    func testFileStoreVerifies500FilesQuicklyAndRejectsTrashAndSymlinkedAncestors() async throws {
        let state = root.appendingPathComponent("StateBulk", isDirectory: true)
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let libraryDir = store.libraryDirectory
        let folderURL = libraryDir.appendingPathComponent("BigAlbum", isDirectory: true)
        let nestedURL = folderURL.appendingPathComponent("Disc 2", isDirectory: true)
        let trashURL = libraryDir.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        let fixtureData = try Data(contentsOf: fixture)

        let fixtureHash = try AudioFileStore.fileHash(fixture)
        var docs: [AudioDocument] = []
        docs.reserveCapacity(500)
        for index in 0..<500 {
            let parent = index < 450 ? folderURL : nestedURL
            let relPrefix = index < 450 ? "BigAlbum" : "BigAlbum/Disc 2"
            let name = String(format: "%03d - Track %03d.m4a", index + 1, index + 1)
            let url = parent.appendingPathComponent(name)
            try fixtureData.write(to: url)
            let tags = AudioTags(title: "Track \(index + 1)", artist: "Artist", album: "BigAlbum")
            docs.append(AudioDocument(
                url: url,
                original: tags,
                draft: tags,
                duration: 180,
                sourceHash: fixtureHash,
                importFolderIDs: ["big-album"],
                libraryRelativePath: "\(relPrefix)/\(name)"
            ))
        }

        // Hidden file, symlinked leaf, symlinked folder, and .Trash entry must all be rejected.
        try Data([0x01]).write(to: folderURL.appendingPathComponent(".hidden.m4a"))
        let trashedFile = trashURL.appendingPathComponent("deleted.m4a")
        try fixtureData.write(to: trashedFile)
        let outsideDir = try directory("OutsideDir")
        let outsideTrack = try audio("Escaped", in: outsideDir)
        let linkedDir = libraryDir.appendingPathComponent("LinkedFolder")
        try FileManager.default.createSymbolicLink(at: linkedDir, withDestinationURL: outsideDir)
        let linkedLeaf = folderURL.appendingPathComponent("linked.m4a")
        try FileManager.default.createSymbolicLink(at: linkedLeaf, withDestinationURL: outsideTrack)

        let docStart = CFAbsoluteTimeGetCurrent()
        let verifiedDocs = await store.verifiedExportFiles(for: docs)
        let docElapsed = CFAbsoluteTimeGetCurrent() - docStart
        XCTAssertTrue(verifiedDocs.missing.isEmpty)
        XCTAssertEqual(verifiedDocs.files.count, 500)
        XCTAssertTrue(verifiedDocs.files.allSatisfy { $0.fileSize == Int64(fixtureData.count) })
        XCTAssertLessThan(docElapsed, 0.2, "Verifying 500 library documents should stay fast, took \(docElapsed)s")

        let dirStart = CFAbsoluteTimeGetCurrent()
        let expanded = await store.verifiedExportFiles(for: [folderURL], expandDirectories: true)
        let dirElapsed = CFAbsoluteTimeGetCurrent() - dirStart
        XCTAssertTrue(expanded.missing.isEmpty)
        XCTAssertEqual(expanded.files.count, 500)
        XCTAssertLessThan(dirElapsed, 0.2, "Expanding a 500-file folder should stay fast, took \(dirElapsed)s")

        let rejected = await store.verifiedExportFiles(
            for: [trashedFile, linkedDir, linkedDir.appendingPathComponent("Escaped.m4a"), linkedLeaf],
            expandDirectories: true
        )
        XCTAssertTrue(rejected.files.isEmpty)
        XCTAssertEqual(rejected.missing.count, 4)

        let invalidPaths = [".Trash/deleted.m4a", "LinkedFolder/Escaped.m4a", "BigAlbum/linked.m4a",
                            "../OutsideDir/Escaped.m4a", "BigAlbum/../.Trash/deleted.m4a", outsideTrack.path]
        let invalidDocuments = invalidPaths.map { path in
            AudioDocument(url: libraryDir.appendingPathComponent(path), original: .empty, draft: .empty,
                          duration: 180, sourceHash: fixtureHash, libraryRelativePath: path)
        }
        let rejectedDocuments = await store.verifiedExportFiles(for: invalidDocuments)
        XCTAssertTrue(rejectedDocuments.files.isEmpty)
        XCTAssertEqual(rejectedDocuments.missing.count, invalidPaths.count)

        // Expanding libraryDirectory itself must never include .Trash or symlinked folders.
        let rootExpanded = await store.verifiedExportFiles(for: [libraryDir], expandDirectories: true)
        XCTAssertTrue(rootExpanded.missing.isEmpty)
        XCTAssertEqual(rootExpanded.files.count, 500)
    }

    @MainActor
    func testPresenting500AudioShareSheetAvoidsMainThreadHang() async throws {
        let state = root.appendingPathComponent("StatePresent500", isDirectory: true)
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let folderURL = store.libraryDirectory.appendingPathComponent("BigAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        let fixtureData = try Data(contentsOf: fixture)

        var items: [AudioExportItem] = []
        items.reserveCapacity(500)
        for index in 0..<500 {
            let name = String(format: "%03d - Track %03d.m4a", index + 1, index + 1)
            let url = folderURL.appendingPathComponent(name)
            try fixtureData.write(to: url)
            let tags = AudioTags(title: "Track \(index + 1)", artist: "Artist", album: "BigAlbum")
            let doc = AudioDocument(url: url, original: tags, draft: tags, duration: 180)
            items.append(AudioExportItem(document: doc, url: url, fileSize: Int64(fixtureData.count)))
        }

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first?.windows.first { $0.isKeyWindow } ?? scenes.first?.windows.first
        let presenter = try XCTUnwrap(window?.rootViewController)

        // Warm up ShareSheet framework once so we measure steady-state presentation cost.
        let warmup = UIActivityViewController(activityItems: [items[0].url], applicationActivities: nil)
        if let popover = warmup.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: 100, y: 100, width: 1, height: 1)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            presenter.present(warmup, animated: false) { cont.resume() }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            warmup.dismiss(animated: false) { cont.resume() }
        }

        let request = AudioExportRequest(kind: .share, items: items, collectionTitle: "BigAlbum")
        let t0 = CFAbsoluteTimeGetCurrent()
        let activityItems = AudioShareSheetBuilder.makeActivityItems(for: request, thumbnail: nil)
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        controller.excludedActivityTypes = AudioShareSheetBuilder.excludedActivityTypes(for: request.items.count)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: 100, y: 100, width: 1, height: 1)
        }
        var syncDuration: TimeInterval = 0
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            presenter.present(controller, animated: true) { cont.resume() }
            syncDuration = CFAbsoluteTimeGetCurrent() - t0
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            controller.dismiss(animated: false) { cont.resume() }
        }
        XCTAssertLessThan(syncDuration, 0.8, "Presenting 500-song share sheet blocked main thread for \(Int(syncDuration * 1000))ms")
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

extension AudioExportTests {
    func testSamePathExportSelectsCorrectRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let imported = try await store.importFiles(from: [fixture])
        let doc = try XCTUnwrap(imported.documents.first)
        let first = await store.verifiedExportFiles(for: [doc])
        let copy = try XCTUnwrap(first.files.first?.url)
        let originalData = try Data(contentsOf: doc.url)
        try Data("Replacement file".utf8).write(to: doc.url, options: .atomic)
        XCTAssertEqual(try Data(contentsOf: copy), originalData)
        withExtendedLifetime(first) {}
        let verified = await store.verifiedExportFiles(for: [doc])
        XCTAssertEqual(verified.missing, [doc.fileName])
        XCTAssertTrue(verified.files.isEmpty)
    }

    @MainActor
    func testLocalSelectionCost() throws {
        let model = AppModel(fileStore: AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        var measurements: [String] = []
        for n in [500, 1500] {
            let docs = (0..<n).map { index -> AudioDocument in
                let url = URL(fileURLWithPath: "/tmp/song-\(index).mp3")
                let tags = AudioTags(title: "Track \(index)", artist: "Test artist", album: "Album")
                return AudioDocument(url: url, original: tags, draft: tags, duration: 180)
            }
            model.documents = docs
            let start = ProcessInfo.processInfo.systemUptime
            let hasChanges = docs.contains { model.hasUnsavedDraft(at: $0.url, isDirectory: false) }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTAssertFalse(hasChanges)
            XCTAssertLessThan(elapsed, 0.1)
            measurements.append("\(n) items: \(elapsed) s")
        }
        let attachment = XCTAttachment(string: measurements.joined(separator: "\n"))
        attachment.name = measurements.joined(separator: " | ")
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testBatchCarriesCoverImageType() throws {
        let image = AudioExportItem(localURL: root.appendingPathComponent("cover.jpg"))
        let songs = (1...12).map { AudioExportItem(localURL: root.appendingPathComponent("track-\($0).mp3")) }
        let request = AudioExportRequest(kind: .share, items: [image] + songs)
        let sources = AudioShareSheetBuilder.makeActivityItems(for: request, thumbnail: nil)
        let source = try XCTUnwrap(sources.first as? AudioBatchShareItemSource)
        let type = try XCTUnwrap(UTType(source.typeIdentifier))
        XCTAssertTrue(type.conforms(to: .image), "cover.jpg advertised as \(source.typeIdentifier), conforms to audio: \(type.conforms(to: .audio))")
    }
}
