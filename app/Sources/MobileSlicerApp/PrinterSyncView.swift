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
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                selection
                if let printer = store.selected {
                    connection(printer)
                    installed(printer)
                    if let reading = printer.reading {
                        telemetry(reading)
                        spools(reading)
                        if let error = store.catalogError {
                            Text(error).font(.footnote).foregroundStyle(colors.secondary)
                        }
                        Button(action: openReview) {
                            Label("Filamente vom Drucker übernehmen", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(engine == nil || reading.spools.isEmpty)
                        if engine == nil {
                            Text("Engine nicht enthalten").font(.footnote).foregroundStyle(colors.secondary)
                        }
                    } else {
                        Text(store.link == .connecting ? "Druckerstatus wird gelesen …" : "Noch kein Druckerstatus vorhanden.")
                            .foregroundStyle(colors.secondary)
                    }
                } else {
                    ContentUnavailableView("Kein Drucker hinzugefügt", systemImage: "printer",
                                           description: Text("Füge deinen Bambu-Drucker für den lokalen Abgleich hinzu."))
                    VStack(spacing: 0) {
                        hardwareRow("Druckermodell zum Slicen", value: profileModel ?? "Nicht angegeben", panel: .model)
                    }.settingsCard(colors)
                }
            }
            .padding(14).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(colors.background)
        .task(id: "\(engine != nil) \(profileModel ?? "")") { await store.refreshCatalog(engine) }
        .sheet(item: $panel) { item in
            switch item {
            case .add: PrinterAddSheet(store: store)
            case .model:
                if let engine {
                    PrinterModelSheet(engine: engine, selected: store.selected?.model ?? profileModel, choose: chooseModel)
                } else {
                    unavailableSheet("Druckermodell", text: "Die Engine ist noch nicht gestartet.")
                }
            case .bed:
                if let engine, let printer = store.selected {
                    PrinterPlateSheet(store: store, engine: engine, printer: printer)
                } else {
                    unavailableSheet("Verbaute Druckplatte", text: "Wähle zuerst einen Drucker aus.")
                }
            }
        }
    }

    private func unavailableSheet(_ title: String, text: String) -> some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "exclamationmark.circle", description: Text(text))
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { panel = nil } } }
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
                .accessibilityLabel("Drucker auswählen")
                .disabled(store.testing)
            }
            Spacer(minLength: 0)
            Button { panel = .add } label: {
                Label("Hinzufügen", systemImage: "plus").frame(minHeight: 44)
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
                    ProgressView("Verbindet …")
                case .offline:
                    Label("Offline", systemImage: "wifi.slash").foregroundStyle(colors.secondary)
                }
                Spacer(minLength: 0)
                Button { store.synchronize() } label: {
                    Label("Synchronisieren", systemImage: "arrow.clockwise").frame(minHeight: 44)
                }.disabled(store.testing)
            }
            if let time = printer.reading?.time {
                Text("Zuletzt synchronisiert: \(time.formatted(date: .abbreviated, time: .shortened))")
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
            Text("Im Drucker verbaut").font(.headline).padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            hardwareRow("Druckermodell", value: printer.modelLabel ?? "Nicht angegeben", panel: .model)
            Divider()
            hardwareRow("Druckplatte", value: printer.bed?.label ?? "Nicht angegeben", panel: .bed)
            if let nozzles = printer.reading?.nozzles, !nozzles.isEmpty {
                ForEach(nozzles) { nozzle in
                    Divider()
                    VStack(alignment: .leading, spacing: 5) {
                        Text(syncNozzleTitle(nozzle.id)).font(.subheadline.weight(.semibold))
                        Text(nozzleDescription(nozzle)).font(.footnote).foregroundStyle(colors.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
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
            .frame(minHeight: 44).padding(.horizontal, 14).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(engine == nil || settingUp)
    }

    private func nozzleDescription(_ nozzle: PrinterReading.Nozzle) -> String {
        let diameter = nozzle.diameter.map { $0.formatted(.number.precision(.fractionLength(1...2))) + " mm" }
        let temperature = nozzle.current.map { $0.formatted(.number.precision(.fractionLength(0))) + " °C" }
        let target = nozzle.target.map { "Ziel " + $0.formatted(.number.precision(.fractionLength(0))) + " °C" }
        let parts = [diameter, nozzle.material, nozzle.flow, temperature, target].compactMap { $0 }
        return parts.isEmpty ? "Keine Angaben" : parts.joined(separator: " · ")
    }

    @ViewBuilder private func telemetry(_ reading: PrinterReading) -> some View {
        if reading.status != nil || reading.bedTemperature != nil || reading.chamberTemperature != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let status = reading.status { Text(status).font(.headline) }
                if let percent = reading.percent, (0...100).contains(percent), reading.status == "Druckt" || reading.status == "Pausiert" {
                    ProgressView(value: Double(percent), total: 100) { Text("\(percent) %") }
                }
                if let remaining = reading.remainingMinutes, reading.status == "Druckt" || reading.status == "Pausiert" {
                    Text("Restzeit \(remaining) Min.").font(.subheadline)
                }
                HStack {
                    if let value = reading.bedTemperature { Text("Bett \(value.formatted(.number.precision(.fractionLength(0)))) °C") }
                    if let value = reading.chamberTemperature { Text("Kammer \(value.formatted(.number.precision(.fractionLength(0)))) °C") }
                }.font(.footnote).foregroundStyle(colors.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .settingsCard(colors)
        }
    }

    @ViewBuilder private func spools(_ reading: PrinterReading) -> some View {
        let ids = Set(reading.units.map(\.nozzle) + reading.external.map(\.nozzleID)).sorted { lhs, rhs in
            (lhs ?? Int.max) < (rhs ?? Int.max)
        }
        if !ids.isEmpty {
            Text("Filamente").font(.headline)
            ForEach(ids, id: \.self) { id in
                VStack(alignment: .leading, spacing: 10) {
                    Text(syncNozzleTitle(id)).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
                    ForEach(reading.units.filter { $0.nozzle == id }) { unit in
                        HStack {
                            Text("AMS \(unit.id)").font(.headline)
                            Spacer()
                            Text(unit.humidity.map { "\($0) % Feuchte" } ?? "Feuchte unbekannt").font(.footnote)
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
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        SyncSwatch(color: spool.occupancy == .empty ? nil : spool.color)
                        Text(spool.occupancy == .empty ? "Leer" : spool.material ?? "Material unbekannt")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(spool.title).font(.footnote)
                    if spool.active { Label("Aktiv", systemImage: "checkmark").font(.footnote).foregroundStyle(colors.accent) }
                    if spool.occupancy != .empty {
                        if let id = spool.presetID {
                            let names = store.catalog?.profileNames(for: id) ?? []
                            Text(names.count == 1 ? names[0] :
                                 store.catalog != nil && names.isEmpty ? "Unbekanntes Profil · \(id)" : "Profilkennung \(id)").font(.footnote)
                                .foregroundStyle(colors.secondary)
                        }
                        if let grams = spool.grams { Text("\(grams) g verbleibend").font(.footnote) }
                        else if let percent = spool.percent { Text("\(percent) % verbleibend").font(.footnote) }
                        else { Text("Rest unbekannt").font(.footnote).foregroundStyle(colors.secondary) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .settingsCard(colors)
            }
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
            .accessibilityLabel(color?.hex ?? "Farbe unbekannt")
    }
}
#endif
