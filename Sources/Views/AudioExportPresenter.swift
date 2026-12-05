import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AudioExportUTI {
    /// Resolve the best audio UTType identifier for `UIDocumentInteractionController`
    /// without overriding more specific LaunchServices inferences unnecessarily.
    static func resolvedUTI(for url: URL) -> String? {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty else { return nil }
        if let audioType = UTType(filenameExtension: ext, conformingTo: .audio) {
            return audioType.identifier
        }
        return UTType(filenameExtension: ext)?.identifier
    }
}

final class AudioShareActivityItemSource: NSObject, UIActivityItemSource {
    let item: AudioExportItem
    let thumbnail: UIImage?

    init(item: AudioExportItem, thumbnail: UIImage? = nil) {
        self.item = item
        self.thumbnail = thumbnail
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        item.url
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        item.url
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        item.shareHeadline
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        Self.makeLinkMetadata(for: item, thumbnail: thumbnail)
    }

    static func makeLinkMetadata(for item: AudioExportItem, thumbnail: UIImage?) -> LPLinkMetadata {
        let metadata = LPLinkMetadata()
        metadata.originalURL = item.url
        metadata.url = item.url
        metadata.title = item.shareHeadline
        if let thumbnail {
            let provider = NSItemProvider(object: thumbnail)
            metadata.iconProvider = provider
            metadata.imageProvider = provider
        }
        return metadata
    }
}

@MainActor
final class AudioExportCoordinator: NSObject, UIDocumentInteractionControllerDelegate {
    static let shared = AudioExportCoordinator()

    private var documentController: UIDocumentInteractionController?
    private var openInCompletion: ((Bool) -> Void)?
    private var didSendToApplication = false
    private var presentationTask: Task<Void, Never>?

    func present(_ request: AudioExportRequest,
                 thumbnail: UIImage?,
                 onComplete: @escaping (Bool) -> Void,
                 onOpenInUnavailable: @escaping () -> Void) {
        presentationTask?.cancel()
        presentationTask = Task { [weak self] in
            guard let self else { return }
            guard let presenter = await self.waitForPresenter() else {
                onComplete(false)
                return
            }
            guard !Task.isCancelled else { return }
            switch request.kind {
            case .share:
                self.presentShareSheet(for: request.items, thumbnail: thumbnail, from: presenter, onComplete: onComplete)
            case .openInOtherApp:
                guard let item = request.primaryItem else {
                    onComplete(false)
                    return
                }
                self.presentOpenInMenu(for: item, from: presenter, onComplete: onComplete, onUnavailable: onOpenInUnavailable)
            }
        }
    }

    private func presentShareSheet(for items: [AudioExportItem],
                                   thumbnail: UIImage?,
                                   from presenter: UIViewController,
                                   onComplete: @escaping (Bool) -> Void) {
        let activityItems: [Any]
        if items.count == 1, let single = items.first {
            activityItems = [AudioShareActivityItemSource(item: single, thumbnail: thumbnail)]
        } else {
            activityItems = items.map(\.url)
        }
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = Self.popoverAnchor(in: presenter.view)
            popover.permittedArrowDirections = []
        }
        controller.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in
                onComplete(completed)
            }
        }
        presenter.present(controller, animated: true)
    }

    private func presentOpenInMenu(for item: AudioExportItem,
                                   from presenter: UIViewController,
                                   onComplete: @escaping (Bool) -> Void,
                                   onUnavailable: @escaping () -> Void) {
        let controller = UIDocumentInteractionController(url: item.url)
        controller.name = item.fileName
        if controller.uti == nil || controller.uti == UTType.data.identifier,
           let uti = AudioExportUTI.resolvedUTI(for: item.url) {
            controller.uti = uti
        }
        controller.delegate = self
        didSendToApplication = false
        openInCompletion = onComplete
        documentController = controller

        let anchor = Self.popoverAnchor(in: presenter.view)
        let presented = controller.presentOpenInMenu(from: anchor, in: presenter.view, animated: true)
        if !presented {
            documentController = nil
            openInCompletion = nil
            didSendToApplication = false
            onUnavailable()
        }
    }

    nonisolated func documentInteractionController(_ controller: UIDocumentInteractionController,
                                                   willBeginSendingToApplication application: String?) {
        Task { @MainActor [weak self] in
            self?.didSendToApplication = true
        }
    }

    nonisolated func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let sent = self.didSendToApplication
            let completion = self.openInCompletion
            self.documentController = nil
            self.openInCompletion = nil
            self.didSendToApplication = false
            completion?(sent)
        }
    }

    /// Wait briefly if a context menu or transient sheet is still finishing dismissal.
    private func waitForPresenter() async -> UIViewController? {
        for _ in 0..<8 {
            if Task.isCancelled { return nil }
            if let top = Self.topViewController(), !top.isBeingDismissed, !top.isBeingPresented {
                return top
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return Self.topViewController()
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first { $0.isKeyWindow } ?? activeScene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            if presented.isBeingDismissed { break }
            top = presented
        }
        return top
    }

    private static func popoverAnchor(in view: UIView) -> CGRect {
        let bounds = view.bounds
        return CGRect(x: bounds.midX, y: max(bounds.midY, bounds.height * 0.75), width: 1, height: 1)
    }
}

extension View {
    func audioExportPresenter() -> some View {
        modifier(AudioExportPresenterModifier())
    }

    func audioExportFallbackAlert(isEnabled: Bool = true) -> some View {
        modifier(AudioExportFallbackAlertModifier(isEnabled: isEnabled))
    }
}

private struct AudioExportPresenterModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content.task(id: model.activeExportRequest?.id) {
            guard let request = model.activeExportRequest else { return }
            var thumbnail: UIImage?
            if request.kind == .share, request.items.count == 1, let artwork = request.items[0].artwork,
               artwork.byteCount > 0, let data = try? await model.artworkBytes(artwork),
               let cgImage = await ArtworkImage.makeThumbnail(data: data, maximumPixelSize: 512) {
                thumbnail = UIImage(cgImage: cgImage)
            }
            guard !Task.isCancelled, model.activeExportRequest?.id == request.id else { return }
            AudioExportCoordinator.shared.present(
                request,
                thumbnail: thumbnail,
                onComplete: { completed in
                    model.completeExport(requestID: request.id, completed: completed)
                },
                onOpenInUnavailable: {
                    model.handleOpenInUnavailable(for: request)
                }
            )
        }
    }
}

private struct AudioExportFallbackAlertModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let fallback = isEnabled ? model.exportFallback : nil
        content.alert(
            L10n.text("No compatible app found", "未找到支持的应用"),
            isPresented: Binding(
                get: { fallback != nil },
                set: { if !$0 && isEnabled { model.dismissExportFallback() } }
            ),
            presenting: fallback
        ) { current in
            Button(L10n.text("Share instead", "改用分享")) {
                model.fallbackToShare(current)
            }
            .accessibilityIdentifier("exportFallbackShareButton")
            Button(L10n.text("Cancel", "取消"), role: .cancel) {
                model.dismissExportFallback()
            }
            .accessibilityIdentifier("exportFallbackCancelButton")
        } message: { current in
            Text(L10n.text(
                "No installed app declares support for opening \(current.item.formatLabel) files directly. You can use Share instead.",
                "当前设备暂未安装声明支持直接打开 \(current.item.formatLabel) 文件的应用。你可以改用「分享」发送该文件。"
            ))
        }
    }
}
