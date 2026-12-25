import Foundation

/// Reads only bounded headers and Ogg pages. Offsets and lengths are checked before every seek.
struct AudioContainer {
    let size: UInt64
    let read: (UInt64, Int) throws -> Data

    private func invalid() -> MusTagError { NativeAudio.invalidAudio() }

    func riff(wave: Bool) throws -> [AudioPayloadRange] {
        let header = try read(0, 12)
        let rf64 = wave && header.starts(with: "RF64".utf8)
        guard wave ? (header.starts(with: "RIFF".utf8) || rf64) && header.matches("WAVE", at: 8)
                   : header.starts(with: "FORM".utf8) && (header.matches("AIFF", at: 8) || header.matches("AIFC", at: 8))
        else { throw invalid() }
        let declaredSize = header.number(4, 4, little: wave)
        let containerEnd = rf64 ? size : declaredSize + 8
        if rf64 {
            guard declaredSize == UInt32.max else { throw invalid() }
        } else if containerEnd != size {
            // Some WAV writers append one ID3v1 tag outside RIFF. Never count it as chunk data or padding.
            guard wave, containerEnd >= 12, containerEnd + 128 == size,
                  try read(containerEnd, 3).starts(with: "TAG".utf8) else { throw invalid() }
        }
        var audioLength: UInt64?
        var formatFound = false
        var id3Found = false
        var ranges: [AudioPayloadRange] = []
        var offset: UInt64 = 12
        var chunks = 0
        while offset < containerEnd {
            try Task.checkCancellation()
            chunks += 1
            guard chunks <= 131_072, containerEnd - offset >= 8 else { throw invalid() }
            let chunk = try read(offset, 8)
            var length = chunk.number(4, 4, little: wave)
            offset += 8
            if rf64 && offset == 20 {
                guard chunk.starts(with: "ds64".utf8), length >= 28 else { throw invalid() }
                let ds = try read(offset, 28)
                guard ds.number(0, 8) == size - 8, 28 + ds.number(24, 4) * 12 <= length else { throw invalid() }
                audioLength = ds.number(8, 8)
            }
            let isAudio = chunk.starts(with: (wave ? "data" : "SSND").utf8)
            if rf64 && isAudio && length == UInt32.max {
                guard let audioLength else { throw invalid() }
                length = audioLength
            }
            guard length <= containerEnd - offset, length + length % 2 <= containerEnd - offset else { throw invalid() }
            if chunk.starts(with: (wave ? "fmt " : "COMM").utf8) {
                let minimum = wave ? 16 : (header.matches("AIFC", at: 8) ? 22 : 18)
                guard !formatFound, length >= minimum else { throw invalid() }
                let fmt = try read(offset, wave ? 16 : 18)
                guard (1...32).contains(fmt.number(wave ? 2 : 0, 2, little: wave)) else { throw invalid() }
                if wave {
                    guard fmt.number(0, 2) > 0, fmt.number(4, 4) > 0, fmt.number(12, 2) > 0 else { throw invalid() }
                } else {
                    // A positive, normal 80-bit extended sample rate has its explicit integer bit set.
                    guard fmt.number(2, 4, little: false) > 0, fmt.number(6, 2, little: false) > 0,
                          (1..<0x7fff).contains(fmt.number(8, 2, little: false)), fmt[10] & 0x80 != 0
                    else { throw invalid() }
                }
                formatFound = true
            } else if isAudio {
                var skip: UInt64 = 0
                if !wave {
                    guard length >= 8 else { throw invalid() }
                    skip = 8 + (try read(offset, 4)).number(0, 4, little: false)
                }
                guard length > skip else { throw invalid() }
                ranges.append((offset + skip, length - skip))
            } else {
                if chunk.starts(with: "ID3 ".utf8) || chunk.starts(with: "id3 ".utf8) {
                    guard !id3Found else { throw invalid() }
                    id3Found = true
                }
                guard length <= 64 * 1024 * 1024 else { throw invalid() }
            }
            offset += length + length % 2
        }
        guard formatFound, !ranges.isEmpty else { throw invalid() }
        return ranges
    }

