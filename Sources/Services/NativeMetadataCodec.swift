import Foundation

struct NativeMetadataCodec: AudioMetadataCodec {
    func read(from url: URL) throws -> AudioSnapshot {
        try NativeAudio.validateContainer(url: url)
        return try Self.readMetadata(fromValidatedFile: url)
    }

    static func readMetadata(fromValidatedFile url: URL) throws -> AudioSnapshot {
        let raw = try MTTagBridge.read(url: url)
        let tags = raw["tags"] as? [String: String] ?? [:]
        let image = raw["artwork"] as? [String: Any]
        let artwork: AudioArtwork?
        if let data = image?["data"] as? Data, let mimeType = image?["mimeType"] as? String {
            artwork = AudioArtwork(data: data, mimeType: mimeType)
        } else { artwork = nil }
        let payload = raw["lyrics"] as? [String: Any]
        let lyrics = parseLyrics(payload)
        return AudioSnapshot(tags: AudioTags(
            title: tags["title"] ?? "", artist: tags["artist"] ?? "",
            album: tags["album"] ?? "", albumArtist: tags["albumArtist"] ?? "",
            year: tags["year"] ?? "", trackNumber: tags["trackNumber"] ?? "",
            discNumber: tags["discNumber"] ?? "", genre: tags["genre"] ?? ""
        ), duration: (raw["duration"] as? NSNumber)?.doubleValue ?? 0, artwork: artwork, lyrics: lyrics.lyrics,
           hasID3v2SyncedLyricsFrame: lyrics.hasSYLT, id3LyricsLanguage: payload?["language"] as? String)
    }

    private static func parseLyrics(_ payload: [String: Any]?) -> (lyrics: AudioLyrics?, hasSYLT: Bool) {
        guard let payload else { return (nil, false) }
        let rawText = payload["text"] as? String
        let rawSYLT = payload["syltLines"] as? [[String: Any]]
        let rawSYLTLines: [LyricsLine] = (rawSYLT ?? []).compactMap { entry in
            guard let time = entry["time"] as? NSNumber, let text = entry["text"] as? String else { return nil }
            return LyricsLine(timeMilliseconds: time.uint32Value, text: text)
        }
        let syltLines = LRCParser.linesFromSYLT(rawSYLTLines)
        let hasSYLT = !syltLines.isEmpty
        if let rawText, let parsed = AudioLyrics(text: rawText), parsed.kind == .synced {
            return (parsed, hasSYLT)
        }
        if !syltLines.isEmpty, let parsed = AudioLyrics(syncedLines: syltLines) {
            return (parsed, true)
        }
        if let rawText, let parsed = AudioLyrics(text: rawText) {
            return (parsed, hasSYLT)
        }
        return (nil, hasSYLT)
    }

    func write(_ tags: AudioTags, to url: URL) throws {
        try NativeAudio.validateContainer(url: url)
        try MTTagBridge.write(tags: [
            "title": tags.title, "artist": tags.artist, "album": tags.album,
            "albumArtist": tags.albumArtist, "year": tags.year,
            "trackNumber": tags.trackNumber, "discNumber": tags.discNumber, "genre": tags.genre
        ], to: url)
    }

    func writeArtwork(_ artwork: AudioArtwork, to url: URL) throws {
        try NativeAudio.validateContainer(url: url)
        try MTTagBridge.writeArtwork(artwork.data, mimeType: artwork.mimeType, to: url)
    }

    func writeLyrics(_ lyrics: AudioLyrics?, to url: URL) throws {
        try NativeAudio.validateContainer(url: url)
        let syncedPayload: [[String: Any]]? = lyrics.flatMap { value in
            let lines = value.syncedLines
            guard !lines.isEmpty else { return nil }
            return lines.map { ["time": NSNumber(value: $0.timeMilliseconds), "text": $0.text] }
        }
        try MTTagBridge.writeLyrics(lyrics?.text, syncedLines: syncedPayload, to: url)
    }
}
