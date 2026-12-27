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
        #if MS_SCREENS
        ReplayViewport(preview: preview)
        #else
        engineView
        #endif
    }

    private var engineView: some View {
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
            allowObjectDrag: !thumbnail && !model.editor.busy && !model.slicing,
            allowPick: !thumbnail && !model.editor.busy && !model.slicing,
            painting: !thumbnail && model.editor.paintKind != nil,
            command: model.editor.viewportCommand,
            commandGate: model.editor.commandGate
        )
        .overlay(alignment: .bottom) { if !thumbnail, !preview { DragReadoutLabel().padding(.bottom, 12) } }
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

/// Names what is selected, so that nobody has to guess what a tool will change. The cross clears the selection.
@MainActor
struct SelectionChip: View {
    let model: Workspace
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let name {
            let colors = Palette(scheme: scheme)
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(colors.accent)
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(colors.ink).lineLimit(1).truncationMode(.middle)
                Button { Task { await model.selectEditorItem(nil) } } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(tr("Auswahl aufheben")).disabled(!model.editingAvailable)
            }
            .padding(.leading, 12).frame(minHeight: 44)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .contain)
        }
    }

    private var name: String? {
        guard let project = model.project, let first = project.selection.first,
              project.objects.indices.contains(first.obj) else { return nil }
        if project.selection.count > 1 { return tr("\(project.selection.count) ausgewählt") }
        let object = project.objects[first.obj]
        let label = object.volumes.indices.contains(first.vol) ? object.volumes[first.vol].name : object.name
        return label.isEmpty ? tr("Ohne Namen") : label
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
                Button(tr("Isometrisch")) { send(.orientation("iso")) }
                Button(tr("Oben")) { send(.orientation("top")) }
                Button(tr("Unten")) { send(.orientation("bottom")) }
                Button(tr("Vorne")) { send(.orientation("front")) }
                Button(tr("Hinten")) { send(.orientation("rear")) }
                Button(tr("Links")) { send(.orientation("left")) }
                Button(tr("Rechts")) { send(.orientation("right")) }
                Toggle(tr("Bildrate anzeigen"), isOn: $showFrameRate)
            } label: { icon("view.3d", tr("Ansicht")) }
            Button { send(.wholePlate) } label: { icon("arrow.up.left.and.arrow.down.right", tr("Ganze Platte zeigen")) }
            Button(action: togglePin) { icon(pinned ? "pin.slash" : "pin", pinned ? tr("Pin lösen") : tr("3D-Ansicht anpinnen")) }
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

extension Workspace {
    /// The toolpaths of the plate that is shown.
    var shownPreview: ToolpathPreview? {
        guard let preview = editor.preview, preview.loaded, preview.plate == project?.currentPlate else { return nil }
        return preview
    }
}

