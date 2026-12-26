#if os(iOS)
import SwiftUI
import EngineClient

extension PaintKind {
    var title: String {
        switch self { case .color: "Farbe"; case .support: "Stützen"; case .seam: "Naht"; case .fuzzy: "Raue Oberfläche" }
    }
    var symbol: String {
        switch self { case .color: "paintbrush"; case .support: "square.stack.3d.up"; case .seam: "line.diagonal"; case .fuzzy: "circle.dotted" }
    }
    /// Label and the core's stroke mode.
    var modes: [(String, Int)] {
        switch self {
        case .color: [("Malen", 0), ("Radieren", 2)]
        case .support, .seam: [("Erzwingen", 0), ("Verhindern", 1), ("Radieren", 2)]
        case .fuzzy: [("Malen", 0), ("Radieren", 1)]
        }
    }
}

extension PaintTool {
    var title: String {
        switch self {
        case .circle: "Kreis"; case .sphere: "Kugel"; case .pointer: "Dreieck"; case .fill, .smartFill: "Füllen"
        case .height: "Höhenbereich"; case .gapFill: "Lücken"
        }
    }
}

@MainActor
extension Workspace {
    func openPainter(_ kind: PaintKind) async {
        // Clear any previous paint state before switching modes so mismatched modes never render.
        if editor.paintKind != kind {
            editor.paint = nil
            editor.paintKind = nil
        }
        await openEditorGizmo(kind.gizmo)
        guard editor.gizmo == kind.gizmo, let engine else { return }
        do {
            let state = try await engine.paintState()
            guard editor.gizmo == kind.gizmo else { return }
            guard state.object >= 0 else { throw EngineError.core("Dieses Objekt lässt sich nicht bemalen.") }
            editor.paint = state
            editor.paintKind = kind
        } catch {
            let text = error.localizedDescription
            editor.paint = nil
            editor.paintKind = nil
            await closeEditorGizmo()
            editor.problem = text
        }
    }

    func changePaint(_ change: PaintChange) async {
        await paintCommand(edits: false) { try await $0.setPaint(change) }
    }

    /// `edits`: the command changed the model, not only the brush.
    func paintCommand(edits: Bool, _ action: @MainActor (EngineClient) async throws -> PaintState) async {
        guard let engine, let expectedKind = editor.paintKind else { return }
        if edits {
            guard !editor.busy else { return }
            editor.busy = true
            editor.problem = nil
        }
        defer { if edits { editor.busy = false } }
        do {
            let state = try await action(engine)
            if editor.paintKind == expectedKind { editor.paint = state }
            if edits {
                // Always refresh the project if the core mutated the model, even if the painter closed meanwhile.
                acceptEdit(try await engine.project(), changed: true)
            } else if editor.paintKind == expectedKind {
                renderToken &+= 1
            }
        } catch { editor.problem = error.localizedDescription }
    }
}

@MainActor
struct PaintInspector: View {
    let model: Workspace
    let kind: PaintKind
    let state: PaintState
    @State private var eraseAll = false

