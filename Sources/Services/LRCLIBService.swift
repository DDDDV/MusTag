import Foundation

struct LRCLIBRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    let id: Int
    let trackName: String
    let artistName: String
    let albumName: String?
    let duration: Double?
    let instrumental: Bool
    let plainLyrics: String?
    let syncedLyrics: String?

    var parsedSyncedLyrics: AudioLyrics? {
        guard let syncedLyrics, let parsed = AudioLyrics(text: syncedLyrics), parsed.kind == .synced else { return nil }
        return parsed
    }

    var parsedPlainLyrics: AudioLyrics? {
        guard let plainLyrics, let parsed = AudioLyrics(text: plainLyrics) else { return nil }
        return parsed
    }

    var bestAvailableLyrics: AudioLyrics? {
        parsedSyncedLyrics ?? parsedPlainLyrics
    }

    func preferredLyrics(syncedOnly: Bool) -> AudioLyrics? {
        if let synced = parsedSyncedLyrics { return synced }
        if syncedOnly { return nil }
        return parsedPlainLyrics
    }

    private enum CodingKeys: String, CodingKey {
        case id, trackName, artistName, albumName, duration, instrumental, plainLyrics, syncedLyrics
    }

    init(id: Int, trackName: String, artistName: String, albumName: String? = nil,
         duration: Double? = nil, instrumental: Bool = false,
         plainLyrics: String? = nil, syncedLyrics: String? = nil) {
        self.id = id
        self.trackName = trackName
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.instrumental = instrumental
        self.plainLyrics = plainLyrics
        self.syncedLyrics = syncedLyrics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        trackName = try container.decodeIfPresent(String.self, forKey: .trackName) ?? ""
        artistName = try container.decodeIfPresent(String.self, forKey: .artistName) ?? ""
        albumName = try container.decodeIfPresent(String.self, forKey: .albumName)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        instrumental = try container.decodeIfPresent(Bool.self, forKey: .instrumental) ?? false
        plainLyrics = try container.decodeIfPresent(String.self, forKey: .plainLyrics)
        syncedLyrics = try container.decodeIfPresent(String.self, forKey: .syncedLyrics)
    }
}

struct LRCLIBQuery: Equatable, Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: Double?

    init(title: String, artist: String, album: String = "", duration: Double? = nil) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        self.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if let duration, duration.isFinite, duration > 0 {
            self.duration = duration
        } else {
            self.duration = nil
        }
    }

    var canAutoLookup: Bool {
        !title.isEmpty && !artist.isEmpty
    }
}

enum LRCLIBMatchResult: Equatable, Sendable {
    case matched(lyrics: AudioLyrics, record: LRCLIBRecord)
    case instrumental(record: LRCLIBRecord)
    case plainOnlySkipped(record: LRCLIBRecord)
    case ambiguous(candidates: [LRCLIBRecord])
    case notFound
}

