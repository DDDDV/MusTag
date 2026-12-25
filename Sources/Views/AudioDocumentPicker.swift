import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AudioPickerMode {
    case files, folder
}

struct AudioPickerRequest: Identifiable {
    let id = UUID()
    let mode: AudioPickerMode
    var iCloud = false
}

struct AudioDocumentPicker: UIViewControllerRepresentable {
    let request: AudioPickerRequest
    let store: ConnectionStore
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        makePicker(delegate: context.coordinator)
    }

    func makePicker(delegate: Coordinator) -> UIDocumentPickerViewController {
        let types = request.mode == .folder ? [.folder] : AudioFormats.documentTypes
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = request.mode == .files
        if request.iCloud { picker.directoryURL = store.iCloudPickerDirectory }
        picker.delegate = delegate
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) { }
    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: { urls in
            guard let first = urls.first else { onCancel(); return }
            if request.iCloud, first.isFileURL {
                store.iCloudPickerDirectory = request.mode == .folder ? first : first.deletingLastPathComponent()
            }
            onPick(urls)
        }, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }
}
