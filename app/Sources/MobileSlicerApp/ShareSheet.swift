#if os(iOS)
import SwiftUI
import UIKit

/// System-Teilen-Menü für den Export von `.gcode.3mf`- und Projektdateien.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
