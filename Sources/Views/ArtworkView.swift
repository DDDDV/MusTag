import ImageIO
import SwiftUI

/// Thread-safe, memory-bounded thumbnail cache so scrolling large lists never re-decodes artwork.
final class ArtworkThumbnailCache: @unchecked Sendable {
    static let shared = ArtworkThumbnailCache()

    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    func image(for key: ArtworkReference, maximumPixelSize: Int) -> CGImage? {
        cache.object(forKey: Self.cacheKey(key, maximumPixelSize: maximumPixelSize))
    }

    func store(_ image: CGImage, for key: ArtworkReference, maximumPixelSize: Int) {
        let cost = max(1, image.bytesPerRow * image.height)
        cache.setObject(image, forKey: Self.cacheKey(key, maximumPixelSize: maximumPixelSize), cost: cost)
    }

    private static func cacheKey(_ key: ArtworkReference, maximumPixelSize: Int) -> NSString {
        "\(key.byteCount)-\(key.digest)-\(maximumPixelSize)" as NSString
    }
}

/// Decode only the pixels needed for this view, including for embedded artwork.
struct ArtworkImage: View {
    let artwork: ArtworkReference?
    var maximumPixelSize = 600
    var plainPlaceholder = false
    @EnvironmentObject private var model: AppModel
    @State private var thumbnail: CGImage?
    @State private var loadedRequest: Request?

    private var resolvedKey: ArtworkReference? {
        return artwork.flatMap { $0.byteCount > 0 ? $0 : nil }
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
            } else if plainPlaceholder {
                Color(uiColor: .tertiarySystemFill)
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.indigo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(plainPlaceholder ? Color.clear : Color.indigo.opacity(0.06))
        .task(id: request) {
            guard let key = request.key else {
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
            guard let data = try? await model.artworkBytes(key), !Task.isCancelled else { return }
            let result = await Self.makeThumbnail(data: data, maximumPixelSize: size)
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
        let key: ArtworkReference?
        let maximumPixelSize: Int
    }

    nonisolated static func makeThumbnail(data: Data, maximumPixelSize: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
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

struct ComparisonCover: View {
    var artwork: ArtworkReference? = nil
    var memoryArtwork: AudioArtwork? = nil
    let label: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if let bytes = artwork?.byteCount ?? memoryArtwork?.data.count {
                ArtworkPreviewButton(artwork: artwork, memoryArtwork: memoryArtwork, size: 72, cornerRadius: 5,
                                     label: label, plainPlaceholder: true)
                    .accessibilityIdentifier(identifier)
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text(L10n.text("No cover", "无封面")).font(.subheadline)
            }
        }
    }
}

struct ArtworkPreviewButton: View {
    var artwork: ArtworkReference? = nil
    var memoryArtwork: AudioArtwork? = nil
    var size: CGFloat = 160
    var cornerRadius: CGFloat = 8
    var label = L10n.text("Preview cover", "预览封面")
    var plainPlaceholder = false
    @Environment(\.displayScale) private var displayScale
    @State private var showsPreview = false

    var body: some View {
        Button { showsPreview = true } label: {
            previewImage(maximumPixelSize: Int(size * displayScale))
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08))
                }
        }
        .buttonStyle(.plain)
        .disabled(artwork == nil && memoryArtwork == nil)
        .accessibilityLabel(artwork == nil && memoryArtwork == nil ? L10n.text("No cover", "无封面") : label)
        .sheet(isPresented: $showsPreview) {
            ArtworkPreviewSheet { previewImage(maximumPixelSize: 1600) }
        }
    }

    @ViewBuilder private func previewImage(maximumPixelSize: Int) -> some View {
        if let memoryArtwork {
            MemoryArtworkImage(data: memoryArtwork.data, maximumPixelSize: maximumPixelSize)
        } else {
            ArtworkImage(artwork: artwork, maximumPixelSize: maximumPixelSize, plainPlaceholder: plainPlaceholder)
        }
    }
}

private struct MemoryArtworkImage: View {
    let data: Data
    let maximumPixelSize: Int
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: maximumPixelSize) {
            let decoded = await ArtworkImage.makeThumbnail(data: data, maximumPixelSize: maximumPixelSize)
            if !Task.isCancelled { image = decoded }
        }
        .accessibilityHidden(true)
    }
}

private struct ArtworkPreviewSheet<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content()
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
