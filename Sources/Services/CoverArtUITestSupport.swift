#if DEBUG
import UIKit

/// Fixed responses are enabled only by the isolated UI-test launch arguments.
enum CoverArtUITestSupport {
    static let recordingID = "10000000-0000-0000-0000-000000000001"
    static let lowerRecordingID = "10000000-0000-0000-0000-000000000002"

    static func writeCompleteMetadata(to url: URL, title: String) throws {
        let codec = NativeMetadataCodec()
        try codec.write(AudioTags(title: title, artist: "Test artist", album: "Test album",
                                  albumArtist: "Test artist", year: "2026", trackNumber: "1",
                                  discNumber: "1", genre: "Pop"), to: url)
        try codec.writeArtwork(artwork(color: .systemIndigo), to: url)
    }

    private static func artwork(color: UIColor) -> AudioArtwork {
        let data = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        return AudioArtwork(data: data, mimeType: "image/png")
    }

    static func reviewBatch(from source: URL, store: AudioFileStore) async throws -> [AudioDocument] {
        let urls = try (1...13).map { index in
            let url = source.deletingLastPathComponent().appendingPathComponent(String(format: "Review %02d.m4a", index))
            try FileManager.default.copyItem(at: source, to: url)
            if index == 1 { try NativeMetadataCodec().writeArtwork(artwork(color: .systemOrange), to: url) }
            return url
        }
        let library = try await store.importFiles(from: urls)
        if !library.failures.isEmpty { throw MusTagError.message(library.failures.joined(separator: "\n")) }
        let draftCover = try await store.storeArtwork(artwork(color: .systemIndigo))
        return library.documents.map { original in
            var file = original
            file.draft.albumArtist = "Ensemble"
            if file.fileName == urls[0].lastPathComponent {
                file.draft.title = "A longer title for the first movement of a live recording"
                file.draft.artist = ""
                file.draftArtwork = draftCover
            }
            return file
        }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoverArtUITestProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func candidate(tags: AudioTags) -> MetadataCandidate {
        var match = shazamResult()
        match.title = tags.title
        match.artist = tags.artist
        return MetadataCandidate(id: "ui-cover-release", tags: tags, detail: "Cover preview test match",
                                 source: .shazamKit, artworkURL: match.artworkURL,
                                 appleMusicURL: match.appleMusicURL, shazamMetadata: match)
    }

    static func shazamResult() -> ShazamRecognitionResult {
        ShazamRecognitionResult(id: "ui-shazam-song", title: "Shazam matched title",
            artist: "Shazam matched artist", genres: ["Pop"], isrc: "USAAA2600001",
            artworkURL: URL(string: "https://is1-ssl.mzstatic.com/ui-shazam-cover.png"),
            appleMusicURL: URL(string: "https://music.apple.com/us/album/test/123?i=456"),
            subtitle: "Shazam supplementary details", appleMusicID: "456",
            webURL: URL(string: "https://www.shazam.com/track/456/test"), explicitContent: false)
    }

    static func appleMusicSong() -> AppleMusicSongMetadata {
        AppleMusicSongMetadata(id: "456", title: "Catalog title differs", artist: "Catalog artist differs",
            albumTitle: "Test album", albumArtist: "Album artist",
            releaseDate: ISO8601DateFormatter().date(from: "1998-04-05T00:00:00Z"),
            trackNumber: 7, discNumber: 2, isrc: "USAAA2600001", duration: 120,
            url: URL(string: "https://music.apple.com/us/album/test/123?i=456"),
            artworkURL: URL(string: "https://is1-ssl.mzstatic.com/ui-shazam-cover.png"), genres: ["Jazz"])
    }

}

private final class CoverArtUITestProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let data: Data
        if url.host == "api.acoustid.org", url.path == "/v2/lookup" {
            // Deliberately return the lower score first to exercise the user-visible ranking.
            data = Data("""
            {"status":"ok","results":[
              {"score":0.89,"recordings":[{"id":"\(CoverArtUITestSupport.lowerRecordingID)","title":"Similar title","duration":120,"artists":[{"name":"Other artist"}]}]},
              {"score":0.97,"recordings":[{"id":"\(CoverArtUITestSupport.recordingID)","title":"Matched title","duration":120,"artists":[{"name":"Matched artist"}]}]}
            ]}
            """.utf8)
        } else if url.host == "is1-ssl.mzstatic.com", url.path == "/ui-shazam-cover.png" {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            data = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300), format: format).pngData { context in
                UIColor.systemIndigo.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
                UIColor.systemTeal.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 60, y: 60, width: 180, height: 180))
            }
        } else if url.host == LRCLIBService.host {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let items = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            if url.path == "/api/get" {
                let track = items["track_name"] ?? ""
                if track.localizedCaseInsensitiveContains("Instrumental") {
                    data = Data("""
                    {"id":9001,"trackName":"\(track)","artistName":"\(items["artist_name"] ?? "Test artist")","albumName":"Test album","duration":1.0,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}
                    """.utf8)
                } else if track.localizedCaseInsensitiveContains("Fallback") || track.localizedCaseInsensitiveContains("Missing") {
                    let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data("{\"statusCode\":404}".utf8))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                } else {
                    data = Data("""
                    {"id":9002,"trackName":"\(track)","artistName":"\(items["artist_name"] ?? "Test artist")","albumName":"Test album","duration":1.0,"instrumental":false,"plainLyrics":"Line one of the song\\nSecond line in Chinese 晴天","syncedLyrics":"[00:00.50] Line one of the song\\n[00:01.25] Second line in Chinese 晴天"}
                    """.utf8)
                }
            } else if url.path == "/api/search" {
                let query = items["q"] ?? items["track_name"] ?? ""
                if query.localizedCaseInsensitiveContains("Missing") {
                    data = Data("[]".utf8)
                } else {
                    data = Data("""
                    [
                      {"id":9101,"trackName":"\(query.isEmpty ? "Original title" : query)","artistName":"Test artist","albumName":"Test album","duration":1.0,"instrumental":false,"plainLyrics":"Search synced line 1\\nSearch synced line 2","syncedLyrics":"[00:00.20] Search synced line 1\\n[00:00.80] Search synced line 2"},
                      {"id":9102,"trackName":"\(query.isEmpty ? "Original title" : query) (Acoustic)","artistName":"Test artist","albumName":"Acoustic EP","duration":1.0,"instrumental":false,"plainLyrics":"Plain acoustic line 1\\nPlain acoustic line 2","syncedLyrics":null}
                    ]
                    """.utf8)
                }
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
