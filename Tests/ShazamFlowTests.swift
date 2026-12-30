import UIKit
import XCTest
@testable import MusTag

final class ShazamFlowTests: XCTestCase {
    private let artworkURL = URL(string: "https://is1-ssl.mzstatic.com/image/recognized-cover.png")!

    override func tearDown() {
        ShazamFlowURLProtocol.handler = nil
        super.tearDown()
    }

    @MainActor
    func testShazamBatchRunsThreeFilesAndReplenishesInCompletionOrder() async throws {
        let gate = ShazamBatchGate()
        let (context, documents) = try await batchContext(count: 6) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        let selected = Array(documents.prefix(5))
        let first = selected[0], failed = selected[1], third = selected[2]
        let fourth = selected[3], unmatched = selected[4], unselected = documents[5]

        context.model.identify(Set(selected.map(\.id)), automaticallyApply: true, respectScrapeScope: true)
        let batch = try XCTUnwrap(context.model.matchBatch)
        XCTAssertTrue(batch.isRunning)
        XCTAssertEqual(batch.processed, 0)
        XCTAssertEqual(batch.total, 5)
        let pendingOrder = context.model.groups.standalone.pending.map(\.id)
        try await waitForBatch { gate.started.count == 3 }
        XCTAssertEqual(Set(gate.started), Set(selected.prefix(3).map(\.fileName)))
        XCTAssertEqual(gate.activeCount, 3)
        XCTAssertEqual(context.model.completedCount, 0)
        XCTAssertEqual(context.model.activeTaskItems.map(\.fileName), selected.prefix(3).map(\.fileName).sorted())
        XCTAssertEqual(context.model.activeTaskItems.map(\.phase), [.identifying, .identifying, .identifying])

        gate.succeed(third.fileName)
        try await waitForBatch { gate.started.count == 4 && context.model.completedCount == 1 }
        XCTAssertEqual(context.model.document(third.id)?.draft.title, "Matched \(third.fileName)")
        XCTAssertEqual(context.model.document(first.id)?.draft, first.draft,
                       "The first file can remain pending while later files enter the draft")
        XCTAssertTrue(gate.started.contains(fourth.fileName))
        XCTAssertTrue(batch.isRunning)
        XCTAssertEqual(batch.processed, 1)
        XCTAssertEqual(batch.matched, 1)
        XCTAssertEqual(batch.recent.map(\.id), [third.id])
        XCTAssertEqual(batch.changedIDs, [third.id])
        XCTAssertEqual(context.model.groups.standalone.pending.map(\.id), pendingOrder)
        XCTAssertTrue(context.model.groups.standalone.pending.first { $0.id == third.id }?.isScraped == true)

        gate.finish(failed.fileName, result: .failure(URLError(.cannotConnectToHost)))
        try await waitForBatch { gate.started.count == 5 && context.model.completedCount == 2 }
        XCTAssertNotNil(context.model.document(failed.id)?.error)
        XCTAssertEqual(batch.issue(for: failed.id), .failed)
        XCTAssertEqual(batch.pending, 1)
        XCTAssertEqual(batch.processed, 2)
        XCTAssertTrue(gate.started.contains(unmatched.fileName), "A failed file must release its batch slot")
        gate.finish(unmatched.fileName, result: .success([]))
        try await waitForBatch { context.model.completedCount == 3 }
        gate.succeed(fourth.fileName)
        gate.succeed(first.fileName)
        try await waitUntilIdle(context.model)

        XCTAssertEqual(gate.maximumActiveCount, 3)
        XCTAssertEqual(gate.activeCount, 0)
        XCTAssertEqual(context.model.completedCount, 5)
        XCTAssertEqual(context.model.totalCount, 5)
        XCTAssertTrue(context.model.activeTaskItems.isEmpty)
        XCTAssertEqual(Set(gate.started), Set(selected.map(\.fileName)))
        let persisted = try await context.store.loadLibrary()
        for document in [first, third, fourth] {
            XCTAssertEqual(context.model.document(document.id)?.draft.title, "Matched \(document.fileName)")
            XCTAssertEqual(context.model.candidates[document.id]?.first?.tags.title, "Matched \(document.fileName)")
            XCTAssertNotNil(context.model.appliedCandidates[document.id])
            XCTAssertEqual(context.model.document(document.id)?.effectiveScrapeStatus, .matched)
            XCTAssertEqual(persisted.documents.first { $0.id == document.id }?.isScraped, true)
            XCTAssertEqual(persisted.documents.first { $0.id == document.id }?.draft.title,
                           "Matched \(document.fileName)")
        }
        for document in [failed, unmatched, unselected] {
            XCTAssertEqual(context.model.document(document.id)?.draft, document.draft)
            XCTAssertNil(context.model.appliedCandidates[document.id])
            XCTAssertEqual(context.model.document(document.id)?.isScraped, false)
        }
        XCTAssertEqual(context.model.document(failed.id)?.effectiveScrapeStatus, .failed)
        XCTAssertEqual(persisted.documents.first { $0.id == unmatched.id }?.effectiveScrapeStatus, .failed)
        XCTAssertEqual(context.model.document(unselected.id)?.effectiveScrapeStatus, .pending)
        XCTAssertNil(context.model.candidates[unselected.id])
        XCTAssertEqual(context.model.candidates[unmatched.id]?.count, 0)
        XCTAssertNil(context.model.notice)
        XCTAssertFalse(batch.isRunning)
        XCTAssertEqual(batch.matched, 3)
        XCTAssertEqual(batch.processed, 5)
        XCTAssertEqual(batch.issues[.failed], [failed.id])
        XCTAssertEqual(batch.issues[.noMatch], [unmatched.id])
        XCTAssertEqual(context.model.groups.standalone.completed.map(\.id), [first.id, third.id, fourth.id])
        XCTAssertEqual(batch.recent.count, 3)

        context.model.retryFailedMatches()
        try await waitForBatch { gate.isPending(failed.fileName) }
        XCTAssertTrue(context.model.matchBatch === batch)
        XCTAssertEqual(context.model.totalCount, 1)
        XCTAssertTrue(batch.isRetrying)
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)
        XCTAssertTrue(batch.stopped)
        XCTAssertEqual(batch.issues[.failed], [failed.id])

