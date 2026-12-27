#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

/// Action dock directly beneath the stage. Shows only controls reported in `live.controls`.
@MainActor
struct PrinterDeckDock: View {
    let printer: SyncPrinter
    let live: PrinterSnapshot?
    let status: BambuState.PrintStatus?
    let pendingLight: Bool?
    let colors: Palette
    let toggleLight: (Bool) -> Void
    let pauseOrResume: (PrinterSyncStore.Control) -> Void
    let stop: () -> Void
    /// The maker's own app. nil when there is none for this printer.
    let makerApp: MakerApp?
    let openMakerApp: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showDeveloperInfo = false

    private var controls: Set<PrinterControl> { live?.controls ?? [] }
    private var hasLight: Bool { controls.contains(.light) && (live?.light != nil || pendingLight != nil) }
    private var isLightOn: Bool { pendingLight ?? live?.light ?? false }
    private var printing: Bool { PrinterDeckFormat.isPrinting(status) }
    private var hasJob: Bool { printing && controls.contains(.job) }
    private var isLocked: Bool { live?.isLocked == true }

    private var buttonCount: Int {
        (hasLight ? 1 : 0) + (hasJob ? 2 : 0) + (makerApp != nil ? 1 : 0)
    }

    var body: some View {
        if buttonCount > 0 {
            let wide = buttonCount <= 2
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    if hasLight {
                        lightButton(wide: wide)
                    }
                    if hasJob {
                        Button {
                            pauseOrResume(status == .paused ? .resume : .pause)
                        } label: {
                            dockLabel(title: status == .paused ? tr("Fortsetzen") : tr("Pause"),
                                      icon: status == .paused ? "play.fill" : "pause.fill", wide: wide)
                                .foregroundStyle(colors.ink)
                                .background(colors.surface, in: RoundedRectangle(cornerRadius: 20))
                        }
                        .buttonStyle(.plain)

                        PrinterHoldStopButton(wide: wide, colors: colors, voiceOver: voiceOver, action: stop)
                    }
                    if let makerApp {
                        Button(action: openMakerApp) {
                            dockLabel(title: wide ? makerApp.name : makerApp.shortName, icon: "arrow.up.right", wide: wide)
                                .foregroundStyle(colors.ink)
                                .background(colors.surface, in: RoundedRectangle(cornerRadius: 20))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("\(makerApp.name) öffnen"))
                    }
                }
                if isLocked {
                    HStack(spacing: 4) {
                        Text(tr("Mehr Steuerung im Entwicklermodus"))
                            .font(.footnote)
                            .foregroundStyle(colors.secondary)
                        Button { showDeveloperInfo = true } label: {
                            Image(systemName: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(colors.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("Hinweis zum Entwicklermodus"))
                    }
                    .alert(tr("Mehr Steuerung im Entwicklermodus"), isPresented: $showDeveloperInfo) {
                        Button(tr("OK"), role: .cancel) {}
                    } message: {
                        Text(tr("Dein Drucker nimmt Temperatur, Lüfter, Tempo und Pause nur von Bambus eigenen Apps an. Schaltest du am Drucker „Nur LAN“ und danach den Entwicklermodus ein, erscheinen die Regler hier von selbst. Bambu Handy und die Cloud funktionieren dann nicht mehr."))
                    }
                }
            }
        }
    }

    private func lightButton(wide: Bool) -> some View {
        Button { toggleLight(!isLightOn) } label: {
            dockLabel(title: tr("Licht"), icon: isLightOn ? "lightbulb.fill" : "lightbulb", wide: wide)
                .foregroundStyle(isLightOn ? Color(red: 0.30, green: 0.21, blue: 0.0) : colors.ink)
                .background(isLightOn ? Color(red: 1.0, green: 0.91, blue: 0.69) : colors.surface,
                            in: RoundedRectangle(cornerRadius: 20))
                .animation(reduceMotion ? .easeInOut(duration: 0.18) : .easeOut(duration: 0.35), value: isLightOn)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isLightOn ? tr("An") : tr("Aus"))
    }

    @ViewBuilder
    private func dockLabel(title: String, icon: String, wide: Bool) -> some View {
        Group {
            if wide {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
            } else {
                VStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 64)
        .contentShape(Rectangle())
    }
}

/// Stop button that fills red over 0.8 seconds while held. Under VoiceOver it falls back to a confirmation alert.
@MainActor
private struct PrinterHoldStopButton: View {
    let wide: Bool
    let colors: Palette
    let voiceOver: Bool
    let action: () -> Void

    @State private var fill: CGFloat = 0
    @State private var confirmAlert = false

