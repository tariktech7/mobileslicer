#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

/// Rounded rectangle outline starting at the top center and tracing clockwise.
struct RoundedRectTopCenterPath: Shape {
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) / 2)
        let midX = rect.midX
        var p = Path()
        p.move(to: CGPoint(x: midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
                 radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
                 radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
                 radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r),
                 radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.addLine(to: CGPoint(x: midX, y: rect.minY))
        return p
    }
}

/// The stage: live camera (or calm dark fallback) framed by the clockwise progress ring.
@MainActor
struct PrinterDeckStage: View {
    let store: PrinterSyncStore
    let printer: SyncPrinter
    let status: BambuState.PrintStatus?
    let percent: Int?
    let lightOn: Bool
    let hasLightInfo: Bool
    let colors: Palette

    @State private var player = PrinterCameraPlayer()
    @State private var fullScreen = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cameraOn: Bool { printer.camera == true && PrinterHostConnector.supportsCamera(printer.host) }
    private var reportsStatus: Bool { printer.host?.reportsStatus ?? true }
    private var progress: Double { reportsStatus ? PrinterDeckFormat.progressFraction(percent: percent, status: status) : 0 }
    private var ringColor: Color { PrinterDeckFormat.ringColor(status: status, colors: colors) }
    private var trackColor: Color { colors.border.opacity(colors.scheme == .dark ? 0.9 : 0.8) }
    private var isDimmed: Bool { hasLightInfo && !lightOn }
    private var detailLine: String? {
        if !reportsStatus {
            guard store.link == .online, let host = printer.host else { return nil }
            return host.canStart(model: printer.model)
                ? tr("Du kannst von hier drucken.")
                : tr("Du kannst von hier Dateien hochladen.")
        }
        let parts = [
            PrinterDeckFormat.isPrinting(status) ? PrinterDeckFormat.finishText(live: store.live, reading: printer.reading) : nil,
            PrinterDeckFormat.isPrinting(status) ? PrinterDeckFormat.layerText(live: store.live) : nil
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        ZStack {
            RoundedRectTopCenterPath(cornerRadius: 26)
                .stroke(trackColor, lineWidth: 4)
            RoundedRectTopCenterPath(cornerRadius: 26)
                .trim(from: 0, to: progress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.3), value: progress)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.3), value: status)

            Group {
                if cameraOn {
                    cameraStage
                } else {
                    calmStage
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 21))
            .padding(6)
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .padding(2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stageAccessibilityLabel)
        .onChange(of: scenePhase) { _, phase in
            guard cameraOn else { return }
            if phase == .active { player.start(store) }
            else if phase == .background { player.stop() }
        }
        .fullScreenCover(isPresented: $fullScreen) {
            PrinterCameraSurface(player: player) { player.start(store) }
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    CloseButton { fullScreen = false }
                        .font(.title3).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.45), in: Circle())
                        .padding(16)
                }
        }
    }

    private var cameraStage: some View {
        ZStack {
            if fullScreen {
                Color.black
            } else {
                PrinterCameraSurface(player: player) { player.start(store) }
                    .brightness(isDimmed ? -0.18 : 0)
                    .saturation(isDimmed ? 0.6 : 1)
                    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.35), value: isDimmed)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: UnitPoint(x: 0.5, y: 0.42), endPoint: .bottom)
                .allowsHitTesting(false)
            stageOverlay(centered: false)
        }
        .overlay(alignment: .bottomTrailing) {
            if player.phase == .playing {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.48), in: Circle())
                }
                .padding(10)
                .accessibilityLabel(tr("Kamera groß anzeigen"))
            }
        }
        .onAppear { player.start(store) }
        .onDisappear { if !fullScreen { player.stop() } }
    }

    private var calmStage: some View {
        ZStack {
            Color(red: 0.05, green: 0.07, blue: 0.06)
            VStack(spacing: 12) {
                if let percent {
                    Text("\(percent) %")
                        .font(.system(size: 46, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                } else {
                    Text(primaryStatusText)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                }
                if let detailLine {
                    Text(detailLine)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                if PrinterHostConnector.supportsCamera(printer.host) {
                    Button {
                        store.setCamera(true, for: printer.id)
                    } label: {
                        Label(tr("Kamera einschalten"), systemImage: "video")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .foregroundStyle(.white)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func stageOverlay(centered: Bool) -> some View {
        if case .failed = player.phase {
            EmptyView()
        } else {
            VStack(alignment: centered ? .center : .leading, spacing: 3) {
                if let percent {
                    Text("\(percent) %")
                        .font(.system(size: 40, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                } else {
                    Text(primaryStatusText)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                if let detailLine {
                    Text(detailLine)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .center : .bottomLeading)
            .padding(.leading, 16)
            .padding(.bottom, 12)
            .padding(.trailing, 60)
            .allowsHitTesting(false)
        }
    }

    private var primaryStatusText: String {
        if !reportsStatus {
            return switch store.link {
            case .online: tr("Erreichbar")
            case .connecting: tr("Verbindet …")
            case .offline: tr("Offline")
            }
        }
        if printer.reading == nil && store.live == nil {
            return store.link == .connecting ? tr("Druckerstatus wird gelesen …") : tr("Noch kein Druckerstatus vorhanden.")
        }
        return PrinterDeckFormat.statusText(status)
    }

    private var stageAccessibilityLabel: String {
        var parts = [primaryStatusText]
        if let percent { parts.append("\(percent) %") }
        if let detailLine { parts.append(detailLine) }
        return parts.joined(separator: ", ")
    }
}
#endif
