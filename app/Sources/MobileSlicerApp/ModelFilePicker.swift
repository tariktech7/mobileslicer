#if os(iOS)
import EngineClient
import ObjectiveC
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

    /// LiveContainer and its variants (zContainer) exchange this method with one of their own that lets every file through.
    private static let containerMethods: (Method, Method)? = {
        guard let current = class_getInstanceMethod(UIDocumentPickerViewController.self, Selector(("initForOpeningContentTypes:asCopy:"))),
              let original = class_getInstanceMethod(UIDocumentPickerViewController.self, Selector(("hook_initForOpeningContentTypes:asCopy:")))
        else { return nil }
        return (current, original)
    }()

    static var runsInContainer: Bool { containerMethods != nil }
    /// Setting for the container only: false leaves its picker as it is, in case iOS greys out a file that would work.
    static let filterKey = "import.filter"

    /// The picker with our file types. In a container the exchange is undone just while the picker is made.
    private static func makePicker() -> UIDocumentPickerViewController {
        let wanted = UserDefaults.standard.object(forKey: filterKey) as? Bool ?? true
        let methods = wanted ? containerMethods : nil
        if let methods { method_exchangeImplementations(methods.0, methods.1) }
        defer { if let methods { method_exchangeImplementations(methods.0, methods.1) } }
        return UIDocumentPickerViewController(forOpeningContentTypes: modelTypes, asCopy: true)
    }

    func makeCoordinator() -> Coordinator { Coordinator(choose: choose, cancel: cancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = Self.makePicker()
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
