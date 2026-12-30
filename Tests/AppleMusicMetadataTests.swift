import Foundation
import MusicKit
import XCTest
@testable import MusTag

final class AppleMusicMetadataTests: XCTestCase {
    func testInvalidCatalogIDsFailBeforePermissionOrNetworking() async {
        for id in ["", " ", "0", "-1", "123/456", "١٢٣", "18446744073709551616", "library-id"] {
            do {
                _ = try await AppleMusicMetadataService.song(id: id,
                    authorizationStatus: { XCTFail("Invalid IDs must not check authorization"); return .authorized },
                    requestAuthorization: { XCTFail("Invalid IDs must not request authorization"); return .denied },
                    storefront: { XCTFail("Invalid IDs must not look up the storefront"); return "us" },
                    request: { _ in XCTFail("Invalid IDs must not reach the catalog"); return Data() })
                XCTFail("Expected invalid ID: \(id)")
            } catch { XCTAssertTrue(error is MusTagError) }
        }
    }

    func testDeniedOrRestrictedAccessNeverQueriesCatalogOrRequestsAgain() async {
        for status in [MusicAuthorization.Status.denied, .restricted] {
            do {
                _ = try await lookup(status: status,
                    request: { _ in XCTFail("Denied access must not query the catalog"); return Data() })
                XCTFail("Expected permission error")
            } catch {
                XCTAssertTrue(error is MusTagError)
                XCTAssertTrue(error.localizedDescription.contains(L10n.text("music access in Settings", "在系统设置中允许访问音乐")))
                XCTAssertTrue(error.localizedDescription.contains(L10n.text("You can still identify songs without it.", "无需授权也能识别歌曲。")))
            }
        }
    }

    func testFirstPermissionRequestCanAuthorizeExactCatalogLookup() async throws {
        let song = try fixtureSong()
        let authorization = expectation(description: "Music permission requested")
        let result = try await lookup(id: " 123 ", status: .notDetermined,
            requestAuthorization: { authorization.fulfill(); return .authorized },
            request: { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.music.apple.com/v1/catalog/us/songs/123?include=albums")
                return song
            })
        await fulfillment(of: [authorization], timeout: 1)
        XCTAssertEqual(result?.id, "123")
        XCTAssertEqual(result?.title, "Song")
    }

    func testDecliningFirstPermissionRequestKeepsCatalogUnused() async {
        do {
            _ = try await lookup(status: .notDetermined, requestAuthorization: { .denied },
                request: { _ in XCTFail("Declined access must not query the catalog"); return Data() })
            XCTFail("Expected permission error")
        } catch { XCTAssertTrue(error is MusTagError) }
    }

    func testExactCatalogSongSuppliesReleaseFieldsAndPersists() async throws {
        let song = try fixtureSong(albums: ["data": [fixtureAlbum("Various Artists")]])
        let optional = try await lookup(request: { _ in song })
        let result = try XCTUnwrap(optional)
        XCTAssertEqual(result.artist, "Artist")
        XCTAssertEqual(result.albumTitle, "Album")
        XCTAssertEqual(result.albumArtist, "Various Artists")
        XCTAssertEqual(result.trackNumber, 7)
        XCTAssertEqual(result.discNumber, 2)
        XCTAssertEqual(result.releaseDateText, "2001-12-31")
        XCTAssertEqual(MusicRecognitionService.appleMusicTags(result).year, "2001-12-31")
        XCTAssertEqual(result.isrc, "USAAA0000001")
        XCTAssertEqual(result.duration, 210)
        XCTAssertEqual(result.genres, ["Pop"])
        XCTAssertEqual(result.url?.absoluteString, "https://music.apple.com/us/song/123")
        XCTAssertEqual(result.artworkURL?.absoluteString, "https://is1-ssl.mzstatic.com/artwork/1200x1200.jpg")
        XCTAssertEqual(try JSONDecoder().decode(AppleMusicSongMetadata.self,
                                                from: JSONEncoder().encode(result)), result)
    }

