#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct SettingsRow: View {
    let field: ProcessSetting
    let title: String
    let showPath, favorite, ordering: Bool
    let canMoveUp, canMoveDown: Bool
    let thickness: Double?
    let busy: Bool
    let colors: Palette
    let open, toggleFavorite: () -> Void
    let move: (Int) -> Void
    let change: (SettingValue) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    /// Always one line per setting: long names wrap, the control keeps its place on the right.
    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    label
                    HStack { Spacer(minLength: 0); actions }
                }
            } else {
                HStack(spacing: 8) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    actions.layoutPriority(1)
                }
            }
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if field.changed {
                        Image(systemName: "circle.fill").font(.system(size: 6))
                            .foregroundStyle(colors.accent).accessibilityLabel(tr("Geändert"))
                    }
                }
                if showPath { Text(field.entry.path).font(.footnote).foregroundStyle(colors.secondary) }
                if let thickness {
                    let millimeters = thickness.formatted(.number.precision(.fractionLength(2))
                        .locale(AppLanguage.current.locale))
                    Text(millimeters + " mm nominal").font(.footnote).foregroundStyle(colors.secondary)
                }
            }
            .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(tr("Erklärung und Wert öffnen"))
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if ordering {
                iconButton("chevron.up", tr("Nach oben")) { move(-1) }.disabled(!canMoveUp)
                iconButton("chevron.down", tr("Nach unten")) { move(1) }.disabled(!canMoveDown)
            } else {
                MaxWidth(width: textSize.isAccessibilitySize ? .infinity : 150) { valueControl }
                    .disabled(!field.enabled || busy)
                    .opacity(field.enabled ? 1 : 0.55)
            }
            iconButton(favorite ? "star.fill" : "star",
                       favorite ? tr("Aus Häufig entfernen") : tr("Zu Häufig hinzufügen"), action: toggleFavorite)
        }
    }

    @ViewBuilder private var valueControl: some View {
        if let current = field.boolean {
            Toggle(title, isOn: Binding(get: { current }, set: { change(.scalar($0 ? "1" : "0")) }))
                .labelsHidden().padding(.trailing, 2).frame(minHeight: 44)
        } else if field.definition.type == .int, field.choices.isEmpty, let value = field.scalar.flatMap({ Int($0) }) {
            HStack(spacing: 0) {
                iconButton("minus", tr("\(title) verringern")) { change(.scalar(String(value - 1))) }
                    .disabled(value == Int.min || field.definition.min.map { Double(value) - 1 < $0 } == true)
                Button(action: open) { Text(String(value)).monospacedDigit().frame(minWidth: 44, minHeight: 44) }
                    .buttonStyle(.plain).accessibilityLabel("\(title) \(value)")
                iconButton("plus", tr("\(title) erhöhen")) { change(.scalar(String(value + 1))) }
                    .disabled(value == Int.max || field.definition.max.map { Double(value) + 1 > $0 } == true)
            }
            .background(colors.control, in: RoundedRectangle(cornerRadius: 10))
        } else {
            Button(action: open) {
                HStack(spacing: 6) {
                    if field.id == "sparse_infill_pattern", let pattern = field.scalar {
                        InfillSample(pattern: pattern).frame(width: 23, height: 23)
                    }
                    Text(field.display).font(.subheadline.weight(.medium)).lineLimit(1)
                    if !field.choices.isEmpty {
                        Image(systemName: "chevron.down").font(.footnote)
                    }
                }
                .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
                .background(colors.control, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain)
        }
    }

    private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(icon == "star.fill" ? colors.accent : colors.secondary)
        .accessibilityLabel(label)
    }
}

/// As wide as its content, but never wider than `width`.
private struct MaxWidth: Layout {
    let width: CGFloat

