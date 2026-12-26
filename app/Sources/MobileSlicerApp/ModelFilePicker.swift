#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system file picker, handing over a copy of the file. SwiftUI's `fileImporter` opens files in place, which reports
/// nothing back when the app was signed again under another identifier (AltStore, LiveContainer).
struct ModelFilePicker: UIViewControllerRepresentable {
    let multiple: Bool
    let choose: ([URL]) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(choose: choose, cancel: cancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Any file can be tapped: another app may have claimed .3mf with its own type, then a list of types would grey
        // the file out. The extension is checked after the choice.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let choose: ([URL]) -> Void
        private let cancel: () -> Void

        init(choose: @escaping ([URL]) -> Void, cancel: @escaping () -> Void) {
            self.choose = choose
            self.cancel = cancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { choose(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancel() }
    }
}
#endif
