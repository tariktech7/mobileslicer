#if os(iOS)
import EngineClient
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system file picker, handing over a copy of the file. SwiftUI's `fileImporter` opens files in place, which reports
/// nothing back when the app was signed again under another identifier (AltStore, LiveContainer).
struct ModelFilePicker: UIViewControllerRepresentable {
    let multiple: Bool
    let choose: ([URL]) -> Void
    let cancel: () -> Void

    /// Everything iOS knows under our file extensions. Another app may have claimed .3mf with its own type, so each
    /// extension brings all of its types. iOS greys out the rest. If an app claims an extension with a general type like
    /// `public.data`, that type would let every file through, so it stays out.
    static var modelTypes: [UTType] {
        var types: [UTType] = []
        for ext in ModelFormat.fileExtensions {
            types += UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        let others: [UTType] = [.pdf, .jpeg, .plainText, .zip, .mpeg4Movie, .mp3, .json]
        return Array(Set(types)).filter { type in !others.contains { $0.conforms(to: type) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(choose: choose, cancel: cancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.modelTypes, asCopy: true)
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