    var body: some View {
        let tool = PaintTool(rawValue: state.tool) ?? .circle
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(kind.title) malen").font(.headline)
                Spacer()
                Button("Alles entfernen", role: .destructive) { eraseAll = true }.frame(minHeight: 44)
                Button("Fertig") { Task { await model.closeEditorGizmo() } }
                    .buttonStyle(.borderedProminent).frame(minHeight: 44)
            }
            if kind == .color { filaments }
            if tool != .gapFill {
                Picker("Wirkung", selection: Binding(get: { state.mode }, set: { send(.mode($0)) })) {
                    ForEach(kind.modes, id: \.1) { Text($0.0).tag($0.1) }
                }.pickerStyle(.segmented).frame(minHeight: 44)
            }
            Picker("Werkzeug", selection: Binding(get: { tool }, set: { send(.tool($0)) })) {
                ForEach(kind.tools, id: \.self) { Text($0.title).tag($0) }
            }.frame(minHeight: 44)
            switch tool {
            case .circle, .sphere:
                PaintSlider(title: "Pinselgröße", unit: "mm", value: state.radius, range: 0.4...8) { v, done in send(.radius(v), done) }
                Toggle("Nur senkrecht", isOn: Binding(get: { state.verticalOnly }, set: { send(.verticalOnly($0)) })).frame(minHeight: 44)
                Toggle("Nur waagerecht", isOn: Binding(get: { state.horizontalOnly }, set: { send(.horizontalOnly($0)) })).frame(minHeight: 44)
            case .fill, .smartFill:
                PaintSlider(title: "Kantenwinkel", unit: "°", value: state.smartFillAngle, range: 0...90) { v, done in send(.fillAngle(v), done) }
            case .height:
                PaintSlider(title: "Höhe", unit: "mm", value: state.height, range: 0.1...8) { v, done in send(.height(v), done) }
            case .gapFill:
                PaintSlider(title: "Größte Lücke", unit: "mm²", value: state.gapArea, range: 0...5) { v, done in send(.gapArea(v), done) }
                Button("Lücken füllen") { Task { await model.paintCommand(edits: true) { try await $0.fillPaintGaps() } } }
                    .buttonStyle(.bordered).frame(minHeight: 44)
            case .pointer: EmptyView()
            }
            if kind == .support {
                PaintSlider(title: "Überhänge hervorheben", unit: "°", value: state.highlightAngle, range: 0...90) { v, done in send(.highlight(v), done) }
                Toggle("Nur auf hervorgehobenen Überhängen", isOn: Binding(get: { state.overhangsOnly }, set: { send(.overhangsOnly($0)) }))
                    .frame(minHeight: 44).disabled(state.highlightAngle <= 0)
            }
            Text("Auf dem Modell malst du, daneben drehst du die Ansicht. Zwei Finger verschieben und zoomen.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .disabled(model.editor.busy)
        .confirmationDialog("Alles Gemalte entfernen?", isPresented: $eraseAll, titleVisibility: .visible) {
            Button("Entfernen", role: .destructive) {
                Task { await model.paintCommand(edits: true) { try await $0.erasePaint() } }
            }
        }
    }

    @ViewBuilder private var filaments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.colors.indices, id: \.self) { index in
                    let selected = state.extruder == index
                    Button { send(.filament(index)) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color(filamentHex: state.colors[index]) ?? .gray).frame(width: 24, height: 24)
                                .overlay(Circle().stroke(.secondary, lineWidth: 1))
                            Text("\(index + 1)").font(.subheadline.weight(selected ? .bold : .regular))
                        }
                        .padding(.horizontal, 10).frame(minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Filament \(index + 1)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(2)
        }
        if state.colors.count < 2 {
            Text("Lege unter Mehr, Filamente einen zweiten Platz an, um mehrfarbig zu malen.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func send(_ change: PaintChange, _ done: (@MainActor () -> Void)? = nil) {
        Task {
            await model.changePaint(change)
            done?()
        }
    }
}

/// Follows the finger locally and tells the core the value once the finger lifts.
@MainActor
private struct PaintSlider: View {
    let title, unit: String
    let value: Double
    let range: ClosedRange<Double>
    let commit: (Double, @escaping @MainActor () -> Void) -> Void
    @State private var draft: Double?

    var body: some View {
        let shown = min(range.upperBound, max(range.lowerBound, draft ?? value))
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text("\(shown.formatted(.number.precision(.fractionLength(1)))) \(unit)").monospacedDigit().foregroundStyle(.secondary)
            }.font(.subheadline)
            Slider(value: Binding(get: { shown }, set: { draft = $0 }), in: range) { editing in
                if !editing, let pending = draft {
                    let clamped = min(range.upperBound, max(range.lowerBound, pending))
                    // Always clear draft after commit completes (even if core rounded or rejected the value).
                    commit(clamped) { draft = nil }
                }
            }.frame(minHeight: 44).accessibilityLabel(title)
        }
        .onChange(of: value) { _, _ in draft = nil }
        .onChange(of: range) { _, _ in draft = nil }
        .onChange(of: title) { _, _ in draft = nil }
    }
}
#endif
