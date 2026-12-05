import XCTest
@testable import MusTag

final class ActiveTaskBannerTests: XCTestCase {
    func testDownloadStartsIndeterminateThenUsesBytesOrCompletedFiles() {
        var state = ActiveTaskBannerState(status: .working(.downloading), total: 4, receivedBytes: 0,
                                          items: [.init(id: "a", fileName: "A.dsf", phase: .downloading)])
        XCTAssertNil(state.progress)
        XCTAssertEqual(state.title, L10n.text("Downloading · 0/4", "正在下载 · 0/4"))
        XCTAssertEqual(state.subtitle, (state.bytesText ?? "") + L10n.text(" · 1 active", " · 1 个并行"))
        state.receivedBytes = 25
        XCTAssertNil(state.progress)
        state.expectedBytes = 100
        XCTAssertEqual(state.progress, 0.25)
        state.completed = 2
        state.expectedBytes = nil
        XCTAssertEqual(state.progress, 0.5)
        for phase in [ActiveTaskPhase.scanning, .checking, .verifying, .importing] {
            let busy = ActiveTaskBannerState(status: .working(phase), completed: 2, total: 4, receivedBytes: 100, expectedBytes: 100)
            XCTAssertNil(busy.progress)
        }
    }

    func testConcurrentSubtitleNamesOneFileAndCountsWorkersAcrossRecognitionPhases() {
        var state = ActiveTaskBannerState(status: .working(.identifying), total: 4, items: [
            .init(id: "a", fileName: "Just For You.dsf", phase: .readingMatch),
            .init(id: "b", fileName: "Second.dsf", phase: .downloadingCover),
            .init(id: "c", fileName: "Third.dsf", phase: .identifying)
        ])
        XCTAssertEqual(state.subtitle, L10n.text("Just For You.dsf and 2 more", "Just For You.dsf 等 3 个文件"))
        state.items.removeLast(2)
        XCTAssertEqual(state.subtitle, "Just For You.dsf")
    }

    func testOnlySuccessfulNonemptySummariesCanEdit() {
        for status in [ActiveTaskBannerState.Status.failed, .cancelled, .noAudio, .ready(0)] {
            let state = ActiveTaskBannerState(status: status)
            XCTAssertFalse(state.canEdit)
            XCTAssertTrue(state.isFinished)
        }
        let cancelled = ActiveTaskBannerState(status: .cancelled, completed: 1, total: 4)
        XCTAssertEqual(cancelled.detailProgress, 0.25)
        let ready = ActiveTaskBannerState(status: .ready(4), completed: 4, total: 4)
        XCTAssertEqual(ready.detailProgress, 1)
        XCTAssertTrue(ready.canEdit)
        XCTAssertFalse(ready.canShareSaved)
        XCTAssertEqual(ready.title, L10n.text("4 files ready", "4 个文件已就绪"))
    }

    func testSavedSummaryDistinguishesSingleAndBatchExportStates() {
        let single = ActiveTaskBannerState(status: .saved(1), completed: 1, total: 1, savedFileName: "Sunny Day")
        XCTAssertTrue(single.isFinished)
        XCTAssertFalse(single.canEdit)
        XCTAssertTrue(single.canShareSaved)
        XCTAssertTrue(single.isSingleSaved)
        XCTAssertEqual(single.savedCount, 1)
        XCTAssertEqual(single.title, L10n.text("Saved 1 track", "已保存 1 首"))
        XCTAssertEqual(single.subtitle, "Sunny Day")

        let batch = ActiveTaskBannerState(status: .saved(3), completed: 3, total: 3)
        XCTAssertTrue(batch.isFinished)
        XCTAssertTrue(batch.canShareSaved)
        XCTAssertFalse(batch.isSingleSaved)
        XCTAssertEqual(batch.savedCount, 3)
        XCTAssertEqual(batch.title, L10n.text("Saved 3 tracks", "已保存 3 首"))
        XCTAssertEqual(batch.subtitle, L10n.text("Ready to share", "可立即分享"))

        let partialFailure = ActiveTaskBannerState(status: .saved(2), completed: 2, total: 3, failures: ["bad.flac: failed"])
        XCTAssertEqual(partialFailure.subtitle, L10n.text("1 failed · tap for details", "1 项失败 · 轻点查看"))
    }
}