    var body: some View {
        let label = Group {
            if wide {
                HStack(spacing: 10) {
                    Image(systemName: "stop.fill").font(.system(size: 18, weight: .semibold))
                    Text(tr("Stopp")).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "stop.fill").font(.system(size: 18, weight: .semibold))
                    Text(tr("Stopp")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 64)
        .foregroundStyle(fill > 0.55 ? .white : colors.ink)
        .background(alignment: .leading) {
            ZStack(alignment: .leading) {
                colors.surface
                GeometryReader { proxy in
                    Color(red: 0.89, green: 0.34, blue: 0.18)
                        .frame(width: proxy.size.width * fill)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())

        Group {
            if voiceOver {
                Button { confirmAlert = true } label: { label }
                    .buttonStyle(.plain)
            } else {
                label
                    .onLongPressGesture(minimumDuration: 0.8, maximumDistance: 20) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.easeOut(duration: 0.15)) { fill = 0 }
                        action()
                    } onPressingChanged: { pressing in
                        if pressing {
                            withAnimation(.linear(duration: 0.8)) { fill = 1 }
                        } else {
                            withAnimation(.easeOut(duration: 0.15)) { fill = 0 }
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Stopp"))
        .accessibilityHint(voiceOver ? tr("Öffnet eine Rückfrage zum Abbrechen des Drucks.") : tr("Zum Abbrechen 0,8 Sekunden gedrückt halten."))
        .accessibilityAddTraits(.isButton)
        .alert(tr("Druck abbrechen?"), isPresented: $confirmAlert) {
            Button(tr("Weiterdrucken"), role: .cancel) {}
            Button(tr("Druck abbrechen"), role: .destructive, action: action)
        } message: {
            Text(tr("Der Druck lässt sich danach nicht fortsetzen."))
        }
        .onDisappear { fill = 0 }
    }
}

/// Horizontal compact tool bar used when a printer has three or more hotends/tools.
@MainActor
struct PrinterDeckToolStrip: View {
    let tools: [PrinterDeckMetric]
    let printing: Bool
    let colors: Palette
    let select: (PrinterDeckMetric) -> Void
    let turnAllOff: () -> Void

    private var canTurnAllOff: Bool {
        !printing && tools.contains { $0.control != nil && ($0.target ?? 0) > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("Werkzeuge"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.secondary)
                Spacer()
                if canTurnAllOff {
                    Button(tr("Alle aus"), action: turnAllOff)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colors.accent)
                        .frame(minHeight: 32)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tools) { tool in
                            if tool.control != nil {
                                Button { select(tool) } label: { card(tool) }
                                    .buttonStyle(.plain)
                                    .accessibilityHint(tr("Öffnet den Regler."))
                                    .id(tool.id)
                            } else {
                                card(tool).id(tool.id)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onAppear {
                    if let active = tools.first(where: \.isActive) {
                        proxy.scrollTo(active.id, anchor: .center)
                    }
                }
            }
        }
    }

    private func card(_ tool: PrinterDeckMetric) -> some View {
        let valueText = tool.current.map(tool.displayValue) ?? "–"
        let subText = tool.target.flatMap { $0 > 0 ? tr("Ziel \(Int($0.rounded()))°") : nil } ?? tr("aus")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let c = tool.spoolColor {
                    Circle()
                        .fill(Color(red: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255))
                        .overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.75))
                        .frame(width: 8, height: 8)
                }
                Text(tool.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tool.isActive ? colors.accent : colors.secondary)
                    .lineLimit(1)
            }
            Text(valueText)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(colors.ink)
                .lineLimit(1)
            Text(subText)
                .font(.caption2)
                .foregroundStyle(colors.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 84, minHeight: 74, alignment: .leading)
        .background(tool.isActive ? colors.accent.opacity(0.10) : colors.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(tool.isActive ? colors.accent : .clear, lineWidth: 1.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(tool.title), \(valueText), \(subText)\(tool.isActive ? ", \(tr("Aktiv"))" : "")")
    }
}

/// Grid of temperature, fan and speed tiles. 4 columns for exactly 4 tiles, otherwise 3; 2 for large text.
@MainActor
struct PrinterDeckMetricsGrid: View {
    let metrics: [PrinterDeckMetric]
    let colors: Palette
    let select: (PrinterDeckMetric) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var columnCount: Int {
        if typeSize >= .xxLarge { return 2 }
        return metrics.count == 4 ? 4 : 3
    }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(metrics) { metric in
                if metric.control != nil {
                    Button { select(metric) } label: { tile(metric) }
                        .buttonStyle(.plain)
                        .accessibilityHint(tr("Öffnet den Regler."))
                } else {
                    tile(metric)
                }
            }
        }
    }

    private func tile(_ metric: PrinterDeckMetric) -> some View {
        let current = metric.current ?? 0
        let fraction = min(1, max(0, current / max(1, metric.maximum)))
        let targetFraction = metric.target.flatMap { $0 > 0 ? min(1, max(0, $0 / max(1, metric.maximum))) : nil }
        let valueText = metric.current.map(metric.displayValue) ?? "–"
        return VStack(alignment: .leading, spacing: 2) {
            Text(metric.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(colors.secondary)
                .lineLimit(1)
            Text(valueText)
                .font(.system(size: 25, weight: .bold))
                .tracking(-0.7)
                .monospacedDigit()
                .foregroundStyle(colors.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(metric.subtitle(displayTarget: metric.target))
                .font(.caption)
                .foregroundStyle(colors.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(colors.border.opacity(0.8)).frame(height: 6)
                    if metric.isHeat {
                        Capsule()
                            .fill(LinearGradient(
                                colors: [Color(red: 0.56, green: 0.65, blue: 0.60),
                                         Color(red: 0.94, green: 0.65, blue: 0.23),
                                         Color(red: 0.89, green: 0.34, blue: 0.18)],
                                startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(0, width * fraction), height: 6)
                            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.3), value: fraction)
                    } else {
                        Capsule()
                            .fill(colors.accent)
                            .frame(width: max(0, width * fraction), height: 6)
                            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.3), value: fraction)
                    }
                    if let targetFraction {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(colors.ink)
                            .frame(width: 3, height: 12)
                            .offset(x: min(max(0, width * targetFraction - 1.5), max(0, width - 3)))
                            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.3), value: targetFraction)
                    }
                }
                .frame(height: 12)
            }
            .frame(height: 12)
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .leading)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}
#endif
