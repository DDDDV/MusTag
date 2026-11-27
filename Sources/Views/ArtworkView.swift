import ImageIO
import SwiftUI

/// Lightweight identity key for artwork caching without comparing entire image buffers on every SwiftUI diff pass.
struct ArtworkCacheKey: Hashable, Sendable {
    let byteCount: Int
    let digest: UInt64

    init(data: Data) {
        self.byteCount = data.count
        self.digest = Self.sampledHash(data)
    }

    /// Samples up to 4 KB across the head, middle, and tail of the buffer using FNV-1a
    /// so hashing a multi-megabyte cover takes microseconds.
    private static func sampledHash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let count = data.count
        hash ^= UInt64(count)
        hash &*= 1_099_511_628_211
        guard count > 0 else { return hash }

        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let step = max(1, count / 1024)
            var index = 0
            while index < count {
                hash ^= UInt64(bytes[index])
                hash &*= 1_099_511_628_211
                index += step
            }
            // Always mix in the last 64 bytes where progressive/EXIF trailers differ.
            let tailStart = max(0, count - 64)
            for tail in tailStart..<count {
                hash ^= UInt64(bytes[tail])
                hash &*= 1_099_511_628_211
            }
        }
        return hash
    }
}

/// Thread-safe, memory-bounded thumbnail cache so scrolling large lists never re-decodes artwork.
final class ArtworkThumbnailCache: @unchecked Sendable {
    static let shared = ArtworkThumbnailCache()

    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    func image(for key: ArtworkCacheKey, maximumPixelSize: Int) -> CGImage? {
        cache.object(forKey: Self.cacheKey(key, maximumPixelSize: maximumPixelSize))
    }

    func store(_ image: CGImage, for key: ArtworkCacheKey, maximumPixelSize: Int) {
        let cost = max(1, image.bytesPerRow * image.height)
        cache.setObject(image, forKey: Self.cacheKey(key, maximumPixelSize: maximumPixelSize), cost: cost)
    }

    private static func cacheKey(_ key: ArtworkCacheKey, maximumPixelSize: Int) -> NSString {
        "\(key.byteCount)-\(key.digest)-\(maximumPixelSize)" as NSString
    }
}

/// Decode only the pixels needed for this view, including for embedded artwork.
struct ArtworkImage: View {
    let artwork: AudioArtwork?
    var maximumPixelSize = 600
    var cacheKey: ArtworkCacheKey? = nil
    @State private var thumbnail: CGImage?
    @State private var loadedRequest: Request?

    private var resolvedKey: ArtworkCacheKey? {
        if let cacheKey { return cacheKey }
        guard let data = artwork?.data, !data.isEmpty else { return nil }
        return ArtworkCacheKey(data: data)
    }

    private var request: Request {
        Request(key: resolvedKey, maximumPixelSize: maximumPixelSize)
    }

    private var displayedThumbnail: CGImage? {
        if loadedRequest == request, let thumbnail { return thumbnail }
        if let key = request.key {
            return ArtworkThumbnailCache.shared.image(for: key, maximumPixelSize: maximumPixelSize)
        }
        return nil
    }

    var body: some View {
        Group {
            if let image = displayedThumbnail {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.indigo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.indigo.opacity(0.06))
        .task(id: request) {
            guard let key = request.key, let data = artwork?.data, !data.isEmpty else {
                thumbnail = nil
                loadedRequest = request
                return
            }
            if let cached = ArtworkThumbnailCache.shared.image(for: key, maximumPixelSize: maximumPixelSize) {
                thumbnail = cached
                loadedRequest = request
                return
            }
            thumbnail = nil
            loadedRequest = nil
            let size = maximumPixelSize
            let result = await Task.detached(priority: .utility) {
                Self.makeThumbnail(data: data, maximumPixelSize: size)
            }.value
            guard !Task.isCancelled else { return }
            if let result {
                ArtworkThumbnailCache.shared.store(result, for: key, maximumPixelSize: size)
            }
            thumbnail = result
            loadedRequest = request
        }
        .accessibilityHidden(true)
    }

    private struct Request: Equatable {
        let key: ArtworkCacheKey?
        let maximumPixelSize: Int
    }

    nonisolated private static func makeThumbnail(data: Data, maximumPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ] as CFDictionary)
    }
}

struct ArtworkPreviewButton: View {
    let artwork: AudioArtwork?
    var size: CGFloat = 160
    var cornerRadius: CGFloat = 8
    var cacheKey: ArtworkCacheKey? = nil
    var label = L10n.text("Preview cover", "预览封面")
    @Environment(\.displayScale) private var displayScale
    @State private var showsPreview = false

    var body: some View {
        Button { showsPreview = true } label: {
            ArtworkImage(artwork: artwork, maximumPixelSize: Int(size * displayScale), cacheKey: cacheKey)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08))
                }
        }
        .buttonStyle(.plain)
        .disabled(artwork == nil)
        .accessibilityLabel(artwork == nil ? L10n.text("No cover", "无封面") : label)
        .sheet(isPresented: $showsPreview) {
            if let artwork { ArtworkPreviewSheet(artwork: artwork) }
        }
    }
}

private struct ArtworkPreviewSheet: View {
    let artwork: AudioArtwork
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ArtworkImage(artwork: artwork, maximumPixelSize: 1600)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
                .navigationTitle(L10n.text("Cover preview", "封面预览"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done", "完成")) { dismiss() }
                            .accessibilityIdentifier("artworkPreviewDoneButton")
                    }
                }
        }
    }
}
