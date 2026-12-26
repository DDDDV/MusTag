import XCTest
@testable import MusTag

final class LRCLIBLyricsTests: XCTestCase {
    override func tearDown() {
        LRCLIBTestURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - LRC Parser & AudioLyrics

    func testLRCParserExpandsMultiTimestampsSortsStablyAndStripsEnhancedWordTags() {
        let raw = """
        [ar:Jay Chou]
        [ti:Sunny Day]
        [00:10.50][01:02.25] Chorus <00:10.80>line
        [00:05.00] First line
        [00:05.00] 翻译第一行
        [00:20.125]
        """
        let lines = LRCParser.parseSyncedLines(raw)
        XCTAssertEqual(lines, [
            LyricsLine(timeMilliseconds: 5_000, text: "First line"),
            LyricsLine(timeMilliseconds: 5_000, text: "翻译第一行"),
            LyricsLine(timeMilliseconds: 10_500, text: "Chorus line"),
            LyricsLine(timeMilliseconds: 20_125, text: ""),
            LyricsLine(timeMilliseconds: 62_250, text: "Chorus line")
        ])

        let formatted = LRCParser.formatLRC(from: lines)
        XCTAssertEqual(formatted, """
        [00:05.00] First line
        [00:05.00] 翻译第一行
        [00:10.50] Chorus line
        [00:20.125]
        [01:02.25] Chorus line
        """)
        XCTAssertEqual(LRCParser.parseSyncedLines(formatted), lines)
    }

    func testAudioLyricsDetectsSyncedVsPlainAndEnforcesSizeLimit() throws {
        let synced = try XCTUnwrap(AudioLyrics(text: "\r\n[00:01.00] Line 1\r\n[00:02.50] Line 2\r\n"))
        XCTAssertEqual(synced.kind, .synced)
        XCTAssertEqual(synced.text, "[00:01.00] Line 1\n[00:02.50] Line 2")
        XCTAssertEqual(synced.lineCount, 2)
        XCTAssertEqual(synced.plainText, "Line 1\nLine 2")

        let plain = try XCTUnwrap(AudioLyrics(text: "Line 1\nLine 2"))
        XCTAssertEqual(plain.kind, .plain)
        XCTAssertTrue(plain.syncedLines.isEmpty)

        XCTAssertNil(AudioLyrics(text: "   \n\t  "))
        XCTAssertNil(AudioLyrics(text: String(repeating: "a", count: AudioLyrics.maximumByteCount + 1)))
    }

    func testLRCParserAppliesOffsetHeaderAndDropsShadowingEmptySameTimestampLines() {
        let earlier = """
        [offset:+500]
        [00:00.20] Clamped to zero
        [00:10.50] Shifted earlier
        [00:10.50] 翻译同行保留
        [00:10.50]
        [00:15.00]
        [00:15.00]
        """
        XCTAssertEqual(LRCParser.parseSyncedLines(earlier), [
            LyricsLine(timeMilliseconds: 0, text: "Clamped to zero"),
            LyricsLine(timeMilliseconds: 10_000, text: "Shifted earlier"),
            LyricsLine(timeMilliseconds: 10_000, text: "翻译同行保留"),
            LyricsLine(timeMilliseconds: 14_500, text: "")
        ])

        let later = """
        [OFFSET: -750]
        [00:01.00] Delayed line
        """
        XCTAssertEqual(LRCParser.parseSyncedLines(later), [
            LyricsLine(timeMilliseconds: 1_750, text: "Delayed line")
        ])
    }

    func testLinesFromSYLTHandlesNewlinePrefixedLegacyTrailingAndSyllableFrames() {
        // 1. Standard ID3v2 `$0A`-prefixed line stream (what MusTag writes)
        let prefixed = [
            LyricsLine(timeMilliseconds: 1_200, text: "First line"),
            LyricsLine(timeMilliseconds: 5_500, text: "\n第二行"),
            LyricsLine(timeMilliseconds: 9_000, text: "\n"),
            LyricsLine(timeMilliseconds: 12_000, text: "\nThird line"),
            LyricsLine(timeMilliseconds: 15_000, text: "\n")
        ]
        XCTAssertEqual(LRCParser.linesFromSYLT(prefixed), [
            LyricsLine(timeMilliseconds: 1_200, text: "First line"),
            LyricsLine(timeMilliseconds: 5_500, text: "第二行"),
            LyricsLine(timeMilliseconds: 9_000, text: ""),
            LyricsLine(timeMilliseconds: 12_000, text: "Third line"),
            LyricsLine(timeMilliseconds: 15_000, text: "")
        ])

        // 2. Legacy newline-free line entries
        let legacy = [
            LyricsLine(timeMilliseconds: 1_000, text: "Line A"),
            LyricsLine(timeMilliseconds: 2_000, text: "Line B")
        ]
        XCTAssertEqual(LRCParser.linesFromSYLT(legacy), legacy)

        // 3. Trailing newline per line
        let trailing = [
            LyricsLine(timeMilliseconds: 1_000, text: "Line A\n"),
            LyricsLine(timeMilliseconds: 2_000, text: "Line B\n")
        ]
        XCTAssertEqual(LRCParser.linesFromSYLT(trailing), legacy)

        // 4. ID3v2 spec syllable stream with `$0A` starting the next line
        let syllables = [
            LyricsLine(timeMilliseconds: 1_000, text: "Strang"),
            LyricsLine(timeMilliseconds: 1_200, text: "ers"),
            LyricsLine(timeMilliseconds: 1_500, text: " in"),
            LyricsLine(timeMilliseconds: 1_800, text: " the"),
            LyricsLine(timeMilliseconds: 2_200, text: " night"),
            LyricsLine(timeMilliseconds: 3_000, text: "\nEx"),
            LyricsLine(timeMilliseconds: 3_400, text: "chang"),
            LyricsLine(timeMilliseconds: 3_600, text: "ing"),
            LyricsLine(timeMilliseconds: 3_800, text: " glan"),
            LyricsLine(timeMilliseconds: 4_000, text: "ces")
        ]
        XCTAssertEqual(LRCParser.linesFromSYLT(syllables), [
            LyricsLine(timeMilliseconds: 1_000, text: "Strangers in the night"),
            LyricsLine(timeMilliseconds: 3_000, text: "Exchanging glances")
        ])
    }

    // MARK: - LRCLIBService

    func testTwoLevelLookupExactThenDropsAlbumThenFallsBackToSearch() async throws {
        var paths: [String] = []
        LRCLIBTestURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "lrclib.net")
            XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.contains("MusTag") == true)
            let url = try XCTUnwrap(request.url)
            paths.append(url.path + "?" + (url.query ?? ""))
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let params = Dictionary(uniqueKeysWithValues: items.compactMap { i in i.value.map { (i.name, $0) } })

