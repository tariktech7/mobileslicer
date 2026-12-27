#if os(iOS)
import SwiftUI
import EngineClient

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
                            Label(tr("Synchronisieren"), systemImage: "arrow.clockwise")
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
                                Text(printer.host == nil ? syncNozzleTitle(nozzle.id) : tr("Düse"))
                                    .font(.subheadline.weight(.semibold))
                                Text(nozzleDescription(nozzle))
                                    .font(.footnote).foregroundStyle(colors.secondary)
                            }
                            .frame(minHeight: 44, alignment: .leading)
                        }
                    }
                }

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

    private func nozzleDescription(_ nozzle: PrinterReading.Nozzle) -> String {
        let diameter = nozzle.diameter.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1...2))) + " mm" }
        let temperature = nozzle.current.map { $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let target = nozzle.target.flatMap { $0 > 0 ? $0 : nil }.map { tr("Ziel ") + $0.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0))) + " °C" }
        let parts = [diameter, nozzle.material, nozzle.flow, temperature, target].compactMap { $0 }
        return parts.isEmpty ? tr("Keine Angaben") : parts.joined(separator: " · ")
    }
}
#endif
