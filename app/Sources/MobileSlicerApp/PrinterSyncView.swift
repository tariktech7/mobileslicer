#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct PrinterSyncView: View {
    private enum Panel: String, Identifiable {
        case add, model, bed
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
    @State private var panel: Panel?
    @State private var stopping = false
    @State private var controlProblem: String?
    @State private var modelAsked: Set<UUID> = []
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                selection
                if let printer = store.selected {
                    connection(printer)
                    installed(printer)
                    PrinterCameraCard(store: store, printer: printer).id(printer.id)
                    if let reading = printer.reading {
                        telemetry(reading)
                        spools(reading)
                        if let error = store.catalogError {
                            Text(error).font(.footnote).foregroundStyle(colors.secondary)
                        }
                        if printer.host == nil {
                        Button(action: openReview) {
                            Label(tr("Filamente vom Drucker übernehmen"), systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .prominentButton()
                        .disabled(engine == nil || reading.spools.isEmpty)
                        }
                        if engine == nil {
                            Text(tr("Engine nicht enthalten")).font(.footnote).foregroundStyle(colors.secondary)
                        }
                    } else {
                        Text(store.link == .connecting ? tr("Druckerstatus wird gelesen …") : tr("Noch kein Druckerstatus vorhanden."))
                            .foregroundStyle(colors.secondary)
                    }
                } else {
                    ContentUnavailableView(tr("Kein Drucker hinzugefügt"), systemImage: "printer",
                                           description: Text(tr("Füge deinen Drucker im Heimnetz hinzu: Bambu Lab, Klipper oder OctoPrint. Für alle anderen wählst du nur das Modell und exportierst den G-Code.")))
                    VStack(spacing: 0) {
                        hardwareRow(tr("Druckermodell zum Slicen"), value: profileModel ?? tr("Nicht angegeben"), panel: .model)
                    }.settingsCard(colors)
                }
            }
            .padding(14).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(colors.background)
        .task(id: "\(engine != nil) \(profileModel ?? "")") { await store.refreshCatalog(engine) }
        .alert(tr("Druck abbrechen?"), isPresented: $stopping) {
            Button(tr("Weiterdrucken"), role: .cancel) {}
            Button(tr("Druck abbrechen"), role: .destructive) { control(.stop) }
        } message: { Text(tr("Der Druck lässt sich danach nicht fortsetzen.")) }
        .sheet(item: $panel, onDismiss: {
            // The profile decides how the machine moves, so a new printer needs its model right away.
            if let printer = store.selected, printer.host != nil, printer.model == nil, engine != nil, !modelAsked.contains(printer.id) {
                modelAsked.insert(printer.id)
                panel = .model
            }
        }) { item in
            switch item {
            case .add: PrinterAddSheet(store: store)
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
            }
        }
    }

    private func unavailableSheet(_ title: String, text: String) -> some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "exclamationmark.circle", description: Text(text))
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { panel = nil } } }
        }
    }

    private var selection: some View {
        HStack(spacing: 8) {
            if let printer = store.selected {
                Menu {
                    ForEach(store.printers) { item in
                        Button { store.select(item.id) } label: {
                            if item.id == printer.id { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.name) }
                        }
                    }
                } label: {
                    Label(printer.name, systemImage: "printer")
                        .font(.headline).frame(minHeight: 44).lineLimit(1)
                }
                .accessibilityLabel(tr("Drucker auswählen"))
                .disabled(store.testing)
            }
            Spacer(minLength: 0)
            Button { panel = .add } label: {
                Label(tr("Hinzufügen"), systemImage: "plus").frame(minHeight: 44)
            }.disabled(store.testing)
        }
    }

    private func connection(_ printer: SyncPrinter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                switch store.link {
                case .online:
                    Label("Online", systemImage: "checkmark.circle.fill").foregroundStyle(colors.accent)
                case .connecting:
                    ProgressView(tr("Verbindet …"))
                case .offline:
                    Label("Offline", systemImage: "wifi.slash").foregroundStyle(colors.secondary)
                }
                Spacer(minLength: 0)
                Button { store.synchronize() } label: {
                    Label(tr("Synchronisieren"), systemImage: "arrow.clockwise").frame(minHeight: 44)
                }.disabled(store.testing)
            }
            if let time = printer.reading?.time {
                Text(tr("Zuletzt synchronisiert: \(time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.current.locale)))"))
            }
            if let error = store.connectionError {
                Label(error, systemImage: "exclamationmark.circle")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
        .settingsCard(colors)
    }

    private func installed(_ printer: SyncPrinter) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Im Drucker verbaut")).font(.headline).padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            hardwareRow(tr("Druckermodell"), value: printer.modelLabel ?? tr("Nicht angegeben"), panel: .model)
            if printer.host == nil {
                Divider()
                hardwareRow(tr("Druckplatte"), value: printer.bed?.label ?? tr("Nicht angegeben"), panel: .bed)
            }
            if let nozzles = printer.reading?.nozzles, !nozzles.isEmpty {
                ForEach(nozzles) { nozzle in
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(printer.host == nil ? syncNozzleTitle(nozzle.id) : tr("Düse")).font(.subheadline.weight(.semibold))
                        Text(nozzleDescription(nozzle)).font(.footnote).foregroundStyle(colors.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 6)
                }
            }
        }
        .settingsCard(colors)
    }

    private func hardwareRow(_ label: String, value: String, panel next: Panel) -> some View {
        Button { panel = next } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(colors.ink)
                    Text(value).font(.footnote).foregroundStyle(colors.secondary)
                }
                Spacer(minLength: 0)
                if engine != nil { Image(systemName: "chevron.right").font(.footnote) }
            }
            .frame(minHeight: 44).padding(.horizontal, 14).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(engine == nil || settingUp)
    }

    private func nozzleDescription(_ nozzle: PrinterReading.Nozzle) -> String {
        let diameter = nozzle.diameter.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1...2))) + " mm" }
        let temperature = nozzle.current.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let target = nozzle.target.flatMap { $0 > 0 ? $0 : nil }.map { tr("Ziel ") + $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let parts = [diameter, nozzle.material, nozzle.flow, temperature, target].compactMap { $0 }
        return parts.isEmpty ? tr("Keine Angaben") : parts.joined(separator: " · ")
    }

    @ViewBuilder private func telemetry(_ reading: PrinterReading) -> some View {
        if reading.status != nil || reading.bedTemperature != nil || reading.chamberTemperature != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let status = reading.status { Text(status).font(.headline) }
                if let percent = reading.percent, (0...100).contains(percent), reading.status == tr("Druckt") || reading.status == tr("Pausiert") {
                    ProgressView(value: Double(percent), total: 100) { Text("\(percent) %") }
                }
                if let remaining = reading.remainingMinutes, reading.status == tr("Druckt") || reading.status == tr("Pausiert") {
                    Text(tr("Restzeit \(remaining) Min.")).font(.subheadline)
                }
                HStack {
                    if let value = reading.bedTemperature { Text(tr("Bett \(value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0)))) °C")) }
                    if let value = reading.chamberTemperature { Text(tr("Kammer \(value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0)))) °C")) }
                }.font(.footnote).foregroundStyle(colors.secondary)
                if store.selected?.host != nil, store.link == .online { controls }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .settingsCard(colors)
        }
    }

    @ViewBuilder private var controls: some View {
        if [.running, .paused, .preparing].contains(store.activity) {
            HStack(spacing: 10) {
                if store.activity == .paused {
                    Button { control(.resume) } label: { Label(tr("Fortsetzen"), systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 34) }
                } else {
                    Button { control(.pause) } label: { Label(tr("Pausieren"), systemImage: "pause.fill").frame(maxWidth: .infinity, minHeight: 34) }
                }
                Button(role: .destructive) { stopping = true } label: { Label(tr("Abbrechen"), systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 34) }
            }
            .buttonStyle(.bordered).padding(.top, 4)
        }
        if let controlProblem { Label(controlProblem, systemImage: "exclamationmark.circle").font(.footnote) }
    }

    private func control(_ action: PrinterSyncStore.Control) {
        controlProblem = nil
        Task {
            do { try await store.control(action) } catch { controlProblem = error.localizedDescription }
        }
    }

    @ViewBuilder private func spools(_ reading: PrinterReading) -> some View {
        let ids = Set(reading.units.map(\.nozzle) + reading.external.map(\.nozzleID)).sorted { lhs, rhs in
            (lhs ?? Int.max) < (rhs ?? Int.max)
        }
        if !ids.isEmpty {
            Text(tr("Filamente")).font(.headline)
            ForEach(ids, id: \.self) { id in
                VStack(alignment: .leading, spacing: 10) {
                    Text(syncNozzleTitle(id)).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
                    ForEach(reading.units.filter { $0.nozzle == id }) { unit in
                        HStack {
                            Text("AMS \(unit.id)").font(.headline)
                            Spacer()
                            Text(unit.humidity.map { tr("\($0) % Feuchte") } ?? tr("Feuchte unbekannt")).font(.footnote)
                        }.padding(.horizontal, 4)
                        spoolGrid(unit.spools)
                    }
                    spoolGrid(reading.external.filter { $0.nozzleID == id })
                }
            }
        }
    }

    private func spoolGrid(_ spools: [SyncSpool]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
            ForEach(spools) { spool in
                // Every card has the same four lines, so that all cards of a grid are equally high.
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        SyncSwatch(color: spool.occupancy == .empty ? nil : spool.color)
                        Text(spool.occupancy == .empty ? tr("Leer") : spool.material ?? tr("Unbekannt"))
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        if spool.active {
                            Text(tr("Aktiv")).font(.caption.weight(.semibold)).foregroundStyle(colors.accent)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(colors.soft, in: Capsule())
                        }
                    }.frame(minHeight: 22)
                    Text(spool.title).font(.footnote)
                    Text(profile(spool)).font(.footnote).foregroundStyle(colors.secondary)
                    Text(remaining(spool)).font(.footnote).foregroundStyle(colors.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .settingsCard(colors)
            }
        }
    }

    private func profile(_ spool: SyncSpool) -> String {
        guard spool.occupancy != .empty else { return "–" }
        guard let id = spool.presetID else { return tr("Profil unbekannt") }
        let names = store.catalog?.profileNames(for: id) ?? []
        if names.count == 1 { return names[0].components(separatedBy: " @").first ?? names[0] }
        return store.catalog != nil && names.isEmpty ? tr("Unbekannt · \(id)") : tr("Kennung \(id)")
    }

    private func remaining(_ spool: SyncSpool) -> String {
        guard spool.occupancy != .empty else { return "–" }
        if let grams = spool.grams { return tr("\(grams) g übrig") }
        return spool.percent.map { tr("\($0) % übrig") } ?? tr("Rest unbekannt")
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
