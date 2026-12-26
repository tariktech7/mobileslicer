#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct EditorViewport: View {
    let model: Workspace
    let preview: Bool
    var thumbnail = false
    @AppStorage("editor.framerate") private var showFrameRate = false

    var body: some View {
        OrcaViewportView(
            isPreview: preview,
            plate: Int32(clamping: model.project?.currentPlate ?? 0),
            renderToken: model.renderToken,
            onSelectionChanged: { [weak model] result in
                Task { @MainActor [weak model] in await model?.pickEditorItem(result) }
            },
            onDragFinished: { [weak model] result in
                Task { @MainActor [weak model] in await model?.refreshAfterViewportDrag(result) }
            },
            allowObjectDrag: !thumbnail && model.editor.transform == nil && !model.editor.busy && !model.slicing,
            allowPick: !thumbnail && !model.editor.busy && !model.slicing,
            painting: !thumbnail && model.editor.paintKind != nil,
            command: model.editor.viewportCommand,
            commandGate: model.editor.commandGate
        )
        .overlay(alignment: .bottomLeading) {
            if showFrameRate, !thumbnail {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(RenderStats.shared.text).font(.caption.monospacedDigit()).padding(6)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6))
                }.padding(8).allowsHitTesting(false)
            }
        }
    }
}

@MainActor
struct ViewportToolbar: View {
    let model: Workspace
    let pinned: Bool
    let togglePin: () -> Void
    @AppStorage("editor.framerate") private var showFrameRate = false

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Button("Isometrisch") { send(.orientation("iso")) }
                Button("Oben") { send(.orientation("top")) }
                Button("Unten") { send(.orientation("bottom")) }
                Button("Vorne") { send(.orientation("front")) }
                Button("Hinten") { send(.orientation("rear")) }
                Button("Links") { send(.orientation("left")) }
                Button("Rechts") { send(.orientation("right")) }
                Toggle("Bildrate anzeigen", isOn: $showFrameRate)
            } label: { icon("view.3d", "Ansicht") }
            Button { send(.wholePlate) } label: { icon("arrow.up.left.and.arrow.down.right", "Ganze Platte zeigen") }
            Button(action: togglePin) { icon(pinned ? "pin.slash" : "pin", pinned ? "Pin lösen" : "3D-Ansicht anpinnen") }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private func send(_ action: ViewportAction) { model.editor.viewportCommand = ViewportCommand(action) }
    private func icon(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(label)
    }
}

/// Slider for whole numbers. It follows the finger at once instead of waiting for the engine, and it has no `step`: iOS
/// taps the Taptic Engine for every step, which is a constant buzz with thousands of them.
@MainActor
struct StepSlider<Content: View>: View {
    let value: Int
    let range: ClosedRange<Int>
    let send: (Int) -> Void
    @ViewBuilder let label: (Slider<EmptyView, EmptyView>, Int) -> Content
    @State private var draft: Double?
    @State private var dragging = false

    private var shown: Int { min(range.upperBound, max(range.lowerBound, draft.map { Int($0.rounded()) } ?? value)) }

    var body: some View {
        label(Slider(value: Binding(get: { draft ?? Double(value) }, set: { new in
            let before = shown
            draft = new
            if shown != before { send(shown) }
        }), in: Double(range.lowerBound)...Double(range.upperBound)) { editing in
            dragging = editing
            // Until the engine has answered, the last position stays visible.
            if !editing, shown == value { draft = nil }
        }, shown)
        .onChange(of: value) { _, _ in if !dragging { draft = nil } }
        .onChange(of: range) { _, _ in if !dragging { draft = nil } }
    }
}

@MainActor
struct ToolpathControls: View {
    let model: Workspace
    let toolbar: ViewportToolbar
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var showLegend = false