        context.model.retryFailedMatches()
        try await waitForBatch { gate.isPending(failed.fileName) }
        gate.succeed(failed.fileName)
        try await waitUntilIdle(context.model)
        XCTAssertEqual(batch.matched, 4)
        XCTAssertEqual(batch.pending, 1)
        XCTAssertEqual(batch.issues[.noMatch], [unmatched.id])
        XCTAssertEqual(batch.processed, 5)
        XCTAssertEqual(batch.recent.first?.id, failed.id)
        XCTAssertEqual(batch.recent.count, 3)
        XCTAssertEqual(gate.started.suffix(2), [failed.fileName, failed.fileName])
        context.model.dismissMatchBatch()
        XCTAssertNil(context.model.matchBatch)
        try await assertBatchFilesUntouched(context, documents: documents, stagedURLs: gate.stagedURLs)
    }

    @MainActor
    func testRepeatBatchDoesNotClaimExistingDraftOrResurfaceSavedChanges() async throws {
        let match = ShazamRecognitionResult(id: "repeat", title: "Matched", artist: "Artist")
        let context = try await context(matches: [match])
        defer { context.cleanUp() }
        let model = context.model
        let id = context.document.id
        model.scrapeScope = .all
        model.identify([id], automaticallyApply: true, respectScrapeScope: true)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.matchBatch?.changedIDs, [id])
        model.identify([id], automaticallyApply: true, respectScrapeScope: true)
        try await waitUntilIdle(model)
        let repeated = try XCTUnwrap(model.matchBatch)
        XCTAssertEqual(repeated.matched, 1)
        XCTAssertEqual(repeated.unchanged, 1)
        XCTAssertEqual(repeated.addedCovers, 0)
        XCTAssertTrue(repeated.changedIDs.isEmpty)
        XCTAssertEqual(model.groups.changedIDs, [id])
        model.discardChanges(for: id)
        model.identify([id], automaticallyApply: true, respectScrapeScope: true)
        try await waitUntilIdle(model)
        model.save([id])
        try await waitUntilIdle(model)
        XCTAssertNil(model.matchBatch)
        XCTAssertFalse(try XCTUnwrap(model.document(id)).hasChanges)
    }

    @MainActor
    func testBatchScopeSkipsOnlyCompleteTracksUnderMissingOnlyAndRescrapesAllWhenConfigured() async throws {
        let gate = ShazamBatchGate()
        let fullOriginal = AudioTags(title: "Original title", artist: "Original artist", album: "Original album",
                                     albumArtist: "Original album artist", year: "2001", trackNumber: "3",
                                     discNumber: "2", genre: "")
        let (context, documents) = try await batchContext(count: 6, originalTags: fullOriginal) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        let model = context.model
        XCTAssertEqual(model.scrapeScope, .missingOnly)
        let completeDraft = documents[0], completeSaved = documents[1], incompleteMatched = documents[2]
        let failed = documents[3], unmatched = documents[4], new = documents[5]

        model.identify(Set([completeDraft, completeSaved, incompleteMatched, failed, unmatched].map(\.id)),
                       automaticallyApply: true, respectScrapeScope: true)
        try await waitForBatch { gate.started.count == 3 }
        gate.succeed(completeDraft.fileName, genres: ["Pop"])
        gate.succeed(completeSaved.fileName, genres: ["Pop"])
        gate.succeed(incompleteMatched.fileName, genres: [])
        try await waitForBatch { gate.started.count == 5 }
        gate.finish(failed.fileName, result: .failure(URLError(.timedOut)))
        gate.finish(unmatched.fileName, result: .success([]))
        try await waitUntilIdle(model)
        model.save([completeSaved.id])
        try await waitUntilIdle(model)

        XCTAssertTrue(model.document(completeDraft.id)?.hasCompleteMetadata == true)
        XCTAssertTrue(model.document(completeSaved.id)?.hasCompleteMetadata == true)
        XCTAssertEqual(model.document(completeSaved.id)?.originalScrapeStatus, .matched)
        XCTAssertEqual(model.document(incompleteMatched.id)?.isScraped, true)
        XCTAssertEqual(model.document(incompleteMatched.id)?.hasCompleteMetadata, false,
                       "A matched track that still misses a tag field remains eligible under missing-only scope")
        XCTAssertEqual(model.document(failed.id)?.effectiveScrapeStatus, .failed)
        XCTAssertEqual(model.document(unmatched.id)?.effectiveScrapeStatus, .failed)

        let source = context.root.appendingPathComponent("complete.m4a")
        try FileManager.default.copyItem(at: context.source, to: source)
        try NativeMetadataCodec().write(AudioTags(title: "Complete", artist: "Artist", album: "Album",
            albumArtist: "Artist", year: "2020", trackNumber: "1", discNumber: "1", genre: "Pop"), to: source)
        model.importFiles([source])
        try await waitUntilIdle(model)
        let completeImport = try XCTUnwrap(model.documents.first { $0.fileName == source.lastPathComponent })
        XCTAssertTrue(completeImport.hasCompleteMetadata)
        XCTAssertFalse(completeImport.isScraped)
        let skipped = try [completeDraft, completeSaved, completeImport].map { try XCTUnwrap(model.document($0.id)) }
        let candidates = model.candidates
        let applied = model.appliedCandidates
        let callsBeforeRetry = gate.started.count

        model.identify(Set(model.documents.map(\.id)), automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(model.totalCount, 4)
        try await waitForBatch { gate.activeCount == 3 }
        let retries = [incompleteMatched, failed, unmatched, new].map(\.fileName)
        for name in gate.started.dropFirst(callsBeforeRetry) { gate.succeed(name, genres: ["Rock"]) }
        try await waitForBatch { gate.started.count == callsBeforeRetry + retries.count }
        for name in retries where gate.isPending(name) { gate.succeed(name, genres: ["Rock"]) }
        try await waitUntilIdle(model)

        XCTAssertEqual(model.completedCount, 4)
        XCTAssertEqual(gate.started.dropFirst(callsBeforeRetry).sorted(), retries.sorted())
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.matchBatch?.skipped, 3)
        XCTAssertEqual(model.matchBatch?.matched, 4)
        XCTAssertTrue(model.matchBatch?.changedIDs.isDisjoint(with: skipped.map(\.id)) == true)
        for before in skipped {
            let after = try XCTUnwrap(model.document(before.id))
            XCTAssertEqual(after.draft, before.draft)
            XCTAssertEqual(after.draftArtwork, before.draftArtwork)
            XCTAssertEqual(after.draftShazamAttribution, before.draftShazamAttribution)
            XCTAssertEqual(after.draftScrapeStatus, before.draftScrapeStatus)
            XCTAssertEqual(after.error, before.error)
            XCTAssertEqual(model.candidates[before.id]?.map(\.id), candidates[before.id]?.map(\.id))
            XCTAssertEqual(model.appliedCandidates[before.id], applied[before.id])
        }

        // Switching to re-scrape all tracks persists and re-matches even complete files while honoring write rules.
        model.scrapeScope = .all
        XCTAssertEqual(AppModel(fileStore: context.store, preferences: context.preferences).scrapeScope, .all)
        model.metadataApplicationPolicy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: [.titleAndArtist])
        let callsBeforeAll = gate.started.count
        let allIDs = Set(model.documents.map(\.id))
        model.identify(allIDs, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(model.totalCount, model.documents.count)
        while model.isWorking {
            try await Task.sleep(for: .milliseconds(10))
            for doc in model.documents where gate.isPending(doc.fileName) {
                gate.succeed(doc.fileName, title: "Updated \(doc.fileName)", genres: ["Jazz"])
            }
        }
        XCTAssertEqual(model.completedCount, model.documents.count)
        XCTAssertEqual(Set(gate.started.dropFirst(callsBeforeAll)), Set(model.documents.map(\.fileName)))
        XCTAssertEqual(model.matchBatch?.skipped, 0)
        XCTAssertEqual(model.document(completeImport.id)?.draft.title, "Complete",
                       "Re-scraping all tracks must still honor protected Match write rules")
        XCTAssertEqual(model.document(completeImport.id)?.draft.genre, L10n.text("Jazz", "爵士"))
    }

    @MainActor
    func testCancellingConcurrentShazamBatchCancelsActiveFilesAndKeepsCompletedDrafts() async throws {
        let gate = ShazamBatchGate()
        let missingGenre = AudioTags(title: "Original title", artist: "Original artist", album: "Original album",
                                     albumArtist: "Original album artist", year: "2001", trackNumber: "3",
                                     discNumber: "2", genre: "")
        let (context, documents) = try await batchContext(count: 6, originalTags: missingGenre) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        let completed = documents[2]
        for document in [documents[1], documents[5]] {
            var draft = document.draft
            draft.title = "Manual \(document.fileName)"
            context.model.updateDraft(draft, for: document.id)
        }
        let draftsBeforeMatching = Dictionary(uniqueKeysWithValues: context.model.documents.map { ($0.id, $0.draft) })

        let ids = Set(documents.map(\.id))
        context.model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        try await waitForBatch { gate.started.count == 3 }
        gate.succeed(completed.fileName, genres: ["Pop"])
        try await waitForBatch { gate.started.count == 4 && context.model.completedCount == 1 }
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        XCTAssertEqual(gate.maximumActiveCount, 3)
        XCTAssertEqual(gate.activeCount, 0)
        XCTAssertEqual(gate.started.count, 4, "Queued files must not start after cancellation")
        XCTAssertEqual(gate.cancelled, Set([documents[0], documents[1], documents[3]].map(\.fileName)))
        XCTAssertEqual(context.model.completedCount, 1, "Cancelled work is not counted as completed")
        XCTAssertEqual(context.model.document(completed.id)?.draft.title, "Matched \(completed.fileName)")
        XCTAssertTrue(context.model.document(completed.id)?.hasCompleteMetadata == true)
        XCTAssertNotNil(context.model.appliedCandidates[completed.id])
        XCTAssertNil(context.model.operation)
        XCTAssertEqual(context.model.currentFile, "")
        let persisted = try await context.store.loadLibrary()
        for document in documents {
            let expected = document.id == completed.id
                ? context.model.document(completed.id)?.draft : draftsBeforeMatching[document.id]
            XCTAssertEqual(context.model.document(document.id)?.draft, expected)
            XCTAssertEqual(persisted.documents.first { $0.id == document.id }?.draft, expected)
            XCTAssertEqual(persisted.documents.first { $0.id == document.id }?.isScraped,
                           document.id == completed.id)
            if document.id != completed.id {
                XCTAssertNil(context.model.appliedCandidates[document.id])
                XCTAssertNil(context.model.document(document.id)?.error)
            }
        }
        for document in documents.suffix(2) { XCTAssertNil(context.model.candidates[document.id]) }
        XCTAssertNil(context.model.notice)
        let summary = try XCTUnwrap(context.model.matchBatch)
        XCTAssertTrue(summary.stopped)
        XCTAssertEqual(summary.unprocessed, 5)
        XCTAssertEqual(summary.changedIDs, [completed.id])
        XCTAssertEqual(summary.pending, 0)

        let callsBeforeResume = gate.started.count
        context.model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(context.model.totalCount, 5)
        let remaining = documents.filter { $0.id != completed.id }
        try await waitForBatch { gate.activeCount == 3 }
        for document in remaining.prefix(3) { gate.succeed(document.fileName, genres: ["Pop"]) }
        try await waitForBatch { gate.started.count == callsBeforeResume + remaining.count }
        for document in remaining.suffix(2) { gate.succeed(document.fileName, genres: ["Pop"]) }
        try await waitUntilIdle(context.model)
        XCTAssertEqual(gate.started.dropFirst(callsBeforeResume).sorted(), remaining.map(\.fileName).sorted())
        XCTAssertEqual(context.model.completedCount, 5)
        try await assertBatchFilesUntouched(context, documents: documents, stagedURLs: gate.stagedURLs)
    }

    @MainActor
    func testAllCompleteAfterRestartReportsSkippedWithoutRecognitionOrAPIKeyAndAllowsSingleOrAllScope() async throws {
        let gate = ShazamBatchGate()
        let missingGenre = AudioTags(title: "Original title", artist: "Original artist", album: "Original album",
                                     albumArtist: "Original album artist", year: "2001", trackNumber: "3",
                                     discNumber: "2", genre: "")
        let (context, documents) = try await batchContext(count: 2, originalTags: missingGenre) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        let ids = Set(documents.map(\.id))
        context.model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        try await waitForBatch { gate.activeCount == 2 }
        for document in documents { gate.succeed(document.fileName, genres: ["Pop"]) }
        try await waitUntilIdle(context.model)
        context.model.save([documents[0].id])
        try await waitUntilIdle(context.model)

        var shazamCalls = 0
        let recognition = MusicRecognitionService(session: context.session, fingerprintProvider: { _ in
            XCTFail("A complete track under missing-only scope must not be fingerprinted")
            throw URLError(.unsupportedURL)
        }, shazamProvider: { url in
            shazamCalls += 1
            return [ShazamRecognitionResult(id: url.lastPathComponent, title: "Re-matched", artist: "Artist", genres: ["Pop"])]
        })
        let reopened = AppModel(pro: .unlockedForTests, fileStore: context.store, recognition: recognition, preferences: context.preferences)
        await reopened.load()
        let saved = try XCTUnwrap(reopened.document(documents[0].id))
        let draft = try XCTUnwrap(reopened.document(documents[1].id))
        XCTAssertEqual(saved.originalScrapeStatus, .matched)
        XCTAssertTrue(saved.hasCompleteMetadata)
        XCTAssertFalse(saved.hasChanges)
        XCTAssertEqual(draft.draftScrapeStatus, .matched)
        XCTAssertTrue(draft.hasCompleteMetadata)
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(reopened.scrapeScope, .missingOnly)

        for (provider, key) in [(RecognitionProvider.shazamKit, ""), (.acoustID, "test-key"), (.acoustID, "")] {
            reopened.recognitionProvider = provider
            reopened.apiKey = key
            reopened.notice = nil
            reopened.identify(ids, automaticallyApply: true, respectScrapeScope: true)
            XCTAssertNil(reopened.operation)
            XCTAssertEqual(reopened.selectedTab, .home)
            XCTAssertEqual(reopened.totalCount, 0)
            XCTAssertEqual(reopened.completedCount, 0)
            XCTAssertEqual(shazamCalls, 0)
            let notice = try XCTUnwrap(reopened.notice)
            XCTAssertTrue(notice.contains(L10n.text("Skipped (complete tags): 2", "已跳过（标签已完整）：2")))
            XCTAssertTrue(notice.contains(L10n.text("Settings", "设置")))
        }

        // Single-track detail matching always bypasses scrapeScope even under .missingOnly.
        reopened.recognitionProvider = .shazamKit
        reopened.identify([saved.id], automaticallyApply: true)
        try await waitUntilIdle(reopened)
        XCTAssertEqual(shazamCalls, 1)
        XCTAssertEqual(reopened.document(saved.id)?.draft.title, "Re-matched")

        // Under .all, missing AcoustID key routes to Settings because complete tracks are not skipped.
        reopened.scrapeScope = .all
        reopened.recognitionProvider = .acoustID
        reopened.apiKey = ""
        reopened.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(reopened.selectedTab, .settings)
    }

    @MainActor
    func testBatchRetriesDiscardedAndRestoredTracksAndRescrapesIncompleteLegacyMatch() async throws {
        let gate = ShazamBatchGate()
        let missingGenre = AudioTags(title: "Original title", artist: "Original artist", album: "Original album",
                                     albumArtist: "Original album artist", year: "2001", trackNumber: "3",
                                     discNumber: "2", genre: "")
        let (context, documents) = try await batchContext(count: 4, originalTags: missingGenre) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        let model = context.model
        let discarded = documents[0], restored = documents[1], legacyComplete = documents[2], legacyIncomplete = documents[3]
        let attribution = ShazamAttribution(title: "Legacy title", artist: "Legacy artist")
        model.documents[2].originalShazamAttribution = attribution
        model.documents[2].draftShazamAttribution = attribution
        model.documents[2].original.genre = "Pop"
        model.documents[2].draft.genre = "Pop"
        model.documents[3].originalShazamAttribution = attribution
        model.documents[3].draftShazamAttribution = attribution
        XCTAssertTrue(model.document(legacyComplete.id)?.hasCompleteMetadata == true)
        XCTAssertFalse(model.document(legacyIncomplete.id)?.hasCompleteMetadata == true)
        let ids = Set(documents.map(\.id))

        model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(model.totalCount, 3)
        try await waitForBatch { gate.activeCount == 3 }
        XCTAssertEqual(gate.started.sorted(), [discarded, restored, legacyIncomplete].map(\.fileName).sorted())
        for doc in [discarded, restored, legacyIncomplete] { gate.succeed(doc.fileName, genres: ["Pop"]) }
        try await waitUntilIdle(model)

        model.discardChanges(for: discarded.id)
        model.save([restored.id])
        try await waitUntilIdle(model)
        XCTAssertEqual(model.matchBatch?.changedIDs, [legacyIncomplete.id])
        let backup = try XCTUnwrap(model.backupRecords.first)
        model.restore(backup)
        try await waitUntilIdle(model)
        XCTAssertFalse(model.document(discarded.id)?.hasCompleteMetadata == true)
        XCTAssertFalse(model.document(restored.id)?.hasCompleteMetadata == true)
        XCTAssertTrue(model.document(legacyIncomplete.id)?.hasCompleteMetadata == true)

        let callsBeforeSecondPass = gate.started.count
        model.identify(ids, automaticallyApply: true, respectScrapeScope: true)
        XCTAssertEqual(model.totalCount, 2)
        try await waitForBatch { gate.activeCount == 2 }
        XCTAssertEqual(gate.started.dropFirst(callsBeforeSecondPass).sorted(),
                       [discarded, restored].map(\.fileName).sorted())
        for doc in [discarded, restored] { gate.succeed(doc.fileName, genres: ["Pop"]) }
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(legacyComplete.id)?.draftShazamAttribution, attribution)
    }

    @MainActor
    func testConcurrentShazamCandidateLookupPreservesDrafts() async throws {
        let gate = ShazamBatchGate()
        let (context, documents) = try await batchContext(count: 4) { try await gate.match($0) }
        defer { gate.cancelAll(); context.cleanUp() }
        var manualDraft = documents[0].draft
        manualDraft.title = "Manual edit before lookup"
        context.model.updateDraft(manualDraft, for: documents[0].id)

        context.model.identify(Set(documents.map(\.id)))
        try await waitForBatch { gate.started.count == 3 }
        gate.succeed(documents[1].fileName)
        try await waitForBatch { gate.started.count == 4 && context.model.completedCount == 1 }
        for document in [documents[3], documents[2], documents[0]] { gate.succeed(document.fileName) }
        try await waitUntilIdle(context.model)

        XCTAssertEqual(gate.maximumActiveCount, 3)
        XCTAssertEqual(context.model.completedCount, 4)
        XCTAssertTrue(context.model.appliedCandidates.isEmpty)
        let persisted = try await context.store.loadLibrary()
        for document in documents {
            let expected = document.id == documents[0].id ? manualDraft : document.draft
            XCTAssertEqual(context.model.document(document.id)?.draft, expected)
            XCTAssertEqual(persisted.documents.first { $0.id == document.id }?.draft, expected)
            XCTAssertEqual(context.model.candidates[document.id]?.first?.tags.title, "Matched \(document.fileName)")
            XCTAssertEqual(context.model.document(document.id)?.effectiveScrapeStatus, .pending,
                           "Finding candidates alone must not move a track into the scraped group")
        }
        try await assertBatchFilesUntouched(context, documents: documents, stagedURLs: gate.stagedURLs)
    }

    @MainActor
    func testDefaultShazamNeedsNoKeyAndKeepsFieldsMissingFromRecognition() async throws {
        let match = ShazamRecognitionResult(id: "101", title: "Recognized title", artist: "")
        let context = try await context(matches: [match])
        defer { context.cleanUp() }
        XCTAssertEqual(context.model.recognitionProvider, .shazamKit)
        XCTAssertFalse(context.model.hasAPIKey)

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.title, match.title)
        XCTAssertEqual(document.draft.artist, context.document.original.artist)
        XCTAssertEqual(document.draft.album, context.document.original.album)
        XCTAssertEqual(document.draft.albumArtist, context.document.original.albumArtist)
        XCTAssertEqual(document.draft.year, context.document.original.year)
        XCTAssertEqual(document.draft.trackNumber, context.document.original.trackNumber)
        XCTAssertEqual(document.draft.discNumber, context.document.original.discNumber)
        XCTAssertEqual(document.draft.genre, context.document.original.genre)
        XCTAssertEqual(document.draftArtwork, context.document.originalArtwork)
        let candidate = try XCTUnwrap(context.model.candidates[document.id]?.first)
        XCTAssertTrue(candidate.source == .shazamKit)
        XCTAssertNil(candidate.score, "Shazam results must not fabricate an AcoustID similarity score")
        XCTAssertEqual(context.model.appliedCandidates[document.id]?.id, candidate.id)
        XCTAssertEqual(context.model.selectedTab, .home)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testShazamNetworkChoicesPersistAndApplyToAutomaticAndExplicitMatches() async throws {
        let legacy = try JSONDecoder().decode(MetadataApplicationPolicy.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.lookUpAppleMusic)
        XCTAssertTrue(legacy.downloadMatchedCovers)
        let match = ShazamRecognitionResult(id: "15", title: "Identified", artist: "Artist",
            artworkURL: artworkURL, appleMusicURL: URL(string: "https://music.apple.com/us/song/example/15"),
            appleMusicID: "15")
        let context = try await context(matches: [match], appleMusicProvider: { _ in
            XCTFail("Turning off catalog lookup must skip MusicKit and its permission request")
            return nil
        }, hasOriginalCover: false)
        defer { context.cleanUp() }
        let model = context.model, id = context.document.id
        model.metadataApplicationPolicy.lookUpAppleMusic = false
        model.metadataApplicationPolicy.downloadMatchedCovers = false
        let reopened = AppModel(fileStore: context.store, preferences: context.preferences)
        XCTAssertEqual(reopened.metadataApplicationPolicy, model.metadataApplicationPolicy)
        model.identify([id], automaticallyApply: true)
        try await waitUntilIdle(model)
        let candidate = try XCTUnwrap(model.candidates[id]?.first)
        XCTAssertEqual(candidate.appleMusicURL, match.appleMusicURL)
        XCTAssertNil(candidate.appleMusicMetadata)
        XCTAssertNil(candidate.supplementationNotice)
        XCTAssertEqual(model.document(id)?.draft.title, match.title)
        XCTAssertNil(model.document(id)?.draftArtwork)
        XCTAssertNil(model.document(id)?.error)
        model.useCandidate(candidate, for: id, useAllMatchedInfo: true)
        try await waitUntilIdle(model)
        XCTAssertNil(model.document(id)?.draftArtwork)
        XCTAssertNil(model.document(id)?.error)

        let image = try artwork(color: .blue)
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, match.artworkURL)
            return .init(status: 200, data: image.data)
        }
        model.metadataApplicationPolicy.downloadMatchedCovers = true
        model.identify([id], automaticallyApply: true)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(id)?.draftArtworkSource, .shazam)
        XCTAssertEqual(model.document(id)?.draftArtwork, ArtworkReference(image))
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testCatalogCanSupplyTagsWithoutARequestForArtwork() async throws {
        let match = ShazamRecognitionResult(id: "15", title: "Identified", artist: "Artist",
                                           artworkURL: artworkURL, appleMusicID: "15")
        let song = appleSong(id: "15")
        let context = try await context(matches: [match], appleMusicProvider: { _ in song })
        defer { context.cleanUp() }
        context.model.metadataApplicationPolicy.downloadMatchedCovers = false
        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)
        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.album, song.albumTitle)
        XCTAssertEqual(document.draftArtwork, context.document.originalArtwork)
        XCTAssertNil(document.draftArtworkSource)
        XCTAssertNil(document.error)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testLocalCoverSurvivesRematchAndInvalidReplacementUntilReviewedAndShared() async throws {
        let match = ShazamRecognitionResult(id: "15", title: "Identified", artist: "Artist",
                                           artworkURL: artworkURL, appleMusicID: "15")
        let song = appleSong(id: "15")
        let context = try await context(matches: [match], appleMusicProvider: { _ in song })
        defer { context.cleanUp() }
        let model = context.model, id = context.document.id
        let image = try artwork(color: .green)
        let url = context.root.appendingPathComponent("chosen.png")
        try image.data.write(to: url)
        model.importCover(from: url, for: id)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(id)?.draftArtworkSource, .files)
        model.resetArtwork(for: id)
        XCTAssertNil(model.document(id)?.draftArtworkSource)
        XCTAssertEqual(model.document(id)?.draftArtwork, context.document.originalArtwork)
        model.importCover(from: url, for: id)
        try await waitUntilIdle(model)
        for invalid in [Data("invalid".utf8), Data(repeating: 0, count: 8 * 1024 * 1024 + 1)] {
            try invalid.write(to: url)
            model.importCover(from: url, for: id)
            try await waitUntilIdle(model)
            XCTAssertNotNil(model.notice)
            XCTAssertEqual(model.document(id)?.draftArtwork, ArtworkReference(image))
        }
        model.identify([id], automaticallyApply: true)
        try await waitUntilIdle(model)
        let persisted = try await context.store.loadLibrary()
        let draft = try XCTUnwrap(persisted.documents.first)
        XCTAssertEqual(ReviewItem(document: draft)?.draftArtworkSource, .files)
        XCTAssertEqual(draft.draft.album, song.albumTitle)
        XCTAssertEqual(draft.draftArtwork, ArtworkReference(image))
        XCTAssertFalse(AudioExportEligibility.canExport(draft))
        try await assertOriginalUntouched(context)
        model.save([id])
        try await waitUntilIdle(model)
        let saved = try XCTUnwrap(model.document(id))
        XCTAssertNil(saved.draftArtworkSource)
        XCTAssertTrue(AudioExportEligibility.canExport(saved))
        model.requestShare(documentIDs: [id])
        try await waitForBatch { model.activeExportRequest != nil }
        let exported = try XCTUnwrap(model.activeExportRequest?.primaryItem?.url)
        XCTAssertEqual(try NativeMetadataCodec().read(from: exported).artwork, image)
        XCTAssertEqual(try NativeAudio.payloadHash(url: exported), try NativeAudio.payloadHash(url: context.source))
        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes)
    }

    @MainActor
    func testExplicitShazamAddsTagsAndCoverToPersistentDraftOnly() async throws {
        let appleMusicURL = try XCTUnwrap(URL(string: "https://music.apple.com/us/album/example/123?i=456"))
        let match = ShazamRecognitionResult(id: "102", title: "Identified song", artist: "Matched artist",
                                           genres: ["Pop"], isrc: "USAAA2600001", artworkURL: artworkURL,
                                           appleMusicURL: appleMusicURL)
        let context = try await context(matches: [match], provider: .shazamKit)
        defer { context.cleanUp() }
        let downloaded = try artwork(color: .blue)
        let expectedURL = artworkURL
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, expectedURL, "The matched artwork URL must be used unchanged")
            return .init(status: 200, data: downloaded.data)
        }

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.title, match.title)
        XCTAssertEqual(document.draft.artist, match.artist)
        XCTAssertEqual(document.draft.genre, L10n.text("Pop", "流行"))
        XCTAssertEqual(document.draftArtwork, ArtworkReference(downloaded))
        XCTAssertNotNil(document.error, "Missing catalog data should remain visible without losing the Shazam match")
        let candidate = try XCTUnwrap(context.model.candidates[document.id]?.first)
        XCTAssertEqual(candidate.appleMusicURL, appleMusicURL)
        XCTAssertEqual(candidate.isrc, match.isrc)
        XCTAssertNil(candidate.score)
        let attribution = ShazamAttribution(title: match.title, artist: match.artist,
                                           appleMusicURL: appleMusicURL, metadata: match)
        XCTAssertEqual(document.draftShazamAttribution, attribution)
        XCTAssertNil(document.originalShazamAttribution)
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, document.draft)
        XCTAssertEqual(persisted.documents.first?.draftArtwork, ArtworkReference(downloaded))
        XCTAssertEqual(persisted.documents.first?.draftShazamAttribution, attribution)
        let reopened = AppModel(fileStore: context.store, preferences: context.preferences)
        await reopened.load()
        XCTAssertEqual(reopened.document(document.id)?.draftShazamAttribution, attribution,
                       "Restarting the app must not lose the attribution link")
        XCTAssertEqual(reopened.document(document.id)?.isScraped, true)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testMissingAndFailedShazamCoversKeepOriginalArtworkWhileApplyingText() async throws {
        for status in [404, 503] {
            let match = ShazamRecognitionResult(id: "103", title: "Recognized title", artist: "Matched artist",
                                               artworkURL: artworkURL)
            let context = try await context(matches: [match], originalTags: AudioTags(title: "Original title"))
            defer { context.cleanUp() }
            ShazamFlowURLProtocol.handler = { request in
                XCTAssertEqual(request.url, self.artworkURL)
                return .init(status: status, data: Data())
            }

            context.model.identify([context.document.id], automaticallyApply: true)
            try await waitUntilIdle(context.model)

            let document = try XCTUnwrap(context.model.document(context.document.id))
            XCTAssertEqual(document.draft.title, match.title, "HTTP \(status)")
            XCTAssertEqual(document.draftArtwork, context.document.originalArtwork, "HTTP \(status)")
            XCTAssertNotNil(document.error)
            XCTAssertNotNil(context.model.appliedCandidates[document.id])
            XCTAssertTrue(document.isScraped, "A cover warning must not discard a successfully applied song match")
            XCTAssertFalse(document.hasCompleteMetadata)
            let requests = ShazamFlowURLProtocol.requests.count
            context.model.identify([document.id], automaticallyApply: true, respectScrapeScope: true)
            try await waitUntilIdle(context.model)
            XCTAssertEqual(ShazamFlowURLProtocol.requests.count, requests + 1,
                           "Missing metadata under missing-only scope should still be eligible for batch retries")
            try await assertOriginalUntouched(context)
        }
    }

    @MainActor
    func testNoMatchAndAmbiguousMatchesPreserveExistingDraft() async throws {
        let matches = [ShazamRecognitionResult(id: "104", title: "First song", artist: "Artist"),
                       ShazamRecognitionResult(id: "105", title: "Second song", artist: "Artist")]
        for results in [[], matches] {
            let context = try await context(matches: results)
            defer { context.cleanUp() }
            var draft = context.document.draft
            draft.title = "My unsaved edit"
            context.model.updateDraft(draft, for: context.document.id)

            context.model.identify([context.document.id], automaticallyApply: true)
            try await waitUntilIdle(context.model)

            let document = try XCTUnwrap(context.model.document(context.document.id))
            XCTAssertEqual(document.draft, draft)
            XCTAssertEqual(document.draftArtwork, context.document.draftArtwork)
            XCTAssertEqual(context.model.candidates[document.id]?.count, results.count)
            XCTAssertNil(context.model.appliedCandidates[document.id])
            XCTAssertNotNil(document.error)
            XCTAssertEqual(document.effectiveScrapeStatus, results.isEmpty ? .failed : .pending)
            XCTAssertFalse(document.isScraped)
            let persisted = try await context.store.loadLibrary()
            XCTAssertEqual(persisted.documents.first?.draft, draft)
            try await assertOriginalUntouched(context)
        }
    }

    @MainActor
    func testAmbiguousShazamMatchCanBeSelectedManually() async throws {
        let matches = [ShazamRecognitionResult(id: "106", title: "First song", artist: "Artist"),
                       ShazamRecognitionResult(id: "107", title: "Second song", artist: "Artist")]
        let context = try await context(matches: matches)
        defer { context.cleanUp() }
        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)
        let chosen = try XCTUnwrap(context.model.candidates[context.document.id]?.last)

        context.model.useCandidate(chosen, for: context.document.id)
        try await waitUntilIdle(context.model)

        XCTAssertEqual(context.model.document(context.document.id)?.draft.title, "Second song")
        XCTAssertEqual(context.model.document(context.document.id)?.isScraped, true)
        XCTAssertEqual(context.model.appliedCandidates[context.document.id]?.id, chosen.id)
        XCTAssertNil(chosen.score)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testFailedRetryStaysUnprocessedAfterManualEditAndRestart() async throws {
        let gate = ShazamBatchGate()
        let context = try await context(matches: [], shazamProvider: { try await gate.match($0) })
        defer { gate.cancelAll(); context.cleanUp() }
        let id = context.document.id
        XCTAssertFalse(context.document.isScraped, "Existing tags do not establish a scraping history")

        context.model.identify([id], automaticallyApply: true)
        try await waitForBatch { gate.started.count == 1 }
        gate.succeed(context.document.fileName)
        try await waitUntilIdle(context.model)
        XCTAssertEqual(context.model.document(id)?.isScraped, true)

        context.model.identify([id], automaticallyApply: true)
        try await waitForBatch { gate.started.count == 2 }
        gate.finish(context.document.fileName, result: .failure(URLError(.cannotConnectToHost)))
        try await waitUntilIdle(context.model)
        XCTAssertEqual(context.model.document(id)?.effectiveScrapeStatus, .failed)
        XCTAssertNotNil(context.model.document(id)?.draftShazamAttribution,
                        "A failed retry retains the earlier draft without treating it as a new success")

        var draft = try XCTUnwrap(context.model.document(id)).draft
        draft.title = "Manual correction after failed retry"
        context.model.updateDraft(draft, for: id)
        await context.model.persistNow()
        XCTAssertNil(context.model.document(id)?.error)
        XCTAssertEqual(context.model.document(id)?.isScraped, false,
                       "Clearing an error through manual editing must not clear the failed scraping status")

        let reopened = AppModel(fileStore: context.store, preferences: context.preferences)
        await reopened.load()
        XCTAssertEqual(reopened.document(id)?.effectiveScrapeStatus, .failed)
        XCTAssertEqual(reopened.document(id)?.draft, draft)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testCancellationWhileRecognizingKeepsPriorDraft() async throws {
        let started = expectation(description: "Shazam recognition started")
        let match = ShazamRecognitionResult(id: "108", title: "Should not apply", artist: "Artist")
        let context = try await context(matches: [], shazamProvider: { url in
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            return [match]
        })
        defer { context.cleanUp() }
        var draft = context.document.draft
        draft.title = "Keep this edit"
        context.model.updateDraft(draft, for: context.document.id)

        context.model.identify([context.document.id], automaticallyApply: true)
        await fulfillment(of: [started], timeout: 3)
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        XCTAssertEqual(context.model.document(context.document.id)?.draft, draft)
        XCTAssertEqual(context.model.document(context.document.id)?.draftArtwork, context.document.draftArtwork)
        XCTAssertNil(context.model.appliedCandidates[context.document.id])
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, draft)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testCancellationWhileDownloadingShazamCoverKeepsPriorTagsAndArtwork() async throws {
        let match = ShazamRecognitionResult(id: "109", title: "Should not apply", artist: "Artist",
                                           artworkURL: artworkURL)
        let context = try await context(matches: [match])
        defer { context.cleanUp() }
        var draft = context.document.draft
        draft.title = "Keep this edit"
        context.model.updateDraft(draft, for: context.document.id)
        let previousCover = try artwork(color: .green)
        context.model.documents[0].draftArtwork = try await context.store.storeArtwork(previousCover)
        let started = expectation(description: "Shazam cover started")
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, self.artworkURL)
            started.fulfill()
            return .init(status: 200, data: Data(), stalls: true)
        }

        context.model.identify([context.document.id], automaticallyApply: true)
        await fulfillment(of: [started], timeout: 3)
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft, draft)
        XCTAssertEqual(document.draftArtwork, ArtworkReference(previousCover))
        XCTAssertNil(context.model.appliedCandidates[document.id])
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draftArtwork, ArtworkReference(previousCover))
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testProviderChoicePersistsAndExplicitChoiceOverridesSavedPreference() async throws {
        let context = try await context(matches: [])
        defer { context.cleanUp() }
        XCTAssertEqual(context.model.recognitionProvider, .shazamKit)
        context.model.recognitionProvider = .acoustID
        let restored = AppModel(fileStore: context.store, preferences: context.preferences)
        XCTAssertEqual(restored.recognitionProvider, .acoustID)
        let explicit = AppModel(fileStore: context.store, recognitionProvider: .shazamKit,
                                preferences: context.preferences)
        XCTAssertEqual(explicit.recognitionProvider, .shazamKit)
        context.preferences.set("unknown-future-provider", forKey: "recognitionProvider")
        let recovered = AppModel(fileStore: context.store, preferences: context.preferences)
        XCTAssertEqual(recovered.recognitionProvider, .shazamKit)
    }

    @MainActor
    func testConfirmedShazamDraftSavesWithBackupAndPreservesAudioThenRestores() async throws {
        let previousMatch = ShazamRecognitionResult(id: "previous", title: "Original title", artist: "Original artist",
            appleMusicID: "100", explicitContent: false)
        let previousAttribution = ShazamAttribution(title: "Original title", artist: "Original artist",
            appleMusicURL: URL(string: "https://music.apple.com/us/song/original/100"), metadata: previousMatch)
        let match = ShazamRecognitionResult(id: "110", title: "Saved recognition", artist: "Matched artist",
            isrc: "USAAA2600001", artworkURL: artworkURL,
            appleMusicURL: URL(string: "https://music.apple.com/us/song/new/110"),
            subtitle: "Live performance", appleMusicID: "110",
            webURL: URL(string: "https://www.shazam.com/track/110/song"),
            videoURL: URL(string: "https://example.com/video"), explicitContent: true,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            timeRanges: [2..<8], frequencySkewRanges: [0.95..<1.05],
            matchOffset: 12, frequencySkew: 1.01, predictedCurrentMatchOffset: 14)
        let song = appleSong(id: "110")
        let expectedAttribution = ShazamAttribution(title: match.title, artist: match.artist,
            appleMusicURL: match.appleMusicURL, metadata: match, appleMusicMetadata: song)
        let context = try await context(matches: [match], appleMusicProvider: { _ in song },
                                        originalAttribution: previousAttribution, originalAlbum: "")
        defer { context.cleanUp() }
        let downloaded = try artwork(color: .blue)
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL)
            return .init(status: 200, data: downloaded.data)
        }
        let originalAudioHash = try NativeAudio.payloadHash(url: context.source)
        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)
        XCTAssertEqual(context.model.document(context.document.id)?.draftArtworkSource, .appleMusic)
        try await assertOriginalUntouched(context)

        context.model.save([context.document.id])
        try await waitUntilIdle(context.model)

        let saved = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertFalse(saved.hasChanges)
        XCTAssertEqual(saved.original.title, match.title)
        XCTAssertEqual(saved.originalShazamAttribution, expectedAttribution)
        XCTAssertEqual(saved.draftShazamAttribution, expectedAttribution)
        let snapshot = try NativeMetadataCodec().read(from: saved.url)
        XCTAssertEqual(snapshot.tags.title, match.title)
        XCTAssertEqual(snapshot.tags.album, "Catalog album")
        XCTAssertEqual(snapshot.tags.year, "1998-04-05", "The Shazam item's creation date must not become the release year")
        XCTAssertEqual(snapshot.tags.trackNumber, "7")
        XCTAssertEqual(snapshot.tags.discNumber, "2")
        XCTAssertEqual(snapshot.artwork, downloaded)
        XCTAssertEqual(try NativeAudio.payloadHash(url: saved.url), originalAudioHash)
        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes)
        let backups = try await context.store.backups()
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(try AudioFileStore.fileHash(backup.backupURL), backup.backupHash)
        XCTAssertEqual(backup.backupURL.pathExtension, "mustagbackup")
        let archive = try AudioMetadataBackup(data: Data(contentsOf: backup.backupURL))
        XCTAssertEqual(archive.originalFileSize, UInt64(context.originalBytes.count))
        XCTAssertLessThan(try Data(contentsOf: backup.backupURL).count, context.originalBytes.count)
        XCTAssertEqual(backup.originalShazamAttribution, previousAttribution)
        let reopened = AppModel(fileStore: context.store, preferences: context.preferences)
        await reopened.load()
        XCTAssertEqual(reopened.document(saved.id)?.originalShazamAttribution, expectedAttribution)

        context.model.restore(backup)
        try await waitUntilIdle(context.model)
        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes)
        XCTAssertEqual(try Data(contentsOf: saved.url), context.originalBytes)
        XCTAssertEqual(context.model.document(context.document.id)?.original, context.document.original)
        XCTAssertEqual(context.model.document(context.document.id)?.originalArtwork, context.document.originalArtwork)
        XCTAssertEqual(context.model.document(context.document.id)?.originalShazamAttribution, previousAttribution)
        XCTAssertEqual(context.model.document(context.document.id)?.draftShazamAttribution, previousAttribution)
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.originalShazamAttribution, previousAttribution)
    }

    @MainActor
    func testLocalizedShazamGenreMatchesDraftSavedFileAndRestoresOriginal() async throws {
        let match = ShazamRecognitionResult(id: "111", title: "Original title", artist: "Original artist",
                                           genres: ["国语流行", "音乐", "国际流行"])
        let context = try await context(matches: [match])
        defer { context.cleanUp() }
        let expectedGenre = L10n.text("Mandopop; Music; Pop", "国语流行; 音乐; 流行")
        let originalAudioHash = try NativeAudio.payloadHash(url: context.source)

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let draft = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(context.model.candidates[draft.id]?.first?.tags.genre, expectedGenre)
        XCTAssertEqual(TagField.genre.value(in: draft.draft), expectedGenre,
                       "The review sheet must show the same genre that will be written")
        var expectedTags = context.document.original
        expectedTags.genre = expectedGenre
        XCTAssertEqual(draft.draft, expectedTags, "Genre localization must not change unrelated tags")
        let pendingLibrary = try await context.store.loadLibrary()
        XCTAssertEqual(pendingLibrary.documents.first?.draft.genre, expectedGenre)
        try await assertOriginalUntouched(context)

        context.model.save([draft.id])
        try await waitUntilIdle(context.model)

        let saved = try XCTUnwrap(context.model.document(draft.id))
        XCTAssertFalse(saved.hasChanges)
        XCTAssertEqual(saved.original.genre, expectedGenre)
        XCTAssertEqual(try NativeMetadataCodec().read(from: saved.url).tags.genre, expectedGenre)
        XCTAssertEqual(try NativeAudio.payloadHash(url: saved.url), originalAudioHash)
        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes)
        let savedLibrary = try await context.store.loadLibrary()
        XCTAssertEqual(savedLibrary.documents.first?.original.genre, expectedGenre)
        let backups = try await context.store.backups()
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)

        context.model.restore(backup)
        try await waitUntilIdle(context.model)

        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes)
        XCTAssertEqual(try NativeMetadataCodec().read(from: saved.url).tags.genre, context.document.original.genre)
        XCTAssertEqual(try Data(contentsOf: saved.url), context.originalBytes)
        XCTAssertEqual(context.model.document(draft.id)?.draft.genre, context.document.original.genre)
    }

    @MainActor
    func testAppleMusicCompletesAlbumYearAndPositionInPersistentDraftOnly() async throws {
        let match = ShazamRecognitionResult(id: "112", title: "Shazam title", artist: "Shazam artist",
            genres: ["Pop"], isrc: "USAAA2600001", artworkURL: artworkURL,
            appleMusicURL: URL(string: "https://music.apple.com/us/song/456"), appleMusicID: "456")
        let song = appleSong()
        let context = try await context(matches: [match], appleMusicProvider: { id in
            XCTAssertEqual(id, "456")
            return song
        })
        defer { context.cleanUp() }
        let downloaded = try artwork(color: .blue)
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL, "The selected catalog edition supplies its own cover")
            return .init(status: 200, data: downloaded.data)
        }

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.title, match.title)
        XCTAssertEqual(document.draft.artist, match.artist)
        XCTAssertEqual(document.draft.genre, L10n.text("Pop", "流行"))
        XCTAssertEqual(document.draft.album, "Catalog album")
        XCTAssertEqual(document.draft.albumArtist, "Album artist")
        XCTAssertEqual(document.draft.year, "1998-04-05")
        XCTAssertEqual(document.draft.trackNumber, "7")
        XCTAssertEqual(document.draft.discNumber, "2")
        XCTAssertEqual(document.draftArtwork, ArtworkReference(downloaded))
        XCTAssertEqual(document.draftShazamAttribution?.metadata, match)
        XCTAssertEqual(document.draftShazamAttribution?.appleMusicMetadata, song)
        XCTAssertEqual(context.model.candidates[document.id]?.count, 1,
                       "The recognized song and its catalog details must be one candidate")
        XCTAssertTrue(document.isScraped)
        XCTAssertEqual(context.model.appliedCandidates[document.id]?.retainedLabels, [])
        XCTAssertTrue(context.model.notice?.contains(L10n.text("Needs manual selection: 0", "待手动确认：0")) == true)
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, document.draft)
        XCTAssertEqual(persisted.documents.first?.draftShazamAttribution?.appleMusicMetadata, song)
        XCTAssertEqual(ShazamFlowURLProtocol.requests.count, 1)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testMissingShazamCoverUsesOnlyTheSelectedAppleMusicArtwork() async throws {
        let match = ShazamRecognitionResult(id: "113", title: "Shazam title", artist: "Shazam artist",
                                           appleMusicID: "456")
        let song = appleSong()
        let context = try await context(matches: [match], appleMusicProvider: { _ in song }, originalAlbum: "")
        defer { context.cleanUp() }
        let downloaded = try artwork(color: .blue)
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL)
            return .init(status: 200, data: downloaded.data)
        }

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.album, song.albumTitle)
        XCTAssertEqual(document.draftArtwork, ArtworkReference(downloaded))
        XCTAssertEqual(ShazamFlowURLProtocol.requests.count, 1)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testAppleMusicFailureRetainsRecognizedSongAndExistingReleaseFields() async throws {
        let match = ShazamRecognitionResult(id: "114", title: "Shazam title", artist: "Shazam artist",
                                           genres: ["Pop"], appleMusicID: "456")
        let context = try await context(matches: [match], appleMusicProvider: { _ in
            throw URLError(.notConnectedToInternet)
        })
        defer { context.cleanUp() }

        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.title, match.title)
        XCTAssertEqual(document.draft.artist, match.artist)
        XCTAssertEqual(document.draft.album, context.document.original.album)
        XCTAssertEqual(document.draft.year, context.document.original.year)
        XCTAssertEqual(document.draft.trackNumber, context.document.original.trackNumber)
        XCTAssertEqual(document.draft.discNumber, context.document.original.discNumber)
        XCTAssertEqual(document.draftArtwork, context.document.originalArtwork)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.draftShazamAttribution?.metadata, match)
        XCTAssertNil(document.draftShazamAttribution?.appleMusicMetadata)
        XCTAssertTrue(ShazamFlowURLProtocol.requests.isEmpty)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testProtectedReleaseAndCoverApplyAutomaticallyAndAllowSingleTrackOverride() async throws {
        let match = ShazamRecognitionResult(id: "115", title: "Shazam title", artist: "Shazam artist",
                                           genres: ["Pop"], artworkURL: artworkURL, appleMusicID: "456")
        let song = appleSong()
        let original = AudioTags(title: "Original title", artist: "Original artist", album: "Original album")
        let context = try await context(matches: [match], appleMusicProvider: { _ in song }, originalTags: original)
        defer { context.cleanUp() }
        let model = context.model
        let id = context.document.id
        let downloaded = try artwork(color: .green)
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL)
            return .init(status: 200, data: downloaded.data)
        }
        let policy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: [.release, .artwork])
        model.metadataApplicationPolicy = policy
        var draft = original
        draft.album = "Previous draft album"
        draft.year = "2005"
        model.updateDraft(draft, for: id)

        model.identify([id], automaticallyApply: true)
        try await waitUntilIdle(model)
        let kept = try XCTUnwrap(model.document(id))
        var expected = original
        expected.title = match.title
        expected.artist = match.artist
        expected.genre = L10n.text("Pop", "流行")
        XCTAssertEqual(kept.draft, expected)
        XCTAssertEqual(kept.draftArtwork, context.document.originalArtwork)
        XCTAssertEqual(kept.draftShazamAttribution?.appleMusicMetadata, song)
        XCTAssertTrue(kept.isScraped)
        XCTAssertTrue(model.notice?.contains(L10n.text("Needs manual selection: 0", "待手动确认：0")) == true)
        let applied = try XCTUnwrap(model.appliedCandidates[id])
        XCTAssertEqual(applied.retainedFields, [.album, .albumArtist, .year, .trackNumber, .discNumber])
        XCTAssertTrue(applied.retainedArtwork)

        model.metadataApplicationPolicy.mode = .preferMatch
        XCTAssertEqual(model.document(id)?.draft, expected)
        XCTAssertEqual(model.document(id)?.draftArtwork, kept.draftArtwork)
        XCTAssertEqual(model.appliedCandidates[id], applied)
        model.metadataApplicationPolicy.mode = .keepSelected
        let chosen = try XCTUnwrap(model.candidates[id]?.first)
        model.useCandidate(chosen, for: id, useAllMatchedInfo: true)
        try await waitUntilIdle(model)
        let overridden = try XCTUnwrap(model.document(id))
        XCTAssertEqual(overridden.draft, chosen.tags)
        XCTAssertEqual(overridden.draftArtwork, ArtworkReference(downloaded))
        XCTAssertEqual(model.appliedCandidates[id]?.retainedLabels, [])
        XCTAssertEqual(model.metadataApplicationPolicy, policy)
        XCTAssertEqual(AppModel(fileStore: context.store, preferences: context.preferences).metadataApplicationPolicy, policy)

        model.useCandidate(chosen, for: id)
        try await waitUntilIdle(model)
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, expected)
        XCTAssertEqual(persisted.documents.first?.draftArtwork, kept.draftArtwork)
        XCTAssertEqual(persisted.documents.first?.effectiveScrapeStatus, .matched)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testProtectedCoverFillsMissingArtworkAndOnlyReportsDifferentArtwork() async throws {
        for (hasOriginalCover, sameCover) in [(false, false), (true, true), (true, false)] {
            let match = ShazamRecognitionResult(id: "118", title: "Song", artist: "Artist", artworkURL: artworkURL)
            let context = try await context(matches: [match], hasOriginalCover: hasOriginalCover)
            defer { context.cleanUp() }
            let cover: AudioArtwork
            if sameCover {
                cover = try await context.store.readArtwork(XCTUnwrap(context.document.originalArtwork))
            } else {
                cover = try artwork(color: .blue)
            }
            XCTAssertEqual(context.document.originalArtwork != nil, hasOriginalCover)
            ShazamFlowURLProtocol.handler = { _ in .init(status: 200, data: cover.data) }
            context.model.metadataApplicationPolicy = .init(mode: .keepSelected, protectedGroups: [.artwork])
            context.model.identify([context.document.id], automaticallyApply: true)
            try await waitUntilIdle(context.model)
            let document = try XCTUnwrap(context.model.document(context.document.id))
            let conflict = hasOriginalCover && !sameCover
            XCTAssertEqual(document.draftArtwork, conflict ? document.originalArtwork : ArtworkReference(cover))
            XCTAssertEqual(document.draft.title, "Song")
            XCTAssertEqual(context.model.appliedCandidates[document.id]?.retainedArtwork, conflict)
            XCTAssertEqual(ShazamFlowURLProtocol.requests.count, 1)
        }
    }

    @MainActor
    func testCancellingOverrideKeepsPreviousProtectedMatch() async throws {
        let match = ShazamRecognitionResult(id: "120", title: "Shazam title", artist: "Shazam artist",
                                           appleMusicID: "456")
        let song = appleSong()
        let context = try await context(matches: [match], appleMusicProvider: { _ in song })
        defer { context.cleanUp() }
        context.model.metadataApplicationPolicy = .init(mode: .keepSelected, protectedGroups: [.release, .artwork])
        let downloaded = try artwork(color: .blue)
        ShazamFlowURLProtocol.handler = { _ in .init(status: 200, data: downloaded.data) }
        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)
        let chosen = try XCTUnwrap(context.model.candidates[context.document.id]?.first)
        let before = try XCTUnwrap(context.model.document(context.document.id))
        let applied = try XCTUnwrap(context.model.appliedCandidates[before.id])
        XCTAssertTrue(before.isScraped)
        let started = expectation(description: "Catalog cover started")
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL)
            started.fulfill()
            return .init(status: 200, data: Data(), stalls: true)
        }

        context.model.useCandidate(chosen, for: before.id, useAllMatchedInfo: true)
        await fulfillment(of: [started], timeout: 3)
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        let after = try XCTUnwrap(context.model.document(before.id))
        XCTAssertEqual(after.draft, before.draft)
        XCTAssertEqual(after.draftArtwork, before.draftArtwork)
        XCTAssertEqual(after.draftShazamAttribution, before.draftShazamAttribution)
        XCTAssertEqual(after.effectiveScrapeStatus, before.effectiveScrapeStatus,
                       "Cancelling a replacement match must keep the accepted match in its group")
        XCTAssertEqual(context.model.appliedCandidates[after.id]?.id, chosen.id)
        XCTAssertEqual(context.model.appliedCandidates[after.id], applied)
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, before.draft)
        XCTAssertEqual(persisted.documents.first?.draftArtwork, before.draftArtwork)
        XCTAssertEqual(persisted.documents.first?.isScraped, true)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testCancellingImmediateCatalogSelectionPersistsPendingManualEdits() async throws {
        let match = ShazamRecognitionResult(id: "121", title: "Shazam title", artist: "Shazam artist",
                                           appleMusicID: "456")
        let song = appleSong()
        let context = try await context(matches: [match], appleMusicProvider: { _ in song })
        defer { context.cleanUp() }
        context.model.identify([context.document.id])
        try await waitUntilIdle(context.model)
        XCTAssertEqual(context.model.candidates[context.document.id]?.count, 1)
        let chosen = try XCTUnwrap(context.model.candidates[context.document.id]?.first)
        let before = try XCTUnwrap(context.model.document(context.document.id))
        let started = expectation(description: "Catalog cover started before manual edits were persisted")
        ShazamFlowURLProtocol.handler = { request in
            XCTAssertEqual(request.url, song.artworkURL)
            started.fulfill()
            return .init(status: 200, data: Data(), stalls: true)
        }
        var manualDraft = before.draft
        manualDraft.title = "My unsaved title"
        manualDraft.album = "My unsaved album"
        manualDraft.year = "2005"

        // Keep both calls in the same MainActor turn, before the persistence debounce can run.
        context.model.updateDraft(manualDraft, for: before.id)
        context.model.useCandidate(chosen, for: before.id, useAllMatchedInfo: true)
        await fulfillment(of: [started], timeout: 3)
        let duringDownload = try await context.store.loadLibrary()
        XCTAssertEqual(duringDownload.documents.first?.draft, before.draft,
                       "This exercises cancellation while the manual edits are still only in memory")
        XCTAssertNotEqual(duringDownload.documents.first?.draft, manualDraft)

        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        let after = try XCTUnwrap(context.model.document(before.id))
        XCTAssertEqual(after.draft, manualDraft)
        XCTAssertEqual(after.draftArtwork, before.draftArtwork)
        XCTAssertEqual(after.draftShazamAttribution, before.draftShazamAttribution)
        XCTAssertNil(context.model.appliedCandidates[after.id])
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, manualDraft,
                       "Cancelling a selection must persist edits whose debounce was cancelled by begin()")
        XCTAssertEqual(persisted.documents.first?.draftArtwork, before.draftArtwork)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testUnavailableCatalogFieldsDoNotEraseExistingTags() async throws {
        let match = ShazamRecognitionResult(id: "116", title: "Shazam title", artist: "Shazam artist", appleMusicID: "456")
        let song = AppleMusicSongMetadata(id: "456", title: "Catalog title", artist: "Catalog artist",
                                          albumTitle: "Original album")
        let context = try await context(matches: [match], appleMusicProvider: { _ in song })
        defer { context.cleanUp() }
        context.model.identify([context.document.id], automaticallyApply: true)
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft.title, match.title)
        XCTAssertEqual(document.draft.albumArtist, context.document.original.albumArtist)
        XCTAssertEqual(document.draft.year, context.document.original.year)
        XCTAssertEqual(document.draft.trackNumber, context.document.original.trackNumber)
        XCTAssertEqual(document.draft.discNumber, context.document.original.discNumber)
        try await assertOriginalUntouched(context)
    }

    @MainActor
    func testCancellationDuringAppleMusicSupplementationKeepsPriorDraft() async throws {
        let match = ShazamRecognitionResult(id: "117", title: "Should not apply", artist: "Shazam artist", appleMusicID: "456")
        let started = expectation(description: "Apple Music lookup started")
        let context = try await context(matches: [match], appleMusicProvider: { _ in
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            return nil
        })
        defer { context.cleanUp() }
        var draft = context.document.draft
        draft.title = "My pending edit"
        context.model.updateDraft(draft, for: context.document.id)

        context.model.identify([context.document.id], automaticallyApply: true)
        await fulfillment(of: [started], timeout: 3)
        context.model.cancelOperation()
        try await waitUntilIdle(context.model)

        let document = try XCTUnwrap(context.model.document(context.document.id))
        XCTAssertEqual(document.draft, draft)
        XCTAssertEqual(document.draftArtwork, context.document.draftArtwork)
        XCTAssertNil(document.draftShazamAttribution)
        XCTAssertNil(context.model.appliedCandidates[document.id])
        let persisted = try await context.store.loadLibrary()
        XCTAssertEqual(persisted.documents.first?.draft, draft)
        XCTAssertTrue(ShazamFlowURLProtocol.requests.isEmpty)
        try await assertOriginalUntouched(context)
    }

    func testReleaseProtectionComparesNormalizedValuesAndKeepsTheWholeEdition() {
        let policy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: [.release])
        let original = AudioTags(album: "  Cafe\u{0301}   ALBUM", year: "2001", discNumber: "02")
        let equivalent = AudioTags(album: "Café\tAlbum", year: "2001", trackNumber: "7", discNumber: "2")
        XCTAssertEqual(policy.apply(equivalent, to: original).tags, equivalent)
        XCTAssertTrue(policy.apply(equivalent, to: original).retainedFields.isEmpty)
        for field in [TagField.album, .albumArtist, .year, .trackNumber, .discNumber] {
            var file = original
            var match = equivalent
            field.set("Original", in: &file)
            field.set("Different", in: &match)
            XCTAssertEqual(policy.apply(match, to: file).tags, file, field.label)
        }
    }

    func testGenreAndSongProtectionWorkIndependentlyAndOnlyForConflictingFields() {
        let original = AudioTags(title: "Song", artist: "Artist", genre: "Rock")
        let matched = AudioTags(title: "New title", artist: "New artist", genre: "Pop")
        let cases: [(Set<MetadataApplicationPolicy.Group>, AudioTags)] = [
            ([], matched),
            ([.genre], AudioTags(title: "New title", artist: "New artist", genre: "Rock")),
            ([.titleAndArtist], AudioTags(title: "Song", artist: "Artist", genre: "Pop")),
            ([.genre, .titleAndArtist], original)
        ]
        for (groups, expected) in cases {
            let policy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: groups)
            XCTAssertEqual(policy.apply(matched, to: original).tags, expected)
        }
        let policy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: Set(MetadataApplicationPolicy.Group.allCases))
        let partial = AudioTags(title: "Song", artist: "  ", genre: "\n")
        let result = policy.apply(matched, to: partial)
        XCTAssertEqual(result.retainedFields, [.title])
        XCTAssertEqual(result.tags, AudioTags(title: "Song", artist: "New artist", genre: "Pop"))
    }

    @MainActor
    func testMissingCandidateFieldsUseFileValuesAfterPreviousDraftEdits() async throws {
        let context = try await context(matches: [])
        defer { context.cleanUp() }
        let model = context.model
        let id = context.document.id
        let match = MetadataCandidate(id: "fingerprint", tags: AudioTags(title: "Matched", album: " \n"), detail: "")
        var previous = context.document.original
        previous.year = "Previous match"
        previous.album = "Edited album"
        model.updateDraft(previous, for: id)
        model.useCandidate(match, for: id)
        try await waitUntilIdle(model)
        var expected = context.document.original
        expected.title = "Matched"
        XCTAssertEqual(model.document(id)?.draft, expected)
        model.metadataApplicationPolicy = .init(mode: .keepSelected, protectedGroups: [.titleAndArtist])
        model.useCandidate(match, for: id)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(id)?.draft, context.document.original)
        XCTAssertEqual(model.appliedCandidates[id]?.retainedFields, [.title])
    }

    func testExistingAttributionWithoutExtendedMetadataStillDecodes() throws {
        let json = Data(#"{"title":"Song","artist":"Artist","appleMusicURL":"https://music.apple.com/us/song/456"}"#.utf8)
        let attribution = try JSONDecoder().decode(ShazamAttribution.self, from: json)
        XCTAssertEqual(attribution.title, "Song")
        XCTAssertNil(attribution.metadata)
        XCTAssertNil(attribution.appleMusicMetadata)
    }

    private func appleSong(id: String = "456") -> AppleMusicSongMetadata {
        var song = AppleMusicSongMetadata(id: id, title: "Catalog title", artist: "Catalog artist")
        song.albumTitle = "Catalog album"
        song.albumArtist = "Album artist"
        song.releaseDateText = "1998-04-05"
        song.trackNumber = 7
        song.discNumber = 2
        song.isrc = "USAAA2600001"
        song.artworkURL = URL(string: "https://is1-ssl.mzstatic.com/catalog-cover.png")
        return song
    }

    @MainActor
    private func context(matches: [ShazamRecognitionResult], provider: RecognitionProvider? = nil,
                         shazamProvider: MusicRecognitionService.ShazamProvider? = nil,
                         appleMusicProvider: @escaping @Sendable (String) async throws -> AppleMusicSongMetadata? = { _ in nil },
                         originalAttribution: ShazamAttribution? = nil,
                         originalAlbum: String = "Original album",
                         originalTags: AudioTags? = nil, hasOriginalCover: Bool = true) async throws -> Context {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShazamFlow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("song.m4a")
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: fixture, to: source)
        let codec = NativeMetadataCodec()
        try codec.write(originalTags ?? AudioTags(title: "Original title", artist: "Original artist", album: originalAlbum,
                                  albumArtist: "Original album artist", year: "2001", trackNumber: "3",
                                  discNumber: "2", genre: "Local genre"), to: source)
        if hasOriginalCover { try codec.writeArtwork(artwork(color: .red), to: source) }
        let store = AudioFileStore(codec: codec, storageDirectory: root.appendingPathComponent("State"))
        let imported = try await store.importFiles(from: [source])
        var document = try XCTUnwrap(imported.documents.first, imported.failures.joined(separator: "; "))
        document.originalShazamAttribution = originalAttribution
        document.draftShazamAttribution = originalAttribution
        try await store.persistLibrary(AudioLibrary(documents: [document], folders: []))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShazamFlowURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let recognize: MusicRecognitionService.ShazamProvider = shazamProvider ?? { _ in matches }
        let recognition = MusicRecognitionService(session: session, minimumAcoustIDInterval: 0, fingerprintProvider: { _ in
                XCTFail("Selecting Shazam must not run AcoustID fingerprinting")
                throw URLError(.unsupportedURL)
            }, shazamProvider: recognize, appleMusicProvider: appleMusicProvider)
        ShazamFlowURLProtocol.handler = { request in
            XCTFail("Unexpected network request: \(request.url?.host ?? "nil")")
            throw URLError(.unsupportedURL)
        }
        let suiteName = "MusTag.ShazamFlowTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let model = AppModel(pro: .unlockedForTests, fileStore: store, recognition: recognition, coverArt: CoverArtService(session: session),
                             recognitionProvider: provider, preferences: preferences)
        model.apiKey = ""
        await model.load()
        return Context(root: root, source: source, originalBytes: try Data(contentsOf: source), document: document,
                       store: store, session: session, preferences: preferences, suiteName: suiteName, model: model)
    }

    @MainActor
    private func batchContext(count: Int,
                              originalTags: AudioTags = AudioTags(title: "Original title", artist: "Original artist"),
                              shazamProvider: @escaping MusicRecognitionService.ShazamProvider)
        async throws -> (Context, [AudioDocument]) {
        let context = try await context(matches: [], shazamProvider: shazamProvider,
                                        originalTags: originalTags)
        var sources: [URL] = []
        for index in 1..<count {
            let source = context.root.appendingPathComponent("song-\(index).m4a")
            try FileManager.default.copyItem(at: context.source, to: source)
            sources.append(source)
        }
        let imported = try await context.store.importFiles(from: sources)
        XCTAssertTrue(imported.failures.isEmpty, imported.failures.joined(separator: "; "))
        let documents = [context.document] + imported.documents
        XCTAssertEqual(documents.count, count)
        context.model.documents = documents
        await context.model.persistNow()
        return (context, documents)
    }

    @MainActor
    private func waitForBatch(_ condition: () -> Bool, file: StaticString = #filePath,
                              line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else {
            XCTFail("Concurrent batch did not reach the expected state", file: file, line: line)
            throw URLError(.timedOut)
        }
    }

    @MainActor
    private func assertBatchFilesUntouched(_ context: Context, documents: [AudioDocument], stagedURLs: [URL],
                                           file: StaticString = #filePath, line: UInt = #line) async throws {
        for document in documents {
            XCTAssertEqual(try Data(contentsOf: document.url), context.originalBytes, file: file, line: line)
            if let source = document.sourceURL {
                XCTAssertEqual(try Data(contentsOf: source), context.originalBytes, file: file, line: line)
            }
        }
        for url in stagedURLs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path),
                           "Every completed or cancelled file must remove its temporary copy", file: file, line: line)
        }
        let backups = try await context.store.backups()
        XCTAssertTrue(backups.isEmpty, file: file, line: line)
    }

    @MainActor
    private func waitUntilIdle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(8)
        while model.isWorking, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard !model.isWorking else {
            model.cancelOperation()
            XCTFail("Shazam operation did not complete before the deadline")
            throw URLError(.timedOut)
        }
    }

    @MainActor
    private func assertOriginalUntouched(_ context: Context, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertEqual(try Data(contentsOf: context.source), context.originalBytes, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: context.document.url), context.originalBytes, file: file, line: line)
        let backups = try await context.store.backups()
        XCTAssertTrue(backups.isEmpty, "Recognition must not write a source file or create a backup", file: file, line: line)
    }

    private func artwork(color: UIColor) throws -> AudioArtwork {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return AudioArtwork(data: try XCTUnwrap(image.pngData()), mimeType: "image/png")
    }

    @MainActor
    private struct Context {
        let root: URL
        let source: URL
        let originalBytes: Data
        let document: AudioDocument
        let store: AudioFileStore
        let session: URLSession
        let preferences: UserDefaults
        let suiteName: String
        let model: AppModel

        func cleanUp() {
            model.cancelOperation()
            session.invalidateAndCancel()
            preferences.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
    }
}

