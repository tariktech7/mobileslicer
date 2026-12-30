#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct HeightRangeList: View {
    let model: Workspace
    let object: Int
    let document: UUID

    @State private var state: HeightRanges?
    @State private var problem: String?
    @State private var removal: HeightRange?

    private var isCurrent: Bool {
        document == model.syncDocumentID && object == model.editTarget?.obj && model.project?.onlyGcode == false
    }

    var body: some View {
        List {
            if !isCurrent {
                Text(tr("Die Objektauswahl hat sich geändert."))
            } else if let state {
                if let name = model.project?.objects[object].name {
                    Section {
                        LabeledContent(tr("Objekt"), value: name)
                    } footer: {
                        Text(tr("Die Z-Höhen gelten ab der Unterseite des Objekts für alle seine Instanzen. Außerhalb der Bereiche gelten die normalen Einstellungen."))
                    }
                }
                ForEach(state.ranges, id: \.self) { range in
                    Section {
                        NavigationLink(value: RangeDraft(range: range, bounds: true)) {
                            LabeledContent(tr("Z-Grenzen"), value: Self.title(range)).monospacedDigit()
                                .frame(minHeight: 44)
                        }
                        NavigationLink(value: RangeDraft(range: range, bounds: false)) {
                            LabeledContent(tr("Schichthöhe"), value: Workspace.editNumber(range.layerHeight) + " mm")
                                .monospacedDigit().frame(minHeight: 44)
                        }
                        Button(tr("Bereich entfernen"), role: .destructive) { removal = range }
                            .frame(minHeight: 44)
                            .accessibilityLabel(tr("Bereich entfernen") + ", " + Self.title(range))
                    }
                }
                Section {
                    Button { Task { _ = await apply(.append) } } label: {
                        Label(tr("Höhenbereich hinzufügen"), systemImage: "plus").frame(minHeight: 44)
                    }
                } footer: {
                    if state.ranges.isEmpty {
                        Text(tr("Noch keine Höhenbereiche. Der erste Bereich beginnt bei 0 mm und endet bei 2 mm."))
                    } else {
                        Text(tr("Ein neuer Bereich beginnt am Ende des letzten Bereichs. Die Grenzen kannst du anschließend ändern."))
                    }
                }
            } else if problem == nil {
                ProgressView(tr("Höhenbereiche werden geladen …"))
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.circle")
                    if state == nil && isCurrent {
                        Button(tr("Erneut versuchen")) { Task { await load() } }
                    }
                }
            }
        }
        .listColors()
        .navigationTitle(tr("Höhenbereiche"))
        .disabled(!model.editingAvailable)
        .task { if state == nil { await load() } }
        .navigationDestination(for: RangeDraft.self) { draft in
            RangeFields(draft: draft, busy: model.editor.busy) { change in
                let saved = await apply(change)
                return saved ? nil : (problem ?? tr("Die Objektauswahl hat sich geändert."))
            }
        }
        .confirmationDialog(tr("Höhenbereich entfernen?"), isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { range in
            Button(tr("Bereich entfernen"), role: .destructive) { Task { _ = await apply(.remove(range)) } }
        } message: { range in Text(Self.title(range)) }
    }

    static func title(_ range: HeightRange) -> String {
        tr("\(Workspace.editNumber(range.min)) bis \(Workspace.editNumber(range.max)) mm")
    }

    private func load() async {
        guard isCurrent, let engine = model.engine else { return }
        problem = nil
        do {
            let response = try await engine.heightRanges(for: object)
            guard !Task.isCancelled, isCurrent, model.engine === engine else { return }
            // Reading must not add an undo step, invalidate a slice or schedule a save.
            state = response.layers
            problem = response.notice
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func apply(_ change: HeightRangeChange) async -> Bool {
        guard isCurrent, model.editingAvailable, let engine = model.engine, let previous = state else { return false }
        model.editor.busy = true
        defer { model.editor.busy = false }
        problem = nil
        do {
            // Recheck the exact range keys: an older draft must never delete/edit a different interval.
            let latest = try await engine.heightRanges(for: object)
            guard isCurrent, model.engine === engine else { return false }
            guard latest.layers == previous else {
                state = latest.layers
                problem = tr("Die Höhenbereiche wurden geändert. Prüfe die aktuellen Werte.")
                return false
            }
            let response = try await engine.updateHeightRanges(previous, change: change)
            guard isCurrent, model.engine === engine else { return false }
            state = response.layers
            guard response.layers != previous else {
                problem = response.notice ?? tr("Die Engine hat den Höhenbereich nicht geändert.")
                return false
            }
            model.acceptEdit(response.project, changed: true)
            problem = response.notice
            return true
        } catch { problem = error.localizedDescription; return false }
    }
}

private struct RangeDraft: Hashable {
    let range: HeightRange
    let bounds: Bool
}

@MainActor
private struct RangeFields: View {
    let draft: RangeDraft
    let busy: Bool
    let apply: @MainActor (HeightRangeChange) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var lower: String
    @State private var upper: String
    @State private var height: String
    @State private var problem: String?
    @State private var saving = false

    init(draft: RangeDraft, busy: Bool, apply: @escaping @MainActor (HeightRangeChange) async -> String?) {
        self.draft = draft
        self.busy = busy
        self.apply = apply
        _lower = State(initialValue: Workspace.editNumber(draft.range.min))
        _upper = State(initialValue: Workspace.editNumber(draft.range.max))
        _height = State(initialValue: Workspace.editNumber(draft.range.layerHeight))
    }

    var body: some View {
        Form {
            Section(HeightRangeList.title(draft.range)) {
                if draft.bounds {
                    number(tr("Start (mm)"), $lower)
                    number(tr("Ende (mm)"), $upper)
                } else {
                    number(tr("Schichthöhe (mm)"), $height)
                }
            }
            if let problem { Label(problem, systemImage: "exclamationmark.circle") }
        }
        .listColors()
        .navigationTitle(draft.bounds ? tr("Z-Grenzen") : tr("Schichthöhe"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Übernehmen")) { Task { await save() } }.disabled(busy || saving)
            }
        }
        .disabled(busy || saving)
    }

    private func number(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: text)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel(label)
        }.frame(minHeight: 44)
    }

    private func save() async {
        guard !saving, !busy else { return }
        saving = true
        defer { saving = false }
        do {
            let range = draft.range
            func value(_ text: String, _ old: Double) throws -> Double {
                try HeightRange.millimetres(text, initially: Workspace.editNumber(old), original: old)
            }
            let change: HeightRangeChange
            if draft.bounds {
                let lo = try value(lower, range.min), hi = try value(upper, range.max)
                if lo == range.min && hi == range.max { dismiss(); return }
                change = .bounds(range, min: lo, max: hi)
            } else {
                let h = try value(height, range.layerHeight)
                if h == range.layerHeight { dismiss(); return }
                change = .layerHeight(range, h)
            }
            problem = await apply(change)
            if problem == nil { dismiss() }
        } catch { problem = error.localizedDescription }
    }
}
#endif