    var body: some View {
        GeometryReader { proxy in
            VStack {
                HStack {
                    toolbar
                    Spacer(minLength: 0)
                    if let modes = result?.legend?.viewTypes, !modes.isEmpty {
                        Menu {
                            ForEach(modes) { mode in
                                Button(mode.name) { send(.colorMode(mode.id)) }
                            }
                        } label: { buttonIcon("paintpalette", "Farbansicht") }
                        Button {
                            if widthClass == .regular { showLegend = true }
                            else { model.editor.panel = .legend }
                        } label: { buttonIcon("list.bullet", "Legende") }
                            .background(.background, in: RoundedRectangle(cornerRadius: 10))
                            .popover(isPresented: $showLegend) {
                                ToolpathLegendView(model: model).frame(idealWidth: 380, idealHeight: 480)
                            }
                    }
                }
                Spacer()
                if let result, let layers = result.layers, layers.count > 1 {
                    let end = layerIndex(result, count: layers.count)
                    let length = min(210, max(44, proxy.size.height - 155))
                    HStack {
                        Spacer()
                        VStack {
                            StepSlider(value: end, range: 0...(layers.count - 1)) { value in
                                send(.layers(0...value))
                            } label: { slider, shown in
                                slider.frame(width: length).rotationEffect(.degrees(-90))
                                    .frame(width: 44, height: length)
                                    .accessibilityLabel("Schicht")
                                Text("\(shown + 1)/\(layers.count)").font(.caption.monospacedDigit())
                            }
                        }.padding(.vertical, 8).background(.background, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                Spacer()
                if let result, let range = result.fullRange, range.count == 2, range[0] >= 0,
                   range[0] < range[1], range[1] < Int.max / 2 {
                    let current = min(range[1], max(range[0], result.viewRange?.last ?? range[1]))
                    StepSlider(value: current, range: range[0]...range[1]) { value in
                        send(.moves(range[0]...value))
                    } label: { slider, _ in slider }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Werkzeugbewegungen")
                }
                if let stats = model.lastSlice, stats.plate == model.project?.currentPlate {
                    VStack(alignment: .leading) {
                        Text("Zeit \(printTime(stats.time)) · Kosten \(stats.cost.formatted(.number.precision(.fractionLength(2))))")
                        Text("Filament \(stats.filamentM.formatted(.number.precision(.fractionLength(2)))) m · \(stats.weight.formatted(.number.precision(.fractionLength(1)))) g")
                    }.font(.subheadline.monospacedDigit()).padding(8)
                        .background(.background, in: RoundedRectangle(cornerRadius: 10))
                } else if let time = result?.time {
                    Text("Zeit \(printTime(time))")
                        .font(.subheadline.monospacedDigit()).padding(8)
                        .background(.background, in: RoundedRectangle(cornerRadius: 10))
                }
            }.padding(8)
        }
    }

    private var result: ToolpathPreview? {
        guard let preview = model.editor.preview, preview.loaded, preview.plate == model.project?.currentPlate else { return nil }
        return preview
    }
    private func printTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return "unbekannt" }
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
    private func layerIndex(_ result: ToolpathPreview, count: Int) -> Int {
        min(count - 1, max(0, result.layerRange?.last ?? count - 1))
    }
    private func send(_ action: ViewportAction) { model.editor.viewportCommand = ViewportCommand(action) }
    private func buttonIcon(_ name: String, _ label: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(label)
    }
}

@MainActor
struct ToolpathLegendView: View {
    let model: Workspace

    var body: some View {
        List {
            if let legend = model.editor.preview?.legend {
                ForEach(Array(legend.sections.enumerated()), id: \.offset) { _, section in
                    if let title = section.title, !title.isEmpty { Text(title).font(.headline) }
                    if let headers = section.headers { Text(headers.joined(separator: " · ")).font(.footnote.weight(.semibold)) }
                    if let rows = section.rows {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            if let role = row.toggle?["role"] {
                                Button { send(.role(role)) } label: { legendRow(row) }
                            } else if let option = row.toggle?["option"] {
                                Button { send(.option(option)) } label: { legendRow(row) }
                            } else { legendRow(row) }
                        }
                    }
                    if let pairs = section.pairs {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                            Text(pair.joined(separator: " · ")).font(.subheadline)
                        }
                    }
                    if let button = section.button, let mode = section.timeMode {
                        Button(button) { send(.timeMode(mode)) }.frame(minHeight: 44)
                    }
                }
            } else {
                Text("Die Engine hat noch keine Legende geliefert.").foregroundStyle(.secondary)
            }
        }
    }

    private func legendRow(_ row: ToolpathPreview.Legend.Section.Row) -> some View {
        HStack(spacing: 8) {
            if let rgb = row.color, rgb.count >= 3, rgb.prefix(3).allSatisfy({ (0...255).contains($0) }) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: Double(rgb[0]) / 255, green: Double(rgb[1]) / 255, blue: Double(rgb[2]) / 255))
                    .frame(width: 14, height: 14).accessibilityHidden(true)
            }
            Text(row.cols.joined(separator: " · ")).font(.subheadline)
            Spacer(minLength: 0)
            if let visible = row.visible { Image(systemName: visible ? "eye" : "eye.slash") }
        }.frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
    private func send(_ action: ViewportAction) { model.editor.viewportCommand = ViewportCommand(action) }
}

@MainActor
struct PinnedEditorViewport: View {
    let model: Workspace
    let preview: Bool
    @Binding var large: Bool
    @Binding var corner: Int
    let open, close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: open) { icon("arrow.up.left.and.arrow.down.right", "Vollansicht öffnen") }
                Image(systemName: "line.3.horizontal").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                        var next = corner
                        if abs(value.translation.width) > 24 {
                            next = (next & 2) | (value.translation.width > 0 ? 1 : 0)
                        }
                        if abs(value.translation.height) > 24 {
                            next = (next & 1) | (value.translation.height > 0 ? 2 : 0)
                        }
                        corner = next
                    })
                    .accessibilityLabel("Frei positionieren")
                    .accessibilityAction(named: Text("Nächste Ecke")) { corner = (corner + 1) % 4 }
                Button { large.toggle() } label: { icon(large ? "minus.magnifyingglass" : "plus.magnifyingglass", "Größe wechseln") }
                Button(action: close) { icon("xmark", "Pin schließen") }
            }.background(.background)
            EditorViewport(model: model, preview: preview, thumbnail: true)
                .frame(height: large ? 155 : 100)
                .accessibilityLabel(preview ? "Angepinnte Werkzeugwege" : "Angepinntes Modell")
        }
        .frame(width: large ? 236 : 184).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func icon(_ name: String, _ title: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(title)
    }
}
#endif