    func testUnavailableOrDifferentCatalogID() async throws {
        for response in [Data(#"{"data":[]}"#.utf8), try fixtureSong(id: "999"), try fixtureSong(type: "albums")] {
            let result = try await lookup(request: { _ in response })
            XCTAssertNil(result)
        }
    }

    func testCatalogRequestFailureOnlyExposesFixedDiagnosisAndCode() async {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                            userInfo: [NSLocalizedDescriptionKey: "private-token"])
        do {
            _ = try await lookup(request: { _ in throw error })
            XCTFail("Expected catalog failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("NSURLErrorDomain -1001"))
            XCTAssertFalse(error.localizedDescription.contains("private-token"))
        }
    }

    func testAlbumArtistRequiresASingleFullyIncludedAlbum() async throws {
        let album = fixtureAlbum("Various Artists")
        let cases: [[String: Any]?] = [nil, ["data": []], ["data": [album, album]], ["data": "invalid"],
                                       ["next": "/page2", "data": [album]], ["data": [["id": "456", "type": "albums"]]]]
        for albums in cases {
            let song = try fixtureSong(albums: albums)
            let result = try await lookup(request: { _ in song })
            XCTAssertEqual(result?.albumTitle, "Album")
            XCTAssertEqual(result?.trackNumber, 7)
            XCTAssertEqual(result?.discNumber, 2)
            XCTAssertEqual(result?.releaseDateText, "2001-12-31")
            XCTAssertNil(result?.albumArtist)
        }
    }

    func testRawReleaseDatePrecisionAndGregorianValidity() throws {
        let cases: [(Any, String?)] = [
            ("2001-12-31", "2001-12-31"), ("1998", "1998"), ("1998-04", "1998"),
            ("0001-01-01", "0001-01-01"), ("9999-12-31", "9999-12-31"),
            ("2000-02-29", "2000-02-29"), ("1900-02-29", nil), ("2024-02-30", nil),
            ("0000", nil), ("1998-00", nil), ("1998-13", nil), ("1998-12-00", nil),
            (1998, nil), (NSNull(), nil), ("1998-4", nil), ("1998-04-01T00:00:00Z", nil), ("1998\n", nil), ("１９９８", nil)
        ]
        for (raw, expected) in cases {
            let data = try fixtureSong(attributes: ["releaseDate": raw])
            let song = try XCTUnwrap(AppleMusicMetadataService.metadata(from: data, id: "123"))
            XCTAssertEqual(song.releaseDateText, expected, String(describing: raw))
            XCTAssertEqual(MusicRecognitionService.appleMusicTags(song).year, expected ?? "", String(describing: raw))
        }
    }

    func testMissingReleaseFieldsRemainUnknown() throws {
        let song = try fixtureSong(attributes: ["name": "Song", "artistName": "Artist", "genreNames": []])
        let result = try XCTUnwrap(AppleMusicMetadataService.metadata(from: song, id: "123"))
        XCTAssertNil(result.albumTitle)
        XCTAssertNil(result.albumArtist)
        XCTAssertNil(result.releaseDate)
        XCTAssertNil(result.trackNumber)
        XCTAssertNil(result.discNumber)
        XCTAssertNil(result.duration)
        XCTAssertNil(result.artworkURL)
        XCTAssertNil(result.url)
    }

    func testInvalidPositionsAndUnsafeLinksAreNotExposed() throws {
        let song = try fixtureSong(attributes: [
            "name": " Song ", "artistName": " Artist ", "genreNames": ["Pop", " "],
            "trackNumber": 0, "discNumber": -1, "durationInMillis": -1000,
            "url": "https://user:secret@music.apple.com/song/123",
            "artwork": ["width": 10, "height": 10, "url": "http://is1-ssl.mzstatic.com/{w}x{h}.jpg"]
        ])
        let result = try XCTUnwrap(AppleMusicMetadataService.metadata(from: song, id: "123"))
        XCTAssertEqual(result.title, "Song")
        XCTAssertEqual(result.artist, "Artist")
        XCTAssertEqual(result.genres, ["Pop"])
        XCTAssertNil(result.trackNumber)
        XCTAssertNil(result.discNumber)
        XCTAssertNil(result.duration)
        XCTAssertNil(result.url)
        XCTAssertNil(result.artworkURL)
    }

    func testCatalogAndStorefrontCancellationAlwaysPropagate() async {
        for error in [CancellationError() as Error, URLError(.cancelled) as Error] {
            do {
                _ = try await lookup(request: { _ in throw error })
                XCTFail("Catalog cancellation must propagate")
            } catch { XCTAssertTrue(error is CancellationError) }
            do {
                _ = try await lookup(storefront: { throw error }, request: { _ in XCTFail(); return Data() })
                XCTFail("Storefront cancellation must propagate")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
    }

    func testCancellingInFlightCatalogLookupStopsSupplementation() async {
        let started = expectation(description: "Catalog lookup started")
        let task = Task {
            try await lookup(request: { _ in
                started.fulfill()
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return Data()
            })
        }
        await fulfillment(of: [started], timeout: 1)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled supplementation must not return metadata")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testTokenFailuresIdentifyConfigurationPermissionAndAccountActions() {
        let developer = AppleMusicMetadataService.diagnosticMessage(for: MusicTokenRequestError.developerTokenRequestFailed)
        XCTAssertTrue(developer.contains("MusicKit developerTokenRequestFailed"))
        XCTAssertTrue(developer.contains("App ID"))
        XCTAssertTrue(developer.contains("Apple Developer"))
        XCTAssertTrue(developer.contains(L10n.text("connection", "网络")),
                      "Token failure must not assert that App Service configuration is its only possible cause")

        let cases: [(MusicTokenRequestError, String)] = [
            (.permissionDenied, L10n.text("Settings", "系统设置")),
            (.userTokenRevoked, L10n.text("Settings", "系统设置")),
            (.userNotSignedIn, L10n.text("Sign in", "登录")),
            (.privacyAcknowledgementRequired, L10n.text("privacy", "隐私")),
            (.userTokenRequestFailed, "MusicKit userTokenRequestFailed"),
            (.unknown, "MusicKit unknown")
        ]
        for (error, expected) in cases {
            XCTAssertTrue(AppleMusicMetadataService.diagnosticMessage(for: error).contains(expected))
        }
    }

    func testHTTPDiagnosticsSeparateAuthenticationCatalogAvailabilityAndServiceFailures() {
        let cases: [(Int, String)] = [
            (401, "App ID"),
            (403, L10n.text("authorization", "认证")),
            (404, L10n.text("current Apple Music catalog", "当前 Apple Music 曲库")),
            (429, L10n.text("too many requests", "过于频繁")),
            (503, L10n.text("temporarily unavailable", "暂不可用")),
            (400, L10n.text("could not complete", "无法完成"))
        ]
        for (status, expected) in cases {
            let message = AppleMusicMetadataService.diagnosticMessage(httpStatus: status, code: 12345)
            XCTAssertTrue(message.contains(expected), message)
            XCTAssertTrue(message.contains("HTTP \(status)"), message)
            XCTAssertTrue(message.contains("Apple Music 12345"), message)
        }
    }

    func testNetworkAndUnknownDiagnosticsNeverExposePrivateErrorDetails() {
        let secretURL = URL(string: "https://private-token.example/path?token=secret-token")!
        let info: [String: Any] = [NSLocalizedDescriptionKey: "private-description secret-token",
                                   NSURLErrorFailingURLErrorKey: secretURL,
                                   NSLocalizedFailureReasonErrorKey: "private-reason"]
        let networkCases: [(URLError.Code, String)] = [
            (.timedOut, L10n.text("timed out", "超时")),
            (.notConnectedToInternet, L10n.text("cannot access the network", "无法使用网络")),
            (.dnsLookupFailed, L10n.text("resolved", "解析")),
            (.networkConnectionLost, L10n.text("interrupted", "中断")),
            (.serverCertificateUntrusted, L10n.text("secure connection", "安全连接"))
        ]
        for (code, expected) in networkCases {
            let message = AppleMusicMetadataService.diagnosticMessage(for: URLError(code, userInfo: info))
            XCTAssertTrue(message.contains(expected), message)
            XCTAssertTrue(message.contains("NSURLErrorDomain \(code.rawValue)"), message)
            XCTAssertFalse(message.contains("secret"), message)
            XCTAssertFalse(message.contains("private"), message)
            XCTAssertFalse(message.contains("https://"), message)
        }
        let unknown = NSError(domain: "private-domain-secret-token", code: 81234, userInfo: info)
        let message = AppleMusicMetadataService.diagnosticMessage(for: unknown)
        XCTAssertTrue(message.contains("81234"))
        XCTAssertFalse(message.contains("secret"))
        XCTAssertFalse(message.contains("private"))
        XCTAssertFalse(message.contains("https://"))
    }

    private func lookup(
        id: String = "123", status: MusicAuthorization.Status = .authorized,
        requestAuthorization: AppleMusicMetadataService.AuthorizationRequest = {
            XCTFail("Determined authorization must not prompt again"); return .denied
        },
        storefront: AppleMusicMetadataService.Storefront = { "US" },
        request: AppleMusicMetadataService.CatalogRequest
    ) async throws -> AppleMusicSongMetadata? {
        try await AppleMusicMetadataService.song(id: id, authorizationStatus: { status },
            requestAuthorization: requestAuthorization, storefront: storefront, request: request)
    }

    private func fixtureSong(id: String = "123", type: String = "songs",
                             attributes: [String: Any]? = nil, albums: [String: Any]? = nil) throws -> Data {
        let attributes = attributes ?? [
            "name": "Song", "artistName": "Artist", "albumName": "Album", "genreNames": ["Pop"],
            "releaseDate": "2001-12-31", "trackNumber": 7, "discNumber": 2,
            "isrc": "USAAA0000001", "durationInMillis": 210000,
            "url": "https://music.apple.com/us/song/123",
            "artwork": ["width": 1200, "height": 1200,
                        "url": "https://is1-ssl.mzstatic.com/artwork/{w}x{h}.jpg"]
        ]
        var song: [String: Any] = ["id": id, "type": type, "attributes": attributes]
        if let albums { song["relationships"] = ["albums": albums] }
        return try JSONSerialization.data(withJSONObject: ["data": [song]])
    }

    private func fixtureAlbum(_ artist: String) -> [String: Any] {
        ["id": "456", "type": "albums", "attributes": ["artistName": artist]]
    }
}
