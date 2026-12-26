#if os(iOS)
import SwiftUI
import EngineClient

struct PrinterSyncReview: Identifiable {
    enum Purpose: Equatable, Sendable { case filaments, openedProject, slice, export }
    enum Decision { case adoptFilaments([PrinterSyncMatch]), mapFilaments, applyBed, keepProject, settings, printer }

    let id = UUID()
    let purpose: Purpose
    let documentID: UUID
    let printer: SyncPrinter
    let online: Bool
    let project: SyncEngineProject
    let catalog: SyncProfileCatalog?
    let catalogError: String?
    var fillingEmptyProject: Bool {
        project.project.objects.isEmpty && project.filaments.allSatisfy { !$0.mixed }
    }
    var haveBedMismatch: Bool {
        guard let installed = printer.bed?.value else { return false }
        return installed != project.bed
    }

    var machineWarnings: [PrinterSync.MachineWarning] {
        let nozzles = (printer.reading?.nozzles ?? []).compactMap { nozzle in
            nozzle.diameter.map { (nozzle.id, $0) }
        }
        return PrinterSync.machineWarnings(projectModel: project.printer.printerModel,
            printerModel: printer.model, projectNozzles: project.nozzleDiameters,
            printerNozzles: Dictionary(nozzles, uniquingKeysWith: { first, _ in first }),
            projectBed: project.bed, installedBed: printer.bed?.value)
    }

    func matches(selections: [Int: String] = [:]) -> [PrinterSyncMatch] {
        guard let catalog, let spools = printer.reading?.spools else { return [] }
        if purpose == .filaments, fillingEmptyProject {
            let occupied = spools.filter { $0.occupancy == .occupied }
            let pairs = occupied.enumerated().map { index, spool in
                SyncProjectFilament(slot: index, profileName: nil, material: spool.material,
                                    color: spool.color, nozzleID: nil)
            }
            let fromPrinter = Dictionary(uniqueKeysWithValues: occupied.enumerated().map { ($0.offset, $0.element.id) })
            return PrinterSync.suggestions(filaments: pairs, spools: spools, profiles: catalog.profiles,
                                           ids: catalog.ids, selections: fromPrinter)
        }
        return PrinterSync.suggestions(filaments: project.filaments, spools: spools, profiles: catalog.profiles,
                                       ids: catalog.ids, selections: selections)
    }

    var needsPreflight: Bool {
        !online || printer.model == nil || printer.bed == nil || haveBedMismatch || !machineWarnings.isEmpty
            || catalog == nil || catalogError != nil || matches().contains { !$0.warnings.isEmpty }
            || matches().contains { $0.profile != nil && $0.profile?.id != $0.filament.profileName }
            || (project.nozzleDiameters.count > 1 && project.filaments.contains { $0.nozzleID == nil })
    }

    func sameSetup(as new: SyncPrinter?) -> Bool {
        guard let new, new.id == printer.id, new.bed == printer.bed, new.model == printer.model else { return false }
        let oldSpools = printer.reading?.spools ?? []
        let newSpools = new.reading?.spools ?? []
        guard oldSpools.count == newSpools.count else { return false }
        return zip(oldSpools, newSpools).allSatisfy { old, new in
            old.id == new.id && old.nozzleID == new.nozzleID && old.occupancy == new.occupancy
                && old.presetID == new.presetID && old.material == new.material && old.color == new.color
        }
    }
}

