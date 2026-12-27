#if os(iOS)
import SwiftUI
import EngineClient

struct PrinterSyncReview: Identifiable {
    enum Purpose: Equatable, Sendable { case filaments, openedProject, slice, export, send }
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

    private var isBambu: Bool { printer.host == nil }

    var needsPreflight: Bool {
        if !project.excessUsedFilaments.isEmpty { return true }
        guard isBambu else { return false }
        return !online || printer.model == nil || printer.bed == nil || haveBedMismatch || !machineWarnings.isEmpty
            || catalog == nil || catalogError != nil || matches().contains { !$0.warnings.isEmpty }
            || matches().contains { $0.profile != nil && $0.profile?.id != $0.filament.profileName }
            || (project.nozzleDiameters.count > 1 && project.filaments.contains { $0.nozzleID == nil })
    }

    func sameSetup(as new: SyncPrinter?) -> Bool {
        guard let new, new.id == printer.id, new.bed == printer.bed, new.model == printer.model else { return false }
        let oldNozzles = printer.reading?.nozzles ?? []
        let newNozzles = new.reading?.nozzles ?? []
        guard oldNozzles.count == newNozzles.count,
              zip(oldNozzles, newNozzles).allSatisfy({ $0.id == $1.id && $0.diameter == $1.diameter }) else {
            return false
        }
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

    @Environment(\.colorScheme) private var scheme
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.circle").font(.subheadline)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                    }
                    if review.purpose != .filaments { machineCards }
                    if review.purpose != .openedProject && (review.purpose == .filaments || review.printer.host == nil) { filamentCard }
                }
                .padding(16).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
            .background(colors.background)
            .disabled(applying)
            .safeAreaInset(edge: .bottom) { bottomBar }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton(tr("Abbrechen")) { dismiss() }.disabled(applying)
                }
            }
        }
        .tint(colors.accent)
        .interactiveDismissDisabled(applying)
    }

    private var title: String {
        switch review.purpose {
        case .filaments: tr("Filamente synchronisieren")
        case .openedProject: tr("Druckplatte")
        case .slice: tr("Vor dem Slicen")
        case .export: tr("Vor dem Export")
        case .send: tr("Vor dem Senden")
        }
    }

    // MARK: What this is about

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(headline).font(.title3.weight(.semibold))
            Text(explanation).font(.subheadline).foregroundStyle(colors.secondary)
            if !review.online {
                Label(tr("Drucker gerade offline") + (review.printer.reading.map {
                    tr(", Stand \($0.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.current.locale)))")
                } ?? ""), systemImage: "wifi.slash")
                    .font(.footnote).foregroundStyle(colors.secondary).padding(.top, 4)
            }
        }.padding(.bottom, 4)
    }

    private var headline: String {
        switch review.purpose {
        case .filaments: return tr("Filamente vom Drucker holen")
        case .openedProject: return tr("Das Projekt nutzt eine andere Platte")
        case .slice, .export, .send:
            let count = findings
            if count == 0 { return review.online ? tr("Alles bereit") : tr("Drucker offline") }
            return count == 1 ? tr("1 Hinweis zum Drucker") : tr("\(count) Hinweise zum Drucker")
        }
    }

    private var explanation: String {
        switch review.purpose {
        case .filaments: tr("So werden die Fächer den Filamenten im Projekt zugeordnet.")
        case .openedProject: tr("Welche Platte soll gelten?")
        case .slice: findings == 0 ? tr("Du kannst jetzt slicen.") : tr("Hier passt das Projekt nicht genau zum Drucker. Du kannst es anpassen oder unten trotzdem slicen.")
        case .export: findings == 0 ? tr("Du kannst jetzt exportieren.") : tr("Hier passt das Projekt nicht genau zum Drucker. Du kannst es anpassen oder unten trotzdem exportieren.")
        case .send: findings == 0 ? tr("Du kannst jetzt senden.") : tr("Hier passt das Projekt nicht genau zum Drucker. Wenn du etwas anpasst, wird neu geslict.")
        }
    }

    private var findings: Int { cards.count + (filamentsDiffer ? 1 : 0) }

    private var filamentsDiffer: Bool {
        guard review.purpose == .filaments || review.printer.host == nil else { return false }
        return review.catalogError != nil || rows.contains { !$0.warnings.isEmpty || ($0.profile != nil && $0.profile?.id != $0.filament.profileName) }
    }

    // MARK: One card per finding, each with the one button that fixes it

    private struct Card: Identifiable {
        let id: String
        let icon, title, text, button: String
        let decision: PrinterSyncReview.Decision
    }

    private var cards: [Card] {
        var result: [Card] = []
        let isBambu = review.printer.host == nil
        let excess = review.purpose == .filaments ? review.project.excessFilaments : review.project.excessUsedFilaments
        if !excess.isEmpty {
            let list = excess.map { "Filament \($0 + 1)" }.joined(separator: ", ")
            let text = review.purpose == .filaments
                ? tr("Dein Drucker hat \(review.project.toolCount) Werkzeuge. Nicht zugeordnet: \(list).")
                : tr("Dein Drucker hat \(review.project.toolCount) Werkzeuge, diese benutzten Filamente gehen damit nicht: \(list). Es wird nichts automatisch gelöscht.")
            result.append(Card(id: "tooManyFilaments", icon: "exclamationmark.triangle",
                               title: tr("Zu viele Filamente für diesen Drucker"),
                               text: text,
                               button: tr("Einstellungen öffnen"), decision: .settings))
        }
        guard isBambu else { return result }
        if review.printer.model == nil {
            result.append(Card(id: "model", icon: "printer", title: tr("Druckermodell fehlt"),
                               text: tr("Gib an, welches Modell du hast."), button: tr("Modell angeben"), decision: .printer))
        }
        if review.printer.bed == nil {
            result.append(Card(id: "nobed", icon: "square.dashed", title: tr("Eingelegte Platte unbekannt"),
                               text: tr("Gib an, welche Platte im Drucker liegt."), button: tr("Platte angeben"), decision: .printer))
        } else if review.haveBedMismatch {
            let plate = review.project.printer.bedType?.types.first { $0.value == review.project.bed }?.label ?? tr("andere Platte")
            result.append(Card(id: "bed", icon: "square.on.square", title: tr("Andere Druckplatte"),
                               text: tr("Projekt: \(plate)\nIm Drucker: \(review.printer.bed?.label ?? "unbekannt")"),
                               button: tr("Platte aus dem Drucker nehmen"), decision: .applyBed))
        }
        for (index, warning) in review.machineWarnings.enumerated() {
            if case .bed = warning { continue }
            result.append(Card(id: "machine\(index)", icon: "exclamationmark.triangle", title: machineTitle(warning),
                               text: machineMessage(warning), button: tr("Einstellungen öffnen"), decision: .settings))
        }
        return result
    }

    @ViewBuilder private var machineCards: some View {
        // The plate question of a freshly opened project is answered with the buttons at the bottom.
        ForEach(cards.filter { review.purpose != .openedProject || $0.id == "bed" }) { card in
            box {
                cardTitle(card.icon, card.title)
                Text(card.text).font(.subheadline).foregroundStyle(colors.secondary)
                if review.purpose != .openedProject {
                    fixButton(card.button) { submit(card.decision) }
                }
            }
        }
    }

    @ViewBuilder private var filamentCard: some View {
        if let error = review.catalogError {
            box {
                cardTitle("exclamationmark.triangle", tr("Filamentprofile nicht lesbar"))
                Text(error).font(.subheadline).foregroundStyle(colors.secondary)
            }
        }
        if !rows.isEmpty {
            box {
                if review.purpose == .filaments {
                    cardTitle("circle.hexagongrid", review.fillingEmptyProject ? tr("Belegte Fächer") : tr("Zuordnung"), warning: false)
                } else {
                    cardTitle(filamentsDiffer ? "exclamationmark.triangle" : "checkmark.circle",
                              filamentsDiffer ? tr("Filamente weichen ab") : tr("Filamente passen"), warning: filamentsDiffer)
                }
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider() }
                    filamentRow(row)
                }
                if review.purpose != .filaments, filamentsDiffer, review.printer.reading?.spools.isEmpty == false {
                    fixButton(tr("Filamente anpassen")) { submit(.mapFilaments) }
                }
                if review.purpose == .filaments, rows.contains(where: { !$0.warnings.isEmpty }) {
                    fixButton(tr("Filamentprofile öffnen")) { submit(.settings) }
                }
            }
            if review.purpose == .filaments, !review.project.singleExtruderMultiMaterial, review.project.toolCount > 1 {
                Label(tr("Ohne gemeinsame Düse nutzt jedes Filament sein Werkzeug in derselben Reihenfolge."), systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(colors.secondary).padding(.horizontal, 4)
            }
            if review.purpose != .filaments, review.project.nozzleDiameters.count > 1,
               review.project.filaments.contains(where: { $0.nozzleID == nil }) {
                Label(tr("Welche Düse welches Filament druckt, legt die Automatik beim Slicen fest."), systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(colors.secondary).padding(.horizontal, 4)
            }
        } else if review.purpose == .filaments {
            box { Text(tr("Der Drucker meldet keine belegten Fächer.")).font(.subheadline) }
        }
    }

    private func filamentRow(_ row: PrinterSyncMatch) -> some View {
        let isBambu = review.printer.host == nil
        let toolText = (!review.project.singleExtruderMultiMaterial && review.project.toolCount > 1)
            ? (row.id < review.project.toolCount ? syncNozzleTitle(row.filament.nozzleID ?? row.id, isBambu: isBambu, count: review.project.toolCount) : tr("Kein Werkzeug"))
            : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if review.purpose != .filaments || !review.fillingEmptyProject {
                    SyncSwatch(color: row.filament.color)
                    Text(row.filament.material ?? "Filament \(row.id + 1)").font(.subheadline.weight(.medium))
                    if let toolText {
                        Text("(\(toolText))").font(.caption).foregroundStyle(colors.secondary)
                    }
                    Image(systemName: "arrow.right").font(.footnote).foregroundStyle(colors.secondary)
                        .accessibilityLabel("aus")
                }
                if review.purpose == .filaments, !review.fillingEmptyProject, !row.filament.mixed {
                    Menu {
                        Button(tr("Automatischer Vorschlag")) { choices.removeValue(forKey: row.id) }
                        ForEach(review.printer.reading?.spools ?? []) { spool in
                            Button("\(spool.title) · \(spool.material ?? occupancy(spool))") { choices[row.id] = spool.id }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            spoolLabel(row)
                            Image(systemName: "chevron.up.chevron.down").font(.footnote)
                        }
                    }
                } else { spoolLabel(row) }
                Spacer(minLength: 0)
            }.frame(minHeight: 36)
            if review.purpose == .filaments, let profile = row.profile {
                Text(profile.label).font(.footnote).foregroundStyle(colors.secondary)
            }
            if review.purpose != .filaments, row.warnings.isEmpty, let profile = row.profile,
               profile.id != row.filament.profileName {
                Text(tr("Im Drucker: \(profile.label)")).font(.footnote).foregroundStyle(colors.secondary)
            }
            ForEach(Array(row.warnings.enumerated()), id: \.offset) { _, warning in
                Text(message(warning)).font(.footnote).foregroundStyle(colors.secondary)
            }
        }
    }

    private func spoolLabel(_ row: PrinterSyncMatch) -> some View {
        HStack(spacing: 6) {
            SyncSwatch(color: row.spool?.color)
            Text(row.spool?.title ?? tr("kein passendes Fach")).font(.subheadline)
            if let nozzle = row.spool?.nozzleID {
                Text("· \(syncNozzleTitle(nozzle, isBambu: review.printer.host == nil, count: review.project.toolCount))").font(.footnote).foregroundStyle(colors.secondary)
            }
        }
    }

    // MARK: The decision

    private var bottomBar: some View {
        VStack(spacing: 6) {
            switch review.purpose {
            case .slice:
                mainButton(tr("Jetzt slicen"), "scissors") { submit(.keepProject) }
                if findings > 0 { note(tr("Slict mit den Werten aus dem Projekt.")) }
            case .export:
                mainButton(tr("Jetzt exportieren"), "square.and.arrow.up") { submit(.keepProject) }
                if findings > 0 { note(tr("Exportiert mit den Werten aus dem Projekt.")) }
            case .send:
                mainButton(tr("Weiter zum Senden"), "paperplane.fill") { submit(.keepProject) }
                if findings > 0 { note(tr("Sendet das Ergebnis, wie es ist.")) }
            case .openedProject:
                if review.haveBedMismatch {
                    mainButton(tr("Platte aus dem Drucker nehmen"), "checkmark") { submit(.applyBed) }
                    Button(tr("Platte des Projekts behalten")) { submit(.keepProject) }.frame(minHeight: 44).disabled(blocked || applying)
                } else {
                    mainButton(tr("Weiter"), "checkmark") { submit(.keepProject) }
                }
            case .filaments:
                let eligible = rows.filter(\.canApply)
                mainButton(eligible.count == 1 ? tr("1 Filament synchronisieren") : tr("\(eligible.count) Filamente synchronisieren"), "checkmark",
                           enabled: !eligible.isEmpty) { submit(.adoptFilaments(eligible)) }
                if eligible.count != rows.count { note(tr("Die übrigen Filamente bleiben unverändert.")) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 620).frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func mainButton(_ title: String, _ icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if applying { ProgressView().tint(colors.onAccent) } else { Image(systemName: icon) }
                Text(title)
            }
            .font(.title3.weight(.bold)).frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(colors.onAccent)
            .background(colors.accent, in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled && !blocked ? 1 : 0.4)
        }
        .buttonStyle(.plain).disabled(!enabled || blocked || applying)
    }

    private func note(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(colors.secondary) }

    private func fixButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.subheadline.weight(.medium)).frame(minHeight: 32) }
            .buttonStyle(.bordered).disabled(blocked)
    }

    private func cardTitle(_ icon: String, _ text: String, warning: Bool = true) -> some View {
        Label { Text(text).font(.headline) } icon: {
            Image(systemName: icon).foregroundStyle(warning ? Color.orange : colors.accent)
        }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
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
        spool.occupancy == .empty ? tr("Leer") : tr("Material unbekannt")
    }

    private func machineTitle(_ warning: PrinterSync.MachineWarning) -> String {
        switch warning {
        case .model: tr("Anderer Drucker")
        case .nozzleDiameter: tr("Andere Düsengröße")
        case .nozzleMissing: tr("Düse nicht gemeldet")
        case .bed: tr("Andere Druckplatte")
        }
    }

    private func machineMessage(_ warning: PrinterSync.MachineWarning) -> String {
        switch warning {
        case .model(let expected, let installed):
            return tr("Projekt: \(expected)\nDein Drucker: \(installed)")
        case .nozzleDiameter(let id, let expected, let installed):
            return tr("\(syncNozzleTitle(id, isBambu: review.printer.host == nil, count: review.project.toolCount))\nProjekt: \(expected.formatted(.number.locale(AppLanguage.current.locale))) mm\nIm Drucker: \(installed.formatted(.number.locale(AppLanguage.current.locale))) mm")
        case .nozzleMissing(let id):
            return tr("\(syncNozzleTitle(id, isBambu: review.printer.host == nil, count: review.project.toolCount)) wurde vom Drucker nicht gemeldet. Prüfe Düsen und Profil.")
        case .bed(let expected, _):
            let projectPlate = review.project.printer.bedType?.types.first { $0.value == expected }?.label ?? tr("andere Projektplatte")
            return tr("Projektplatte \(projectPlate), verbaut \(review.printer.bed?.label ?? "unbekannt").")
        }
    }

    private func message(_ warning: PrinterSyncMatch.Warning) -> String {
        switch warning {
        case .noMaterial: tr("Passendes Material einlegen oder ein anderes Fach wählen.")
        case .differentMaterial: tr("Material weicht ab. Wähle ein Fach mit passendem Material.")
        case .emptySlot: tr("Fach leer. Lege eine Spule ein oder wähle ein anderes Fach.")
        case .unknownOccupancy: tr("Belegung unbekannt. Prüfe das Fach und synchronisiere erneut.")
        case .differentNozzle: tr("Fach an der anderen Düse. Wähle ein Fach an der vorgesehenen Düse.")
        case .unknownNozzle: tr("Düse des Fachs unbekannt. Prüfe die Zuordnung am Drucker.")
        case .unknownProfile(let id): tr("Profil \(id) nicht verfügbar. Prüfe die installierten Filamentprofile.")
        case .ambiguousProfile: tr("Mehrere Profile passen. Wähle im Projekt ein eindeutiges Filamentprofil.")
        case .mixedFilament: tr("Mischfilament. Die Mischung bleibt im Projekt erhalten.")
        case .missingColor: tr("Farbe unbekannt. Prüfe das Fach und synchronisiere erneut.")
        }
    }
}
#endif
