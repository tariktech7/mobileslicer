#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

/// Shared vertical dial sheet for nozzle, bed, fan and speed.
/// Keeps its own draft value so live printer updates never close or reset the sheet.
@MainActor
struct PrinterDeckDialSheet: View {
    let metric: PrinterDeckMetric
    let liveCurrent: Double?
    let colors: Palette
    let apply: (PrinterSetting) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var value: Int
    @State private var lastStep: Int

    init(metric: PrinterDeckMetric, liveCurrent: Double?, colors: Palette, apply: @escaping (PrinterSetting) -> Void) {
        self.metric = metric
        self.liveCurrent = liveCurrent
        self.colors = colors
        self.apply = apply
        let initial = Int((metric.target ?? metric.current ?? 0).rounded())
        let resolved: Int
        if metric.isChoiceOnly, !metric.presets.isEmpty {
            resolved = metric.presets.min(by: { abs($0.value - initial) < abs($1.value - initial) })?.value ?? initial
        } else {
            resolved = Self.snap(initial, step: metric.step, min: metric.minimum, max: Int(metric.maximum.rounded()))
        }
        _value = State(initialValue: resolved)
        _lastStep = State(initialValue: resolved)
    }

    private var maximum: Int { Int(metric.maximum.rounded()) }
    private var fraction: CGFloat { CGFloat(min(1, max(0, Double(value) / max(1, Double(maximum))))) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 22) {
                    if !metric.isChoiceOnly {
                        pipe
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(metric.dialValueText(value))
                            .font(.system(size: metric.isChoiceOnly ? 44 : 62, weight: .bold))
                            .tracking(metric.isChoiceOnly ? -1.4 : -2.4)
                            .monospacedDigit()
                            .foregroundStyle(colors.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if let liveCurrent {
                            let rounded = Int(liveCurrent.rounded())
                            Text(metric.isHeat ? tr("Jetzt \(rounded)°") : tr("Jetzt \(rounded) %"))
                                .font(.subheadline)
                                .foregroundStyle(colors.secondary)
                        }
                        if !metric.presets.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(metric.presets, id: \.value) { preset in
                                    let clamped = min(maximum, max(0, preset.value))
                                    let selected = metric.isChoiceOnly && value == clamped
                                    Button {
                                        value = clamped
                                        lastStep = clamped
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    } label: {
                                        HStack {
                                            Text(preset.label).font(.subheadline.weight(.semibold))
                                            Spacer()
                                            if preset.value > 0 {
                                                Text(metric.isHeat ? "\(clamped)°" : "\(clamped) %")
                                                    .font(.subheadline)
                                                    .foregroundStyle(selected ? colors.accent : colors.secondary)
                                            }
                                        }
                                        .padding(.horizontal, 14)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .foregroundStyle(selected ? colors.accent : colors.ink)
                                        .background(selected ? colors.accent.opacity(0.14) : colors.surface,
                                                    in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 12)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)

                Button {
                    if let setting = metric.setting(for: value) {
                        apply(setting)
                    }
                    dismiss()
                } label: {
                    Text(metric.actionTitle(for: value))
                        .font(.headline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(colors.onAccent)
                        .background(colors.accent, in: RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
            .padding(20)
            .background(colors.background)
            .navigationTitle(metric.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.height(520), .large])
    }

    private var pipe: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 34)
                    .fill(colors.border.opacity(0.8))
                RoundedRectangle(cornerRadius: 34)
                    .fill(metric.isHeat
                          ? LinearGradient(colors: [Color(red: 0.94, green: 0.75, blue: 0.38),
                                                    Color(red: 0.89, green: 0.34, blue: 0.18)],
                                           startPoint: .bottom, endPoint: .top)
                          : LinearGradient(colors: [colors.accent, colors.accent], startPoint: .bottom, endPoint: .top))
                    .frame(height: max(0, height * fraction))
            }
            .clipShape(RoundedRectangle(cornerRadius: 34))
            .contentShape(RoundedRectangle(cornerRadius: 34))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let raw = (1 - Double(gesture.location.y / max(1, height))) * Double(maximum)
                        let next = Self.snap(Int(raw.rounded()), step: metric.step, min: metric.minimum, max: maximum)
                        if next != lastStep {
                            lastStep = next
                            value = next
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(metric.title)
            .accessibilityValue(metric.dialValueText(value))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? metric.step : -metric.step
                let next = min(maximum, max(metric.minimum, value + delta))
                if next != value {
                    value = next
                    lastStep = next
                }
            }
        }
        .frame(width: 104, height: 270)
    }

    private static func snap(_ raw: Int, step: Int, min minimum: Int, max maximum: Int) -> Int {
        let clamped = Swift.min(maximum, Swift.max(minimum, raw))
        guard step > 1 else { return clamped }
        return Swift.min(maximum, Swift.max(minimum, Int((Double(clamped) / Double(step)).rounded()) * step))
    }
}
#endif
