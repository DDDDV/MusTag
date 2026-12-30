import Security
import XCTest
import MusicKit
@testable import MusTag

final class MusicRecognitionTests: XCTestCase {
    func testShazamFailureRemovesStagedFile() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
        try Data("local audio".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let captured = ShazamStagedFile()
        let service = MusicRecognitionService(shazamProvider: { staged in
            await captured.record(staged)
            throw CancellationError()
        })
        do {
            _ = try await service.identify(url: source)
            XCTFail("Expected cancellation")
        } catch is CancellationError { }
        let staged = await captured.url
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staged).deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testOnlyOneDistinctShazamSongIsAutomaticallySelected() {
        let first = MetadataCandidate(id: "shazam:first", tags: AudioTags(title: "First"), detail: "")
        let second = MetadataCandidate(id: "shazam:second", tags: AudioTags(title: "Second"), detail: "")
        guard case .noMatch = MusicRecognitionService.automaticMatch(from: []) else {
            return XCTFail("No results must leave the draft alone")
        }
        guard case .selected(let selected) = MusicRecognitionService.automaticMatch(from: [first, first]) else {
            return XCTFail("A repeated identity is a single choice")
        }
        XCTAssertEqual(selected.id, first.id)
        guard case .ambiguous = MusicRecognitionService.automaticMatch(from: [first, second]) else {
            return XCTFail("Different Shazam songs require manual selection")
        }
    }

    func testGenresUseChineseNamesForEnglishProviderValues() {
        XCTAssertEqual(
            GenreLocalization.localized(["pop", "Mandopop", "MUSIC", "Rock", "Jazz", "R&B/Soul"], isChinese: true),
            "流行; 国语流行; 音乐; 摇滚; 爵士; R&B/灵魂乐")
    }

    func testGenresUseEnglishNamesForSimplifiedAndTraditionalChineseProviderValues() {
        for genres in [["国语流行", "音乐", "国际流行"], ["國語流行", "音樂", "國際流行"]] {
            XCTAssertEqual(GenreLocalization.localized(genres, isChinese: false), "Mandopop; Music; Pop")
        }
    }

    func testGenreAliasesDeduplicateWithoutChangingProviderOrder() {
        let genres = [" Jazz ", "pop", "国际流行", "流行", "POP", "Mandopop", "國語流行", "爵士"]
        XCTAssertEqual(GenreLocalization.localized(genres, isChinese: true), "爵士; 流行; 国语流行")
        XCTAssertEqual(GenreLocalization.localized(genres, isChinese: false), "Jazz; Pop; Mandopop")
    }

    func testUnknownGenresKeepTheirOriginalTextInBothLanguages() {
        let genres = ["  Future Garage  ", "地方曲风", "R&B/Soul"]
        XCTAssertEqual(GenreLocalization.localized(genres, isChinese: true), "Future Garage; 地方曲风; R&B/灵魂乐")
        XCTAssertEqual(GenreLocalization.localized(genres, isChinese: false), "Future Garage; 地方曲风; R&B/Soul")
    }

    func testGenreLocalizationOmitsEmptyValuesAndTrimsWhitespace() {
        for isChinese in [false, true] {
            XCTAssertEqual(GenreLocalization.localized([], isChinese: isChinese), "")
            XCTAssertEqual(GenreLocalization.localized(["", " \n\t "], isChinese: isChinese), "")
            XCTAssertEqual(GenreLocalization.localized(["", " \nPop\t ", "  "], isChinese: isChinese),
                           isChinese ? "流行" : "Pop")
        }
    }