            if url.path == "/api/get" {
                return .init(status: 404, data: Data("{\"statusCode\":404}".utf8))
            }
            if url.path == "/api/search" {
                XCTAssertEqual(params["track_name"], "Sunny Day")
                XCTAssertEqual(params["artist_name"], "Jay Chou")
                return .init(status: 200, data: Data("""
                [
                  {"id":1,"trackName":"Sunny Day","artistName":"Jay Chou","albumName":"Other","duration":269.0,"instrumental":false,"plainLyrics":"Far","syncedLyrics":"[00:01.00] Far"},
                  {"id":2,"trackName":"Sunny Day","artistName":"Jay Chou","albumName":"Ye Hui Mei","duration":269.4,"instrumental":false,"plainLyrics":"Close","syncedLyrics":"[00:01.00] Close"}
                ]
                """.utf8))
            }
            XCTFail("Unexpected path \(url.path)")
            return .init(status: 500, data: Data())
        }

        let service = makeLRCLIBService()
        let result = try await service.lookup(
            LRCLIBQuery(title: "Sunny Day", artist: "Jay Chou", album: "Ye Hui Mei", duration: 269.2),
            syncedOnly: false
        )
        XCTAssertEqual(paths.count, 3, "Must try /api/get with album, /api/get without album, then /api/search")
        XCTAssertTrue(paths[0].hasPrefix("/api/get?"))
        XCTAssertTrue(paths[0].contains("album_name=Ye%20Hui%20Mei"))
        XCTAssertTrue(paths[1].hasPrefix("/api/get?"))
        XCTAssertFalse(paths[1].contains("album_name="))
        XCTAssertTrue(paths[2].hasPrefix("/api/search?"))

        guard case .matched(let lyrics, let record) = result else {
            return XCTFail("Expected matched result, got \(result)")
        }
        XCTAssertEqual(record.id, 2)
        XCTAssertEqual(lyrics.kind, .synced)
        XCTAssertEqual(lyrics.text, "[00:01.00] Close")
    }

    func testLookupHandlesInstrumentalPlainFallbackSyncedOnlyAndAmbiguity() async throws {
        let service = makeLRCLIBService()

        // 1. Instrumental
        LRCLIBTestURLProtocol.handler = { _ in
            .init(status: 200, data: Data("""
            {"id":10,"trackName":"Nocturne","artistName":"Chopin","albumName":"Nocturnes","duration":240,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}
            """.utf8))
        }
        let inst = try await service.lookup(LRCLIBQuery(title: "Nocturne", artist: "Chopin", duration: 240))
        if case .instrumental(let record) = inst { XCTAssertEqual(record.id, 10) }
        else { XCTFail("Expected instrumental") }

        // 2. Plain-only fallback vs syncedOnly
        LRCLIBTestURLProtocol.handler = { _ in
            .init(status: 200, data: Data("""
            {"id":11,"trackName":"Folk","artistName":"Singer","albumName":null,"duration":180,"instrumental":false,"plainLyrics":"Line A\\nLine B","syncedLyrics":null}
            """.utf8))
        }
        let plainAllowed = try await service.lookup(LRCLIBQuery(title: "Folk", artist: "Singer", duration: 180), syncedOnly: false)
        if case .matched(let lyrics, _) = plainAllowed { XCTAssertEqual(lyrics.kind, .plain) }
        else { XCTFail("Expected plain fallback") }

        let syncedRequired = try await service.lookup(LRCLIBQuery(title: "Folk", artist: "Singer", duration: 180), syncedOnly: true)
        if case .plainOnlySkipped(let record) = syncedRequired { XCTAssertEqual(record.id, 11) }
        else { XCTFail("Expected plainOnlySkipped") }

        // 3. Ambiguous /api/search results with different synced text & tied duration
        LRCLIBTestURLProtocol.handler = { request in
            if request.url?.path == "/api/get" {
                return .init(status: 404, data: Data())
            }
            return .init(status: 200, data: Data("""
            [
              {"id":21,"trackName":"Echo","artistName":"Band","albumName":"LP","duration":200.0,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:01.00] Version A"},
              {"id":22,"trackName":"Echo","artistName":"Band","albumName":"LP","duration":200.5,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:01.00] Version B"}
            ]
            """.utf8))
        }
        let ambiguous = try await service.lookup(LRCLIBQuery(title: "Echo", artist: "Band", album: "LP", duration: 200.2))
        if case .ambiguous(let records) = ambiguous {
            XCTAssertEqual(records.map(\.id), [21, 22])
        } else {
            XCTFail("Expected ambiguous result, got \(ambiguous)")
        }

        // 4. Out-of-tolerance duration rejected
        LRCLIBTestURLProtocol.handler = { request in
            if request.url?.path == "/api/get" { return .init(status: 404, data: Data()) }
            return .init(status: 200, data: Data("""
            [{"id":31,"trackName":"Echo","artistName":"Band","albumName":"LP","duration":215.0,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:01.00] Extended"}]
            """.utf8))
        }
        let tooFar = try await service.lookup(LRCLIBQuery(title: "Echo", artist: "Band", duration: 200.0))
        XCTAssertEqual(tooFar, .notFound)
    }

    func testLRCLIBRedirectDelegateAndRetryOn429() async throws {
        XCTAssertTrue(LRCLIBRedirectDelegate.allows(URL(string: "https://lrclib.net/api/get")))
        for rejected in [
            "http://lrclib.net/api/get",
            "https://evil.example/api/get",
            "https://lrclib.net.evil.example/api/get",
            "https://user:pass@lrclib.net/api/get",
            "https://lrclib.net:8443/api/get"
        ] {
            XCTAssertFalse(LRCLIBRedirectDelegate.allows(URL(string: rejected)), rejected)
        }

        var attempts = 0
        LRCLIBTestURLProtocol.handler = { _ in
            attempts += 1
            if attempts == 1 {
                return .init(status: 429, headers: ["Retry-After": "1"], data: Data())
            }
            return .init(status: 200, data: Data("""
            {"id":55,"trackName":"Retry","artistName":"Artist","duration":100,"instrumental":false,"plainLyrics":"OK","syncedLyrics":"[00:01.00] OK"}
            """.utf8))
        }
        let service = makeLRCLIBService()
        let result = try await service.lookup(LRCLIBQuery(title: "Retry", artist: "Artist", duration: 100))
        XCTAssertEqual(attempts, 2)
        if case .matched(let lyrics, _) = result { XCTAssertEqual(lyrics.text, "[00:01.00] OK") }
        else { XCTFail("Expected match after retry") }
    }

    // MARK: - Policy & Scope

    func testLyricsProtectionPolicyAndLegacyDecoding() throws {
        // Legacy JSON without `upgradePlainLyricsWithSynced` must default to true.
        let legacyJSON = Data("""
        {"mode":"keepSelected","protectedGroups":["release","lyrics"]}
        """.utf8)
        let decoded = try JSONDecoder().decode(MetadataApplicationPolicy.self, from: legacyJSON)
        XCTAssertTrue(decoded.protects(.lyrics))
        XCTAssertTrue(decoded.upgradePlainLyricsWithSynced)

        let plain = try XCTUnwrap(AudioLyrics(text: "Plain original"))
        let synced = try XCTUnwrap(AudioLyrics(text: "[00:01.00] Synced incoming"))
        let syncedOther = try XCTUnwrap(AudioLyrics(text: "[00:02.00] Different synced"))

        XCTAssertTrue(decoded.shouldApply(lyrics: plain, over: nil))
        XCTAssertTrue(decoded.shouldApply(lyrics: synced, over: plain), "Default upgrade allows synced over plain")
        XCTAssertFalse(decoded.shouldApply(lyrics: syncedOther, over: synced), "Protected synced lyrics must be kept")
        XCTAssertFalse(decoded.shouldApply(lyrics: plain, over: synced), "Plain must never downgrade protected synced")

        var strict = decoded
        strict.upgradePlainLyricsWithSynced = false
        XCTAssertFalse(strict.shouldApply(lyrics: synced, over: plain), "Strict protection keeps original plain lyrics")
        XCTAssertFalse(strict.needsLyricsFetch(for: LyricsReference(plain), scope: .missingOnly))
        XCTAssertTrue(decoded.needsLyricsFetch(for: LyricsReference(plain), scope: .missingOnly))
        XCTAssertFalse(decoded.needsLyricsFetch(for: LyricsReference(synced), scope: .missingOnly))
        XCTAssertTrue(strict.needsLyricsFetch(for: LyricsReference(synced), scope: .all))
    }

    // MARK: - End-to-End 10-Format Save, Audio Payload Verification, Undo & GC

    func testSaveVerifyAndByteExactRestoreLyricsAcrossAllTenFormats() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-LyricsFormats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let synced = try XCTUnwrap(AudioLyrics(text: "[00:00.50] First line\n[00:01.20] 第二行"))
        let syncedRef = try await store.storeLyrics(synced)
        let bundle = Bundle(for: Self.self)

        for ext in ["mp3", "flac", "m4a", "wav", "aiff", "dsf", "ogg", "opus", "wv", "ape"] {
            let fixture = try XCTUnwrap(bundle.url(forResource: "sample", withExtension: ext, subdirectory: "Fixtures"), ext)
            let source = root.appendingPathComponent("track-\(ext).\(ext)")
            try FileManager.default.copyItem(at: fixture, to: source)
            let originalBytes = try Data(contentsOf: source)

            let imported = try await store.importFiles(from: [source])
            XCTAssertTrue(imported.failures.isEmpty, "\(ext): \(imported.failures)")
            var doc = try XCTUnwrap(imported.documents.first, ext)
            XCTAssertNil(doc.originalLyrics, ext)
            XCTAssertFalse(doc.hasChanges, ext)

            // Save lyrics-only edit
            doc.draftLyrics = syncedRef
            XCTAssertTrue(doc.hasLyricsChanges, ext)
            XCTAssertTrue(doc.hasChanges, ext)
            let (saved, backup) = try await store.save(doc)
            XCTAssertEqual(saved.originalLyrics, syncedRef, ext)
            XCTAssertEqual(saved.draftLyrics, syncedRef, ext)
            XCTAssertEqual(backup.writtenLyrics, syncedRef, ext)
            XCTAssertNil(backup.originalLyrics, ext)

            let snapshot = try NativeMetadataCodec().read(from: saved.url)
            XCTAssertEqual(snapshot.lyrics, synced, ext)
            if ["mp3", "wav", "aiff", "dsf"].contains(ext) {
                XCTAssertTrue(snapshot.hasID3v2SyncedLyricsFrame, "\(ext) must have SYLT frame")
            }

            // Preview restore shows lyrics comparison
            let preview = try await store.previewRestore(backup)
            XCTAssertEqual(preview.state, .ready, ext)
            XCTAssertTrue(preview.lyricsChanged, ext)
            XCTAssertEqual(preview.currentLyrics, synced, ext)
            XCTAssertNil(preview.restoredLyrics, ext)

            // Restore recovers exact original file bytes
            let restored = try await store.restore(backup)
            XCTAssertNil(restored.originalLyrics, ext)
            XCTAssertEqual(try Data(contentsOf: restored.url), originalBytes, "\(ext) undo must be byte-exact")
        }

        // Verify storage usage measures stored lyrics & GC sweeps unused blobs
        let usageBefore = await store.storageUsage()
        XCTAssertGreaterThan(usageBefore.lyrics ?? 0, 0)
        try await store.persistLibrary(AudioLibrary(documents: [], folders: []), collectArtwork: true)
        let usageAfter = await store.storageUsage()
        XCTAssertEqual(usageAfter.lyrics, 0)
    }

    func testMP3SYLTBytesIncludeID3v2NewlineDelimitersAndApplyOffset() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-SYLTBytes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let url = root.appendingPathComponent("sylt-spec.mp3")
        try FileManager.default.copyItem(at: fixture, to: url)

        let lrc = try XCTUnwrap(AudioLyrics(text: """
        [offset:+500]
        [00:02.00] First line
        [00:05.50] 第二行
        [00:05.50]
        [00:09.00]
        """))
        try NativeMetadataCodec().writeLyrics(lrc, to: url)

        let data = try Data(contentsOf: url)
        XCTAssertEqual(String(data: data.prefix(3), encoding: .ascii), "ID3")
        let majorVersion = data[3]
        let tagSize = (Int(data[6] & 0x7F) << 21) | (Int(data[7] & 0x7F) << 14)
            | (Int(data[8] & 0x7F) << 7) | Int(data[9] & 0x7F)
        let tagEnd = min(data.count, 10 + tagSize)
        var offset = 10
        var syltPayload: Data?
        while offset + 10 <= tagEnd, data[offset] != 0 {
            let id = String(data: data.subdata(in: offset..<(offset + 4)), encoding: .ascii)
            let frameSize: Int
            if majorVersion == 4 {
                frameSize = (Int(data[offset + 4] & 0x7F) << 21) | (Int(data[offset + 5] & 0x7F) << 14)
                    | (Int(data[offset + 6] & 0x7F) << 7) | Int(data[offset + 7] & 0x7F)
            } else {
                frameSize = (Int(data[offset + 4]) << 24) | (Int(data[offset + 5]) << 16)
                    | (Int(data[offset + 6]) << 8) | Int(data[offset + 7])
            }
            if id == "SYLT" {
                syltPayload = data.subdata(in: (offset + 10)..<(offset + 10 + frameSize))
                break
            }
            offset += 10 + frameSize
        }

        let payload = try XCTUnwrap(syltPayload)
        XCTAssertEqual(payload[0], 3, "ID3v2.4 SYLT must use UTF-8 encoding (0x03)")
        XCTAssertEqual(String(data: payload.subdata(in: 1..<4), encoding: .ascii), "und")
        XCTAssertEqual(payload[4], 2, "Timestamp format must be absolute milliseconds (0x02)")
        XCTAssertEqual(payload[5], 1, "Content type must be lyrics (0x01)")
        XCTAssertEqual(payload[6], 0, "Empty descriptor terminated by single NUL")

        var cursor = 7
        var decoded: [(UInt32, String)] = []
        while cursor < payload.count {
            let nul = try XCTUnwrap(payload[cursor...].firstIndex(of: 0))
            let text = try XCTUnwrap(String(data: payload.subdata(in: cursor..<nul), encoding: .utf8))
            let tsStart = nul + 1
            XCTAssertLessThanOrEqual(tsStart + 4, payload.count)
            let ts = (UInt32(payload[tsStart]) << 24) | (UInt32(payload[tsStart + 1]) << 16)
                | (UInt32(payload[tsStart + 2]) << 8) | UInt32(payload[tsStart + 3])
            decoded.append((ts, text))
            cursor = tsStart + 4
        }
        XCTAssertEqual(cursor, payload.count)
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(decoded[0].0, 1_500)
        XCTAssertEqual(decoded[0].1, "First line")
        XCTAssertEqual(decoded[1].0, 5_000)
        XCTAssertEqual(decoded[1].1, "\n第二行")
        XCTAssertEqual(decoded[2].0, 8_500)
        XCTAssertEqual(decoded[2].1, "\n")
    }

    // MARK: - AppModel Flows (Linked Auto-Match, Standalone Fetch, Review)

    @MainActor
    func testAppModelLinkedAutoMatchAndStandaloneLyricsFetchAndReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-LyricsFlow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let songA = root.appendingPathComponent("song-a.mp3")
        let songB = root.appendingPathComponent("song-b.mp3")
        try FileManager.default.copyItem(at: fixture, to: songA)
        try FileManager.default.copyItem(at: fixture, to: songB)
        try NativeMetadataCodec().write(AudioTags(title: "Alpha", artist: "Artist A", album: "Album A"), to: songA)
        try NativeMetadataCodec().write(AudioTags(title: "", artist: ""), to: songB)

        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let imported = try await store.importFiles(from: [songA, songB])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: []))

        let suiteName = "MusTag.LRCLIBLyricsTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }

        LRCLIBTestURLProtocol.handler = { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let params = Dictionary(uniqueKeysWithValues: items.compactMap { i in i.value.map { (i.name, $0) } })
            let track = params["track_name"] ?? ""
            return .init(status: 200, data: Data("""
            {"id":101,"trackName":"\(track)","artistName":"Artist A","albumName":"Album A","duration":1,"instrumental":false,"plainLyrics":"Hello","syncedLyrics":"[00:00.50] Hello \(track)"}
            """.utf8))
        }

        let recognition = MusicRecognitionService(
            shazamProvider: { _ in
                [ShazamRecognitionResult(id: "shaz-1", title: "Matched Song", artist: "Matched Artist", genres: ["Pop"])]
            },
            appleMusicProvider: { _ in nil }
        )
        let model = AppModel(
            pro: .unlockedForTests, fileStore: store,
            recognition: recognition,
            lyricsService: makeLRCLIBService(),
            recognitionProvider: .shazamKit,
            preferences: preferences
        )
        await model.load()
        XCTAssertTrue(model.lyricsSettings.autoFetchDuringMatch)

        // 1. Standalone batch fetch lyrics: songA gets synced lyrics, songB skipped (missing title/artist).
        let docA = try XCTUnwrap(model.documents.first { $0.fileName == "song-a.mp3" })
        let docB = try XCTUnwrap(model.documents.first { $0.fileName == "song-b.mp3" })
        model.fetchLyrics(Set(model.documents.map(\.id)), respectScrapeScope: true)
        try await waitUntilIdle(model)

        let updatedA = try XCTUnwrap(model.document(docA.id))
        XCTAssertEqual(updatedA.draftLyrics?.kind, .synced)
        XCTAssertTrue(updatedA.hasLyricsChanges)
        XCTAssertNil(model.document(docB.id)?.draftLyrics)
        XCTAssertTrue(model.notice?.contains("1") == true)

        // 2. ReviewSnapshot recognizes lyrics-only change and supports lyrics filter + revert.
        let snapshot = ReviewSnapshot(documents: model.documents, targetIDs: [docA.id])
        XCTAssertEqual(snapshot.summary.fileCount, 1)
        XCTAssertEqual(snapshot.summary.lyricsChangeCount, 1)
        XCTAssertEqual(snapshot.items.first?.lyricsDiff?.kind, .added)
        XCTAssertEqual(snapshot.count(for: .lyrics, excludedIDs: []), 1)

        // 3. Second standalone fetch with ScrapeScope.missingOnly skips songA because synced lyrics already exist.
        model.fetchLyrics([docA.id], respectScrapeScope: true)
        XCTAssertFalse(model.isWorking, "Already-synced track should be skipped immediately under missingOnly")

        // 4. Shazam auto-match on songB triggers linked LRCLIB fetch automatically!
        model.identify([docB.id], automaticallyApply: true, respectScrapeScope: true)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.matchBatch?.addedLyrics, 1)
        XCTAssertEqual(model.matchBatch?.recent.first?.addedLyrics, true)
        XCTAssertEqual(model.matchBatch?.addedCovers, 0)
        XCTAssertEqual(model.matchBatch?.changedIDs, [docB.id])
        let updatedB = try XCTUnwrap(model.document(docB.id))
        XCTAssertEqual(updatedB.draft.title, "Matched Song")
        XCTAssertEqual(updatedB.draftLyrics?.kind, .synced)

        // 5. Reverting lyrics clears lyrics draft cleanly.
        model.resetLyrics(for: docA.id)
        XCTAssertFalse(try XCTUnwrap(model.document(docA.id)).hasChanges)
    }

    @MainActor
    func testLRCLIBFailureDoesNotBlockShazamTagsAndProtectionRuleAllowsOneTapOverride() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-LyricsProtect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "m4a", subdirectory: "Fixtures"))
        let song = root.appendingPathComponent("protected.m4a")
        try FileManager.default.copyItem(at: fixture, to: song)
        let originalSynced = try XCTUnwrap(AudioLyrics(text: "[00:01.00] Keep me"))
        try NativeMetadataCodec().write(AudioTags(title: "Keep", artist: "Artist"), to: song)
        try NativeMetadataCodec().writeLyrics(originalSynced, to: song)

        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root.appendingPathComponent("State"))
        let imported = try await store.importFiles(from: [song])
        try await store.persistLibrary(AudioLibrary(documents: imported.documents, folders: []))

        let suiteName = "MusTag.LRCLIBProtectTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            fileStore: store,
            recognition: MusicRecognitionService(
                shazamProvider: { _ in [ShazamRecognitionResult(id: "s1", title: "New Title", artist: "Artist")] },
                appleMusicProvider: { _ in nil }
            ),
            lyricsService: makeLRCLIBService(),
            recognitionProvider: .shazamKit,
            preferences: preferences
        )
        await model.load()
        let id = try XCTUnwrap(model.documents.first?.id)

        // Protect lyrics -> incoming synced lyrics retained, one-tap override works.
        model.metadataApplicationPolicy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: [.lyrics])
        LRCLIBTestURLProtocol.handler = { _ in
            .init(status: 200, data: Data("""
            {"id":202,"trackName":"Keep","artistName":"Artist","duration":1,"instrumental":false,"plainLyrics":"New","syncedLyrics":"[00:02.00] Incoming synced"}
            """.utf8))
        }
        model.fetchLyrics([id], respectScrapeScope: false)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(id)?.draftLyrics, LyricsReference(originalSynced))
        XCTAssertNotNil(model.retainedLyricsOffers[id])

        model.applyRetainedLyrics(for: id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNotEqual(model.document(id)?.draftLyrics, LyricsReference(originalSynced))
        XCTAssertNil(model.retainedLyricsOffers[id])

        // LRCLIB HTTP 500 failure must still apply Shazam tags.
        model.discardChanges(for: id)
        model.metadataApplicationPolicy = MetadataApplicationPolicy(mode: .preferMatch)
        LRCLIBTestURLProtocol.handler = { _ in .init(status: 500, data: Data()) }
        model.identify([id], automaticallyApply: true)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(id)?.draft.title, "New Title")
        XCTAssertEqual(model.document(id)?.draftLyrics, LyricsReference(originalSynced))
    }

    @MainActor
    func testManualDraftSurvivesTagOnlyMatch() async throws {
        let doc = AudioDocument(url: URL(fileURLWithPath: "/tmp/track.mp3"), original: AudioTags(), draft: AudioTags(), duration: 180)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: root)
        let suite = "LyricsTests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = AppModel(fileStore: store, lyricsService: makeLRCLIBService(), preferences: preferences)
        await model.load()
        model.documents = [doc]
        model.lyricsSettings.autoFetchDuringMatch = false
        let manual = try XCTUnwrap(AudioLyrics(text: "Manually edited lyrics"))
        try await model.updateDraftLyrics(manual, for: doc.id)
        XCTAssertEqual(model.document(doc.id)?.draftLyrics, LyricsReference(manual))
        let match = MetadataCandidate(id: "A", tags: AudioTags(title: "New title"), detail: "")
        model.useCandidate(match, for: doc.id)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.document(doc.id)?.draftLyrics, LyricsReference(manual), "Tag-only match discarded the manual lyrics")
    }

    @MainActor
    func testExistingSchemaOneLyricsProtection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let url = root.appendingPathComponent("song.mp3")
        try FileManager.default.copyItem(at: fixture, to: url)
        let codec = NativeMetadataCodec()
        try codec.write(AudioTags(title: "Song", artist: "Artist"), to: url)
        let original = try XCTUnwrap(AudioLyrics(text: "[00:01.00] Original lyrics"))
        try codec.writeLyrics(original, to: url)
        let store = AudioFileStore(codec: codec, storageDirectory: root.appendingPathComponent("State"))
        let imported = try await store.importFiles(from: [url])
        var doc = try XCTUnwrap(imported.documents.first)
        // Pre-2171c91 schema-1 rows contain neither optional key.
        doc.lyricsIndexed = nil
        doc.originalLyrics = nil
        doc.draftLyrics = nil
        try await store.persistLibrary(AudioLibrary(documents: [doc], folders: []))
        let suite = "LyricsTests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = AppModel(fileStore: store, lyricsService: makeLRCLIBService(), preferences: preferences)
        await model.load()
        model.metadataApplicationPolicy = .init(mode: .keepSelected, protectedGroups: [.lyrics], upgradePlainLyricsWithSynced: false)
        LRCLIBTestURLProtocol.handler = { _ in
            .init(status: 200, data: Data(#"{"id":1,"trackName":"Song","artistName":"Artist","syncedLyrics":"[00:03.00] Replacement lyrics"}"#.utf8))
        }
        XCTAssertEqual(try codec.read(from: doc.url).lyrics, original)
        model.fetchLyrics([doc.id], respectScrapeScope: true)
        try await waitUntilIdle(model)
        let updated = try XCTUnwrap(model.document(doc.id))
        XCTAssertEqual(updated.originalLyrics, LyricsReference(original))
        guard updated.hasLyricsChanges else { return }
        let (written, _) = try await store.save(updated)
        XCTAssertEqual(try codec.read(from: written.url).lyrics?.text, original.text, "Protected embedded lyrics were replaced")
    }

    func testThreeWayLyricAmbiguity() {
        let records = ["A", "A", "B"].enumerated().map { i, lyric in
            LRCLIBRecord(id: i + 1, trackName: "Song", artistName: "Artist", albumName: "Album", duration: 180, syncedLyrics: "[00:01.00] " + lyric)
        }
        let query = LRCLIBQuery(title: "Song", artist: "Artist", album: "Album", duration: 180)
        let result = LRCLIBService.selectAutomaticMatch(from: records, for: query, syncedOnly: false)
        guard case .ambiguous(let candidates) = result else { return XCTFail("Expected all three versions to be reported") }
        XCTAssertEqual(candidates.map(\.id), [1, 2, 3])
    }

    func testFormEncodedPlus() async throws {
        LRCLIBTestURLProtocol.handler = { request in
            let query = try XCTUnwrap(request.url?.query)
            XCTAssertEqual(query, "q=A%2BB")
            return .init(status: 200, data: Data("[]".utf8))
        }
        _ = try await makeLRCLIBService().search(keyword: "A+B")
    }

    func testOversizedLyricsResponsesWithAndWithoutLengthAreRejected() async {
        for length in [String(LRCLIBService.maximumResponseBytes + 1), nil] {
            LRCLIBTestURLProtocol.handler = { _ in
                .init(status: 200, headers: length.map { ["Content-Length": $0] } ?? [:],
                      data: length == nil ? Data(repeating: 65, count: LRCLIBService.maximumResponseBytes + 1) : Data("[]".utf8))
            }
            do {
                _ = try await makeLRCLIBService().search(keyword: "Song")
                XCTFail("Expected the response size limit to apply")
            } catch {
                XCTAssertEqual(error.localizedDescription, L10n.text("The LRCLIB response was too large.", "LRCLIB 返回的数据过大。"))
            }
        }
    }

    func testLongTrackFallsBackToSearch() async throws {
        let calls = RecordedLyricsRequests()
        LRCLIBTestURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            calls.record(url)
            if url.path == "/api/search" { return .init(status: 200, data: Data("[]".utf8)) }
            return .init(status: 400, data: Data("duration: must be between 1 and 3600".utf8))
        }
        _ = try await makeLRCLIBService().lookup(.init(title: "Live recording", artist: "Artist", duration: 3601))
        XCTAssertTrue(calls.urls.contains { $0.path == "/api/search" }, "Only requested " + calls.urls.map(\.absoluteString).joined(separator: ","))
    }

    func testHonorRetryAfter() async throws {
        let calls = RecordedLyricsRequests()
        LRCLIBTestURLProtocol.handler = { req in
            calls.record(try XCTUnwrap(req.url))
            if calls.urls.count == 1 { return .init(status: 429, headers: ["Retry-After": "11"], data: Data()) }
            return .init(status: 200, data: Data("[]".utf8))
        }
        let start = ProcessInfo.processInfo.systemUptime
        _ = try await makeLRCLIBService().search(keyword: "Song")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertGreaterThanOrEqual(elapsed, 11, "Retried early")
    }

    func testProtectPlainLyricLineBreaks() throws {
        let original = try XCTUnwrap(AudioLyrics(text: "First verse\nSecond verse"))
        let incoming = try XCTUnwrap(AudioLyrics(text: "First verse Second verse"))
        let policy = MetadataApplicationPolicy(mode: .keepSelected, protectedGroups: [.lyrics], upgradePlainLyricsWithSynced: false)
        XCTAssertFalse(policy.shouldApply(lyrics: incoming, over: original), "A one-line replacement is accepted over protected two-line lyrics")
    }

    // MARK: - Helpers

    private func makeLRCLIBService() -> LRCLIBService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LRCLIBTestURLProtocol.self]
        return LRCLIBService(session: URLSession(configuration: config), minimumRequestInterval: 0)
    }

    @MainActor
    private func waitUntilIdle(_ model: AppModel, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while model.isWorking {
            if Date() > deadline { XCTFail("Timed out waiting for AppModel"); return }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}

private final class LRCLIBTestURLProtocol: URLProtocol {
    struct StubResponse {
        var status: Int
        var headers: [String: String] = [:]
        var data: Data
    }

    nonisolated(unsafe) static var handler: ((URLRequest) throws -> StubResponse)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class RecordedLyricsRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    var urls: [URL] { lock.withLock { recorded } }
    func record(_ url: URL) { lock.withLock { recorded.append(url) } }
}
