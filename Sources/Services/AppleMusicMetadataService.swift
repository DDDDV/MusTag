import Foundation
import MusicKit

/// A snapshot of the exact Apple Music catalog item associated with a Shazam match.
/// Its release fields describe that catalog edition, not an inferred original release.
struct AppleMusicSongMetadata: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var artist: String
    var albumTitle: String? = nil
    var albumArtist: String? = nil
    var releaseDate: Date? = nil
    var releaseDateText: String? = nil
    var trackNumber: Int? = nil
    var discNumber: Int? = nil
    var isrc: String? = nil
    var duration: TimeInterval? = nil
    var url: URL? = nil
    var artworkURL: URL? = nil
    var genres: [String] = []

    /// Old snapshots only retained a Date. The catalog may have supplied just its year.
    var tagReleaseDate: String? {
        if let releaseDateText { return Self.normalizedReleaseDate(releaseDateText) }
        guard let releaseDate, releaseDate.timeIntervalSinceReferenceDate.isFinite else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.era, .year], from: releaseDate)
        guard parts.era == 1, let year = parts.year, (1...9999).contains(year) else { return nil }
        return String(format: "%04d", year)
    }

    static func normalizedReleaseDate(_ text: String?) -> String? {
        guard let text else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        func number(_ part: Substring, digits: Int) -> Int? {
            guard part.utf8.count == digits, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        guard let first = parts.first, let year = number(first, digits: 4), year > 0 else { return nil }
        if parts.count == 1 { return text }
        guard parts.count <= 3, let month = number(parts[1], digits: 2), (1...12).contains(month) else { return nil }
        if parts.count == 2 { return String(first) }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard let day = number(parts[2], digits: 2), (1...days[month - 1]).contains(day) else { return nil }
        return text
    }
}

enum AppleMusicMetadataService {
    typealias AuthorizationStatus = @Sendable () -> MusicAuthorization.Status
    typealias AuthorizationRequest = @Sendable () async -> MusicAuthorization.Status
    typealias Storefront = @Sendable () async throws -> String
    typealias CatalogRequest = @Sendable (URLRequest) async throws -> Data

    static func song(
        id: String,
        authorizationStatus: AuthorizationStatus = { MusicAuthorization.currentStatus },
        requestAuthorization: AuthorizationRequest = { await MusicAuthorization.request() },
        storefront: Storefront = { try await MusicDataRequest.currentCountryCode },
        request: CatalogRequest = { try await MusicDataRequest(urlRequest: $0).response().data }
    ) async throws -> AppleMusicSongMetadata? {
        try Task.checkCancellation()
        guard let id = normalizedID(id) else {
            throw MusTagError.message(L10n.text("The Apple Music song identifier is invalid.",
                                               "Apple Music 歌曲标识无效。"))
        }
        var status = authorizationStatus()
        if status == .notDetermined {
            status = await requestAuthorization()
        }
        try Task.checkCancellation()
        guard status == .authorized else {
            throw MusTagError.message(L10n.text(
                "Allow music access in Settings to look up the album, release date, track number, and disc number. You can still identify songs without it.",
                "在系统设置中允许访问音乐后，可获取专辑名称、发行日期、曲序和碟号。无需授权也能识别歌曲。"))
        }

        do {
            let country = try await storefront().lowercased()
            try Task.checkCancellation()
            guard country.utf8.count == 2, country.utf8.allSatisfy({ (97...122).contains($0) }),
                  let url = URL(string: "https://api.music.apple.com/v1/catalog/\(country)/songs/\(id)?include=albums") else {
                throw MusTagError.message(L10n.text("The Apple Music storefront is invalid.", "Apple Music 商店地区无效。"))
            }
            let data = try await request(URLRequest(url: url))
            try Task.checkCancellation()
            let result = try metadata(from: data, id: id)
            try Task.checkCancellation()
            return result
        } catch {
            try propagateCancellation(error)
            throw MusTagError.message(diagnosticMessage(for: error))
        }
    }

    static func normalizedID(_ text: String?) -> String? {
        guard let id = nonempty(text), id.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt64(id), number > 0 else { return nil }
        return id
    }