@MainActor
struct PrinterSyncReviewView: View {
    let review: PrinterSyncReview
    let decide: @MainActor (PrinterSyncReview.Decision) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Int: String] = [:]
    @State private var problem: String?
    @State private var applying = false
    @State private var blocked = false

    private var rows: [PrinterSyncMatch] { review.matches(selections: choices) }

    var body: some View {
        NavigationStack {
            List {
                if !review.online {
                    Section {
                        Label("Drucker offline. Es gilt der zuletzt gelesene Stand.", systemImage: "wifi.slash")
                        if let time = review.printer.reading?.time { Text(time.formatted(date: .abbreviated, time: .shortened)) }
                    }
                }
                preflight
                if review.purpose == .filaments || review.purpose == .slice || review.purpose == .export {
                    if let error = review.catalogError {
                        Section { Text(error) }
                    }
                    if !rows.isEmpty { mappings }
                    else if review.purpose == .filaments {
                        Section { Text("Keine belegten Fächer mit verwertbarem Status vorhanden.") }
                    }
                }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.circle") }
                }
                if applying { ProgressView("Projekt wird aktualisiert …") }
                actions
            }
            .disabled(applying)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }.disabled(applying)
                }
            }
        }
        .interactiveDismissDisabled(applying)
    }

    private var title: String {
        switch review.purpose {
        case .filaments: "Filamente übernehmen"
        case .openedProject: "Druckplatte abgleichen"
        case .slice: "Vor dem Slicen"
        case .export: "Vor dem Export"
        }
    }

    @ViewBuilder private var preflight: some View {
        if review.printer.bed == nil || review.printer.model == nil || review.haveBedMismatch || !review.machineWarnings.isEmpty
            || (review.project.nozzleDiameters.count > 1 && review.project.filaments.contains { $0.nozzleID == nil }) {
            Section("Drucker und Projekt") {
                if review.printer.model == nil { Label("Druckermodell noch nicht angegeben.", systemImage: "info.circle") }
                if review.printer.bed == nil { Label("Verbaute Platte noch nicht angegeben.", systemImage: "info.circle") }
                ForEach(Array(review.machineWarnings.enumerated()), id: \.offset) { _, warning in
                    Label(machineMessage(warning), systemImage: "exclamationmark.triangle")
                }
                if review.haveBedMismatch && !review.machineWarnings.contains(where: {
                    if case .bed = $0 { return true }; return false
                }) {
                    Text("Die Platte im Projekt konnte nicht eindeutig abgeglichen werden.")
                }
                if review.project.nozzleDiameters.count > 1 && review.project.filaments.contains(where: { $0.nozzleID == nil }) {
                    Text("Die Düsenzuordnung einzelner Filamente steht erst nach der Automatik fest. Prüfe sie in der Vorschau.")
                }
                Button("Drucker und verbaute Platte prüfen") { submit(.printer) }
                Button("Druckerprofil und Einstellungen prüfen") { submit(.settings) }
            }
        }
    }

    private var mappings: some View {
        Section(review.purpose == .filaments && review.fillingEmptyProject ? "Vorschlag für das leere Projekt" : "Projektfarbe und Druckerfach") {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    if review.purpose != .filaments || !review.fillingEmptyProject {
                        HStack(spacing: 8) {
                            SyncSwatch(color: row.filament.color)
                            Text("Filament \(row.id + 1) · \(row.filament.material ?? "Material unbekannt")")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    if review.purpose == .filaments, !review.fillingEmptyProject, !row.filament.mixed {
                        Menu {
                            Button("Automatischer Vorschlag") { choices.removeValue(forKey: row.id) }
                            ForEach(review.printer.reading?.spools ?? []) { spool in
                                Button("\(spool.title) · \(spool.material ?? occupancy(spool))") {
                                    choices[row.id] = spool.id
                                }
                            }
                        } label: { spoolLabel(row) }
                    } else { spoolLabel(row) }
                    if let profile = row.profile { Text(profile.label).font(.footnote).foregroundStyle(.secondary) }
                    if review.purpose != .filaments, let profile = row.profile, profile.id != row.filament.profileName {
                        Text("Das Profil am Drucker weicht ab. Gleiche die Filamente vor dem Slicen ab.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(row.warnings.enumerated()), id: \.offset) { _, warning in
                        Label(message(warning), systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    private func spoolLabel(_ row: PrinterSyncMatch) -> some View {
        HStack(spacing: 8) {
            SyncSwatch(color: row.spool?.color)
            Text(row.spool?.title ?? "Kein passendes Fach")
            if let nozzle = row.spool?.nozzleID { Text("· \(syncNozzleTitle(nozzle))").font(.footnote) }
        }
        .frame(minHeight: 44, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        Section {
            switch review.purpose {
            case .filaments:
                let eligible = rows.filter(\.canApply)
                if !eligible.isEmpty {
                    Button("\(eligible.count) Filamente ins Projekt übernehmen") { submit(.adoptFilaments(eligible)) }
                        .disabled(blocked)
                    if eligible.count != rows.count {
                        Text("Die übrigen Filamente bleiben unverändert.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if rows.contains(where: { !$0.warnings.isEmpty }) {
                    Button("Filamentprofile prüfen") { submit(.settings) }
                }
            case .openedProject, .slice, .export:
                if review.haveBedMismatch {
                    Button("Verbaute Platte ins Projekt übernehmen") { submit(.applyBed) }.disabled(blocked)
                }
                if review.purpose != .openedProject, review.printer.reading?.spools.isEmpty == false {
                    Button("Filamente abgleichen") { submit(.mapFilaments) }
                }
                let proceed: String = switch review.purpose {
                case .slice: "Mit Projektwerten slicen"
                case .export: "Mit Projektwerten exportieren"
                default: "Platte des Projekts beibehalten"
                }
                Button(proceed) { submit(.keepProject) }.disabled(blocked)
            }
        }
    }

    private func submit(_ decision: PrinterSyncReview.Decision) {
        guard !applying else { return }
        applying = true
        problem = nil
        Task {
            defer { applying = false }
            do { try await decide(decision) }
            catch {
                problem = error.localizedDescription
                if error is SyncApplyError || error is PrinterSyncIssue { blocked = true }
            }
        }
    }

    private func occupancy(_ spool: SyncSpool) -> String {
        spool.occupancy == .empty ? "Leer" : "Material unbekannt"
    }

    private func machineMessage(_ warning: PrinterSync.MachineWarning) -> String {
        switch warning {
        case .model(let expected, let installed):
            return "Druckermodell weicht ab. Projekt \(expected), Drucker \(installed)."
        case .nozzleDiameter(let id, let expected, let installed):
            return "\(syncNozzleTitle(id)): Profil \(expected.formatted()) mm, verbaut \(installed.formatted()) mm. Wähle das passende Düsenprofil."
        case .nozzleMissing(let id):
            return "\(syncNozzleTitle(id)) wurde vom Drucker nicht gemeldet. Prüfe Düsen und Profil."
        case .bed(let expected, _):
            let projectPlate = review.project.printer.bedType?.types.first { $0.value == expected }?.label ?? "andere Projektplatte"
            return "Projektplatte \(projectPlate), verbaut \(review.printer.bed?.label ?? "unbekannt")."
        }
    }

    private func message(_ warning: PrinterSyncMatch.Warning) -> String {
        switch warning {
        case .noMaterial: "Passendes Material einlegen oder ein anderes Fach wählen."
        case .differentMaterial: "Material weicht ab. Wähle ein Fach mit passendem Material."
        case .emptySlot: "Fach leer. Lege eine Spule ein oder wähle ein anderes Fach."
        case .unknownOccupancy: "Belegung unbekannt. Prüfe das Fach und synchronisiere erneut."
        case .differentNozzle: "Fach an der anderen Düse. Wähle ein Fach an der vorgesehenen Düse."
        case .unknownNozzle: "Düse des Fachs unbekannt. Prüfe die Zuordnung am Drucker."
        case .unknownProfile(let id): "Profil \(id) nicht verfügbar. Prüfe die installierten Filamentprofile."
        case .ambiguousProfile: "Mehrere Profile passen. Wähle im Projekt ein eindeutiges Filamentprofil."
        case .mixedFilament: "Mischfilament. Die Mischung bleibt im Projekt erhalten."
        case .missingColor: "Farbe unbekannt. Prüfe das Fach und synchronisiere erneut."
        }
    }
}
#endif
