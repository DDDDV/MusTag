import AVFoundation

/// A forward-only reader owned by one recognition task. Native formats keep their
/// AVAudioFile processing format. Independent decoders supply interleaved floats.
final class LocalPCMStream {
    private let system: AVAudioFile?
    private let decoder: MTAudioDecoderBridge?
    let processingFormat: AVAudioFormat
    let duration: TimeInterval
    let length: AVAudioFramePosition
    private(set) var framePosition: AVAudioFramePosition = 0

    init(url: URL, nativeFormat: AVAudioCommonFormat) throws {
        guard url.isFileURL, let format = AudioFormats.format(forExtension: url.pathExtension) else { throw Self.invalid() }
        do {
            try Task.checkCancellation()
            try NativeAudio.validateContainer(url: url)
            let frames: Int64
            let exactDuration: Double
            if format.usesAVFoundation {
                let file = try AVAudioFile(forReading: url, commonFormat: nativeFormat, interleaved: nativeFormat == .pcmFormatInt16)
                system = file
                decoder = nil
                processingFormat = file.processingFormat
                frames = file.length
                exactDuration = Double(frames) / file.processingFormat.sampleRate
            } else {
                let bridge = try MTAudioDecoderBridge.open(url: url, format: format.rawValue)
                guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(bridge.sampleRate),
                                              channels: AVAudioChannelCount(bridge.channels), interleaved: true) else { throw Self.invalid() }
                decoder = bridge
                system = nil
                processingFormat = pcm
                frames = bridge.frameCount
                exactDuration = bridge.totalDuration
            }
            duration = exactDuration > 0 ? exactDuration : try NativeMetadataCodec().read(from: url).duration
            guard duration.isFinite, duration > 0, duration * processingFormat.sampleRate < Double(Int64.max) else { throw Self.invalid() }
            length = frames > 0 ? frames : Int64((duration * processingFormat.sampleRate).rounded())
        } catch is CancellationError { throw CancellationError() }
        catch { throw Self.invalid() }
        guard processingFormat.sampleRate.isFinite, (1...1_536_000).contains(processingFormat.sampleRate),
              (1...32).contains(processingFormat.channelCount) else { throw Self.invalid() }
    }

    func read(into buffer: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws {
        try Task.checkCancellation()
        guard frameCount > 0, frameCount <= min(8192, buffer.frameCapacity) else { throw Self.invalid() }
        do {
            if let system { try system.read(into: buffer, frameCount: frameCount) }
            else if let decoder, let data = buffer.floatChannelData?[0] {
                let count = decoder.read(frames: Int(frameCount), into: data,
                                         capacity: Int(buffer.frameCapacity) * decoder.channels)
                guard count >= 0, count <= frameCount else { throw Self.invalid() }
                buffer.frameLength = AVAudioFrameCount(count)
            } else { throw Self.invalid() }
        } catch { throw Self.invalid() }
        framePosition += Int64(buffer.frameLength)
    }

    static func invalid() -> MusTagError {
        .message(L10n.text("Cannot decode this audio file.", "无法解码此音频文件。"))
    }
}
