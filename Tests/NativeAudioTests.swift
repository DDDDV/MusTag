import AVFoundation
import UIKit
import XCTest
@testable import MusTag

final class NativeAudioTests: XCTestCase {
    func testCoverRoundTripAndReplacementPreserveTagsAndAudioInEveryFormat() throws {
        let first = try artwork(color: .red, jpeg: false)
        let replacement = try artwork(color: .blue, jpeg: true)
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let copy = try audioCopy(ext)
            defer { try? FileManager.default.removeItem(at: copy) }
            let codec = NativeMetadataCodec()
            let before = try NativeAudio.payloadHash(url: copy)
            let originalTags = try codec.read(from: copy).tags
            try codec.writeArtwork(first, to: copy)
            XCTAssertEqual(try codec.read(from: copy).artwork, first, ext)
            XCTAssertEqual(try codec.read(from: copy).tags, originalTags, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), before, ext)

            var tags = originalTags
            tags.title = "Cover preserved during text edit"
            try codec.write(tags, to: copy)
            XCTAssertEqual(try codec.read(from: copy).artwork, first, ext)

            try codec.writeArtwork(replacement, to: copy)
            XCTAssertEqual(try codec.read(from: copy).artwork, replacement, ext)
            XCTAssertEqual(try codec.read(from: copy).tags, tags, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), before, ext)
            XCTAssertNil(try Data(contentsOf: copy).range(of: first.data), "Old front cover must be replaced, not accumulated: \(ext)")
        }
    }

    func testInvalidCoverCannotChangeAudioFile() throws {
        let valid = try artwork(color: .red, jpeg: false)
        let invalid = [
            AudioArtwork(data: Data("not an image".utf8), mimeType: "image/png"),
            AudioArtwork(data: valid.data, mimeType: "image/jpeg"),
            AudioArtwork(data: Data(repeating: 0, count: 8 * 1024 * 1024 + 1), mimeType: "image/png")
        ]
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let copy = try audioCopy(ext)
            defer { try? FileManager.default.removeItem(at: copy) }
            let before = try Data(contentsOf: copy)
            for image in invalid {
                XCTAssertThrowsError(try NativeMetadataCodec().writeArtwork(image, to: copy), ext)
                XCTAssertEqual(try Data(contentsOf: copy), before, ext)
            }
        }
    }

    func testCoverOnlySaveBacksUpAndRestoresExactOriginalBytesInEveryFormat() async throws {
        let originalArtwork = try artwork(color: .red, jpeg: false)
        let replacement = try artwork(color: .blue, jpeg: true)
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let copy = try audioCopy(ext)
            let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(at: copy)
                try? FileManager.default.removeItem(at: state)
            }
            let codec = NativeMetadataCodec()
            try codec.writeArtwork(originalArtwork, to: copy)
            let originalBytes = try Data(contentsOf: copy)
            let payload = try NativeAudio.payloadHash(url: copy)
            let store = AudioFileStore(codec: codec, storageDirectory: state)
            let imported = try await store.importFiles(from: [copy])
            var document = try XCTUnwrap(imported.documents.first, imported.failures.joined(separator: "; "))
            let local = document.url
            XCTAssertEqual(document.originalArtwork, ArtworkReference(originalArtwork), ext)
            document.draftArtwork = try await store.storeArtwork(replacement)
            XCTAssertTrue(document.hasChanges, ext)
            let (saved, backup) = try await store.save(document)
            XCTAssertFalse(saved.hasChanges, ext)
            XCTAssertEqual(saved.originalArtwork, ArtworkReference(replacement), ext)
            XCTAssertEqual(try codec.read(from: local).artwork, replacement, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: local), payload, ext)
            try assertMetadataOnlyBackup(backup, original: originalBytes, audioURL: local)
            let preview = try await store.previewRestore(backup)
            XCTAssertTrue(preview.coverChanged, ext)
            XCTAssertEqual(preview.currentCover, replacement, ext)
            XCTAssertEqual(preview.restoredCover, originalArtwork, ext)
            let restored = try await store.restore(backup)
            XCTAssertEqual(restored.originalArtwork, ArtworkReference(originalArtwork), ext)
            XCTAssertEqual(restored.draftArtwork, ArtworkReference(originalArtwork), ext)
            XCTAssertFalse(restored.hasChanges, ext)
            XCTAssertEqual(try Data(contentsOf: copy), originalBytes)
            XCTAssertEqual(try Data(contentsOf: local), originalBytes, ext)
        }
    }

    func testAddingFirstCoverThenUndoRemovesItInEveryFormat() async throws {
        let cover = try artwork(color: .orange, jpeg: false)
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let copy = try audioCopy(ext)
            let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(at: copy)
                try? FileManager.default.removeItem(at: state)
            }
            if ext == "flac" { try removeFLACPictures(from: copy) }
            let original = try Data(contentsOf: copy)
            let codec = NativeMetadataCodec()
            XCTAssertNil(try codec.read(from: copy).artwork, "The fixture must start without cover art: \(ext)")
            let store = AudioFileStore(codec: codec, storageDirectory: state)
            let imported = try await store.importFiles(from: [copy])
            var document = try XCTUnwrap(imported.documents.first)
            let local = document.url
            document.draftArtwork = try await store.storeArtwork(cover)
            let (_, backup) = try await store.save(document)
            XCTAssertEqual(try codec.read(from: local).artwork, cover, ext)
            let preview = try await store.previewRestore(backup)
            XCTAssertTrue(preview.coverChanged, ext)
            XCTAssertEqual(preview.currentCover, cover, ext)
            XCTAssertNil(preview.restoredCover, ext)
            let restored = try await store.restore(backup)
            XCTAssertNil(restored.originalArtwork, ext)
            XCTAssertNil(try codec.read(from: local).artwork, ext)
            XCTAssertEqual(try Data(contentsOf: copy), original)
            XCTAssertEqual(try Data(contentsOf: local), original, ext)
        }
    }

    func testMetadataBackupsRestoreMultipleSavesInReverseOrderInEveryFormat() async throws {
        let firstCover = try artwork(color: .red, jpeg: false)
        let secondCover = try artwork(color: .blue, jpeg: true)
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let copy = try audioCopy(ext)
            let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(at: copy)
                try? FileManager.default.removeItem(at: state)
            }
            let original = try Data(contentsOf: copy)
            let originalPayload = try NativeAudio.payloadHash(url: copy)
            let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
            let imported = try await store.importFiles(from: [copy])
            var firstEdit = try XCTUnwrap(imported.documents.first)
            let local = firstEdit.url
            firstEdit.draft.title = "First saved title"
            firstEdit.draftArtwork = try await store.storeArtwork(firstCover)
            let (first, firstBackup) = try await store.save(firstEdit)
            let firstBytes = try Data(contentsOf: local)
            var secondEdit = first
            secondEdit.draft.title = "Second saved title"
            secondEdit.draft.artist = "Second saved artist"
            secondEdit.draftArtwork = try await store.storeArtwork(secondCover)
            let (_, secondBackup) = try await store.save(secondEdit)
            let secondBytes = try Data(contentsOf: local)
            do {
                _ = try await store.restore(firstBackup)
                XCTFail("An older metadata snapshot must not overwrite newer edits: \(ext)")
            } catch { }
            XCTAssertEqual(try Data(contentsOf: local), secondBytes, ext)

            let relaunched = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
            _ = try await relaunched.restore(secondBackup)
            XCTAssertEqual(try Data(contentsOf: local), firstBytes, ext)
            _ = try await relaunched.restore(firstBackup)
            XCTAssertEqual(try Data(contentsOf: local), original, ext)
            XCTAssertEqual(try Data(contentsOf: copy), original)
            XCTAssertEqual(try NativeAudio.payloadHash(url: local), originalPayload, ext)
        }
    }

    func testMP3MetadataUndoRestoresMultipleCoversMultivalueAndUnknownFramesExactly() async throws {
        let copy = try audioCopy("mp3")
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.removeItem(at: state)
        }
        var audio = try Data(contentsOf: copy)
        if audio.starts(with: Data("ID3".utf8)), audio.count >= 10 {
            let size = audio[6..<10].reduce(0) { ($0 << 7) | Int($1) }
            audio.removeFirst(10 + size + (audio[5] & 0x10 != 0 ? 10 : 0))
        }
        func frame(_ name: String, _ body: Data) -> Data {
            Data(name.utf8) + syncSafe(body.count) + Data([0, 0]) + body
        }
        func picture(_ artwork: AudioArtwork, type: UInt8) -> Data {
            frame("APIC", Data([0]) + Data(artwork.mimeType.utf8) + Data([0, type, 0]) + artwork.data)
        }
        let front = try artwork(color: .red, jpeg: false)
        let back = try artwork(color: .green, jpeg: false)
        let replacement = try artwork(color: .blue, jpeg: true)
        let unknown = frame("ZZZZ", Data("private untouched metadata".utf8))
        let artists = frame("TPE1", Data([3]) + Data("First Artist\0Second Artist".utf8))
        let frames = picture(front, type: 3) + picture(back, type: 4) + unknown + artists
        let original = Data([73, 68, 51, 4, 0, 0]) + syncSafe(frames.count) + frames + audio
        try original.write(to: copy)
        let originalPayload = try NativeAudio.payloadHash(url: copy)
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let imported = try await store.importFiles(from: [copy])
        var document = try XCTUnwrap(imported.documents.first, imported.failures.joined(separator: "; "))
        let local = document.url
        XCTAssertEqual(document.originalArtwork, ArtworkReference(front))
        XCTAssertTrue(document.original.artist.contains("First Artist"))
        XCTAssertTrue(document.original.artist.contains("Second Artist"))
        document.draft.title = "New title"
        document.draft.artist = "Replacement artist"
        document.draftArtwork = try await store.storeArtwork(replacement)
        let (_, backup) = try await store.save(document)
        let backupData = try Data(contentsOf: backup.backupURL)
        XCTAssertNotNil(backupData.range(of: front.data))
        XCTAssertNotNil(backupData.range(of: back.data))
        XCTAssertNotNil(backupData.range(of: unknown))
        XCTAssertNotNil(backupData.range(of: artists))
        XCTAssertEqual(try NativeAudio.payloadHash(url: local), originalPayload)
        _ = try await store.restore(backup)
        XCTAssertEqual(try Data(contentsOf: copy), original)
        XCTAssertEqual(try Data(contentsOf: local), original)
    }

    func testMP3CoverReplacementPreservesBackCoverAndPrefersFront() throws {
        let copy = try audioCopy("mp3")
        defer { try? FileManager.default.removeItem(at: copy) }
        var audio = try Data(contentsOf: copy)
        if audio.starts(with: Data("ID3".utf8)), audio.count >= 10 {
            let tagSize = audio[6..<10].reduce(0) { ($0 << 7) | Int($1) }
            audio.removeFirst(10 + tagSize + (audio[5] & 0x10 != 0 ? 10 : 0))
        }
        let back = try artwork(color: .green, jpeg: false)
        var body = Data([0]) // ISO-8859-1 encoding, MIME, back-cover type, empty description.
        body.append(Data("image/png".utf8))
        body.append(contentsOf: [0, 4, 0])
        body.append(back.data)
        var frame = Data("APIC".utf8)
        frame.append(syncSafe(body.count))
        frame.append(contentsOf: [0, 0])
        frame.append(body)
        var file = Data([73, 68, 51, 4, 0, 0])
        file.append(syncSafe(frame.count))
        file.append(frame)
        file.append(audio)
        try file.write(to: copy)
        let codec = NativeMetadataCodec()
        XCTAssertEqual(try codec.read(from: copy).artwork, back)
        let before = try NativeAudio.payloadHash(url: copy)
        for front in [try artwork(color: .red, jpeg: false), try artwork(color: .blue, jpeg: true)] {
            try codec.writeArtwork(front, to: copy)
            XCTAssertEqual(try codec.read(from: copy).artwork, front)
            XCTAssertNotNil(try Data(contentsOf: copy).range(of: back.data))
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), before)
        }
    }

    func testTagEditingPreservesEncodedAudioInEverySupportedFormat() throws {
        for ext in AudioFormats.allCases.map(\.rawValue) {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: ext, subdirectory: "Fixtures"))
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let copy = directory.appendingPathComponent("track.\(ext)")
            try FileManager.default.copyItem(at: source, to: copy)
            let codec = NativeMetadataCodec()
            let before = try NativeAudio.payloadHash(url: copy)
            var tags = try codec.read(from: copy).tags
            tags.title = "夜曲 · Nocturne 🎵"
            tags.artist = "MusTag Test Artist"
            tags.album = "Metadata round trip"
            tags.albumArtist = "Album Artist"
            tags.year = "2026"
            tags.trackNumber = "3"
            tags.discNumber = "1"
            tags.genre = "Classical"
            try codec.write(tags, to: copy)
            XCTAssertEqual(try codec.read(from: copy).tags, tags, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), before, ext)
            tags = AudioTags()
            try codec.write(tags, to: copy)
            XCTAssertEqual(try codec.read(from: copy).tags, tags, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), before, ext)
        }
    }

    func testAIFCAliasWithSSNDOffsetAndOddChunkPadding() async throws {
        let source = try audioCopy("aiff")
        let file = source.deletingPathExtension().appendingPathExtension("aif")
        let restored = file.appendingPathExtension("restored")
        defer { for url in [source, file, restored] { try? FileManager.default.removeItem(at: url) } }
        let bytes = try Data(contentsOf: source)
        let pcm = try XCTUnwrap(NativeAudio.payloadRanges(url: source).first)
        func be(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
        func chunk(_ name: String, _ data: Data) -> Data {
            Data(name.utf8) + be(UInt32(data.count)) + data + Data(repeating: 0, count: data.count % 2)
        }
        var body = Data("AIFC".utf8)
        body += chunk("FVER", be(0xa2805140))
        body += chunk("COMM", bytes.subdata(in: 20..<38) + Data("NONE".utf8) + Data([0, 0]))
        body += chunk("ANNO", Data("odd".utf8))
        let audio = bytes.subdata(in: Int(pcm.offset)..<Int(pcm.offset + pcm.length))
        body += chunk("SSND", be(8) + be(0) + Data(repeating: 0, count: 8) + audio)
        let original = Data("FORM".utf8) + be(UInt32(body.count)) + body
        try original.write(to: file)
        let ranges = try NativeAudio.payloadRanges(url: file)
        let archive = try AudioMetadataBackup.capture(from: file, audioRanges: ranges)
        XCTAssertEqual(ranges.first?.length, pcm.length)
        let hash = try NativeAudio.payloadHash(url: source)
        XCTAssertEqual(try NativeAudio.payloadHash(url: file), hash)
        var tags = try NativeMetadataCodec().read(from: file).tags
        tags.title = "AIFC 测试"
        try NativeMetadataCodec().write(tags, to: file)
        XCTAssertEqual(try NativeMetadataCodec().read(from: file).tags, tags)
        XCTAssertEqual(try NativeAudio.payloadHash(url: file), hash)
        let fingerprint = try await NativeAudio.fingerprint(url: file)
        let reference = try await NativeAudio.fingerprint(url: source)
        XCTAssertEqual(fingerprint.fingerprint, reference.fingerprint)
        try archive.restore(from: file, audioRanges: NativeAudio.payloadRanges(url: file), to: restored)
        XCTAssertEqual(try Data(contentsOf: restored), original)
    }

    func testDSFBitOrderChannelBlocksAndRates() throws {
        let original = try audioCopy("dsf")
        defer { try? FileManager.default.removeItem(at: original) }
        let source = try Data(contentsOf: original, options: .mappedIfSafe)
        let firstBlock = source[92..<(92 + 4096)]
        let secondBlock = source[(92 + 4096)..<(92 + 8192)]
        let reverseBits: [UInt8] = (0..<256).map { byte in
            (0..<8).reduce(UInt8(0)) { ($0 << 1) | UInt8((byte >> $1) & 1) }
        }
        func stereoDSF(rate: UInt32, order: UInt32) -> Data {
            var data = Data(source.prefix(92))
            func set<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
                withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
            }
            let payloadSize = 4 * 4096
            set(12, UInt64(92 + payloadSize))
            set(48, UInt32(2))
            set(52, UInt32(2))
            set(56, rate)
            set(60, order)
            set(64, UInt64(65536))
            set(84, UInt64(12 + payloadSize))
            for left in [firstBlock, secondBlock] {
                let bytes = order == 1 ? Data(left) : Data(left.map { reverseBits[Int($0)] })
                data.append(bytes)
                data.append(contentsOf: bytes.map { ~$0 })
            }
            return data
        }
        func decode() throws -> [Float] {
            let stream = try LocalPCMStream(url: original, nativeFormat: .pcmFormatFloat32)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: stream.processingFormat, frameCapacity: 157))
            var result: [Float] = []
            while stream.framePosition < stream.length {
                try stream.read(into: buffer, frameCount: 157)
                let samples = try XCTUnwrap(buffer.floatChannelData?[0])
                result += UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength) * 2)
            }
            return result
        }
        for rate: UInt32 in [2_822_400, 5_644_800, 11_289_600] {
            try stereoDSF(rate: rate, order: 1).write(to: original, options: .atomic)
            let lsb = try decode()
            XCTAssertEqual(lsb.count, 2048)
            for i in stride(from: 16, to: lsb.count, by: 2) {
                XCTAssertEqual(lsb[i], -lsb[i + 1], accuracy: 0.00001)
            }
            var msb = stereoDSF(rate: rate, order: 8)
            try msb.write(to: original, options: .atomic)
            XCTAssertEqual(try decode(), lsb)
            msb[48] = 7
            try msb.write(to: original, options: .atomic)
            XCTAssertThrowsError(try NativeAudio.payloadRanges(url: original))
        }
    }

    func testIntegerAndFloatingPointPCMNormalization() throws {
        let expected: [Float] = [-0.5, 0, 0.25, 0.5]
        for ext in ["ape", "wv"] {
            let names = ["int8", "int16", "int24", "int32"] + (ext == "wv" ? ["float32"] : [])
            for name in names {
                let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext, subdirectory: "Fixtures/PCM"))
                let decoder = try LocalPCMStream(url: url, nativeFormat: .pcmFormatFloat32)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 127))
                var frame = 0
                while frame < 1024 {
                    try decoder.read(into: buffer, frameCount: 127)
                    let samples = try XCTUnwrap(buffer.floatChannelData?[0])
                    XCTAssertGreaterThan(buffer.frameLength, 0)
                    guard buffer.frameLength > 0 else { break }
                    for j in 0..<Int(buffer.frameLength) {
                        XCTAssertEqual(samples[j], expected[(frame + j) % 4], accuracy: 0.00001, "\(name).\(ext)")
                    }
                    frame += Int(buffer.frameLength)
                }
                XCTAssertEqual(frame, 1024)
            }
        }
    }

    func testFingerprintCapsPCMAt120SecondsAndReportsTheWholeDuration() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = try audioCopy("wav")
        defer { try? FileManager.default.removeItem(at: input) }
        let source = try Data(contentsOf: input)
        let range = try XCTUnwrap(NativeAudio.payloadRanges(url: input).first)
        let pcm = source.subdata(in: Int(range.offset)..<Int(range.offset + range.length))
        func wave(seconds: Int) throws -> URL {
            let size = seconds * 16000 * 2
            var file = Data(source.prefix(44))
            func length(_ n: Int) -> Data {
                var word = UInt32(n).littleEndian
                return withUnsafeBytes(of: &word) { Data($0) }
            }
            file.replaceSubrange(4..<8, with: length(size + 36))
            file.replaceSubrange(40..<44, with: length(size))
            while file.count < size + 44 { file.append(pcm.prefix(min(pcm.count, size + 44 - file.count))) }
            let url = dir.appendingPathComponent("\(seconds).wav")
            try file.write(to: url)
            return url
        }
        let prefix = try await NativeAudio.fingerprint(url: wave(seconds: 120))
        let whole = try await NativeAudio.fingerprint(url: wave(seconds: 140))
        XCTAssertEqual(whole.fingerprint, prefix.fingerprint)
        XCTAssertEqual(whole.duration, 140, accuracy: 0.001)
    }

    func testIndependentAndSystemDecodersProduceDeterministicFingerprints() async throws {
        for name in ["sample.wav", "sample.aiff", "sample.ogg", "sample.opus", "sample.wv", "dsd.wv", "sample.ape", "sample.dsf"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
            let first = try await NativeAudio.fingerprint(url: url)
            let second = try await NativeAudio.fingerprint(url: url)
            XCTAssertEqual(first.duration, 18, accuracy: 0.01, name)
            XCTAssertGreaterThan(first.fingerprint.count, 15, name)
            XCTAssertEqual(second.fingerprint, first.fingerprint, name)
        }
    }

    func testCorruptCorpusCannotReachTheDecodersOrMutateTheSource() async throws {
        for name in ["infloop.wav", "infloop.wv", "zerodiv.ape", "longloop.ape", "multiplex.ogg"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
            try FileManager.default.copyItem(at: url, to: copy)
            defer { try? FileManager.default.removeItem(at: copy) }
            let before = try Data(contentsOf: copy)
            XCTAssertThrowsError(try NativeAudio.payloadHash(url: copy), name)
            XCTAssertThrowsError(try NativeMetadataCodec().write(.empty, to: copy), name)
            do { _ = try await NativeAudio.fingerprint(url: copy); XCTFail(name) } catch {}
            XCTAssertEqual(try Data(contentsOf: copy), before, name)
        }
    }

    func testRF64AndLeadingID3APESaveAndRestore() throws {
        for name in ["rf64.wav", "mac-399-id3v2.ape"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let copy = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: url, to: copy)
            let hash = try NativeAudio.payloadHash(url: copy)
            let backup = try AudioMetadataBackup.capture(from: copy, audioRanges: NativeAudio.payloadRanges(url: copy))
            var tags = try NativeMetadataCodec().read(from: copy).tags
            tags.title = "中文 🎧"
            try NativeMetadataCodec().write(tags, to: copy)
            XCTAssertEqual(try NativeMetadataCodec().read(from: copy).tags, tags, name)
            XCTAssertEqual(try NativeAudio.payloadHash(url: copy), hash, name)
            let original = folder.appendingPathComponent("restored")
            try backup.restore(from: copy, audioRanges: NativeAudio.payloadRanges(url: copy), to: original)
            XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: url), name)
        }
    }

    func testContainerID3VersionAndDiscardOnEditGuard() throws {
        func integer(_ n: Int, _ bytes: Int, little: Bool) -> Data {
            let le = (0..<bytes).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) }
            return Data(little ? le : le.reversed())
        }
        for ext in ["wav", "aiff", "dsf"] {
            for discard in [false, true] {
                let url = try audioCopy(ext)
                defer { try? FileManager.default.removeItem(at: url) }
                var bytes = try Data(contentsOf: url)
                let frame = Data("ZZZZ".utf8) + Data([0, 0, 0, 3, discard ? 0x80 : 0, 0, 1, 2, 3])
                let tag = Data([73, 68, 51, 3, 0, 0]) + syncSafe(frame.count) + frame
                if ext == "dsf" {
                    bytes.replaceSubrange(20..<28, with: integer(bytes.count, 8, little: true))
                    bytes.append(tag)
                    bytes.replaceSubrange(12..<20, with: integer(bytes.count, 8, little: true))
                } else {
                    bytes.append(Data("ID3 ".utf8) + integer(tag.count, 4, little: ext == "wav") + tag)
                    if !tag.count.isMultiple(of: 2) { bytes.append(0) }
                    bytes.replaceSubrange(4..<8, with: integer(bytes.count - 8, 4, little: ext == "wav"))
                }
                try bytes.write(to: url)
                let codec = NativeMetadataCodec()
                var tags = try codec.read(from: url).tags
                tags.title = String(repeating: "夜 🎵 ", count: 1024)
                if discard {
                    XCTAssertThrowsError(try codec.write(tags, to: url), ext)
                    XCTAssertThrowsError(try codec.writeArtwork(artwork(color: .red, jpeg: false), to: url), ext)
                    XCTAssertEqual(try Data(contentsOf: url), bytes)
                } else {
                    try codec.write(tags, to: url)
                    let saved = try Data(contentsOf: url)
                    XCTAssertEqual(try codec.read(from: url).tags, tags, ext)
                    XCTAssertNotNil(saved.range(of: Data([73, 68, 51, 3, 0, 0])), ext)
                    XCTAssertNotNil(saved.range(of: frame), ext)
                }
            }
        }
    }

    func testLargeOggCoverRepaginatesAndRestoresOriginalHeaders() throws {
        let art = try noisyArtwork(side: 256)
        XCTAssertGreaterThan(art.data.count, 130_050)
        for ext in ["ogg", "opus"] {
            let file = try audioCopy(ext)
            let restored = file.deletingPathExtension().appendingPathExtension("restored")
            defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: restored) }
            let original = try Data(contentsOf: file)
            let before = try NativeAudio.payloadRanges(url: file)
            let hash = try NativeAudio.payloadHash(url: file)
            let archive = try AudioMetadataBackup.capture(from: file, audioRanges: before)
            let encoded = try archive.encodedData()
            for range in before {
                XCTAssertNil(encoded.range(of: original[Int(range.offset)..<Int(range.offset + range.length)]), ext)
            }
            try NativeMetadataCodec().writeArtwork(art, to: file)
            let after = try NativeAudio.payloadRanges(url: file)
            XCTAssertGreaterThan(try XCTUnwrap(after.first).offset, try XCTUnwrap(before.first).offset + 130_050)
            XCTAssertEqual(try NativeMetadataCodec().read(from: file).artwork, art, ext)
            XCTAssertEqual(try NativeAudio.payloadHash(url: file), hash, ext)
            try AudioMetadataBackup(data: encoded).restore(from: file, audioRanges: after, to: restored)
            XCTAssertEqual(try Data(contentsOf: restored), original, ext)
        }
    }

    func testOggHeadersSharingAnAudioPageAreExcludedFromThePayload() throws {
        func page(_ header: Data, laces: Data, body: Data, isContinuation: Bool) -> Data {
            var bytes = header
            bytes[5] = isContinuation ? bytes[5] | 1 : bytes[5] & ~1
            bytes[22..<26] = Data(repeating: 0, count: 4)
            bytes[26] = UInt8(laces.count)
            bytes += laces + body
            var crc: UInt32 = 0
            for byte in bytes {
                crc ^= UInt32(byte) << 24
                for _ in 0..<8 {
                    crc = (crc << 1) ^ (crc & 0x80000000 != 0 ? 0x04c11db7 : 0)
                }
            }
            withUnsafeBytes(of: crc.littleEndian) { bytes.replaceSubrange(22..<26, with: $0) }
            return bytes
        }
        for ext in ["ogg", "opus"] {
            let file = try audioCopy(ext)
            defer { try? FileManager.default.removeItem(at: file) }
            let original = try Data(contentsOf: file)
            let expected = try NativeAudio.payloadHash(url: file)
            func parts(at offset: Int) -> (header: Data, laces: Data, body: Data, next: Int) {
                let n = Int(original[offset + 26])
                let body = offset + 27 + n
                let laces = original.subdata(in: offset + 27..<body)
                let end = body + laces.reduce(0) { $0 + Int($1) }
                return (original.subdata(in: offset..<offset + 27), laces, original.subdata(in: body..<end), end)
            }
            let first = parts(at: 0)
            let tags = parts(at: first.next)
            let audio = parts(at: tags.next)
            // Split the Vorbis setup packet mid-lace. For Opus, put the entire
            // comment packet and the first audio packets on the same page.
            let n = ext == "ogg" ? 2 : 0
            let prefix = tags.laces.prefix(n)
            let split = prefix.reduce(0) { $0 + Int($1) }
            let metadataPage = page(tags.header, laces: prefix, body: tags.body.prefix(split), isContinuation: false)
            let shared = page(audio.header, laces: tags.laces.dropFirst(n) + audio.laces,
                              body: tags.body.dropFirst(split) + audio.body, isContinuation: n > 0)
            let bytes = original.prefix(first.next) + metadataPage + shared + original.suffix(from: audio.next)
            try bytes.write(to: file)
            XCTAssertEqual(try NativeAudio.payloadHash(url: file), expected, ext)
            let ranges = try NativeAudio.payloadRanges(url: file)
            XCTAssertEqual(ranges[0].length, UInt64(audio.body.count), ext)
            let archive = try AudioMetadataBackup.capture(from: file, audioRanges: ranges)
            let restored = file.appendingPathExtension("restored")
            defer { try? FileManager.default.removeItem(at: restored) }
            try original.write(to: file)
            try archive.restore(from: file, audioRanges: NativeAudio.payloadRanges(url: file), to: restored)
            XCTAssertEqual(try Data(contentsOf: restored), bytes, ext)
        }
    }

    func testTruncationAndWrongExtensionFailBeforeEditing() throws {
        for ext in ["wav", "aiff", "ogg", "opus", "wv", "ape", "dsf"] {
            let copy = try audioCopy(ext)
            defer { try? FileManager.default.removeItem(at: copy) }
            let audio = try Data(contentsOf: copy)
            for invalid in [Data(audio.prefix(audio.count / 2)), Data(repeating: 0, count: 192)] {
                try invalid.write(to: copy)
                XCTAssertThrowsError(try NativeAudio.payloadHash(url: copy), ext)
                XCTAssertThrowsError(try NativeMetadataCodec().write(AudioTags(), to: copy), ext)
                XCTAssertEqual(try Data(contentsOf: copy), invalid, ext)
            }
        }
    }

    func testMalformedContainerCannotBeApprovedForWriting() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0, 0, 0, 1, 109, 100, 97, 116]).write(to: url)
        XCTAssertThrowsError(try NativeAudio.payloadHash(url: url))
        let truncated = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "truncated", withExtension: "mp3", subdirectory: "Fixtures"))
        XCTAssertThrowsError(try NativeAudio.payloadHash(url: truncated))
    }

    func testUnknownID3FrameSurvivesAndDiscardOnEditFrameIsRejected() throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "mp3", subdirectory: "Fixtures"))
        let audio = try Data(contentsOf: source)
        for discard: UInt8 in [0, 0x40] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
            defer { try? FileManager.default.removeItem(at: url) }
            let opaque = Data("private metadata".utf8)
            var frame = Data("ZZZZ".utf8)
            frame.append(contentsOf: [0, 0, 0, UInt8(opaque.count), discard, 0])
            frame.append(opaque)
            var fixture = Data([73, 68, 51, 4, 0, 0, 0, 0, 0, UInt8(frame.count)])
            fixture.append(frame)
            fixture.append(audio)
            try fixture.write(to: url)
            let codec = NativeMetadataCodec()
            var tags = try codec.read(from: url).tags
            tags.title = "Preserve other fields"
            if discard != 0 {
                XCTAssertThrowsError(try codec.write(tags, to: url))
                XCTAssertThrowsError(try codec.writeArtwork(artwork(color: .red, jpeg: false), to: url))
                XCTAssertEqual(try Data(contentsOf: url), fixture)
            } else {
                let before = try NativeAudio.payloadHash(url: url)
                try codec.write(tags, to: url)
                XCTAssertNotNil(try Data(contentsOf: url).range(of: frame))
                XCTAssertEqual(try NativeAudio.payloadHash(url: url), before)
            }
        }
    }

    func testRealChromaprintIsDeterministicAndUsesFullDuration() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 20))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<Int(buffer.frameLength) {
            let frequency = 220.0 + Double((i / 22050) % 12) * 55
            samples[i] = Float(sin(Double(i) * frequency * 2 * .pi / 44100) * 0.5)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let first = try await NativeAudio.fingerprint(url: url)
        let second = try await NativeAudio.fingerprint(url: url)
        XCTAssertGreaterThan(first.fingerprint.count, 20)
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        XCTAssertEqual(first.duration, 20, accuracy: 0.01)
    }

    func testColdLaunch600CoveredTracks() async throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: state) }
        let codec = NativeMetadataCodec()
        let store = AudioFileStore(codec: codec, storageDirectory: state)
        let folder = AudioFolder(url: store.libraryDirectory.appendingPathComponent("Album", isDirectory: true),
                                 libraryRelativePath: "Album", persistentID: "album")
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let source = try audioCopy("mp3")
        defer { try? FileManager.default.removeItem(at: source) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 160), format: format).image { context in
            var seed: UInt32 = 12345
            for y in 0..<160 {
                for x in 0..<160 {
                    seed = seed &* 1664525 &+ 1013904223
                    UIColor(red: CGFloat(seed >> 24) / 255, green: CGFloat((seed >> 16) & 255) / 255,
                            blue: CGFloat((seed >> 8) & 255) / 255, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        let cover = AudioArtwork(data: try XCTUnwrap(image.pngData()), mimeType: "image/png")
        let replacement = try artwork(color: .purple, jpeg: true)
        try codec.writeArtwork(cover, to: source)
        let snapshot = try codec.read(from: source)
        XCTAssertEqual(snapshot.artwork, cover)
        let hash = try AudioFileStore.fileHash(source)
        let index = state.appendingPathComponent("documents.json")
        let originalRef = try await store.storeArtwork(cover)
        let replacementRef = try await store.storeArtwork(replacement)
        let attribution = ShazamAttribution(title: "Matched", artist: "Artist")
        let documents = try (0..<600).map { i in
            let name = "Track-\(i).mp3"
            let url = folder.url.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: url)
            var doc = AudioDocument(url: url, original: snapshot.tags, draft: snapshot.tags,
                                    duration: snapshot.duration, sourceHash: hash,
                                    originalArtwork: originalRef, draftArtwork: i == 0 ? replacementRef : originalRef,
                                    importFolderIDs: [folder.id], libraryRelativePath: "Album/" + name)
            if i == 0 {
                doc.draft.title = "Pending"
                doc.draftScrapeStatus = .matched
                doc.draftShazamAttribution = attribution
            }
            return doc
        }
        try await store.persistLibrary(AudioLibrary(documents: documents, folders: [folder]))
        func attributes() throws -> [FileAttributeKey: Any] {
            try FileManager.default.attributesOfItem(atPath: index.path)
        }
        let initial = try await store.startupSnapshot()
        XCTAssertEqual(initial.directory?.folders, [folder])
        XCTAssertEqual(initial.directory?.counts[folder.id], LibraryCounts(files: 600, changes: 1))
        let library = try await store.loadLibrary(from: initial)
        XCTAssertEqual(library.documents.count, 600)
        XCTAssertEqual(Set(library.documents.map(\.id)).count, 600)
        for (i, document) in library.documents.enumerated() {
            XCTAssertEqual(document.originalArtwork, originalRef)
            XCTAssertEqual(document.draftArtwork, i == 0 ? replacementRef : originalRef)
            XCTAssertEqual(document.importFolderIDs, [folder.id])
            XCTAssertEqual(document.draft.title, i == 0 ? "Pending" : document.original.title)
            XCTAssertEqual(document.draftScrapeStatus, i == 0 ? .matched : nil)
            XCTAssertEqual(document.draftShazamAttribution, i == 0 ? attribution : nil)
        }
        let blobDirectory = state.appendingPathComponent("Artworks")
        func blobs() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: blobDirectory.path)) }
        XCTAssertEqual(try blobs(), [originalRef.digest, replacementRef.digest])
        let storedOriginal = try await store.readArtwork(originalRef)
        let storedDraft = try await store.readArtwork(replacementRef)
        XCTAssertEqual(storedOriginal, cover)
        XCTAssertEqual(storedDraft, replacement)

        let bytes = try Data(contentsOf: index)
        XCTAssertLessThan(bytes.count, 1_000_000)
        let previous = try attributes()
        let cold = AudioFileStore(codec: codec, storageDirectory: state)
        let start = ContinuousClock.now
        let startup = try await cold.startupSnapshot()
        let directoryTime = start.duration(to: .now)
        let loaded = try await cold.loadLibrary(from: startup)
        let coldTime = start.duration(to: .now)
        print("600 covered MP3s: index=\(bytes.count) bytes, directory=\(directoryTime), directory+details=\(coldTime)")
        XCTAssertLessThan(coldTime, .milliseconds(200))
        XCTAssertEqual(loaded.documents.map(\.id), library.documents.map(\.id))
        let model = await AppModel(fileStore: cold)
        let modelStart = ContinuousClock.now
        await model.load()
        print("600 covered MP3s: model.load including folder groups and backups=\(modelStart.duration(to: .now))")
        await model.persistNow() // simulate a scene transition without any edits
        let current = try attributes()
        XCTAssertEqual(previous[.modificationDate] as? Date, current[.modificationDate] as? Date)
        XCTAssertEqual(previous[.systemFileNumber] as? NSNumber, current[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(try Data(contentsOf: index), bytes)

        let first = loaded.documents[0]
        var edited = first.draft
        edited.artist = "Draft artist"
        await model.updateDraft(edited, for: first.id)
        let review = await ReviewSnapshot(documents: model.documents, targetIDs: [first.id])
        XCTAssertEqual(review.items.map(\.id), [first.id])
        XCTAssertEqual(review.items.first?.hasArtworkChange, true)
        await model.persistNow()
        let draft = await model.document(first.id)
        let (saved, backup) = try await cold.save(XCTUnwrap(draft))
        XCTAssertEqual(try codec.read(from: saved.url).artwork, replacement)
        XCTAssertEqual(saved.original, edited)
        let restored = try await cold.restore(backup)
        XCTAssertEqual(try AudioFileStore.fileHash(restored.url), hash)
        XCTAssertEqual(restored.importFolderIDs, [folder.id])
        XCTAssertEqual(restored.draftArtwork, originalRef)

        let single = try await cold.prepareDeletion(urls: [first.url])
        let remaining = try await cold.deleteLocalFiles(single)
        XCTAssertTrue(remaining.failures.isEmpty)
        XCTAssertEqual(remaining.library.documents.count, 599)
        XCTAssertEqual(try blobs(), [originalRef.digest])
        let album = try await cold.prepareDeletion(urls: [folder.url])
        let empty = try await cold.deleteLocalFiles(album)
        XCTAssertTrue(empty.failures.isEmpty)
        XCTAssertTrue(empty.library.documents.isEmpty)
        XCTAssertTrue(empty.library.folders.isEmpty)
        XCTAssertTrue(try blobs().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.backupURL.path))
        XCTAssertEqual(try AudioFileStore.fileHash(source), hash)
    }

    private func audioCopy(_ ext: String) throws -> URL {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: ext, subdirectory: "Fixtures"))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.copyItem(at: source, to: copy)
        return copy
    }

    /// The bundled FLAC has a picture; remove it only from this test's copy.
    private func removeFLACPictures(from url: URL) throws {
        let data = try Data(contentsOf: url)
        var offset = try XCTUnwrap(data.starts(with: Data("fLaC".utf8)) ? 4 : nil)
        var blocks: [Data] = []
        var isLast = false
        while !isLast {
            let header = try XCTUnwrap(offset + 4 <= data.count ? data.subdata(in: offset..<(offset + 4)) : nil)
            isLast = header[0] & 0x80 != 0
            let length = header[1...3].reduce(0) { ($0 << 8) | Int($1) }
            let end = offset + 4 + length
            var block = try XCTUnwrap(end <= data.count ? data.subdata(in: offset..<end) : nil)
            if header[0] & 0x7f != 6 {
                block[0] &= 0x7f
                blocks.append(block)
            }
            offset = end
        }
        let lastIndex = try XCTUnwrap(blocks.indices.last)
        blocks[lastIndex][0] |= 0x80
        var result = Data("fLaC".utf8)
        for block in blocks { result.append(block) }
        result.append(data.suffix(from: offset))
        try result.write(to: url)
    }

    private func assertMetadataOnlyBackup(_ backup: BackupRecord, original: Data, audioURL: URL,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try AudioFileStore.fileHash(backup.backupURL), backup.backupHash, file: file, line: line)
        XCTAssertEqual(backup.backupURL.pathExtension, "mustagbackup", file: file, line: line)
        let data = try Data(contentsOf: backup.backupURL)
        let archive = try AudioMetadataBackup(data: data)
        XCTAssertEqual(archive.originalFileSize, UInt64(original.count), file: file, line: line)
        XCTAssertLessThan(data.count, original.count, file: file, line: line)
        let current = try Data(contentsOf: audioURL)
        let ranges = try NativeAudio.payloadRanges(url: audioURL)
        for range in ranges {
            let audio = current.subdata(in: Int(range.offset)..<Int(range.offset + range.length))
            XCTAssertNil(data.range(of: audio), "The persisted archive must omit the encoded audio", file: file, line: line)
        }
    }

    func testLargeCoverRenameCycleCanUndoAfterHistoryCleanupAndReclaimAllBytes() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let state = root.appendingPathComponent("State")
        let store = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: state)
        let source = try audioCopy("mp3")
        defer { try? manager.removeItem(at: source) }
        let cover = try noisyArtwork(side: 640)
        XCTAssertGreaterThan(cover.data.count, 1_000_000)
        try NativeMetadataCodec().writeArtwork(cover, to: source)
        let original = try Data(contentsOf: source)
        let imported = try await store.importFiles(from: [source])
        var doc = try XCTUnwrap(imported.documents.first)
        try await store.persistDocuments([doc])
        let originalName = doc.url.deletingPathExtension().lastPathComponent
        var saves: [BackupRecord] = []
        for name in ["First", "Second", originalName] {
            doc.draft.title = name
            let (saved, backup) = try await store.save(doc, policy: .title)
            doc = saved
            saves.append(backup)
            XCTAssertGreaterThan(try Data(contentsOf: backup.backupURL).count, 1_000_000)
        }
        try await store.persistDocuments([])  // Remove from list without deleting the audio.
        for index in saves.indices.reversed() {
            try await store.cleanBackupHistory()
            let pending = try await store.backups()
            XCTAssertEqual(Set(pending.map(\.id)), Set(saves[...index].map(\.id)))
            doc = try await store.restore(saves[index])
            XCTAssertFalse(manager.fileExists(atPath: saves[index].backupURL.path))
        }
        XCTAssertEqual(try Data(contentsOf: doc.url), original)
        let plan = try await store.prepareDeletion(urls: [doc.url])
        let result = try await store.deleteLocalFiles(plan)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(result.library.documents.isEmpty)
        let orphan = state.appendingPathComponent("Backups/" + UUID().uuidString + ".mp3")
        try original.write(to: orphan)
        _ = try await store.reconcileExternalRemovals(in: result.library)
        let history = try await store.backups()
        XCTAssertTrue(history.isEmpty)
        for directory in ["Artworks", "Backups", "Staging", "Music"] {
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: state.appendingPathComponent(directory).path), [])
        }
        let files = try manager.contentsOfDirectory(at: state, includingPropertiesForKeys: nil)
        var bytes = 0
        for file in files where file.pathExtension == "json" { bytes += try Data(contentsOf: file).count }
        XCTAssertLessThan(bytes, 1024)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    private func noisyArtwork(side: Int) throws -> AudioArtwork {
        var seed: UInt32 = 224
        let pixels = Data((0..<(side * side * 4)).map { _ -> UInt8 in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(seed >> 24)
        })
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let image = try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return AudioArtwork(data: try XCTUnwrap(UIImage(cgImage: image).pngData()), mimeType: "image/png")
    }

    private func artwork(color: UIColor, jpeg: Bool) throws -> AudioArtwork {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 12), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        }
        return AudioArtwork(data: try XCTUnwrap(jpeg ? image.jpegData(compressionQuality: 0.9) : image.pngData()),
                            mimeType: jpeg ? "image/jpeg" : "image/png")
    }

    private func syncSafe(_ value: Int) -> Data {
        Data([UInt8((value >> 21) & 0x7f), UInt8((value >> 14) & 0x7f),
              UInt8((value >> 7) & 0x7f), UInt8(value & 0x7f)])
    }
}
