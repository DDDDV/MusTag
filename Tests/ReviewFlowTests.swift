import UIKit
import XCTest
@testable import MusTag

final class ReviewFlowTests: XCTestCase {
    func testReviewWarnsOnlyWhenReducingReleaseDateToYear() {
        for before in ["2014-09", "2014-09-25", "2014-25-09", "2014-09-25T12:05", "2014-09-25 12:05"] {
            XCTAssertTrue(TagFieldDiff(field: .year, before: before, after: "2015").reducesDateToYear)
            XCTAssertFalse(TagFieldDiff(field: .title, before: before, after: "2015").reducesDateToYear)
        }
        for (before, after) in [("2014", "2015"), ("", "2015"), ("2014-09-25", ""),
                                ("2014-09-25", "20ab"), ("2014-09-25", "2015-01-01")] {
            XCTAssertFalse(TagFieldDiff(field: .year, before: before, after: after).reducesDateToYear)
        }
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewFlowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testReviewSnapshotClassifiesDiffsFiltersAndSearchesAccurately() throws {
        let coverA = try ArtworkReference(makeArtwork(color: .red))
        let coverB = try ArtworkReference(makeArtwork(color: .blue))

        let addedOnly = AudioDocument(
            url: root.appendingPathComponent("Added.m4a"),
            bookmark: nil,
            original: AudioTags(title: "Song A"),
            draft: AudioTags(title: "Song A", artist: "Artist A", year: "2024"),
            duration: 120,
            error: nil,
            originalArtwork: nil,
            draftArtwork: coverA
        )
        let overwritten = AudioDocument(
            url: root.appendingPathComponent("Overwritten.flac"),
            bookmark: nil,
            original: AudioTags(title: "Old Title", artist: "Old Artist", genre: "Rock"),
            draft: AudioTags(title: "New Title", artist: "Old Artist", genre: ""),
            duration: 180,
            error: nil,
            originalArtwork: coverA,
            draftArtwork: coverB
        )
        let unchanged = AudioDocument(
            url: root.appendingPathComponent("Unchanged.mp3"),
            bookmark: nil,
            original: AudioTags(title: "Same"),
            draft: AudioTags(title: "Same"),
            duration: 90,
            error: nil
        )
        let outOfScope = AudioDocument(
            url: root.appendingPathComponent("OutOfScope.m4a"),
            bookmark: nil,
            original: AudioTags(title: "Before"),
            draft: AudioTags(title: "After"),
            duration: 60,
            error: nil
        )

        let snapshot = ReviewSnapshot(
            documents: [addedOnly, overwritten, unchanged, outOfScope],
            targetIDs: [addedOnly.id, overwritten.id, unchanged.id]
        )

        XCTAssertEqual(snapshot.items.map(\.id), [addedOnly.id, overwritten.id])
        XCTAssertEqual(snapshot.summary.fileCount, 2)
        XCTAssertEqual(snapshot.summary.addedFieldCount, 2)
        XCTAssertEqual(snapshot.summary.modifiedFieldCount, 1)
        XCTAssertEqual(snapshot.summary.clearedFieldCount, 1)
        XCTAssertEqual(snapshot.summary.totalFieldChanges, 4)
        XCTAssertEqual(snapshot.summary.artworkChangeCount, 2)
        XCTAssertEqual(snapshot.summary.overwriteFileCount, 1)
        XCTAssertEqual(snapshot.summary.additionsOnlyFileCount, 1)

        let addedItem = try XCTUnwrap(snapshot.items.first { $0.id == addedOnly.id })
        XCTAssertEqual(addedItem.metadataPreview, "Artist A · 2024")
        XCTAssertEqual(addedItem.changeSummary, L10n.text("Add cover and 2 tags", "新增封面及 2 项标签"))
        XCTAssertEqual(snapshot.availableFilters(excludedIDs: []), [.all, .overwrites, .additionsOnly])
        XCTAssertTrue(addedItem.isAdditionsOnly)
        XCTAssertFalse(addedItem.hasOverwrite)
        XCTAssertEqual(addedItem.fieldDiffs.map(\.kind), [.added, .added])

        let overwrittenItem = try XCTUnwrap(snapshot.items.first { $0.id == overwritten.id })
        XCTAssertEqual(overwrittenItem.metadataPreview, "Old Artist")
        XCTAssertTrue(overwrittenItem.hasOverwrite)
        XCTAssertFalse(overwrittenItem.isAdditionsOnly)
        XCTAssertEqual(overwrittenItem.fieldDiffs.map(\.kind), [.modified, .cleared])

        XCTAssertEqual(snapshot.filteredItems(filter: .overwrites, query: "", excludedIDs: []).map(\.id), [overwritten.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .additionsOnly, query: "", excludedIDs: []).map(\.id), [addedOnly.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .artwork, query: "", excludedIDs: []).map(\.id), [addedOnly.id, overwritten.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .excluded, query: "", excludedIDs: [overwritten.id]).map(\.id), [overwritten.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .all, query: "old title", excludedIDs: []).map(\.id), [overwritten.id])
        XCTAssertEqual(snapshot.filteredItems(filter: .all, query: "artist a", excludedIDs: []).map(\.id), [addedOnly.id])

        let selected = snapshot.selectionSummary(excludedIDs: [overwritten.id])
        XCTAssertEqual(selected.fileCount, 1)
        XCTAssertEqual(selected.fieldChangeCount, 2)
        XCTAssertEqual(selected.artworkChangeCount, 1)
        XCTAssertEqual(snapshot.selectedIDs(excludedIDs: [overwritten.id]), [addedOnly.id])
    }

    func testReviewUsesFilenameAndChangedValueWhenKeyTagsAreMissing() throws {
        var document = AudioDocument(url: root.appendingPathComponent("Track.mp3"), original: .empty,
                                     draft: AudioTags(genre: "Jazz"), duration: 120,
                                     originalArtwork: try ArtworkReference(makeArtwork(color: .red)))
        let item = try XCTUnwrap(ReviewItem(document: document))
        XCTAssertEqual(item.displayTitle, "Track.mp3")
        XCTAssertEqual(item.metadataPreview, TagField.genre.label + " · Jazz")
        XCTAssertEqual(item.changeSummary, L10n.text("Remove cover · Add 1 tag", "移除封面 · 补全 1 项标签"))

        document.draft = .empty
        let coverOnly = try XCTUnwrap(ReviewItem(document: document))
        XCTAssertTrue(coverOnly.metadataPreview.isEmpty)
        XCTAssertEqual(coverOnly.changeSummary, L10n.text("Remove cover", "移除封面"))
        let snapshot = ReviewSnapshot(documents: [document], targetIDs: [document.id])
        XCTAssertEqual(snapshot.availableFilters(excludedIDs: []), [.all])
    }

    func testReviewSnapshotBuildsAndFilters600ChangedFilesQuickly() throws {
        let cover = try ArtworkReference(makeArtwork(color: .systemIndigo, size: 64))
        var documents: [AudioDocument] = []
        documents.reserveCapacity(600)
        for index in 0..<600 {
            let isOverwrite = index % 3 == 0
            let original = AudioTags(
                title: isOverwrite ? "Original \(index)" : "",
                artist: "Artist \(index % 20)",
                album: isOverwrite ? "Old Album" : ""
            )
            let draft = AudioTags(
                title: "Matched Title \(index)",
                artist: "Artist \(index % 20)",
                album: "New Album \(index % 15)",
                year: "2024",
                trackNumber: "\(index + 1)",
                genre: "Pop"
            )
            documents.append(AudioDocument(
                url: root.appendingPathComponent("Track-\(index).m4a"),
                bookmark: nil,
                original: original,
                draft: draft,
                duration: 210,
                error: nil,
                originalArtwork: nil,
                draftArtwork: index % 2 == 0 ? cover : nil
            ))
        }
        let targetIDs = documents.map(\.id)

        let start = ProcessInfo.processInfo.systemUptime
        let snapshot = ReviewSnapshot(documents: documents, targetIDs: targetIDs)
        let overwrites = snapshot.filteredItems(filter: .overwrites, query: "matched title 42", excludedIDs: [])
        let elapsed = ProcessInfo.processInfo.systemUptime - start

        XCTAssertEqual(snapshot.summary.fileCount, 600)
        XCTAssertEqual(snapshot.summary.overwriteFileCount, 200)
        XCTAssertEqual(snapshot.summary.additionsOnlyFileCount, 400)
        XCTAssertEqual(snapshot.summary.artworkChangeCount, 300)
        XCTAssertFalse(overwrites.isEmpty)
        XCTAssertLessThan(elapsed, 0.25, "Building and filtering a 600-file review snapshot must stay well under 250ms")
    }

    @MainActor
    func testRevertFieldAndBatchDiscardUpdateDraftAndCleanState() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        let firstURL = root.appendingPathComponent("First.m4a")
        let secondURL = root.appendingPathComponent("Second.m4a")
        try FileManager.default.copyItem(at: fixture, to: firstURL)
        try FileManager.default.copyItem(at: fixture, to: secondURL)
        let codec = NativeMetadataCodec()
        try codec.write(AudioTags(title: "Original 1", artist: "Artist 1"), to: firstURL)
        try codec.write(AudioTags(title: "Original 2", artist: "Artist 2"), to: secondURL)

        let store = AudioFileStore(codec: codec, storageDirectory: root.appendingPathComponent("State"))
        let model = AppModel(fileStore: store)
        await model.load()
        model.importFiles([firstURL, secondURL])
        try await waitUntilIdle(model)

        let first = try XCTUnwrap(model.documents.first { $0.fileName == "First.m4a" })
        let second = try XCTUnwrap(model.documents.first { $0.fileName == "Second.m4a" })

        var firstDraft = first.draft
        firstDraft.title = "Edited 1"
        firstDraft.artist = "Edited Artist 1"
        model.updateDraft(firstDraft, for: first.id)

        var secondDraft = second.draft
        secondDraft.title = "Edited 2"
        model.updateDraft(secondDraft, for: second.id)

        model.revertField(.artist, for: first.id)
        let partial = try XCTUnwrap(model.document(first.id))
        XCTAssertEqual(partial.draft.title, "Edited 1")
        XCTAssertEqual(partial.draft.artist, "Artist 1")
        XCTAssertTrue(partial.hasChanges)

        model.revertField(.title, for: first.id)
        let reverted = try XCTUnwrap(model.document(first.id))
        XCTAssertFalse(reverted.hasChanges)
        XCTAssertEqual(reverted.draft, reverted.original)

        model.discardChanges(for: [second.id])
        let discarded = try XCTUnwrap(model.document(second.id))
        XCTAssertFalse(discarded.hasChanges)
        XCTAssertEqual(discarded.draft, discarded.original)
    }

    func testArtworkCacheKeyDistinguishesImagesAndCachesThumbnails() throws {
        let red = try makeArtwork(color: .red, size: 64)
        let blue = try makeArtwork(color: .blue, size: 64)

        let redKey = ArtworkReference(red)
        let blueKey = ArtworkReference(blue)
        XCTAssertEqual(redKey, ArtworkReference(red))
        XCTAssertNotEqual(redKey, blueKey)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let cgImage = try XCTUnwrap(renderer.image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }.cgImage)
        ArtworkThumbnailCache.shared.store(cgImage, for: redKey, maximumPixelSize: 48)
        XCTAssertNotNil(ArtworkThumbnailCache.shared.image(for: redKey, maximumPixelSize: 48))
    }

    private func makeArtwork(color: UIColor, size: CGFloat = 16) throws -> AudioArtwork {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        return AudioArtwork(data: data, mimeType: "image/png")
    }

    @MainActor
    private func waitUntilIdle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.isWorking, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.isWorking)
    }
}