    private func tagEnd() throws -> UInt64 {
        var end = size
        if end >= 128, try read(end - 128, 3).starts(with: "TAG".utf8),
           !(end >= 131 && (try? read(end - 131, 8)) == Data("APETAGEX".utf8)) { end -= 128 }
        if end >= 32 {
            let footer = try read(end - 32, 32)
            if footer.starts(with: "APETAGEX".utf8) {
                let length = footer.number(12, 4)
                guard [1000, 2000].contains(footer.number(8, 4)), length >= 32, length <= end,
                      length <= 64 * 1024 * 1024, footer.number(16, 4) <= (length - 32) / 9 else { throw invalid() }
                end -= length
                if footer.number(20, 4) & 0x80000000 != 0 {
                    guard end >= 32, try read(end - 32, 8).starts(with: "APETAGEX".utf8) else { throw invalid() }
                    end -= 32
                }
            }
        }
        return end
    }

    func wavPack() throws -> [AudioPayloadRange] {
        let end = try tagEnd()
        var offset: UInt64 = 0
        var nextFrame: UInt64 = 0
        var activeGroup: UInt64?
        var totalFrames: UInt64?
        while offset < end {
            try Task.checkCancellation()
            let h = try read(offset, 32)
            let length = h.number(4, 4) + 8
            guard h.starts(with: "wvpk".utf8), (0x402...0x410).contains(h.number(8, 2)),
                  length >= 32, length <= min(end - offset, 16 * 1024 * 1024),
                  h.number(20, 4) <= 2_000_000 else { throw invalid() }
            let count = h.number(20, 4)
            if count > 0 {
                let flags = h.number(24, 4)
                let first = flags & 0x800 != 0
                let last = flags & 0x1000 != 0
                guard h.number(16, 4) + (UInt64(h[10]) << 32) == nextFrame,
                      first == (activeGroup == nil), activeGroup == nil || activeGroup == count else { throw invalid() }
                if first {
                    let low = h.number(12, 4)
                    if low != UInt32.max && low != 0 {
                        let total = low + UInt64(h[11]) * UInt64(UInt32.max)
                        guard totalFrames == nil || totalFrames == total else { throw invalid() }
                        totalFrames = total
                    }
                    activeGroup = count
                }
                if last { nextFrame += count; activeGroup = nil }
            }
            offset += length
        }
        guard nextFrame > 0, activeGroup == nil, totalFrames == nil || totalFrames == nextFrame else { throw invalid() }
        return [(0, end)]
    }

    func ape() throws -> [AudioPayloadRange] {
        let end = try tagEnd()
        var start: UInt64 = 0
        let id = try read(0, 10)
        if id.starts(with: "ID3".utf8) {
            guard (2...4).contains(id[3]), id[6...9].allSatisfy({ $0 < 128 }) else { throw invalid() }
            start = 10 + id[6...9].reduce(0) { ($0 << 7) + UInt64($1) }
            if id[3] == 4 && id[5] & 16 != 0 { start += 10 }
        }
        let d = try read(start, 32)
        let version = d.number(4, 2)
        guard start < end, d.starts(with: "MAC ".utf8), (3800...3990).contains(version) else { throw invalid() }
        if version >= 3980 {
            let desc = d.number(8, 4), header = d.number(12, 4), table = d.number(16, 4)
            let prefix = desc + header + table + d.number(20, 4)
            let frames = d.number(24, 8)
            let trailer = (try read(start + 32, 4)).number(0, 4)
            guard desc >= 52, header >= 24, table % 4 == 0, d.number(20, 4) <= 32 * 1024 * 1024,
                  prefix < end - start, frames > 0,
                  frames <= end - start - prefix, trailer == end - start - prefix - frames else { throw invalid() }
            let h = try read(start + desc, 24)
            let count = h.number(12, 4), blocks = h.number(4, 4), last = h.number(8, 4)
            guard count > 0, count * 4 <= table, table <= 32 * 1024 * 1024,
                  blocks > 0, blocks <= 1_179_648, last > 0, last <= blocks,
                  [8, 16, 24, 32].contains(h.number(16, 2)), (1...32).contains(h.number(18, 2)),
                  (1...768_000).contains(h.number(20, 4)),
                  blocks * h.number(18, 2) * 4 <= 64 * 1024 * 1024 else { throw invalid() }
            try validateAPESeeks(offset: start + desc + header, count: count, first: prefix, end: prefix + frames)
        } else {
            let count = d.number(24, 4), flags = d.number(8, 2)
            var table = start + 32 + (flags & 4 != 0 ? 4 : 0)
            var entries = count
            if flags & 16 != 0 {
                entries = try read(table, 4).number(0, 4)
                table += 4
            }
            let waveHeader = flags & 32 == 0 ? d.number(16, 4) : 0
            let blocks: UInt64 = version >= 3950 ? 294912 : (version >= 3900 || d.number(6, 2) == 4000 ? 73728 : 9216)
            guard entries >= count, entries <= 8_388_608, waveHeader <= 32 * 1024 * 1024,
                  d.number(28, 4) <= blocks else { throw invalid() }
            table += waveHeader
            let prefix = table - start + entries * (version <= 3800 ? 5 : 4)
            guard (1...2).contains(d.number(10, 2)), (1...192_000).contains(d.number(12, 4)),
                  count > 0, d.number(28, 4) > 0, count * 4 <= end - start,
                  prefix + d.number(20, 4) < end - start else { throw invalid() }
            try validateAPESeeks(offset: table, count: count, first: prefix, end: end - start - d.number(20, 4))
        }
        return [(start, end - start)]
    }

