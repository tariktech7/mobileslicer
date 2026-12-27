#if os(iOS)
import SwiftUI
import EngineClient

/// Who made what, the licence and the way to the source code. The AGPL asks for this in every app with a user interface.
@MainActor
struct AboutView: View {
    static let source = URL(string: "https://github.com/tariktech7/mobileslicer")!
    static let issues = source.appending(path: "issues/new/choose")
    @Environment(\.dismiss) private var dismiss

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "–") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("MobileSlicer", value: version)
                    Text(tr("Slicer für iPhone und iPad auf Basis von OrcaSlicer. Kein Produkt von Bambu Lab oder OrcaSlicer und nicht mit ihnen verbunden."))
                        .font(.subheadline)
                }
                Section {
                    Link(tr("Quellcode auf GitHub"), destination: Self.source.appending(path: "tree/v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")"))
                    Link(tr("Problem melden"), destination: Self.issues)
                }
                Section(tr("Lizenz")) {
                    Text(tr("Freie Software unter der GNU AGPL, Version 3. Du darfst sie nach deren Bedingungen nutzen, ändern und weitergeben. Ohne jede Gewährleistung."))
                        .font(.subheadline)
                    NavigationLink(tr("Lizenztext")) { LicenseText() }
                }
                Section(tr("Baut auf diesen Projekten auf")) {
                    Text(verbatim: "OrcaSlicer, Bambu Studio, PrusaSlicer, Slic3r\norcaslicer-android © LucasCoraca").font(.subheadline)
                    Link(tr("Alle verwendeten Projekte"), destination: Self.source.appending(path: "blob/main/THIRD_PARTY.md"))
                }
                Section(tr("Datenschutz")) {
                    Text(tr("Deine Modelle bleiben auf dem Gerät. Die App hat keine Werbung, kein Konto und keine Auswertung. Verbindungen gibt es nur zu deinem Drucker im Heimnetz."))
                        .font(.subheadline)
                }
            }
            .listColors()
            .navigationTitle(tr("Über MobileSlicer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } } }
        }
        .sheetColors()
    }
}

private struct LicenseText: View {
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            // In parts, one single text of this length makes scrolling stutter.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(paragraphs.indices, id: \.self) { Text(verbatim: paragraphs[$0]).font(.footnote) }
            }
            .textSelection(.enabled).padding(16)
        }
        .navigationTitle(tr("Lizenztext"))
        .task { paragraphs = LicenseFile.text.components(separatedBy: "\n\n") }
    }
}
#endif
