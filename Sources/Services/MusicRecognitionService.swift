import Foundation

enum AutomaticMatchDecision: Sendable {
    case selected(MetadataCandidate)
    case ambiguous
    case noMatch
}

/// Audio recognition with optional, exact Apple Music catalog supplementation.
/// Shazam receives an audio signature generated on the device.
actor MusicRecognitionService {
    typealias ShazamProvider = @Sendable (URL) async throws -> [ShazamRecognitionResult]
    typealias AppleMusicProvider = @Sendable (String) async throws -> AppleMusicSongMetadata?

    private let shazamProvider: ShazamProvider
    private let appleMusicProvider: AppleMusicProvider

    init(shazamProvider: @escaping ShazamProvider = { try await ShazamRecognitionService.recognize(url: $0) },
         appleMusicProvider: @escaping AppleMusicProvider = { try await AppleMusicMetadataService.song(id: $0) }) {
        self.shazamProvider = shazamProvider
        self.appleMusicProvider = appleMusicProvider
    }

    func identify(url: URL, lookUpAppleMusic: Bool = true) async throws -> [MetadataCandidate] {
        try Task.checkCancellation()
        let staged = try Self.stageForReading(url)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        let matches = try await shazamProvider(staged)
        try Task.checkCancellation()
        let baseMatches = Self.uniqueCandidates(matches.compactMap(Self.shazamCandidate))
        guard lookUpAppleMusic else { return baseMatches }
        var candidates: [MetadataCandidate] = []
        for base in baseMatches {
            try Task.checkCancellation()
            candidates += try await supplementShazam(base)
        }
        return candidates
    }

    /// Supplement one catalog edition only. Missing data must never trigger a title search
    /// or mix positions from another album into the matched Apple Music edition.
    private func supplementShazam(_ base: MetadataCandidate) async throws -> [MetadataCandidate] {
        var fallback = base
        guard let id = AppleMusicMetadataService.normalizedID(base.shazamMetadata?.appleMusicID ?? "") else {
            fallback.supplementationNotice = Self.supplementationUnavailable(L10n.text(
                "Album details could not be requested without a valid song ID.",
                "缺少有效的歌曲标识，无法查询专辑信息。"))
            return [fallback]
        }
        do {
            guard let song = try await appleMusicProvider(id) else {
                try Task.checkCancellation()
                fallback.supplementationNotice = Self.supplementationUnavailable(L10n.text(
                    "No exact match for this song ID was found in the current catalog.",
                    "当前曲库中未找到与此歌曲标识完全一致的结果。"))
                return [fallback]
            }
            try Task.checkCancellation()
            guard song.id == id else {
                fallback.supplementationNotice = Self.supplementationUnavailable(L10n.text(
                    "The album details have a different song ID and were not applied.",
                    "专辑信息中的歌曲标识与请求不一致，未采用该专辑信息。"))
                return [fallback]
            }
            if let expected = Self.normalizedISRC(base.isrc),
               let actual = Self.normalizedISRC(song.isrc), expected != actual {
                fallback.supplementationNotice = Self.supplementationUnavailable(L10n.text(
                    "The recording identifiers (ISRC) do not match. Album details were not applied.",
                    "录音标识（ISRC）不一致，未采用该专辑信息。"))
                return [fallback]
            }
            let tags = Self.appleMusicTags(song)
            // An album title anchors the release-specific fields. Without it, the user
            // cannot review which edition the date and positions belong to.
            guard !tags.album.isEmpty else {
                fallback.supplementationNotice = Self.supplementationUnavailable(L10n.text(
                    "The match has no album name. Release details were not applied because the edition could not be identified.",
                    "匹配结果未返回专辑名称，无法确定版本，未采用发行信息。"))
                return [fallback]
            }
            var candidate = base
            candidate.tags = Self.fillingMissing(base.tags, with: tags)
            candidate.appleMusicMetadata = song
            candidate.duration = song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            candidate.appleMusicURL = Self.validatedAppleMusicURL(song.url) ?? base.appleMusicURL
            candidate.artworkURL = song.artworkURL.flatMap {
                CoverArtRedirectDelegate.allows($0, provider: .shazam) ? $0 : nil
            } ?? base.artworkURL
            candidate.detail = L10n.text("Includes album details", "含专辑信息")
            let complete = !tags.year.isEmpty && !tags.trackNumber.isEmpty && !tags.discNumber.isEmpty
            candidate.hasIncompleteReleaseInfo = !complete
            if !complete {
                candidate.supplementationNotice = L10n.text(
                    "Only some release details are available for this edition.",
                    "此版本仅有部分发行信息。")
            }
            return [candidate]
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            fallback.hasIncompleteReleaseInfo = true
            fallback.supplementationNotice = Self.supplementationUnavailable(
                AppleMusicMetadataService.diagnosticMessage(for: error))
            return [fallback]
        }
    }

    private static func supplementationUnavailable(_ reason: String) -> String {
        reason + "\n" + L10n.text("The match still includes the basic song tags.", "匹配结果中已保留歌曲基础标签。")
    }

    static func appleMusicTags(_ song: AppleMusicSongMetadata) -> AudioTags {
        func clean(_ value: String?) -> String { value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func position(_ value: Int?) -> String { value.flatMap { $0 > 0 ? String($0) : nil } ?? "" }
        return AudioTags(title: clean(song.title), artist: clean(song.artist), album: clean(song.albumTitle),
            albumArtist: clean(song.albumArtist), year: song.tagReleaseDate ?? "", trackNumber: position(song.trackNumber),
            discNumber: position(song.discNumber), genre: GenreLocalization.localized(song.genres))
    }

    static func normalizedISRC(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "").uppercased()
        return normalized.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil ? normalized : nil
    }

    private static func shazamCandidate(_ match: ShazamRecognitionResult) -> MetadataCandidate? {
        let title = match.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !match.id.isEmpty else { return nil }
        // A catalog song is one choice even when Shazam returns multiple identifiers
        // for it. Keep this identity unchanged if catalog supplementation is unavailable.
        let id = AppleMusicMetadataService.normalizedID(match.appleMusicID)
            .map { "shazam:appleMusic:\($0)" } ?? "shazam:\(match.id)"
        return MetadataCandidate(id: id,
            tags: AudioTags(title: title, artist: match.artist, genre: GenreLocalization.localized(match.genres)),
            detail: L10n.text("Basic song details", "歌曲基础信息"),
            artworkURL: match.artworkURL, appleMusicURL: validatedAppleMusicURL(match.appleMusicURL),
            isrc: match.isrc, shazamMetadata: match)
    }

    private static func validatedAppleMusicURL(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "music.apple.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }

    private static func fillingMissing(_ primary: AudioTags, with supplement: AudioTags) -> AudioTags {
        var result = primary
        for field in TagField.allCases where field.value(in: primary).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            field.set(field.value(in: supplement), in: &result)
        }
        return result
    }

    static func automaticMatch(from candidates: [MetadataCandidate]) -> AutomaticMatchDecision {
        let matches = uniqueCandidates(candidates)
        guard let match = matches.first else { return .noMatch }
        guard matches.count == 1, !match.tags.title.isEmpty else { return .ambiguous }
        return .selected(match)
    }

    private static func uniqueCandidates(_ candidates: [MetadataCandidate]) -> [MetadataCandidate] {
        var seen: Set<String> = []
        return candidates.filter { candidate in
            let id: String
            if let catalogID = AppleMusicMetadataService.normalizedID(candidate.shazamMetadata?.appleMusicID) {
                id = "shazam:appleMusic:\(catalogID)"
            } else {
                id = candidate.id
            }
            return seen.insert(id).inserted
        }
    }

    private static func stageForReading(_ url: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-recognition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(url.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinated in
            do {
                try Task.checkCancellation()
                try FileManager.default.copyItem(at: coordinated, to: destination)
            } catch { copyError = error }
        }
        if let error = coordinationError ?? (copyError as NSError?) {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return destination
    }
}