    func testShazamStagesLocalAudioAndDoesNotQueryWithoutCatalogID() async throws {
        let source = try temporaryAudio()
        defer { try? FileManager.default.removeItem(at: source) }
        let captured = ShazamStagedFile()
        let service = MusicRecognitionService(shazamProvider: { staged in
            await captured.record(staged)
            XCTAssertNotEqual(staged, source)
            XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: source))
            return [.init(id: "123", title: "Song", artist: "Artist", genres: ["Pop"],
                          appleMusicURL: URL(string: "https://music.apple.com/us/song/123"))]
        }, appleMusicProvider: { _ in
            XCTFail("Without an Apple Music ID the service must keep the basic match")
            return nil
        })
        let matches = try await service.identify(url: source)
        let match = try XCTUnwrap(matches.first)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(match.id, "shazam:123")
        XCTAssertEqual(match.detail, L10n.text("Basic song details", "歌曲基础信息"))
        XCTAssertEqual(match.tags.genre, L10n.text("Pop", "流行"))
        XCTAssertTrue(match.tags.album.isEmpty)
        XCTAssertNotNil(match.appleMusicURL)
        XCTAssertNotNil(match.supplementationNotice)
        let staged = await captured.url
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staged).deletingLastPathComponent().path))
    }

    func testShazamDropsEmptyAndDuplicateMatchesAndUntrustedLinks() async throws {
        let service = MusicRecognitionService(shazamProvider: { _ in
            let result = ShazamRecognitionResult(id: "123", title: "Song", artist: "Artist",
                appleMusicURL: URL(string: "https://music.apple.com.example.org/song/123"))
            return [result, result, .init(id: "456", title: "  ", artist: "")]
        }, appleMusicProvider: { _ in
            XCTFail("No valid catalog ID was returned")
            return nil
        })
        let matches = try await identifyShazam(using: service)
        XCTAssertEqual(matches.count, 1)
        XCTAssertNil(matches.first?.appleMusicURL)
    }

    func testShazamMatchesSharingCatalogSongProduceOneChoiceAndOneLookup() async throws {
        let first = catalogShazam()
        var duplicate = first
        duplicate.id = "another-shazam-id"
        duplicate.title = "Another spelling of the same song"
        duplicate.appleMusicID = " 456 "
        let second = duplicate
        let song = appleSong()
        for catalogAvailable in [true, false] {
            let lookups = CatalogLookupIDs()
            let service = MusicRecognitionService(shazamProvider: { _ in [first, second] },
                appleMusicProvider: { id in
                    await lookups.record(id)
                    return catalogAvailable ? song : nil
                })
            let matches = try await identifyShazam(using: service)
            let requestedIDs = await lookups.ids
            XCTAssertEqual(requestedIDs, ["456"], "Repeated catalog songs must not trigger repeated lookups")
            XCTAssertEqual(matches.count, 1)
            let match = try XCTUnwrap(matches.first)
            XCTAssertEqual(match.tags.title, first.title)
            XCTAssertEqual(match.shazamMetadata, first)
            XCTAssertEqual(match.appleMusicMetadata, catalogAvailable ? song : nil)
            guard case .selected(let selected) = MusicRecognitionService.automaticMatch(from: matches) else {
                return XCTFail("Repeated identities for one song must not require a choice")
            }
            XCTAssertEqual(selected.id, match.id)
        }
    }

    func testShazamMatchesWithoutValidCatalogIDsAreNotMergedByTitle() async throws {
        let invalidIDs: [String?] = [nil, "", "invalid", "0", "-456", "456?storefront=us"]
        for catalogID in invalidIDs {
            let first = ShazamRecognitionResult(id: "first", title: "Same title", artist: "Same artist",
                                               appleMusicID: catalogID)
            let second = ShazamRecognitionResult(id: "second", title: first.title, artist: first.artist,
                                                appleMusicID: catalogID)
            let service = MusicRecognitionService(shazamProvider: { _ in [first, second] },
                appleMusicProvider: { _ in
                    XCTFail("Absent or invalid catalog IDs must not be queried")
                    return nil
                })
            let matches = try await identifyShazam(using: service)
            XCTAssertEqual(matches.count, 2, "A shared title or invalid ID does not establish song identity")
            XCTAssertEqual(Set(matches.map(\.id)).count, 2)
            guard case .ambiguous = MusicRecognitionService.automaticMatch(from: matches) else {
                return XCTFail("Distinct Shazam matches without catalog identity remain separate choices")
            }
        }
    }

    func testAppleMusicCompletesEditionWithoutReplacingShazamPrimaryMetadata() async throws {
        let shazam = ShazamRecognitionResult(id: "123", title: "Shazam title", artist: "Shazam artist",
            genres: ["Pop"], isrc: "us-aaa-26-00001",
            artworkURL: URL(string: "https://is1-ssl.mzstatic.com/shazam.jpg"), appleMusicID: "456")
        let song = appleSong()
        let matches = try await identifyShazam(using: shazamService(shazam) { id in
            XCTAssertEqual(id, "456")
            return song
        })
        XCTAssertEqual(matches.count, 1, "Supplementation must enrich the existing song, not add another choice")
        let edition = try XCTUnwrap(matches.first)
        XCTAssertEqual(edition.detail, L10n.text("Includes album details", "含专辑信息"))
        XCTAssertEqual(edition.tags.title, shazam.title)
        XCTAssertEqual(edition.tags.artist, shazam.artist)
        XCTAssertEqual(edition.tags.genre, L10n.text("Pop", "流行"))
        XCTAssertEqual(edition.tags.album, "Catalog album")
        XCTAssertEqual(edition.tags.albumArtist, "Album artist")
        XCTAssertEqual(edition.tags.year, "1998")
        XCTAssertEqual(edition.tags.trackNumber, "7")
        XCTAssertEqual(edition.tags.discNumber, "2")
        XCTAssertEqual(edition.duration, 210)
        XCTAssertEqual(edition.artworkURL, song.artworkURL, "The selected catalog edition supplies its own cover")
        XCTAssertEqual(edition.appleMusicMetadata, song)
        XCTAssertEqual(edition.shazamMetadata, shazam)
    }

    func testAppleMusicAutomaticSelectionReturnsTheSingleEnrichedSong() async throws {
        let song = appleSong()
        let matches = try await identifyShazam(using: shazamService(catalogShazam()) { _ in song })
        guard case .selected(let selected) = MusicRecognitionService.automaticMatch(from: matches) else {
            return XCTFail("A unique recognized song should be selected with its available catalog metadata")
        }
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(selected.appleMusicMetadata, song)
        XCTAssertEqual(selected.tags.album, song.albumTitle)
        XCTAssertNil(selected.supplementationNotice)
    }

    func testMissingCatalogArtworkRetainsShazamArtwork() async throws {
        let shazam = ShazamRecognitionResult(id: "123", title: "Shazam title", artist: "Shazam artist",
            artworkURL: URL(string: "https://is1-ssl.mzstatic.com/shazam.jpg"), appleMusicID: "456")
        var catalog = appleSong()
        catalog.artworkURL = nil
        let song = catalog
        let matches = try await identifyShazam(using: shazamService(shazam) { _ in song })
        XCTAssertEqual(matches.first { $0.appleMusicMetadata != nil }?.artworkURL, shazam.artworkURL)
    }

    func testAppleMusicMissingFieldsAndInvalidPositionsNeverInventReleaseData() async throws {
        var song = AppleMusicSongMetadata(id: "456", title: "Catalog title", artist: "Catalog artist")
        song.albumTitle = "Catalog album"
        song.trackNumber = 0
        song.discNumber = -2
        var shazam = catalogShazam()
        shazam.creationDate = Date(timeIntervalSince1970: 1_700_000_000)
        let response = song
        let matches = try await identifyShazam(using: shazamService(shazam) { _ in response })
        let edition = try XCTUnwrap(matches.first { $0.appleMusicMetadata != nil })
        XCTAssertTrue(edition.tags.year.isEmpty, "Shazam creationDate must not become the release year")
        XCTAssertTrue(edition.tags.trackNumber.isEmpty)
        XCTAssertTrue(edition.tags.discNumber.isEmpty)
        XCTAssertTrue(edition.tags.albumArtist.isEmpty, "The song artist does not establish the album artist")
    }

    func testAppleMusicReleaseYearUsesUTCAndGregorianCalendar() async throws {
        var song = appleSong()
        song.releaseDate = ISO8601DateFormatter().date(from: "1999-12-31T23:59:59Z")!
        let response = song
        let matches = try await identifyShazam(using: shazamService(catalogShazam()) { _ in response })
        XCTAssertEqual(matches.first { $0.appleMusicMetadata != nil }?.tags.year, "1999")
    }

    func testLegacyCatalogSnapshotOnlySuppliesYearAndInvalidTextNeverFallsBack() throws {
        let bytes = Data(#"{"id":"456","title":"Song","artist":"Artist","genres":[],"releaseDate":0}"#.utf8)
        var song = try JSONDecoder().decode(AppleMusicSongMetadata.self, from: bytes)
        XCTAssertNil(song.releaseDateText)
        XCTAssertEqual(MusicRecognitionService.appleMusicTags(song).year, "2001")
        song.releaseDateText = "2024-02-30"
        XCTAssertEqual(MusicRecognitionService.appleMusicTags(song).year, "")
        song.releaseDateText = "0007"
        XCTAssertEqual(MusicRecognitionService.appleMusicTags(song).year, "0007")
    }

    func testAppleMusicCanSupplyMissingArtistGenreAndCover() async throws {
        var song = appleSong()
        song.genres = ["Jazz"]
        let shazam = ShazamRecognitionResult(id: "123", title: "Shazam title", artist: "", appleMusicID: "456")
        let response = song
        let matches = try await identifyShazam(using: shazamService(shazam) { _ in response })
        let edition = try XCTUnwrap(matches.first { $0.appleMusicMetadata != nil })
        XCTAssertEqual(edition.tags.artist, song.artist)
        XCTAssertEqual(edition.tags.genre, L10n.text("Jazz", "爵士"))
        XCTAssertEqual(edition.artworkURL, song.artworkURL)
    }

    func testAppleMusicRejectsWrongIDAndConflictingKnownRecording() async throws {
        for mismatch in ["id", "isrc"] {
            var song = appleSong()
            if mismatch == "id" { song.id = "789" }
            else { song.isrc = "USAAA2600002" }
            let response = song
            let matches = try await identifyShazam(using: shazamService(catalogShazam()) { _ in response })
            XCTAssertEqual(matches.count, 1)
            XCTAssertNil(matches.first?.appleMusicMetadata)
            XCTAssertTrue(matches.first?.tags.album.isEmpty == true)
            let notice = try XCTUnwrap(matches.first?.supplementationNotice)
            XCTAssertTrue(notice.contains(mismatch == "id"
                ? L10n.text("different song ID", "歌曲标识与请求不一致") : "ISRC"))
        }
    }

    func testAppleMusicFailureAndNoMatchKeepSuccessfulShazamRecognition() async throws {
        let cases: [(@Sendable (String) async throws -> AppleMusicSongMetadata?, String)] = [
            ({ _ in nil }, L10n.text("No exact match", "未找到与此歌曲标识完全一致")),
            ({ _ in throw URLError(.notConnectedToInternet) }, "NSURLErrorDomain -1009"),
            ({ _ in throw MusTagError.message("Authorization denied") }, "Authorization denied"),
            ({ _ in throw MusicTokenRequestError.developerTokenRequestFailed }, "MusicKit developerTokenRequestFailed")
        ]
        for (provider, reason) in cases {
            let matches = try await identifyShazam(using: shazamService(catalogShazam(), appleMusicProvider: provider))
            XCTAssertEqual(matches.count, 1)
            XCTAssertEqual(matches.first?.tags.title, "Shazam title")
            XCTAssertNil(matches.first?.appleMusicMetadata)
            let notice = try XCTUnwrap(matches.first?.supplementationNotice)
            XCTAssertTrue(notice.contains(reason), notice)
            XCTAssertTrue(notice.hasSuffix(L10n.text("The match still includes the basic song tags.", "匹配结果中已保留歌曲基础标签。")), notice)
        }
    }

    func testAppleMusicMissingAlbumHasDistinctReasonAndKeepsBasicMatch() async throws {
        var catalog = appleSong()
        catalog.albumTitle = " "
        let response = catalog
        let matches = try await identifyShazam(using: shazamService(catalogShazam()) { _ in response })
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.tags.title, "Shazam title")
        XCTAssertTrue(matches.first?.tags.album.isEmpty == true)
        XCTAssertTrue(matches.first?.tags.year.isEmpty == true)
        XCTAssertTrue(matches.first?.tags.trackNumber.isEmpty == true)
        let notice = try XCTUnwrap(matches.first?.supplementationNotice)
        XCTAssertTrue(notice.contains(L10n.text("no album name", "未返回专辑名称")))
    }

    func testAppleMusicUnknownFailureDoesNotExposeProviderDetailsInFallback() async throws {
        let error = NSError(domain: "private-domain-secret-token", code: 5678,
                            userInfo: [NSLocalizedDescriptionKey: "private-description secret-token"])
        let matches = try await identifyShazam(using: shazamService(catalogShazam()) { _ in throw error })
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.tags.title, "Shazam title")
        let notice = try XCTUnwrap(matches.first?.supplementationNotice)
        XCTAssertTrue(notice.contains("5678"))
        XCTAssertFalse(notice.contains("private"))
        XCTAssertFalse(notice.contains("secret"))
    }

    func testInvalidAppleMusicIDsDoNotReachProvider() async throws {
        for id in ["", "../456", "456?storefront=us", "not-a-number", "0", "-456"] {
            var shazam = catalogShazam()
            shazam.appleMusicID = id
            let matches = try await identifyShazam(using: shazamService(shazam) { _ in
                XCTFail("Invalid catalog ID must not reach the provider: \(id)")
                return nil
            })
            XCTAssertEqual(matches.count, 1)
            let notice = try XCTUnwrap(matches.first?.supplementationNotice)
            XCTAssertTrue(notice.contains(L10n.text("without a valid song ID", "缺少有效的歌曲标识")))
        }
    }

    func testAppleMusicCancellationPropagatesInsteadOfApplyingPartialResult() async throws {
        for error in [CancellationError() as Error, URLError(.cancelled)] {
            do {
                _ = try await identifyShazam(using: shazamService(catalogShazam()) { _ in throw error })
                XCTFail("Cancelling catalog lookup must not apply partial tags")
            } catch is CancellationError { }
        }
    }

    func testDifferentCatalogSongsRemainSeparateDespiteSharedTitleAlbumOrShazamID() async throws {
        let first = catalogShazam()
        let song = appleSong()
        for secondShazamID in ["other-shazam-song", first.id] {
            var second = first
            second.id = secondShazamID
            second.appleMusicID = "789"
            let secondMatch = second
            for catalogAvailable in [true, false] {
                let lookups = CatalogLookupIDs()
                let service = MusicRecognitionService(shazamProvider: { _ in [first, secondMatch] },
                    appleMusicProvider: { id in
                        await lookups.record(id)
                        var response = song
                        response.id = id
                        return catalogAvailable ? response : nil
                    })
                let matches = try await identifyShazam(using: service)
                let requestedIDs = await lookups.ids
                XCTAssertEqual(requestedIDs, ["456", "789"])
                XCTAssertEqual(matches.count, 2)
                XCTAssertEqual(Set(matches.map(\.id)).count, 2)
                guard case .ambiguous = MusicRecognitionService.automaticMatch(from: matches) else {
                    return XCTFail("Different catalog song IDs require manual selection even when their text matches")
                }
            }
        }
    }

    private func catalogShazam() -> ShazamRecognitionResult {
        .init(id: "123", title: "Shazam title", artist: "Shazam artist", isrc: "USAAA2600001", appleMusicID: "456")
    }

    private func appleSong() -> AppleMusicSongMetadata {
        var song = AppleMusicSongMetadata(id: "456", title: "Catalog title", artist: "Catalog artist")
        song.albumTitle = "Catalog album"
        song.albumArtist = "Album artist"
        song.releaseDate = ISO8601DateFormatter().date(from: "1998-04-05T00:00:00Z")!
        song.trackNumber = 7
        song.discNumber = 2
        song.isrc = "USAAA2600001"
        song.duration = 210
        song.url = URL(string: "https://music.apple.com/us/song/456")
        song.artworkURL = URL(string: "https://is1-ssl.mzstatic.com/catalog.jpg")
        song.genres = ["Jazz"]
        return song
    }

    private func shazamService(_ match: ShazamRecognitionResult,
                              appleMusicProvider: @escaping @Sendable (String) async throws -> AppleMusicSongMetadata? = { _ in nil }) -> MusicRecognitionService {
        MusicRecognitionService(shazamProvider: { _ in [match] },
                                appleMusicProvider: appleMusicProvider)
    }

    private func temporaryAudio() throws -> URL {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
        try Data("local audio fixture".utf8).write(to: source)
        return source
    }

    private func identifyShazam(using service: MusicRecognitionService) async throws -> [MetadataCandidate] {
        let source = try temporaryAudio()
        defer { try? FileManager.default.removeItem(at: source) }
        return try await service.identify(url: source)
    }

}