    // The SDK allocates its compressed frame buffer from consecutive seek entries.
    // Check only used entries (the table can have spare slots), including 32-bit wrap.
    private func validateAPESeeks(offset: UInt64, count: UInt64, first: UInt64, end: UInt64) throws {
        var previous = first, high = first & ~UInt64(UInt32.max)
        var index: UInt64 = 0
        while index < count {
            try Task.checkCancellation()
            let n = min(count - index, 4096)
            let entries = try read(offset + 4 * index, Int(n * 4))
            for j in 0..<Int(n) {
                let low = entries.number(4 * j, 4)
                if low < (previous & UInt64(UInt32.max)) { high += 1 << 32 }
                let current = high + low
                let initial = index == 0 && j == 0
                guard current < end, initial ? current == first : current > previous,
                      current - previous <= 64 * 1024 * 1024 else { throw invalid() }
                previous = current
            }
            index += n
        }
        guard end - previous <= 64 * 1024 * 1024 else { throw invalid() }
    }

    func ogg(opus: Bool) throws -> [AudioPayloadRange] {
        let prefixes = opus ? ["OpusHead", "OpusTags"] : ["\u{1}vorbis", "\u{3}vorbis", "\u{5}vorbis"]
        var packet = 0, packetLength = 0
        var offset: UInt64 = 0, sequence: UInt64 = 0
        var serial: UInt64?
        var continued = false, eos = false
        var ranges: [AudioPayloadRange] = []
        while offset < size {
            try Task.checkCancellation()
            let h = try read(offset, 27)
            guard sequence < 1_000_000 else { throw invalid() }
            let flags = h[5], id = h.number(14, 4)
            guard h.starts(with: "OggS".utf8), h[4] == 0, flags < 8, !eos,
                  (flags & 2 != 0) == (offset == 0), (flags & 1 != 0) == continued,
                  serial == nil || serial == id, h.number(18, 4) == sequence else { throw invalid() }
            serial = id
            sequence = (sequence + 1) & 0xffffffff
            eos = flags & 4 != 0
            let laces = try read(offset + 27, Int(h[26]))
            let body = offset + 27 + UInt64(laces.count)
            let length = laces.reduce(0) { $0 + Int($1) }
            let bytes = try read(body, length)
            guard MTVerifyOggPage(h + laces, bytes) else { throw invalid() }
            var position = 0, audioStart = length
            for lace in laces {
                if packet < prefixes.count {
                    let prefix = prefixes[packet]
                    if packetLength == 0 {
                        guard Int(lace) >= prefix.utf8.count, bytes.matches(prefix, at: position) else { throw invalid() }
                        if packet == 0 {
                            if opus {
                                guard lace >= 19, bytes[position + 8] < 16,
                                      (1...32).contains(bytes[position + 9]) else { throw invalid() }
                            } else {
                                guard lace == 30, bytes.number(position + 7, 4) == 0,
                                      (1...32).contains(bytes[position + 11]),
                                      (1...768_000).contains(bytes.number(position + 12, 4)) else { throw invalid() }
                            }
                        }
                    }
                } else { audioStart = min(audioStart, position) }
                position += Int(lace)
                packetLength += Int(lace)
                guard packetLength <= 32 * 1024 * 1024 else { throw invalid() }
                continued = lace == 255
                if !continued { packet += 1; packetLength = 0 }
            }
            if audioStart < length { ranges.append((body + UInt64(audioStart), UInt64(length - audioStart))) }
            offset = body + UInt64(length)
        }
        guard eos, !continued, !ranges.isEmpty else { throw invalid() }
        return ranges
    }
}

extension Data {
    fileprivate func matches(_ text: String, at index: Int) -> Bool {
        self[index...].starts(with: text.utf8)
    }

    fileprivate func number(_ index: Int, _ count: Int, little: Bool = true) -> UInt64 {
        let bytes = self[index..<(index + count)]
        return little ? bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
                      : bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }
}