/// Fetches synced and plain lyrics from LRCLIB (https://lrclib.net).
/// Only text metadata (title, artist, album) and integer duration are sent; audio is never uploaded.
actor LRCLIBService {
    static let host = "lrclib.net"
    static let maximumResponseBytes = 4 * 1024 * 1024
    static let fallbackDurationTolerance: Double = 3.0

    private let session: URLSession
    private let minimumRequestInterval: TimeInterval
    private var nextRequestTime = Date.distantPast

    init(session: URLSession? = nil, minimumRequestInterval: TimeInterval = 0.25) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 40
            configuration.urlCache = nil
            configuration.httpMaximumConnectionsPerHost = 2
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
        self.minimumRequestInterval = minimumRequestInterval
    }

    /// Two-level automatic lookup:
    /// 1) Exact `/api/get` with album + duration, then without album if 404.
    /// 2) Fallback `/api/search` filtered by normalized title/artist and duration tolerance.
    func lookup(_ query: LRCLIBQuery, syncedOnly: Bool = false) async throws -> LRCLIBMatchResult {
        guard query.canAutoLookup else { return .notFound }
        try Task.checkCancellation()

        if let exact = try await exactGet(trackName: query.title, artistName: query.artist,
                                          albumName: query.album.isEmpty ? nil : query.album,
                                          duration: query.duration) {
            return Self.classify(exact, syncedOnly: syncedOnly)
        }

        if !query.album.isEmpty {
            try Task.checkCancellation()
            if let relaxed = try await exactGet(trackName: query.title, artistName: query.artist,
                                                albumName: nil, duration: query.duration) {
                return Self.classify(relaxed, syncedOnly: syncedOnly)
            }
        }

        try Task.checkCancellation()
        let results = try await search(keyword: nil, trackName: query.title, artistName: query.artist, albumName: nil)
        return Self.selectAutomaticMatch(from: results, for: query, syncedOnly: syncedOnly)
    }

    /// Manual search for the TrackEditor sheet. Supports either free-text `keyword` (`q`)
    /// or structured `track_name` + optional `artist_name` / `album_name`.
    func search(keyword: String? = nil, trackName: String? = nil,
                artistName: String? = nil, albumName: String? = nil) async throws -> [LRCLIBRecord] {
        var items: [URLQueryItem] = []
        let cleanKeyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanTrack = trackName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanArtist = artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanAlbum = albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !cleanKeyword.isEmpty {
            items.append(URLQueryItem(name: "q", value: cleanKeyword))
        } else if !cleanTrack.isEmpty {
            items.append(URLQueryItem(name: "track_name", value: cleanTrack))
            if !cleanArtist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: cleanArtist)) }
            if !cleanAlbum.isEmpty { items.append(URLQueryItem(name: "album_name", value: cleanAlbum)) }
        } else if !cleanArtist.isEmpty {
            items.append(URLQueryItem(name: "q", value: cleanArtist))
        } else {
            return []
        }

        guard let url = Self.endpointURL(path: "/api/search", queryItems: items) else {
            throw Self.invalidResponse()
        }
        guard let data = try await fetch(url: url, allowNotFound: true) else { return [] }
        let decoded: [LRCLIBRecord] = try decode(data)
        var seen = Set<Int>()
        return decoded.filter { seen.insert($0.id).inserted }
    }

    private func exactGet(trackName: String, artistName: String,
                          albumName: String?, duration: Double?) async throws -> LRCLIBRecord? {
        var items = [
            URLQueryItem(name: "track_name", value: trackName),
            URLQueryItem(name: "artist_name", value: artistName)
        ]
        if let albumName, !albumName.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: albumName))
        }
        if let duration {
            let seconds = duration.rounded()
            // A duration-less exact match could select a shorter edition of a long recording.
            guard (1...3600).contains(seconds) else { return nil }
            items.append(URLQueryItem(name: "duration", value: String(Int(seconds))))
        }
        guard let url = Self.endpointURL(path: "/api/get", queryItems: items) else {
            throw Self.invalidResponse()
        }
        guard let data = try await fetch(url: url, allowNotFound: true) else { return nil }
        return try decode(data)
    }

    static func classify(_ record: LRCLIBRecord, syncedOnly: Bool) -> LRCLIBMatchResult {
        if record.instrumental {
            return .instrumental(record: record)
        }
        if let synced = record.parsedSyncedLyrics {
            return .matched(lyrics: synced, record: record)
        }
        if let plain = record.parsedPlainLyrics {
            return syncedOnly ? .plainOnlySkipped(record: record) : .matched(lyrics: plain, record: record)
        }
        return .notFound
    }

    /// Filters `/api/search` records conservatively so batch auto-matching never embeds lyrics
    /// for the wrong song or wrong edit/live version.
    static func selectAutomaticMatch(from records: [LRCLIBRecord], for query: LRCLIBQuery,
                                     syncedOnly: Bool) -> LRCLIBMatchResult {
        guard !records.isEmpty else { return .notFound }
        let expectedTitle = normalizeIdentity(query.title)
        let expectedTitleCore = normalizeCoreTitle(query.title)
        let expectedArtist = normalizeIdentity(query.artist)
        let expectedAlbum = normalizeIdentity(query.album)
        guard !expectedTitle.isEmpty, !expectedArtist.isEmpty else { return .notFound }

        struct ScoredCandidate {
            let record: LRCLIBRecord
            let exactTitle: Bool
            let exactArtist: Bool
            let albumMatches: Bool
            let durationDiff: Double
            let hasSynced: Bool
            let hasPlain: Bool
        }

        var scored: [ScoredCandidate] = []
        for record in records {
            let title = normalizeIdentity(record.trackName)
            let titleCore = normalizeCoreTitle(record.trackName)
            let artist = normalizeIdentity(record.artistName)

            let exactTitle = title == expectedTitle
            let coreTitleMatch = exactTitle || (!expectedTitleCore.isEmpty && titleCore == expectedTitleCore)
            let exactArtist = artist == expectedArtist
            let looseArtistMatch = exactArtist || artistMatches(expected: expectedArtist, candidate: artist)
            guard coreTitleMatch, looseArtistMatch else { continue }

            let durationDiff: Double
            if let expectedDuration = query.duration, let candidateDuration = record.duration,
               candidateDuration.isFinite, candidateDuration > 0 {
                durationDiff = abs(candidateDuration - expectedDuration)
                guard durationDiff <= fallbackDurationTolerance else { continue }
            } else if query.duration != nil {
                // Without candidate duration we cannot verify timestamp alignment in auto-mode.
                continue
            } else {
                durationDiff = 0
            }

            let hasSynced = record.parsedSyncedLyrics != nil
            let hasPlain = record.parsedPlainLyrics != nil
            guard record.instrumental || hasSynced || hasPlain else { continue }

            let candidateAlbum = normalizeIdentity(record.albumName ?? "")
            let albumMatches = !expectedAlbum.isEmpty && !candidateAlbum.isEmpty &&
                (candidateAlbum == expectedAlbum || normalizeCoreTitle(record.albumName ?? "") == normalizeCoreTitle(query.album))

            scored.append(ScoredCandidate(
                record: record,
                exactTitle: exactTitle,
                exactArtist: exactArtist,
                albumMatches: albumMatches,
                durationDiff: durationDiff,
                hasSynced: hasSynced,
                hasPlain: hasPlain
            ))
        }

        guard !scored.isEmpty else { return .notFound }

        // Separate lyric-bearing candidates from instrumental markers.
        let lyricCandidates = scored.filter { $0.hasSynced || $0.hasPlain }
        if lyricCandidates.isEmpty {
            let instrumentals = scored.filter { $0.record.instrumental && $0.exactTitle && $0.exactArtist && $0.durationDiff <= 2.0 }
            if let best = instrumentals.min(by: { $0.durationDiff < $1.durationDiff }) {
                return .instrumental(record: best.record)
            }
            return .notFound
        }

        func sortPool(_ items: [ScoredCandidate]) -> [ScoredCandidate] {
            items.sorted { lhs, rhs in
                if lhs.exactTitle != rhs.exactTitle { return lhs.exactTitle }
                if lhs.exactArtist != rhs.exactArtist { return lhs.exactArtist }
                if lhs.albumMatches != rhs.albumMatches { return lhs.albumMatches }
                if abs(lhs.durationDiff - rhs.durationDiff) > 0.05 {
                    return lhs.durationDiff < rhs.durationDiff
                }
                return lhs.record.id < rhs.record.id
            }
        }

        let syncedCandidates = lyricCandidates.filter(\.hasSynced)
        let pool: [ScoredCandidate]
        if !syncedCandidates.isEmpty {
            pool = syncedCandidates
        } else if syncedOnly {
            let bestPlain = sortPool(lyricCandidates).first!
            return .plainOnlySkipped(record: bestPlain.record)
        } else {
            pool = lyricCandidates
        }

        let ranked = sortPool(pool)
        let best = ranked[0]
        guard let bestLyrics = best.record.preferredLyrics(syncedOnly: syncedOnly) else { return .notFound }

        let bestText = LRCParser.normalizedComparisonText(bestLyrics)
        for candidate in ranked.dropFirst() where candidate.exactTitle == best.exactTitle
            && candidate.exactArtist == best.exactArtist && candidate.albumMatches == best.albumMatches
            && abs(candidate.durationDiff - best.durationDiff) <= 1 {
            if let lyrics = candidate.record.preferredLyrics(syncedOnly: syncedOnly),
               LRCParser.normalizedComparisonText(lyrics) != bestText {
                return .ambiguous(candidates: ranked.map(\.record))
            }
        }
        return .matched(lyrics: bestLyrics, record: best.record)
    }

    private static func endpointURL(path: String, queryItems: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        components.queryItems = queryItems
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url, LRCLIBRedirectDelegate.allows(url) else { return nil }
        return url
    }

    private func waitForSlot() async throws {
        while true {
            try Task.checkCancellation()
            let now = Date()
            let delay = nextRequestTime.timeIntervalSince(now)
            if delay <= 0 {
                nextRequestTime = now.addingTimeInterval(minimumRequestInterval)
                return
            }
            try await Task.sleep(for: .seconds(min(delay, 60)))
        }
    }

    private func fetch(url: URL, allowNotFound: Bool) async throws -> Data? {
        guard LRCLIBRedirectDelegate.allows(url) else { throw Self.invalidResponse() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("MusTag/0.1.0 (https://github.com/mustag)", forHTTPHeaderField: "User-Agent")
        let redirectDelegate = LRCLIBRedirectDelegate()

        for attempt in 0...1 {
            try await waitForSlot()
            try Task.checkCancellation()
            do {
                let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
                defer { bytes.task.cancel() }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, LRCLIBRedirectDelegate.allows(http.url) else {
                    throw Self.invalidResponse()
                }
                if http.statusCode == 404, allowNotFound { return nil }
                if http.statusCode == 429 || http.statusCode == 503 {
                    let seconds = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "")
                    let delay = seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 2
                    nextRequestTime = max(nextRequestTime, Date().addingTimeInterval(delay))
                    if attempt == 0 { continue }
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw MusTagError.message(L10n.text(
                        "LRCLIB is unavailable (HTTP \(http.statusCode)). Try again later.",
                        "LRCLIB 歌词服务暂不可用（HTTP \(http.statusCode)），请稍后重试。"))
                }
                guard response.expectedContentLength <= Self.maximumResponseBytes else { throw Self.responseTooLarge() }
                var data = Data()
                if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
                for try await byte in bytes {
                    guard data.count < Self.maximumResponseBytes else { throw Self.responseTooLarge() }
                    data.append(byte)
                    if data.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
                }
                try Task.checkCancellation()
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError {
                try Task.checkCancellation()
                throw Self.networkError(error)
            } catch let error as MusTagError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw MusTagError.message(L10n.text(
                    "Unable to reach LRCLIB. Check your connection and retry.\n",
                    "无法连接 LRCLIB 歌词服务，请检查网络后重试。\n") + error.localizedDescription)
            }
        }
        throw MusTagError.message(L10n.text(
            "LRCLIB is busy. Try again later.",
            "LRCLIB 服务繁忙，请稍后重试。"))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Self.invalidResponse() }
    }

    private static func responseTooLarge() -> MusTagError {
        .message(L10n.text("The LRCLIB response was too large.", "LRCLIB 返回的数据过大。"))
    }

    private static func invalidResponse() -> MusTagError {
        .message(L10n.text(
            "The LRCLIB lyrics response could not be read. Try again later.",
            "无法读取 LRCLIB 返回的歌词数据，请稍后重试。"))
    }

    private static func networkError(_ error: URLError) -> MusTagError {
        let reason: String
        switch error.code {
        case .timedOut:
            reason = L10n.text("The LRCLIB request timed out. Try again later.",
                               "请求 LRCLIB 超时，请稍后重试。")
        case .notConnectedToInternet:
            reason = L10n.text("No internet connection is available for LRCLIB.",
                               "当前无网络连接，无法访问 LRCLIB。")
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost:
            reason = L10n.text("Unable to connect to LRCLIB. Check your network and retry.",
                               "无法连接 LRCLIB，请检查网络后重试。")
        default:
            reason = L10n.text("LRCLIB lyrics request failed. Try again later.",
                               "LRCLIB 歌词请求失败，请稍后重试。")
        }
        return .message("\(reason) (\(Self.host) · NSURLErrorDomain \(error.code.rawValue))")
    }

    static func normalizeIdentity(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips trailing parenthetical/bracketed edition annotations such as `(Remastered 2020)` or `- Single`
    /// only for fallback title comparison while preserving strict duration alignment.
    static func normalizeCoreTitle(_ value: String) -> String {
        var result = normalizeIdentity(value)
        let patterns = [
            #"\s*[\(\[（【][^)\]）】]*(?:remaster|deluxe|single|version|edit|feat\.?|ft\.?|explicit|clean|bonus)[^)\]）】]*[\)\]）】]\s*$"#,
            #"\s*[-–—]\s*(?:remaster(?:ed)?|single|album version|radio edit|deluxe).*$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let ns = result as NSString
                result = regex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            }
        }
        return normalizeIdentity(result)
    }

    private static func artistMatches(expected: String, candidate: String) -> Bool {
        func tokens(_ text: String) -> Set<String> {
            let separators = CharacterSet(charactersIn: ",;&/、")
            let normalized = text
                .replacingOccurrences(of: " feat. ", with: ",")
                .replacingOccurrences(of: " ft. ", with: ",")
                .replacingOccurrences(of: " featuring ", with: ",")
                .replacingOccurrences(of: " & ", with: ",")
                .replacingOccurrences(of: " x ", with: ",")
            return Set(normalized.components(separatedBy: separators)
                .map { normalizeIdentity($0) }
                .filter { !$0.isEmpty })
        }
        let lhs = tokens(expected)
        let rhs = tokens(candidate)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs == rhs || lhs.isSubset(of: rhs) || rhs.isSubset(of: lhs)
    }
}

/// Keep all LRCLIB requests and redirects strictly on HTTPS `lrclib.net`.
final class LRCLIBRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return host == LRCLIBService.host
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allows(request.url) ? request : nil)
    }
}