/// Explicit releases make overlap and completion order deterministic without timing network requests.
@MainActor
private final class ShazamBatchGate {
    private var pending: [String: CheckedContinuation<[ShazamRecognitionResult], Error>] = [:]
    private(set) var started: [String] = []
    private(set) var stagedURLs: [URL] = []
    private(set) var cancelled: Set<String> = []
    private(set) var activeCount = 0
    private(set) var maximumActiveCount = 0

    func match(_ url: URL) async throws -> [ShazamRecognitionResult] {
        try Task.checkCancellation()
        let name = url.lastPathComponent
        started.append(name)
        stagedURLs.append(url)
        activeCount += 1
        maximumActiveCount = max(maximumActiveCount, activeCount)
        defer { activeCount -= 1 }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { pending[name] = $0 }
        }, onCancel: {
            Task { @MainActor in self.cancel(name) }
        })
    }

    func isPending(_ name: String) -> Bool {
        pending[name] != nil
    }

    func succeed(_ name: String, title: String? = nil, genres: [String] = []) {
        finish(name, result: .success([ShazamRecognitionResult(id: name, title: title ?? "Matched \(name)", artist: "Artist", genres: genres)]))
    }

    func finish(_ name: String, result: Result<[ShazamRecognitionResult], Error>) {
        guard let continuation = pending.removeValue(forKey: name) else {
            XCTFail("No pending recognition for \(name)")
            return
        }
        continuation.resume(with: result)
    }

    func cancelAll() {
        for name in Array(pending.keys) { cancel(name) }
    }

    private func cancel(_ name: String) {
        guard let continuation = pending.removeValue(forKey: name) else { return }
        cancelled.insert(name)
        continuation.resume(throwing: CancellationError())
    }
}

private final class ShazamFlowURLProtocol: URLProtocol {
    struct Response {
        var status: Int
        var data: Data
        var stalls = false
    }
    private static let lock = NSLock()
    private static var responseHandler: ((URLRequest) throws -> Response)?
    private static var recordedRequests: [URLRequest] = []
    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recordedRequests
    }
    static var handler: ((URLRequest) throws -> Response)? {
        get { lock.lock(); defer { lock.unlock() }; return responseHandler }
        set {
            lock.lock(); defer { lock.unlock() }
            responseHandler = newValue
            recordedRequests = []
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock()
            Self.recordedRequests.append(request)
            Self.lock.unlock()
            let result = try XCTUnwrap(Self.handler)(request)
            if result.stalls { return }
            let response = try XCTUnwrap(HTTPURLResponse(url: request.url!, statusCode: result.status,
                                                       httpVersion: "HTTP/1.1", headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}