private actor ShazamStagedFile {
    var url: URL?
    func record(_ url: URL) { self.url = url }
}

private actor CatalogLookupIDs {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
}

final class LegacyRecognitionCleanupTests: XCTestCase {
    func testRemovesOnlyRetiredCredentialAndRetriesAfterKeychainFailure() throws {
        let suite = "MusTag.MigrationTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set("acoustID", forKey: "recognitionProvider")
        preferences.set("all", forKey: "scrapeScope")
        LegacyRecognitionCleanup.run(preferences: preferences) { _ in errSecInteractionNotAllowed }
        XCTAssertNil(preferences.object(forKey: "recognitionProvider"))
        XCTAssertEqual(preferences.string(forKey: "scrapeScope"), "all")

        // Scope actual keychain operations to this test's random service.
        let target: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: suite,
            kSecAttrAccount as String: "application-key",
            kSecAttrSynchronizable as String: false
        ]
        var unrelated = target
        unrelated[kSecAttrAccount as String] = "connection"
        defer { SecItemDelete(target as CFDictionary); SecItemDelete(unrelated as CFDictionary) }
        for var item in [target, unrelated] {
            item[kSecValueData as String] = Data("fixture".utf8)
            XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
        }
        LegacyRecognitionCleanup.run(preferences: preferences) { query in
            var scoped = query as NSDictionary as! [String: Any]
            XCTAssertEqual(scoped[kSecAttrService as String] as? String, "MusTag.AcoustID")
            scoped[kSecAttrService as String] = suite
            XCTAssertEqual(scoped as NSDictionary, target as NSDictionary)
            return SecItemDelete(scoped as CFDictionary)
        }
        XCTAssertEqual(SecItemCopyMatching(target as CFDictionary, nil), errSecItemNotFound)
        XCTAssertEqual(SecItemCopyMatching(unrelated as CFDictionary, nil), errSecSuccess)
        LegacyRecognitionCleanup.run(preferences: preferences) { _ in
            XCTFail("A successful migration must not access the keychain again")
            return errSecSuccess
        }
    }

    func testAbsentCredentialCompletesCleanupEvenIfOldPreferenceIsMissing() throws {
        let suite = "MusTag.MigrationTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        var calls = 0
        for _ in 0..<2 {
            LegacyRecognitionCleanup.run(preferences: preferences) { _ in
                calls += 1
                return errSecItemNotFound
            }
        }
        XCTAssertEqual(calls, 1)
    }
}
