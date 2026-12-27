#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

/// Equipment sheet opened from the circular button in the top-right header.
@MainActor
struct PrinterDeckEquipmentSheet: View {
    let store: PrinterSyncStore
    let printer: SyncPrinter
    let engine: EngineClient?
    let settingUp: Bool
    let openModel: () -> Void
    let openBed: () -> Void
    let openAdd: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        NavigationStack {
            List {
                Section(tr("Verbindung")) {
                    HStack {
                        switch store.link {
                        case .online:
                            Label("Online", systemImage: "checkmark.circle.fill").foregroundStyle(colors.accent)
                        case .connecting:
                            ProgressView(tr("Verbindet …"))
                        case .offline:
                            Label("Offline", systemImage: "wifi.slash").foregroundStyle(colors.secondary)
                        }
                        Spacer()
                        Button { store.synchronize() } label: {
                            Label(tr("Aktualisieren"), systemImage: "arrow.clockwise")
                        }
                        .disabled(store.testing)
                    }.frame(minHeight: 44)
                    if let time = printer.reading?.time {
                        Text(tr("Zuletzt synchronisiert: \(time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.current.locale)))"))
                            .font(.footnote).foregroundStyle(colors.secondary)
                    }
                    if let error = store.connectionError {
                        Label(error, systemImage: "exclamationmark.circle").font(.footnote)
                    }
                }

                Section(tr("Im Drucker verbaut")) {
                    row(tr("Druckermodell"), value: printer.modelLabel ?? tr("Nicht angegeben")) {
                        dismiss()
                        Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); openModel() }
                    }.disabled(engine == nil || settingUp)

                    if printer.host == nil {
                        row(tr("Druckplatte"), value: printer.bed?.label ?? tr("Nicht angegeben")) {
                            dismiss()
                            Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); openBed() }
                        }.disabled(engine == nil || settingUp)
                    }

                    if let nozzles = printer.reading?.nozzles, !nozzles.isEmpty {
                        ForEach(nozzles) { nozzle in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(syncNozzleTitle(nozzle.id, isBambu: printer.host == nil, count: nozzles.count,
                                                     name: nozzle.name))
                                    .font(.subheadline.weight(.semibold))
                                Text(nozzleDescription(nozzle))
                                    .font(.footnote).foregroundStyle(colors.secondary)
                            }
                            .frame(minHeight: 44, alignment: .leading)
                        }
                    }
                }

                if let rack = store.live?.rack, !rack.isEmpty {
                    Section(tr("Magazin")) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(rack.sorted(by: { $0.id < $1.id })) { slot in
                                    rackCard(slot)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if !extraToolFans.isEmpty {
                    Section(tr("Lüfter je Werkzeug")) {
                        ForEach(extraToolFans) { fan in
                            HStack {
                                Text(tr("Werkzeug \(fan.id + 1)"))
                                Spacer()
                                Text("\(fan.percent) %")
                                    .monospacedDigit()
                                    .foregroundStyle(colors.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }

                if PrinterHostConnector.supportsCamera(printer.host) {
                    Section(tr("Kamera")) {
                        Toggle(isOn: Binding(get: { printer.camera == true }, set: { store.setCamera($0, for: printer.id) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tr("Kamera")).font(.subheadline.weight(.semibold))
                                Text(tr("Zeigt hier das Live-Bild des Druckers.")).font(.footnote).foregroundStyle(colors.secondary)
                            }
                        }
                        .tint(colors.accent)
                        .frame(minHeight: 44)
                    }
                }

                Section {
                    Button {
                        dismiss()
                        Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); openAdd() }
                    } label: {
                        Label(tr("Drucker hinzufügen"), systemImage: "plus").frame(minHeight: 44)
                    }.disabled(store.testing)
                }
            }
            .navigationTitle(tr("Ausstattung"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } }
            }
        }
        .tint(colors.accent)
        .presentationDetents([.medium, .large])
    }

    private func row(_ label: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(colors.ink)
                    Text(value).font(.footnote).foregroundStyle(colors.secondary)
                }
                Spacer(minLength: 0)
                if engine != nil { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(colors.secondary) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var extraToolFans: [PrinterFan] {
        guard let live = store.live, live.tools.count >= 3 else { return [] }
        let partFans = live.fans.filter { $0.kind == .part }.sorted(by: { $0.id < $1.id })
        guard partFans.count > 1 else { return [] }
        let activeID = live.tools.first(where: \.active)?.id ?? partFans.first?.id
        return partFans.filter { $0.id != activeID }
    }

    private func rackCard(_ slot: PrinterRackNozzle) -> some View {
        let empty = slot.diameter == nil && slot.material == nil && slot.flow == nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let c = slot.color, c.alpha > 0 {
                    SyncSwatch(color: SyncColor(red: c.red, green: c.green, blue: c.blue))
                }
                Text(tr("Platz \(slot.id + 1)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(colors.secondary)
            }
            if empty {
                Text(tr("Leer"))
                    .font(.subheadline)
                    .foregroundStyle(colors.secondary)
            } else {
                if let diameter = slot.diameter {
                    Text(diameter.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1...2))) + " mm")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colors.ink)
                }
                let mat = rackMaterial(slot.material)
                let flow = rackFlow(slot.flow)
                if let mat { Text(mat).font(.caption).foregroundStyle(colors.secondary).lineLimit(1) }
                if let flow { Text(flow).font(.caption).foregroundStyle(colors.secondary).lineLimit(1) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 96, alignment: .leading)
        .background(colors.background, in: RoundedRectangle(cornerRadius: 12))
    }

    private func rackMaterial(_ material: BambuState.Nozzle.Material?) -> String? {
        switch material {
        case .stainlessSteel: tr("Edelstahl")
        case .hardenedSteel: tr("Gehärteter Stahl")
        case .tungstenCarbide: tr("Wolframkarbid")
        case .other(let value): value
        case nil: nil
        }
    }

    private func rackFlow(_ flow: BambuState.Nozzle.Flow?) -> String? {
        switch flow {
        case .standard: "Standard"
        case .high: tr("Hoher Durchfluss")
        case .other(let value): value
        case nil: nil
        }
    }

    private func nozzleDescription(_ nozzle: PrinterReading.Nozzle) -> String {
        let diameter = nozzle.diameter.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1...2))) + " mm" }
        let temperature = nozzle.current.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let target = nozzle.target.flatMap { $0 > 0 ? $0 : nil }.map { tr("Ziel ") + $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let parts = [diameter, nozzle.material, nozzle.flow, temperature, target].compactMap { $0 }
        return parts.isEmpty ? tr("Keine Angaben") : parts.joined(separator: " · ")
    }
}
#endif