    private func size(_ proposal: ProposedViewSize, _ subviews: Subviews) -> ProposedViewSize {
        ProposedViewSize(width: min(width, proposal.width ?? width), height: proposal.height)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(size(proposal, subviews)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct InfillSample: View {
    let pattern: String

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let step = side / 5
            var path = Path()
            switch pattern {
            case "gyroid", "tpmsd", "tpmsfk":
                for column in 0..<4 {
                    let center = step * (CGFloat(column) + 1)
                    for sample in 0...24 {
                        let t = CGFloat(sample) / 24
                        let wave = sin(t * .pi * 2 + CGFloat(column) * .pi) * step * 0.45
                        let point = CGPoint(x: center + wave, y: t * side)
                        if sample == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
            case "concentric", "concentricinternal":
                for i in 0..<4 { path.addRect(CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: CGFloat(i) * step / 2, dy: CGFloat(i) * step / 2)) }
            case "honeycomb", "3dhoneycomb", "lateral-honeycomb":
                for row in 0..<3 {
                    for col in 0..<4 {
                        let center = CGPoint(x: step * (CGFloat(col) + 0.5 * CGFloat(row % 2)),
                                             y: step * (CGFloat(row) * 1.5 + 0.5))
                        for vertex in 0...6 {
                            let angle = CGFloat(vertex) * .pi / 3
                            let point = CGPoint(x: center.x + sin(angle) * step,
                                                y: center.y + cos(angle) * step)
                            if vertex == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                    }
                }
            case "grid", "triangles", "tri-hexagon", "cubic", "adaptivecubic", "quartercubic", "supportcubic",
                 "lateral-lattice":
                for i in 0..<5 {
                    let x = step * (CGFloat(i) + 0.5)
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: side))
                    path.move(to: CGPoint(x: 0, y: x))
                    path.addLine(to: CGPoint(x: side, y: x))
                    if pattern != "grid" {
                        path.move(to: CGPoint(x: x - side, y: 0))
                        path.addLine(to: CGPoint(x: x, y: side))
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x + side, y: side))
                    }
                }
            case "rectilinear", "alignedrectilinear", "line", "monotonic", "monotonicline", "crosshatch":
                for i in -5...5 {
                    let x = CGFloat(i) * step
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x + side, y: side))
                    if pattern == "crosshatch" {
                        path.move(to: CGPoint(x: x + side, y: 0))
                        path.addLine(to: CGPoint(x: x, y: side))
                    }
                }
            case "zigzag", "crosszag", "lockedzag":
                for row in 0..<4 {
                    for column in 0...10 {
                        let point = CGPoint(x: CGFloat(column) * step / 2,
                                            y: CGFloat(row + 1) * step + CGFloat(column % 2) * step / 2)
                        if column == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
            case "lightning":
                let center = CGPoint(x: side * 0.5, y: side * 0.6)
                for point in [CGPoint(x: side * 0.25, y: side * 0.2), CGPoint(x: side * 0.5, y: side),
                              CGPoint(x: side * 0.8, y: side * 0.2), CGPoint(x: side, y: side * 0.6)] {
                    path.move(to: center)
                    path.addLine(to: point)
                }
            case "hilbertcurve":
                let points = [(0, 0), (0, 1), (1, 1), (1, 0), (2, 0), (3, 0), (3, 1), (2, 1),
                              (2, 2), (3, 2), (3, 3), (2, 3), (1, 3), (1, 2), (0, 2), (0, 3)]
                for (i, point) in points.enumerated() {
                    let p = CGPoint(x: (CGFloat(point.0) + 1) * step, y: (CGFloat(point.1) + 1) * step)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
            case "archimedeanchords", "octagramspiral":
                for i in 0...96 {
                    let t = CGFloat(i) / 96
                    let angle = t * .pi * 6
                    let radius = t * side * (pattern == "octagramspiral" && i % 4 >= 2 ? 0.32 : 0.48)
                    let p = CGPoint(x: side / 2 + cos(angle) * radius, y: side / 2 + sin(angle) * radius)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
            default:
                // The icon indicates a pattern without pretending to show its actual geometry.
                context.draw(Image(systemName: "square.grid.3x3"), at: CGPoint(x: side / 2, y: side / 2))
            }
            context.stroke(path, with: .foreground, lineWidth: 1)
        }
        .clipped().accessibilityHidden(true)
    }
}
#endif
