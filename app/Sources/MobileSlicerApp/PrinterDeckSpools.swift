#if os(iOS)
import SwiftUI
import EngineClient

/// Spool rows for Bambu Lab printers: one horizontal spool strip per AMS plus external spools.
@MainActor
struct PrinterDeckSpoolsSection: View {
    let store: PrinterSyncStore
    let reading: PrinterReading
    let engine: EngineClient?
    let colors: Palette
    var isBambu: Bool = true
    let openReview: @MainActor () -> Void
    let selectSpool: (SyncSpool) -> Void

    private var hasSpools: Bool { !reading.units.isEmpty || !reading.external.isEmpty }

    var body: some View {
        if hasSpools {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("Filamente")).font(.headline)
                    Spacer()
                    Button(tr("Synchronisieren"), action: openReview)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colors.accent)
                        .frame(minHeight: 32)
                        .disabled(engine == nil || reading.spools.isEmpty)
                }

                if let error = store.catalogError {
                    Text(error).font(.footnote).foregroundStyle(colors.secondary)
                }

                ForEach(reading.units) { unit in
                    VStack(alignment: .leading, spacing: 8) {
                        if isBambu || reading.units.count > 1 || unit.humidity != nil {
                            HStack {
                                Text(isBambu ? "AMS \(unit.id)" : tr("Einheit \(unit.id + 1)"))
                                    .font(.subheadline.weight(.semibold))
                                if let nozzle = unit.nozzle {
                                    Text("· \(syncNozzleTitle(nozzle, isBambu: isBambu, count: reading.nozzles.count))")
                                        .font(.footnote).foregroundStyle(colors.secondary)
                                }
                                Spacer()
                                if isBambu || unit.humidity != nil {
                                    Text(unit.humidity.map { tr("\($0) % Feuchte") } ?? tr("Feuchte unbekannt"))
                                        .font(.footnote).foregroundStyle(colors.secondary)
                                }
                            }
                        }
                        spoolRow(unit.spools)
                    }
                }

                if !reading.external.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Externe Spule")).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
                        spoolRow(reading.external)
                    }
                }
            }
        }
    }

    private func spoolRow(_ spools: [SyncSpool]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(spools) { spool in
                    Button { selectSpool(spool) } label: {
                        VStack(spacing: 5) {
                            spoolRing(spool)
                            Text(spool.occupancy == .empty ? tr("Leer") : spool.material ?? tr("Unbekannt"))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(spool.active ? colors.accent : colors.ink)
                                .lineLimit(1)
                            Text(shortRemaining(spool))
                                .font(.caption)
                                .foregroundStyle(colors.secondary)
                                .lineLimit(1)
                        }
                        .frame(minWidth: 68, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoolAccessibility(spool))
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func spoolRing(_ spool: SyncSpool) -> some View {
        let fraction: Double = if spool.occupancy == .empty { 0 }
            else if let p = spool.percent { min(1, max(0, Double(p) / 100)) }
            else if let g = spool.grams { min(1, max(0, Double(g) / 1000)) }
            else { 0 }
        let ringColor = spool.active ? colors.accent : colors.secondary
        let fill = spool.occupancy == .empty ? colors.border.opacity(0.35) : spool.color.map {
            Color(red: Double($0.red) / 255, green: Double($0.green) / 255, blue: Double($0.blue) / 255)
        } ?? Color.secondary.opacity(0.25)

        return ZStack {
            Circle()
                .stroke(colors.border.opacity(0.8), lineWidth: 4)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(fill)
                .padding(6)
                .overlay(Circle().strokeBorder(colors.secondary.opacity(0.45), lineWidth: 1).padding(6))
            Circle()
                .fill(colors.background)
                .frame(width: 14, height: 14)
        }
        .frame(width: 62, height: 62)
        // The ring is drawn 2 points beyond the circle. The scroll view would cut it off.
        .padding(2)
    }

    private func shortRemaining(_ spool: SyncSpool) -> String {
        guard spool.occupancy != .empty else { return "–" }
        if let grams = spool.grams { return "\(grams) g" }
        if let percent = spool.percent { return "\(percent) %" }
        return isBambu ? tr("unbekannt") : ""
    }

    private func spoolAccessibility(_ spool: SyncSpool) -> String {
        let state = spool.occupancy == .empty ? tr("Leer") : spool.material ?? tr("Unbekannt")
        let activeText = spool.active ? ", \(tr("Aktiv"))" : ""
        return "\(spool.title), \(state), \(shortRemaining(spool))\(activeText)"
    }
}

/// Detail sheet shown when the user taps a spool in the Leitstand.
@MainActor
struct PrinterDeckSpoolDetailSheet: View {
    let spool: SyncSpool
    let catalog: SyncProfileCatalog?
    let colors: Palette
    var isBambu: Bool = true
    var nozzleCount: Int = 2
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SyncSwatch(color: spool.occupancy == .empty ? nil : spool.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(spool.occupancy == .empty ? tr("Leer") : spool.material ?? tr("Unbekannt"))
                                .font(.headline)
                            Text(spool.title).font(.subheadline).foregroundStyle(colors.secondary)
                        }
                        Spacer()
                        if spool.active {
                            Text(tr("Aktiv"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(colors.accent)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(colors.soft, in: Capsule())
                        }
                    }
                    .frame(minHeight: 44)
                }
                Section {
                    detailRow(tr("Profil"), value: profileText)
                    detailRow(tr("Restmenge"), value: remainingText)
                    if let nozzle = spool.nozzleID {
                        detailRow(tr("Düse"), value: syncNozzleTitle(nozzle, isBambu: isBambu, count: nozzleCount))
                    }
                    if spool.occupancy != .empty, let hex = spool.color?.hex {
                        detailRow(tr("Farbe"), value: hex)
                    }
                }
            }
            .navigationTitle(spool.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(colors.secondary)
        }
        .frame(minHeight: 44)
    }

    private var profileText: String {
        guard spool.occupancy != .empty else { return "–" }
        guard let id = spool.presetID else { return tr("Profil unbekannt") }
        let names = catalog?.profileNames(for: id) ?? []
        if names.count == 1 { return names[0].components(separatedBy: " @").first ?? names[0] }
        return catalog != nil && names.isEmpty ? tr("Unbekannt · \(id)") : tr("Kennung \(id)")
    }

    private var remainingText: String {
        guard spool.occupancy != .empty else { return "–" }
        if let grams = spool.grams { return tr("\(grams) g übrig") }
        return spool.percent.map { tr("\($0) % übrig") } ?? tr("Rest unbekannt")
    }
}
#endif
