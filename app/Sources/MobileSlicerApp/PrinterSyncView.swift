#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

@MainActor
struct PrinterSyncView: View {
    private enum Panel: String, Identifiable {
        case add, model, bed, equipment
        var id: String { rawValue }
    }

    let store: PrinterSyncStore
    let engine: EngineClient?
    /// Printer the slicer currently works for. nil while only the generic default printer exists.
    let profileModel: String?
    let settingUp: Bool
    let chooseModel: @MainActor (String) -> Void
    let openReview: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var panel: Panel?
    @State private var controlProblem: String?
    @State private var makerAppFailed = false
    @State private var modelAsked: Set<UUID> = []
    @State private var selectedSpool: SyncSpool?
    @State private var editingKind: PrinterDeckMetric.Kind?
    @State private var pending = PrinterDeckPending()
    @State private var pulse = false

    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        GeometryReader { proxy in
            let sideBySide = widthClass == .regular && proxy.size.width >= 760
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if let printer = store.selected {
                        errorLine
                        let status = PrinterDeckFormat.status(live: store.live, reading: printer.reading)
                        let percent = PrinterDeckFormat.progressPercent(live: store.live, reading: printer.reading, status: status)
                        let metrics = PrinterDeckMetric.build(printer: printer, live: store.live, pending: pending)
                        let nozzleMetrics = metrics.filter { if case .nozzle = $0.kind { true } else { false } }
                        let usesToolStrip = nozzleMetrics.count >= 3
                        let otherMetrics: [PrinterDeckMetric] = {
                            let nonNozzle = metrics.filter { if case .nozzle = $0.kind { false } else { true } }
                            guard usesToolStrip else { return nonNozzle }
                            let partFans = nonNozzle.filter { $0.fanKind == .part }
                            guard partFans.count > 1 else { return nonNozzle }
                            let activeToolID: Int? = nozzleMetrics.first(where: \.isActive).flatMap {
                                if case .nozzle(let id) = $0.kind { id } else { nil }
                            }
                            let keepFanID = partFans.first(where: {
                                if case .fan(let id) = $0.kind { id == activeToolID } else { false }
                            })?.id ?? partFans.first?.id
                            return nonNozzle.filter { $0.fanKind != .part || $0.id == keepFanID }
                        }()
                        let pendingLight = pending.value(for: .light).map { $0 != 0 }
                        let hasLightInfo = (store.live?.light != nil) || (pendingLight != nil)
                        let lightOn = pendingLight ?? store.live?.light ?? false

                        if sideBySide {
                            HStack(alignment: .top, spacing: 18) {
                                VStack(alignment: .leading, spacing: 14) {
                                    stage(printer, status: status, percent: percent, lightOn: lightOn, hasLightInfo: hasLightInfo)
                                    dock(printer, status: status, pendingLight: pendingLight)
                                }
                                .frame(maxWidth: .infinity)

                                VStack(alignment: .leading, spacing: 14) {
                                    if usesToolStrip {
                                        PrinterDeckToolStrip(
                                            tools: nozzleMetrics,
                                            printing: PrinterDeckFormat.isPrinting(status),
                                            colors: colors,
                                            select: { editingKind = $0.kind },
                                            turnAllOff: { turnAllNozzlesOff(nozzleMetrics) }
                                        )
                                        if !otherMetrics.isEmpty {
                                            PrinterDeckMetricsGrid(metrics: otherMetrics, colors: colors) { metric in
                                                editingKind = metric.kind
                                            }
                                        }
                                    } else if !metrics.isEmpty {
                                        PrinterDeckMetricsGrid(metrics: metrics, colors: colors) { metric in
                                            editingKind = metric.kind
                                        }
                                    }
                                    if let reading = printer.reading, !reading.units.isEmpty || !reading.external.isEmpty {
                                        PrinterDeckSpoolsSection(store: store, reading: reading, engine: engine,
                                                                 colors: colors, isBambu: printer.host == nil,
                                                                 openReview: openReview) { spool in
                                            selectedSpool = spool
                                        }
                                    }
                                    if engine == nil {
                                        Text(tr("Engine nicht enthalten")).font(.footnote).foregroundStyle(colors.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            stage(printer, status: status, percent: percent, lightOn: lightOn, hasLightInfo: hasLightInfo)
                            dock(printer, status: status, pendingLight: pendingLight)
                            if usesToolStrip {
                                PrinterDeckToolStrip(
                                    tools: nozzleMetrics,
                                    printing: PrinterDeckFormat.isPrinting(status),
                                    colors: colors,
                                    select: { editingKind = $0.kind },
                                    turnAllOff: { turnAllNozzlesOff(nozzleMetrics) }
                                )
                                if !otherMetrics.isEmpty {
                                    PrinterDeckMetricsGrid(metrics: otherMetrics, colors: colors) { metric in
                                        editingKind = metric.kind
                                    }
                                }
                            } else if !metrics.isEmpty {
                                PrinterDeckMetricsGrid(metrics: metrics, colors: colors) { metric in
                                    editingKind = metric.kind
                                }
                            }
                            if let reading = printer.reading, !reading.units.isEmpty || !reading.external.isEmpty {
                                PrinterDeckSpoolsSection(store: store, reading: reading, engine: engine,
                                                         colors: colors, isBambu: printer.host == nil,
                                                         openReview: openReview) { spool in
                                    selectedSpool = spool
                                }
                            }
                            if engine == nil {
                                Text(tr("Engine nicht enthalten")).font(.footnote).foregroundStyle(colors.secondary)
                            }
                        }
                    } else {
                        emptyState
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: sideBySide ? 1160 : 720)
                .frame(maxWidth: .infinity)
            }
            .background(colors.background)
        }
        .task(id: "\(engine != nil) \(profileModel ?? "")") { await store.refreshCatalog(engine) }
        .onChange(of: store.live) { _, newLive in pending.reconcile(with: newLive) }
        .onChange(of: store.selectedID) { _, _ in
            pending.clearAll()
            controlProblem = nil
            makerAppFailed = false
            editingKind = nil
            selectedSpool = nil
        }
        .sheet(item: $panel, onDismiss: {
            // The profile decides how the machine moves, so a new printer needs its model right away.
            if let printer = store.selected, printer.host != nil, printer.model == nil, engine != nil, !modelAsked.contains(printer.id) {
                modelAsked.insert(printer.id)
                panel = .model
            }
        }) { item in
            switch item {
            case .add: PrinterAddSheet(store: store, engine: engine)
            case .model:
                if let engine {
                    PrinterModelSheet(engine: engine, selected: store.selected?.model ?? profileModel,
                                      bambuOnly: store.selected.map { $0.host == nil } ?? false, choose: chooseModel)
                } else {
                    unavailableSheet(tr("Druckermodell"), text: tr("Die Engine ist noch nicht gestartet."))
                }
            case .bed:
                if let engine, let printer = store.selected {
                    PrinterPlateSheet(store: store, engine: engine, printer: printer)
                } else {
                    unavailableSheet(tr("Verbaute Druckplatte"), text: tr("Wähle zuerst einen Drucker aus."))
                }
            case .equipment:
                if let printer = store.selected {
                    PrinterDeckEquipmentSheet(
                        store: store,
                        printer: printer,
                        engine: engine,
                        settingUp: settingUp,
                        openModel: { panel = .model },
                        openBed: { panel = .bed },
                        openAdd: { panel = .add }
                    )
                } else {
                    unavailableSheet(tr("Ausstattung"), text: tr("Wähle zuerst einen Drucker aus."))
                }
            }
        }
        .sheet(item: $selectedSpool) { spool in
            PrinterDeckSpoolDetailSheet(spool: spool, catalog: store.catalog, colors: colors,
                                        isBambu: store.selected?.host == nil,
                                        nozzleCount: store.selected?.reading?.nozzles.count ?? 2)
        }
        .sheet(isPresented: Binding(get: { editingKind != nil }, set: { if !$0 { editingKind = nil } })) {
            if let kind = editingKind, let printer = store.selected {
                let metrics = PrinterDeckMetric.build(printer: printer, live: store.live, pending: pending)
                if let metric = metrics.first(where: { $0.kind == kind }), metric.control != nil {
                    PrinterDeckDialSheet(metric: metric, liveCurrent: metric.current, colors: colors) { setting in
                        applySetting(setting)
                    }
                    .id(metric.maximum)
                } else {
                    unavailableSheet(tr("Regler"), text: tr("Dieser Wert ist gerade nicht verfügbar."))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let printer = store.selected {
                Menu {
                    ForEach(store.printers) { item in
                        Button { store.select(item.id) } label: {
                            if item.id == printer.id { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.name) }
                        }
                    }
                    Divider()
                    Button { panel = .add } label: {
                        Label(tr("Drucker hinzufügen"), systemImage: "plus")
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(printer.name)
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.4)
                            .foregroundStyle(colors.ink)
                            .lineLimit(1)
                        connectionDot
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(tr("Drucker auswählen"))
                .accessibilityValue("\(printer.name), \(linkLabel)")
                .disabled(store.testing)
            } else {
                Text(tr("Drucker"))
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.ink)
            }

            Spacer(minLength: 0)

            if store.selected != nil {
                Button { panel = .equipment } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(colors.ink)
                        .frame(width: 44, height: 44)
                        .background(colors.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Ausstattung"))
            } else {
                Button { panel = .add } label: {
                    Label(tr("Hinzufügen"), systemImage: "plus").frame(minHeight: 44)
                }
                .disabled(store.testing)
            }
        }
        .frame(minHeight: 44)
    }

    private var connectionDot: some View {
        let color: Color = store.link == .online ? colors.accent : colors.secondary.opacity(0.6)
        return Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(store.link == .connecting && !reduceMotion ? (pulse ? 0.35 : 1.0) : 1.0)
            .onAppear { startPulseIfNeeded() }
            .onChange(of: store.link) { _, _ in startPulseIfNeeded() }
            .accessibilityLabel(linkLabel)
    }

    private func startPulseIfNeeded() {
        if store.link == .connecting && !reduceMotion {
            pulse = false
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(.none) { pulse = false }
        }
    }

    private var linkLabel: String {
        switch store.link {
        case .online: "Online"
        case .connecting: tr("Verbindet …")
        case .offline: "Offline"
        }
    }

    @ViewBuilder
    private var errorLine: some View {
        let message = controlProblem ?? pending.timeoutMessage ?? store.connectionError
        if let message {
            HStack(spacing: 8) {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(colors.ink)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if store.link == .offline {
                    Button(tr("Erneut versuchen")) { store.synchronize() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(colors.accent)
                        .frame(minHeight: 32)
                        .disabled(store.testing)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func stage(_ printer: SyncPrinter, status: BambuState.PrintStatus?, percent: Int?,
                       lightOn: Bool, hasLightInfo: Bool) -> some View {
        PrinterDeckStage(
            store: store,
            printer: printer,
            status: status,
            percent: percent,
            lightOn: lightOn,
            hasLightInfo: hasLightInfo,
            colors: colors
        )
        .id(printer.id)
    }

    private func dock(_ printer: SyncPrinter, status: BambuState.PrintStatus?, pendingLight: Bool?) -> some View {
        let live = store.live
        return VStack(spacing: 8) {
            PrinterDeckDock(
                printer: printer,
                live: live,
                status: status,
                pendingLight: pendingLight,
                colors: colors,
                toggleLight: { on in applySetting(.light(on)) },
                pauseOrResume: { action in control(action, printerID: printer.id, jobID: live?.jobID) },
                stop: { control(.stop, printerID: printer.id, jobID: live?.jobID) },
                makerApp: makerApp,
                openMakerApp: openMakerApp
            )
            // Cancel a hold gesture or VoiceOver confirmation when the displayed job changes.
            .id(live?.jobID)
            .id(printer.id)
            if makerAppFailed, let makerApp {
                Text(tr("\(makerApp.name) ließ sich von hier nicht öffnen. Öffne die App bitte vom Home-Bildschirm."))
                    .font(.footnote)
                    .foregroundStyle(colors.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                tr("Kein Drucker hinzugefügt"),
                systemImage: "printer",
                description: Text(tr("Füge deinen Drucker im Heimnetz hinzu: Bambu Lab, Klipper oder OctoPrint. Für alle anderen wählst du nur das Modell und exportierst den G-Code."))
            )
            VStack(spacing: 0) {
                Button { panel = .model } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tr("Druckermodell zum Slicen")).font(.subheadline.weight(.semibold)).foregroundStyle(colors.ink)
                            Text(profileModel ?? tr("Nicht angegeben")).font(.footnote).foregroundStyle(colors.secondary)
                        }
                        Spacer(minLength: 0)
                        if engine != nil { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(colors.secondary) }
                    }
                    .frame(minHeight: 44).padding(.horizontal, 14).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(engine == nil || settingUp)
            }
            .settingsCard(colors)
        }
    }

    private func unavailableSheet(_ title: String, text: String) -> some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "exclamationmark.circle", description: Text(text))
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { panel = nil; editingKind = nil } } }
        }
    }

    private func turnAllNozzlesOff(_ tools: [PrinterDeckMetric]) {
        for tool in tools where tool.control != nil && (tool.target ?? 0) > 0 {
            if case .nozzle(let id) = tool.kind {
                applySetting(.nozzle(0, id: id))
            }
        }
    }

    private func applySetting(_ setting: PrinterSetting) {
        controlProblem = nil
        pending.set(setting)
        Task {
            do {
                try await store.set(setting)
            } catch {
                pending.clear(setting)
                controlProblem = error.localizedDescription
            }
        }
    }

    private func control(_ action: PrinterSyncStore.Control, printerID: UUID, jobID: Int?) {
        controlProblem = nil
        Task {
            do { try await store.control(action, printerID: printerID, jobID: jobID) }
            catch { controlProblem = error.localizedDescription }
        }
    }

    private var makerApp: MakerApp? {
        guard let printer = store.selected else { return nil }
        return printer.host == nil ? .bambu : MakerApp.app(forModel: printer.model)
    }

    private func openMakerApp() {
        Task {
            guard let makerApp else { return }
            makerAppFailed = !(await makerApp.open())
        }
    }
}

struct SyncSwatch: View {
    let color: SyncColor?

    var body: some View {
        Circle()
            .fill(color.map { Color(red: Double($0.red) / 255, green: Double($0.green) / 255,
                                    blue: Double($0.blue) / 255) } ?? Color.secondary.opacity(0.2))
            .overlay { Circle().strokeBorder(.secondary.opacity(0.35), lineWidth: 1) }
            .frame(width: 17, height: 17)
            .accessibilityLabel(color?.hex ?? tr("Farbe unbekannt"))
    }
}
#endif