    private struct CatalogResponse: Decodable {
        let data: [CatalogSong]
    }

    private struct CatalogSong: Decodable {
        let id, type: String
        let attributes: SongAttributes?
        let relationships: AlbumRelationship?
    }

    private struct SongAttributes: Decodable {
        let name, artistName, albumName, isrc, url: String?
        let releaseDate: CatalogDate?
        let trackNumber, discNumber: Int?
        let durationInMillis: Double?
        let artwork: MusicKit.Artwork?
        let genreNames: [String]?
    }

    private struct CatalogDate: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            text = AppleMusicSongMetadata.normalizedReleaseDate(try? value.decode(String.self))
        }
    }

    private struct AlbumRelationship: Decodable {
        struct Page: Decodable {
            struct Album: Decodable {
                struct Attributes: Decodable { let artistName: String? }
                let type: String
                let attributes: Attributes?
            }
            let data: [Album]?
            let next: String?
        }
        private enum CodingKeys: String, CodingKey { case albums }
        let albums: Page?

        init(from decoder: Decoder) throws {
            // Optional relationship data must never cost us the matched song.
            albums = try? decoder.container(keyedBy: CodingKeys.self).decode(Page.self, forKey: .albums)
        }
    }

    static func metadata(from data: Data, id: String) throws -> AppleMusicSongMetadata? {
        let response = try JSONDecoder().decode(CatalogResponse.self, from: data)
        guard let song = response.data.first(where: { $0.type == "songs" && $0.id == id }),
              let attributes = song.attributes else { return nil }
        var albumArtist: String?
        if let albums = song.relationships?.albums, albums.next == nil,
           albums.data?.count == 1, let album = albums.data?.first, album.type == "albums" {
            albumArtist = nonempty(album.attributes?.artistName)
        }
        return AppleMusicSongMetadata(
            id: id, title: nonempty(attributes.name) ?? "", artist: nonempty(attributes.artistName) ?? "",
            albumTitle: nonempty(attributes.albumName), albumArtist: albumArtist,
            releaseDateText: attributes.releaseDate?.text,
            trackNumber: attributes.trackNumber.flatMap { $0 > 0 ? $0 : nil },
            discNumber: attributes.discNumber.flatMap { $0 > 0 ? $0 : nil },
            isrc: nonempty(attributes.isrc),
            duration: attributes.durationInMillis.flatMap { $0.isFinite && $0 > 0 ? $0 / 1000 : nil },
            url: secureURL(attributes.url.flatMap(URL.init(string:))),
            artworkURL: secureURL(attributes.artwork?.url(width: 1_200, height: 1_200)),
            genres: attributes.genreNames?.compactMap(nonempty) ?? []
        )
    }

    /// Only fixed explanations and numeric codes leave the service boundary. Provider
    /// descriptions, response bodies, URLs, and error domains can contain private details.
    static func diagnosticMessage(for error: Error) -> String {
        if let error = error as? MusTagError { return error.localizedDescription }
        if let error = error as? MusicTokenRequestError {
            switch error {
            case .developerTokenRequestFailed:
                return developerAuthenticationMessage + " (MusicKit developerTokenRequestFailed)"
            case .permissionDenied, .userTokenRevoked:
                return L10n.text(
                    "Apple Music access was denied or revoked. Allow Music access for MusTag in Settings and retry.",
                    "Apple Music 访问权限被拒绝或撤销。请在系统设置中允许 MusTag 访问音乐后重试。")
            case .userNotSignedIn:
                return L10n.text("Sign in to your Apple Music account in the Music app, then retry.",
                                 "请先在“音乐”App 中登录 Apple Music 账户，再重试。")
            case .privacyAcknowledgementRequired:
                return L10n.text("Open the Music app and review its latest privacy notice, then retry.",
                                 "请打开“音乐”App 并确认最新的隐私提示，再重试。")
            case .userTokenRequestFailed:
                return L10n.text(
                    "Apple Music could not authenticate your account. Check your Music sign-in, app permission and connection, then retry.",
                    "Apple Music 无法完成账户认证。请检查“音乐”App 的登录状态、应用权限及网络后重试。")
                    + " (MusicKit userTokenRequestFailed)"
            case .unknown:
                return L10n.text("Apple Music authentication failed. Check your account and connection, then retry.",
                                 "Apple Music 认证失败。请检查账户和网络后重试。") + " (MusicKit unknown)"
            @unknown default:
                return L10n.text("Apple Music authentication failed. Please retry later.",
                                 "Apple Music 认证失败，请稍后重试。")
            }
        }
        if let error = error as? MusicDataRequest.Error {
            return diagnosticMessage(httpStatus: error.status, code: error.code)
        }
        if let error = error as? URLError {
            let message: String
            switch error.code {
            case .timedOut:
                message = L10n.text("The Apple Music lookup timed out. Check your connection and retry.",
                                    "Apple Music 查询超时。请检查网络后重试。")
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                message = L10n.text("Apple Music cannot access the network. Check Wi-Fi and cellular access, then retry.",
                                    "Apple Music 无法使用网络。请检查 Wi-Fi 和蜂窝数据权限后重试。")
            case .cannotFindHost, .dnsLookupFailed:
                message = L10n.text("The Apple Music server address could not be resolved. Try another network.",
                                    "无法解析 Apple Music 服务器地址，请尝试其他网络。")
            case .cannotConnectToHost, .networkConnectionLost:
                message = L10n.text("The connection to Apple Music failed or was interrupted. Check your connection and retry.",
                                    "连接 Apple Music 失败或中断。请检查网络后重试。")
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired,
                 .appTransportSecurityRequiresSecureConnection:
                message = L10n.text("A secure connection to Apple Music could not be established. Check the device date and network.",
                                    "无法与 Apple Music 建立安全连接，请检查设备日期和网络。")
            default:
                message = L10n.text("The Apple Music network request failed. Check your connection and retry.",
                                    "Apple Music 网络请求失败，请检查网络后重试。")
            }
            return "\(message) (NSURLErrorDomain \(error.code.rawValue))"
        }
        return L10n.text("Apple Music lookup failed. Please retry later.", "Apple Music 查询失败，请稍后重试。")
            + " (\(L10n.text("code", "错误码")) \((error as NSError).code))"
    }

    /// Separate numeric classification keeps HTTP error handling testable without service requests.
    static func diagnosticMessage(httpStatus: Int, code: Int) -> String {
        let message: String
        switch httpStatus {
        case 401:
            message = developerAuthenticationMessage
        case 403:
            message = L10n.text(
                "Apple Music rejected the account or request authorization. Check Music sign-in and MusTag's music access, then retry.",
                "Apple Music 拒绝了账户或请求认证。请检查“音乐”App 登录状态及 MusTag 的音乐访问权限后重试。")
        case 404:
            message = L10n.text("This song was not found in the current Apple Music catalog.",
                                "当前 Apple Music 曲库中未找到这首歌曲。")
        case 429:
            message = L10n.text("Apple Music received too many requests. Wait a moment and retry.",
                                "Apple Music 请求过于频繁，请稍后重试。")
        case 500...599:
            message = L10n.text("Apple Music is temporarily unavailable. Please retry later.",
                                "Apple Music 服务暂不可用，请稍后重试。")
        default:
            message = L10n.text("Apple Music could not complete this request. Please retry later.",
                                "Apple Music 无法完成此请求，请稍后重试。")
        }
        return "\(message) (HTTP \(httpStatus); Apple Music \(code))"
    }

    private static var developerAuthenticationMessage: String {
        L10n.text(
            "Apple Music developer authentication failed. For development builds, enable MusicKit for this App ID in Apple Developer, and check the bundle identifier, signing and connection.",
            "Apple Music 开发者认证失败。开发版本请在 Apple Developer 中为此 App ID 启用 MusicKit，并检查 Bundle ID、签名及网络。")
    }

    private static func nonempty(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func secureURL(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func propagateCancellation(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError { throw CancellationError() }
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
            throw CancellationError()
        }
    }
}
