import QuartzCore
import XCTest
@testable import MusTag

final class BackupHistoryIndexTests: XCTestCase {
    private func record(_ path: String) -> BackupRecord {
        BackupRecord(documentID: UUID(), originalURL: URL(fileURLWithPath: "/Music/" + path),
                     backupURL: URL(fileURLWithPath: "/backup"),
                     originalHash: "old", writtenHash: "new", backupHash: "archive", libraryRelativePath: path)
    }

    func testSearchUsesSeparateFieldsAndBothTagVersions() async throws {
        var jay = record("演出/Live/Café.FLAC")
        jay.writtenLibraryRelativePath = "演出/Live/renamed (2).FLAC"
        jay.originalTags = AudioTags(title: "Original", artist: "周杰伦", albumArtist: "Équipe", year: "2003")
        jay.writtenTags = AudioTags(title: "改名", album: "ＪＡＹ", trackNumber: "12/20", genre: "摇滚")
        var other = record("later.mp3")
        other.restored = true
        other.createdAt = jay.createdAt.addingTimeInterval(1)
        other.originalTags = AudioTags(title: "周", artist: "杰伦")
        let engine = BackupHistoryIndex()
        let basic = try await engine.basic(records: [jay, other], documents: [])
        let basicMatches = try await basic.matches(query: "周杰伦 FLAC", filter: .all)
        XCTAssertEqual(basicMatches.map(\.id), [jay.id])
        let enriched = try await engine.enriched(basic)
        let index = try XCTUnwrap(enriched)
        XCTAssertEqual(index.rows.map(\.id), [other.id, jay.id])
        XCTAssertEqual([index.count(.all), index.count(.pending), index.count(.restored)], [2, 1, 1])
        for query in ["  ORIGINAL  改名 ", "ＪＡＹ 2003", "zjl fLaC", "ZHOUJIELUN", "cafe equipe", "演出 12/20", "/Music/演出/Live/renamed (2).FLAC", "/Music/演出/Live/Café.FLAC",
                      "live yaogun", "jay\n2003", "zhoujielun"] {
            let result = try await index.matches(query: query, filter: .all)
            XCTAssertEqual(result.map(\.id), [jay.id], query)
        }
        let noCrossField = try await index.matches(query: "zjl", filter: .restored)
        XCTAssertTrue(noCrossField.isEmpty)
        let pending = try await index.matches(query: "", filter: .pending)
        let restored = try await index.matches(query: "", filter: .restored)
        XCTAssertEqual(pending.map(\.id), [jay.id])
        XCTAssertEqual(restored.map(\.id), [other.id])
        jay.restored = true
        let statusOnly = try await engine.basic(records: [jay, other], documents: [])
        let unnecessary = try await engine.enriched(statusOnly)
        XCTAssertNil(unnecessary, "Changing status must reuse both folded text and pinyin")
        XCTAssertEqual(statusOnly.count(.restored), 2)
    }

    func testLegacyAssociationsAndIncrementalInvalidation() async throws {
        let first = record("folder/01.mp3")
        var second = record("folder/child/../02.mp3")
        second.originalURL = URL(fileURLWithPath: "/old-container/02.mp3")
        var third = record("folder/unused/../03.mp3")
        third.libraryRelativePath = nil
        var docs = [first, second, third].enumerated().map { index, record in
            AudioDocument(id: index == 0 ? record.documentID : UUID(),
                          url: URL(fileURLWithPath: "/Music/folder/0\(index+1).mp3"),
                          original: AudioTags(artist: "旧歌手"), draft: AudioTags(title: "Draft"),
                          duration: 0, libraryRelativePath: "folder/0\(index+1).mp3")
        }
        let records = [first, second, third]
        let engine = BackupHistoryIndex()
        let basic = try await engine.basic(records: records, documents: docs)
        let full = try await engine.enriched(basic)
        let result = try await XCTUnwrap(full).matches(query: "jiugeshou draft", filter: .all)
        XCTAssertEqual(Set(result.map(\.id)), Set(records.map(\.id)))
        docs[1].original.artist = "新歌手"
        let updated = try await engine.basic(records: records, documents: docs)
        let cached = try await updated.matches(query: "jiugeshou", filter: .all)
        XCTAssertEqual(Set(cached.map(\.id)), [first.id, third.id])
        let next = try await engine.enriched(updated)
        let changed = try await XCTUnwrap(next).matches(query: "xingeshou", filter: .all)
        XCTAssertEqual(changed.map(\.id), [second.id])
    }

    func testPerformanceOnMixedHistory() async throws {
        var records = (0..<2400).map { index in
            var backup = record("Concerts/Disc \(index % 9)/Track-\(index).flac")
            backup.originalTags = AudioTags(title: "现场录音 \(index)", artist: "周杰伦", album: "Café", year: "2003")
            backup.writtenTags = AudioTags(title: "Live recording \(index)", artist: "Jay")
            backup.restored = index.isMultiple(of: 3)
            return backup
        }
        let engine = BackupHistoryIndex()
        let start = CACurrentMediaTime()
        let base = try await engine.basic(records: records, documents: [])
        let basicEnd = CACurrentMediaTime()
        let full = try await engine.enriched(base)
        let coldEnd = CACurrentMediaTime()
        let index = try XCTUnwrap(full)
        records[0].writtenTags?.genre = "民谣"
        let incremental = try await engine.basic(records: records, documents: [])
        let merged = try await engine.enriched(incremental)
        let updateEnd = CACurrentMediaTime()
        let genre = try await XCTUnwrap(merged).matches(query: "minyao", filter: .all)
        XCTAssertEqual(genre.map(\.id), [records[0].id])
        var times: [Double] = []
        for _ in 0..<8 {
            for term in ["j", "zj", "zjl flac", "jay 2003", "no match", "现场 42", "cafe"] {
                let start = CACurrentMediaTime()
                _ = try await index.matches(query: term, filter: .pending)
                times.append((CACurrentMediaTime() - start) * 1000)
            }
        }
        times.sort()
        let p95 = times[Int(Double(times.count - 1) * 0.95)]
        print(String(format: "BackupHistory 2400 records: basic %.2f ms, cold total %.2f ms, incremental %.2f ms, 56 queries median %.2f ms, p95 %.2f ms, max %.2f ms",
                     (basicEnd-start)*1000, (coldEnd-start)*1000, (updateEnd-coldEnd)*1000,
                     times[times.count/2], p95, times.last!))
        XCTAssertLessThan(p95, 50)
    }
}