@MainActor
struct ToolpathControls: View {
    let model: Workspace
    let toolbar: ViewportToolbar
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var showLegend = false
    @State private var showViews = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                HStack {
                    if let modes = model.shownPreview?.legend?.viewTypes, !modes.isEmpty {
                        HStack(spacing: 0) {
                            Button {
                                if widthClass == .regular { showViews = true }
                                else { model.editor.panel = .colorView }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "paintpalette")
                                    Text(modes.first { $0.id == model.shownPreview?.viewType }?.name ?? tr("Farbansicht"))
                                        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                                }
                                .padding(.leading, 12).padding(.trailing, 4).frame(minHeight: 44).contentShape(Rectangle())
                                .accessibilityElement(children: .combine).accessibilityLabel(tr("Farbansicht"))
                                .accessibilityValue(modes.first { $0.id == model.shownPreview?.viewType }?.name ?? "")
                            }
                            .popover(isPresented: $showViews) {
                                ColorViewList(model: model) { showViews = false }.listColors()
                                    .frame(idealWidth: 380, idealHeight: 560).sheetColors()
                            }
                            Button {
                                if widthClass == .regular { showLegend = true }
                                else { model.editor.panel = .legend }
                            } label: { buttonIcon("list.bullet", tr("Legende")) }
                                .popover(isPresented: $showLegend) {
                                    ToolpathLegendView(model: model).frame(idealWidth: 380, idealHeight: 480).sheetColors()
                                }
                        }.background(.background, in: RoundedRectangle(cornerRadius: 10))
                    }
                    Spacer(minLength: 0)
                    toolbar
                }
                if let scale = model.shownPreview?.legend?.scale {
                    ColorScale(title: scale.title, rows: scale.rows, compact: proxy.size.height < 340)
                        .padding(.top, 52).allowsHitTesting(false)
                }
                if let result = model.shownPreview, let layers = result.layers, layers.count > 1 {
                    layerSlider(result, count: layers.count, length: min(240, max(60, proxy.size.height - 130)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.top, 52)
                }
            }.padding(8)
        }
    }

    /// The width is fixed, so the bar stays where it is no matter how many digits the layer number has.
    private func layerSlider(_ result: ToolpathPreview, count: Int, length: CGFloat) -> some View {
        StepSlider(value: min(count - 1, max(0, result.layerRange?.last ?? count - 1)), range: 0...(count - 1)) { value in
            send(.layers(0...value))
        } label: { slider, shown in
            VStack(spacing: 2) {
                slider.frame(width: length).rotationEffect(.degrees(-90))
                    .frame(width: 36, height: length)
                    .accessibilityLabel(tr("Schicht")).accessibilityValue(tr("\(shown + 1) von \(count)"))
                Group {
                    Text(verbatim: "\(shown + 1)").font(.footnote.weight(.semibold).monospacedDigit())
                    Text(verbatim: "\(count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3).accessibilityHidden(true)
            }
        }
        .frame(width: 36).padding(.top, 6).padding(.bottom, 12)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func send(_ action: ViewportAction) { model.editor.viewportCommand = ViewportCommand(action) }
    private func buttonIcon(_ name: String, _ label: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(label)
    }
}

/// What the colours of the view mean, right next to the print.
@MainActor
struct ColorScale: View {
    let title: String
    let rows: [ToolpathPreview.Legend.Section.Row]
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if rows.count == 1 {
                HStack(spacing: 6) { swatch(rows[0]); Text(tr("Überall \(rows[0].cols.first ?? "")")).font(.caption.monospacedDigit()) }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        HStack(spacing: 6) {
                            swatch(row)
                            if !compact || index % 5 == 0 { Text(row.cols.first ?? "").font(.caption2.monospacedDigit()) }
                        }.frame(height: compact ? 8 : 15)
                    }
                }
            }
        }
        .frame(maxWidth: 130, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .padding(8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func swatch(_ row: ToolpathPreview.Legend.Section.Row) -> some View {
        let rgb = (row.color ?? [0, 0, 0]).map { Double(min(255, max(0, $0))) / 255 }
        return Rectangle().fill(Color(red: rgb[0], green: rgb[1], blue: rgb[2]))
            .frame(width: 14).frame(maxHeight: rows.count == 1 ? 14 : .infinity)
    }
}

/// All colour views with a sentence on what they are good for. A list instead of a menu: iOS scrolls an open menu back
/// to the top whenever the screen behind it is drawn again.
@MainActor
struct ColorViewList: View {
    let model: Workspace
    let done: () -> Void
    private static let common = [2, 1, 3, 9, 5]

    var body: some View {
        let views = model.shownPreview?.legend?.viewTypes ?? []
        List {
            Section(tr("Häufig")) { ForEach(Self.common.compactMap { id in views.first { $0.id == id } }) { row($0) } }
            Section(tr("Weitere Ansichten")) { ForEach(views.filter { !Self.common.contains($0.id) }) { row($0) } }
        }
    }

    private func row(_ view: ToolpathPreview.Legend.ViewType) -> some View {
        Button {
            model.editor.viewportCommand = ViewportCommand(.colorMode(view.id))
            done()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(view.name)
                    if let text = Self.explanation(view.id) { Text(text).font(.footnote).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if view.id == model.shownPreview?.viewType { Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(view.id == model.shownPreview?.viewType ? .isSelected : [])
    }

    /// The numbers are EViewType of libvgcode.
    private static func explanation(_ id: Int) -> String? {
        switch id {
        case 1: tr("Wände, Füllung, Stützen und Oberflächen")
        case 2: tr("So sieht der Druck mit deinen Farben aus")
        case 3: tr("Eingestelltes Tempo jeder Linie")
        case 4: tr("Echtes Tempo, in Ecken bremst der Drucker")
        case 5: tr("Zeigt vor allem variable Schichthöhen")
        case 6: tr("Wie breit jede Linie gedruckt wird")
        case 7: tr("Wie viel Filament pro Sekunde geplant ist")
        case 8: tr("Fluss beim echten Tempo")
        case 9: tr("Kurze Schichten kühlen schlechter ab")
        case 10: tr("Wie Schichtdauer, zeigt kleine Unterschiede besser")
        case 11: tr("Wo der Bauteillüfter wie stark läuft")
        case 12: tr("Düsentemperatur, etwa bei einem Temperaturturm")
        case 13: tr("Druckausgleich in der Düse")
        case 14: tr("Wie schnell der Drucker Tempo aufbaut")
        case 15: tr("Wie abrupt er in Ecken die Richtung wechselt")
        default: nil
        }
    }
}

/// Move slider and print data. They sit below the 3D view, on top of it they would cover the view cube.
@MainActor
struct ToolpathBar: View {
    let model: Workspace

    var body: some View {
        VStack(spacing: 0) {
            if let result = model.shownPreview, let range = result.fullRange, range.count == 2, range[0] >= 0,
               range[0] < range[1], range[1] < Int.max / 2 {
                let current = min(range[1], max(range[0], result.viewRange?.last ?? range[1]))
                StepSlider(value: current, range: range[0]...range[1]) { value in
                    model.editor.viewportCommand = ViewportCommand(.moves(range[0]...value))
                } label: { slider, _ in slider }
                .frame(minHeight: 44).accessibilityLabel(tr("Werkzeugbewegungen"))
            }
            if let stats = model.lastSlice, stats.plate == model.project?.currentPlate {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { values(stats) }
                    VStack(spacing: 2) { values(stats) }
                }.font(.footnote.monospacedDigit())
            } else if let time = model.shownPreview?.time {
                Label(printTime(time), systemImage: "clock").font(.footnote.monospacedDigit())
            }
        }
        .padding(.horizontal, 16).padding(.top, 2)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func values(_ stats: SliceResult) -> some View {
        Label(printTime(stats.time), systemImage: "clock").accessibilityLabel(tr("Druckzeit \(printTime(stats.time))"))
        Text("\(stats.weight.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1)))) g")
        Text("\(stats.filamentM.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(2)))) m")
        if stats.cost > 0 { Text(tr("Kosten \(stats.cost.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(2))))")) }
    }

    private func printTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return tr("unbekannt") }
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

@MainActor
struct ToolpathLegendView: View {
    let model: Workspace
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            if let legend = model.editor.preview?.legend {
                ForEach(Array(legend.sections.enumerated()), id: \.offset) { _, section in
                    if let title = section.title, !title.isEmpty { Text(title).font(.headline) }
                    if let headers = section.headers {
                        HStack(spacing: 8) {
                            columns(headers, swatch: legend.sections.contains(where: hasColors))
                            if legend.sections.contains(where: { $0.rows?.contains { $0.visible != nil } == true }) { Color.clear.frame(width: 24, height: 1) }
                        }.font(.footnote.weight(.semibold))
                    }
                    if let rows = section.rows {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            if let role = row.toggle?["role"] {
                                Button { send(.role(role)) } label: { legendRow(row) }.buttonStyle(.plain)
                            } else if let option = row.toggle?["option"] {
                                Button { send(.option(option)) } label: { legendRow(row) }.buttonStyle(.plain)
                            } else { legendRow(row) }
                        }
                    }
                    if let pairs = section.pairs {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(pair.first ?? "").frame(maxWidth: .infinity, alignment: .leading)
                                Text(pair.dropFirst().joined(separator: " ")).monospacedDigit().foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            }.font(.subheadline)
                        }
                    }
                    if let button = section.button, let mode = section.timeMode {
                        Button(button) { send(.timeMode(mode)) }.frame(minHeight: 44)
                    }
                }
                // A popover on the iPad would use grey rows.
                .listRowBackground(Palette(scheme: scheme).surface)
            } else {
                Text(tr("Die Engine hat noch keine Legende geliefert.")).foregroundStyle(.secondary)
            }
        }.listColors()
    }

    private func hasColors(_ section: ToolpathPreview.Legend.Section) -> Bool {
        section.rows?.contains { $0.color != nil } == true
    }

    /// First column left, two values right below each other. Further values (length and weight) go under the name,
    /// a phone has no room for five columns.
    private func columns(_ cells: [String], swatch: Bool) -> some View {
        HStack(spacing: 8) {
            if swatch { Color.clear.frame(width: 14, height: 1) }
            VStack(alignment: .leading, spacing: 2) {
                Text(cells.first ?? "")
                let rest = cells.dropFirst(3).filter { !$0.isEmpty }
                if !rest.isEmpty { Text(rest.joined(separator: " · ")).font(.footnote).monospacedDigit().foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(cells.dropFirst().prefix(2).enumerated()), id: \.offset) { _, cell in
                Text(cell).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 66, alignment: .trailing)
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
            columns(row.cols, swatch: false).font(.subheadline)
            if let visible = row.visible { Image(systemName: visible ? "eye" : "eye.slash").foregroundStyle(.tint).frame(width: 24) }
        }.frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
    private func send(_ action: ViewportAction) { model.editor.viewportCommand = ViewportCommand(action) }
}

@MainActor
struct PinnedEditorViewport: View {
    let model: Workspace
    let preview: Bool
    let large: Bool
    let resize: () -> Void
    @Binding var corner: Int
    let open, close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: open) { icon("arrow.up.left.and.arrow.down.right", tr("Vollansicht öffnen")) }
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
                    .accessibilityLabel(tr("Frei positionieren"))
                    .accessibilityAction(named: Text(tr("Nächste Ecke"))) { corner = (corner + 1) % 4 }
                Button(action: resize) { icon(large ? "minus.magnifyingglass" : "plus.magnifyingglass", tr("Größe wechseln")) }
                Button(action: close) { icon("xmark", tr("Pin schließen")) }
            }.frame(maxWidth: .infinity).background(.background)
            EditorViewport(model: model, preview: preview, thumbnail: true)
                .frame(height: large ? 155 : 100)
                .accessibilityLabel(preview ? tr("Angepinnte Werkzeugwege") : tr("Angepinntes Modell"))
        }
        .frame(width: large ? 236 : 184).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func icon(_ name: String, _ title: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(title)
    }
}
#endif
