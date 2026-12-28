#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

/// One numeric tile in the control deck (nozzle, bed, chamber, fan or speed).
struct PrinterDeckMetric: Identifiable, Equatable {
    enum Kind: Hashable {
        case nozzle(id: Int)
        case bed
        case chamber
        case fan(id: Int)
        case speed
    }

    struct Preset: Equatable {
        let label: String
        let value: Int
    }

    let kind: Kind
    let title: String
    let unit: String
    let current: Double?
    let target: Double?
    let maximum: Double
    let step: Int
    let presets: [Preset]
    let isChoiceOnly: Bool
    let control: PrinterControl?
    let subtitleOverride: String?
    var isActive: Bool = false
    var spoolColor: SyncColor? = nil
    var fanKind: PrinterFan.Kind? = nil

    var id: Kind { kind }
    /// Printers refuse a speed near zero, so the dial stops above it.
    var minimum: Int { kind == .speed ? 10 : 0 }
    var isHeat: Bool {
        switch kind {
        case .nozzle, .bed, .chamber: true
        case .fan, .speed: false
        }
    }

    func setting(for value: Int) -> PrinterSetting? {
        guard value >= minimum, Double(value) <= maximum else { return nil }
        return switch kind {
        case .nozzle(let id): .nozzle(value, id: id)
        case .bed: .bed(value)
        case .chamber: .chamber(value)
        case .fan(let id): .fan(value, id: id)
        case .speed: .speed(value)
        }
    }

    func actionTitle(for value: Int) -> String {
        switch kind {
        case .nozzle, .bed, .chamber:
            return value <= 0 ? tr("Heizung ausschalten") : tr("Auf \(value)° heizen")
        case .fan:
            return value <= 0 ? tr("Lüfter ausschalten") : tr("Lüfter auf \(value) %")
        case .speed:
            if isChoiceOnly, let match = presets.first(where: { $0.value == value }) {
                return tr("Tempo auf \(match.label) stellen")
            }
            return tr("Tempo auf \(value) %")
        }
    }

    func displayValue(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return isHeat ? "\(rounded)°" : "\(rounded)%"
    }

    func dialValueText(_ value: Int) -> String {
        if isChoiceOnly, let match = presets.first(where: { $0.value == value }) {
            return match.label
        }
        if value <= 0, kind != .speed { return tr("Aus") }
        return isHeat ? "\(value)°" : "\(value) %"
    }

    func subtitle(displayTarget: Double?) -> String {
        if let subtitleOverride { return subtitleOverride }
        if isHeat {
            if let displayTarget, displayTarget > 0 {
                return tr("Ziel \(Int(displayTarget.rounded()))°")
            }
            return tr("aus")
        }
        switch kind {
        case .fan: return tr("Lüfter")
        case .speed: return Int((current ?? 100).rounded()) == 100 ? tr("normal") : tr("angepasst")
        default: return ""
        }
    }

    private static func speedLabel(at index: Int, value: Int) -> String {
        switch index {
        case 0: tr("Leise")
        case 1: tr("Standard")
        case 2: tr("Sport")
        case 3: tr("Ludicrous")
        default: "\(value) %"
        }
    }

    private static func fanTitle(for kind: PrinterFan.Kind) -> String {
        switch kind {
        case .part: tr("Bauteil")
        case .auxiliary: tr("Zusatz")
        case .chamber: tr("Kammer")
        }
    }

    /// Builds the visible tiles from the live snapshot (when connected) or the last saved reading.
    @MainActor
    static func build(printer: SyncPrinter, live: PrinterSnapshot?, pending: PrinterDeckPending) -> [PrinterDeckMetric] {
        if let host = printer.host, !host.reportsStatus { return [] }
        let reading = printer.reading
        let controls = live?.controls ?? []
        let isBambu = printer.host == nil
        var items: [PrinterDeckMetric] = []

        let liveTools = live?.tools.sorted(by: { $0.id < $1.id }) ?? []
        let liveNozzles = live?.bambu?.nozzles.values.sorted(by: { $0.id < $1.id }) ?? []
        let savedNozzles = reading?.nozzles ?? []
        let nozzleMax = (live?.nozzleMaximum ?? 300).rounded(.down)
        let canControlNozzle = controls.contains(.nozzle)
        let nozzlePresets: [Preset] = [.init(label: tr("Aus"), value: 0), .init(label: "PLA", value: 220), .init(label: "PETG", value: 250), .init(label: "ABS", value: 260)]

        let slotColor: (Int) -> SyncColor? = { toolID in
            guard let slot = live?.slots.first(where: { $0.index == toolID && $0.loaded != false }),
                  let c = slot.color, c.alpha > 0 else { return nil }
            return SyncColor(red: c.red, green: c.green, blue: c.blue)
        }

        if !liveTools.isEmpty {
            let count = liveTools.count
            for tool in liveTools {
                let title: String = if count == 1, tool.name == nil {
                    tr("Düse")
                } else if isBambu && count == 2 {
                    tool.id == 1 ? tr("Links") : tool.id == 0 ? tr("Rechts") : syncNozzleTitle(tool.id, isBambu: isBambu, count: count, name: tool.name)
                } else {
                    syncNozzleTitle(tool.id, isBambu: isBambu, count: count, name: tool.name)
                }
                let nozzleMax = (live?.nozzleLimit(forTool: tool.id) ?? 300).rounded(.down)
                let rawTarget = tool.temperature.target ?? (count == 1 ? live?.nozzle.target : nil)
                let current = tool.temperature.current ?? (count == 1 ? live?.nozzle.current : nil)
                let displayTarget = canControlNozzle ? pending.value(for: .nozzle(id: tool.id)).map(Double.init) ?? rawTarget : rawTarget
                items.append(PrinterDeckMetric(
                    kind: .nozzle(id: tool.id),
                    title: title,
                    unit: "°",
                    current: current,
                    target: displayTarget,
                    maximum: nozzleMax,
                    step: 5,
                    presets: nozzlePresets.filter { Double($0.value) <= nozzleMax },
                    isChoiceOnly: false,
                    control: canControlNozzle ? .nozzle : nil,
                    subtitleOverride: nil,
                    isActive: tool.active,
                    spoolColor: slotColor(tool.id)
                ))
            }
        } else if !liveNozzles.isEmpty {
            let count = liveNozzles.count
            for nozzle in liveNozzles {
                let title: String = if count == 1 {
                    tr("Düse")
                } else if isBambu && count == 2 {
                    nozzle.id == 1 ? tr("Links") : nozzle.id == 0 ? tr("Rechts") : syncNozzleTitle(nozzle.id, isBambu: isBambu, count: count)
                } else {
                    syncNozzleTitle(nozzle.id, isBambu: isBambu, count: count)
                }
                let rawTarget = nozzle.temperature.target ?? (count == 1 ? live?.nozzle.target : nil)
                let current = nozzle.temperature.current ?? (count == 1 ? live?.nozzle.current : nil)
                let displayTarget = canControlNozzle ? pending.value(for: .nozzle(id: nozzle.id)).map(Double.init) ?? rawTarget : rawTarget
                items.append(PrinterDeckMetric(
                    kind: .nozzle(id: nozzle.id),
                    title: title,
                    unit: "°",
                    current: current,
                    target: displayTarget,
                    maximum: nozzleMax,
                    step: 5,
                    presets: nozzlePresets.filter { Double($0.value) <= nozzleMax },
                    isChoiceOnly: false,
                    control: canControlNozzle ? .nozzle : nil,
                    subtitleOverride: nil,
                    isActive: live?.bambu?.activeNozzleID == nozzle.id,
                    spoolColor: slotColor(nozzle.id)
                ))
            }
        } else if !savedNozzles.isEmpty {
            let count = savedNozzles.count
            for nozzle in savedNozzles {
                let customName = nozzle.name
                let title: String = if count == 1, customName == nil {
                    tr("Düse")
                } else if isBambu && count == 2 {
                    nozzle.id == 1 ? tr("Links") : nozzle.id == 0 ? tr("Rechts") : syncNozzleTitle(nozzle.id, isBambu: isBambu, count: count)
                } else {
                    syncNozzleTitle(nozzle.id, isBambu: isBambu, count: count, name: customName)
                }
                let rawTarget = (live != nil && count == 1) ? live?.nozzle.target : nozzle.target
                let current = (live != nil && count == 1) ? (live?.nozzle.current ?? nozzle.current) : nozzle.current
                let displayTarget = canControlNozzle ? pending.value(for: .nozzle(id: nozzle.id)).map(Double.init) ?? rawTarget : rawTarget
                items.append(PrinterDeckMetric(
                    kind: .nozzle(id: nozzle.id),
                    title: title,
                    unit: "°",
                    current: current,
                    target: displayTarget,
                    maximum: nozzleMax,
                    step: 5,
                    presets: nozzlePresets.filter { Double($0.value) <= nozzleMax },
                    isChoiceOnly: false,
                    control: canControlNozzle ? .nozzle : nil,
                    subtitleOverride: nil
                ))
            }
        } else if let liveNozzle = live?.nozzle, liveNozzle.current != nil || liveNozzle.target != nil {
            let target = canControlNozzle ? pending.value(for: .nozzle(id: 0)).map(Double.init) ?? liveNozzle.target : liveNozzle.target
            items.append(PrinterDeckMetric(
                kind: .nozzle(id: 0),
                title: tr("Düse"),
                unit: "°",
                current: liveNozzle.current,
                target: target,
                maximum: nozzleMax,
                step: 5,
                presets: nozzlePresets.filter { Double($0.value) <= nozzleMax },
                isChoiceOnly: false,
                control: canControlNozzle ? .nozzle : nil,
                subtitleOverride: nil
            ))
        }

        let bedCurrent = live?.bed.current ?? reading?.bedTemperature
        let bedTargetRaw = live?.bed.target
        let bedMax = (live?.bedMaximum ?? 120).rounded(.down)
        if bedCurrent != nil || bedTargetRaw != nil {
            let canControl = controls.contains(.bed)
            let target = canControl ? pending.value(for: .bed).map(Double.init) ?? bedTargetRaw : bedTargetRaw
            items.append(PrinterDeckMetric(
                kind: .bed,
                title: tr("Bett"),
                unit: "°",
                current: bedCurrent,
                target: target,
                maximum: bedMax,
                step: 5,
                presets: [Preset(label: tr("Aus"), value: 0), .init(label: "PLA", value: 60), .init(label: "PETG", value: 80), .init(label: "ABS", value: 100)].filter { Double($0.value) <= bedMax },
                isChoiceOnly: false,
                control: canControl ? .bed : nil,
                subtitleOverride: nil
            ))
        }

        let chamberCurrent = live?.chamber.current ?? reading?.chamberTemperature
        let chamberTargetRaw = live?.chamber.target
        let chamberMax = (live?.chamberMaximum ?? 60).rounded(.down)
        if chamberCurrent != nil || chamberTargetRaw != nil {
            let canControl = controls.contains(.chamber)
            let target = canControl ? pending.value(for: .chamber).map(Double.init) ?? chamberTargetRaw : chamberTargetRaw
            items.append(PrinterDeckMetric(
                kind: .chamber,
                title: tr("Kammer"),
                unit: "°",
                current: chamberCurrent,
                target: target,
                maximum: chamberMax,
                step: 5,
                presets: [Preset(label: tr("Aus"), value: 0), .init(label: "45°", value: 45), .init(label: "60°", value: 60)].filter { Double($0.value) <= chamberMax },
                isChoiceOnly: false,
                control: canControl ? .chamber : nil,
                subtitleOverride: nil
            ))
        }

        if let fans = live?.fans, !fans.isEmpty {
            let canControl = controls.contains(.fan)
            for fan in fans {
                let displayed = canControl ? (pending.value(for: .fan(id: fan.id)) ?? fan.percent) : fan.percent
                let fTitle = fanTitle(for: fan.kind)
                let limit = live?.fanMaximums[fan.id] ?? 100
                items.append(PrinterDeckMetric(
                    kind: .fan(id: fan.id),
                    title: fTitle,
                    unit: "%",
                    current: Double(displayed),
                    target: nil,
                    maximum: Double(limit),
                    step: 10,
                    presets: [Preset(label: tr("Aus"), value: 0), .init(label: "50 %", value: 50), .init(label: "100 %", value: 100)].filter { $0.value <= limit },
                    isChoiceOnly: false,
                    control: canControl ? .fan : nil,
                    subtitleOverride: tr("Lüfter"),
                    fanKind: fan.kind
                ))
            }
        }

        if let speed = live?.speedPercent {
            let canControl = controls.contains(.speed)
            let displayed = canControl ? (pending.value(for: .speed) ?? speed) : speed
            let choices = live?.speedChoices ?? []
            if !choices.isEmpty {
                let presets = choices.enumerated().map { idx, val in
                    Preset(label: speedLabel(at: idx, value: val), value: val)
                }
                let matchedLabel = presets.first(where: { $0.value == displayed })?.label ?? tr("angepasst")
                items.append(PrinterDeckMetric(
                    kind: .speed,
                    title: tr("Tempo"),
                    unit: "%",
                    current: Double(displayed),
                    target: nil,
                    maximum: Double(choices.max() ?? 200),
                    step: 10,
                    presets: presets,
                    isChoiceOnly: true,
                    control: canControl ? .speed : nil,
                    subtitleOverride: matchedLabel
                ))
            } else {
                items.append(PrinterDeckMetric(
                    kind: .speed,
                    title: tr("Tempo"),
                    unit: "%",
                    current: Double(displayed),
                    target: nil,
                    maximum: 200,
                    step: 10,
                    presets: [.init(label: "50 %", value: 50), .init(label: "100 %", value: 100), .init(label: "150 %", value: 150)],
                    isChoiceOnly: false,
                    control: canControl ? .speed : nil,
                    subtitleOverride: displayed == 100 ? tr("normal") : tr("angepasst")
                ))
            }
        }

        return items
    }
}

/// Tracks optimistic desired values until the printer confirms them, rejects them, or 8 seconds pass.
@Observable @MainActor
final class PrinterDeckPending {
    enum Key: Hashable {
        case light
        case nozzle(id: Int)
        case bed
        case chamber
        case fan(id: Int)
        case speed
    }

    private struct Entry {
        let value: Int
        let timer: Task<Void, Never>
    }

    private var entries: [Key: Entry] = [:]
    private(set) var timeoutMessage: String?

    func value(for key: Key) -> Int? { entries[key]?.value }

    private static func keyAndValue(for setting: PrinterSetting) -> (Key, Int) {
        switch setting {
        case .light(let on): (.light, on ? 1 : 0)
        case .nozzle(let v, let id): (.nozzle(id: id), v)
        case .bed(let v): (.bed, v)
        case .chamber(let v): (.chamber, v)
        case .fan(let v, let id): (.fan(id: id), v)
        case .speed(let v): (.speed, v)
        }
    }

    func set(_ setting: PrinterSetting) {
        let (key, value) = Self.keyAndValue(for: setting)
        entries[key]?.timer.cancel()
        timeoutMessage = nil
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self else { return }
            self.entries.removeValue(forKey: key)
            self.timeoutMessage = tr("Der Drucker hat den Befehl nicht innerhalb von 8 Sekunden bestätigt.")
        }
        entries[key] = Entry(value: value, timer: timer)
    }

    func clear(_ setting: PrinterSetting) {
        clear(Self.keyAndValue(for: setting).0)
    }

    func clear(_ key: Key) {
        entries[key]?.timer.cancel()
        entries.removeValue(forKey: key)
    }

    func clearMessage() { timeoutMessage = nil }

    func clearAll() {
        for entry in entries.values { entry.timer.cancel() }
        entries.removeAll()
    }

    /// Resolves any optimistic entry once the printer reports the requested value (or disconnects).
    func reconcile(with live: PrinterSnapshot?) {
        guard let live else {
            clearAll()
            return
        }
        for (key, entry) in Array(entries) {
            let confirmed: Bool = switch key {
            case .light:
                live.light.map { ($0 ? 1 : 0) == entry.value } ?? false
            case .nozzle(let id):
                if let tool = live.tools.first(where: { $0.id == id }) {
                    tool.temperature.target.map { Int($0.rounded()) == entry.value } ?? false
                } else if let nozzle = live.bambu?.nozzles[id] {
                    nozzle.temperature.target.map { Int($0.rounded()) == entry.value } ?? false
                } else if id == 0 {
                    live.nozzle.target.map { Int($0.rounded()) == entry.value } ?? false
                } else {
                    false
                }
            case .bed:
                live.bed.target.map { Int($0.rounded()) == entry.value } ?? false
            case .chamber:
                live.chamber.target.map { Int($0.rounded()) == entry.value } ?? false
            case .fan(let id):
                // Older Bambu Lab printers report the fan in 15 steps, so 50 % comes back as 47.
                live.fans.first(where: { $0.id == id }).map { abs($0.percent - entry.value) <= 4 } ?? false
            case .speed:
                live.speedPercent.map { $0 == entry.value } ?? false
            }
            if confirmed { clear(key) }
        }
    }
}

enum PrinterDeckFormat {
    static func status(live: PrinterSnapshot?, reading: PrinterReading?) -> BambuState.PrintStatus? {
        if let status = live?.status { return status }
        switch reading?.status {
        case tr("Bereit"): return .idle
        case tr("Bereitet vor"): return .preparing
        case tr("Slicet"): return .slicing
        case tr("Druckt"): return .running
        case tr("Pausiert"): return .paused
        case tr("Druck beendet"): return .finished
        case tr("Druckfehler"): return .failed
        default: return nil
        }
    }

    static func statusText(_ status: BambuState.PrintStatus?) -> String {
        switch status {
        case .idle: tr("Bereit")
        case .preparing: tr("Bereitet vor")
        case .slicing: tr("Slicet")
        case .running: tr("Druckt")
        case .paused: tr("Pausiert")
        case .finished: tr("Druck beendet")
        case .failed: tr("Druckfehler")
        case .unknown, nil: tr("Unbekannt")
        }
    }

    static func isPrinting(_ status: BambuState.PrintStatus?) -> Bool {
        status == .running || status == .paused || status == .preparing
    }

    static func progressPercent(live: PrinterSnapshot?, reading: PrinterReading?, status: BambuState.PrintStatus?) -> Int? {
        if status == .finished { return 100 }
        guard status == .running || status == .paused || status == .preparing else { return nil }
        if let p = live?.progressPercent, p.isFinite { return Int(min(100, max(0, p.rounded()))) }
        if let p = reading?.percent, (0...100).contains(p) { return p }
        return nil
    }

    static func progressFraction(percent: Int?, status: BambuState.PrintStatus?) -> Double {
        if status == .finished { return 1 }
        guard let percent else { return 0 }
        return min(1, max(0, Double(percent) / 100))
    }

    static func ringColor(status: BambuState.PrintStatus?, colors: Palette) -> Color {
        switch status {
        case .paused: Color(red: 0.94, green: 0.65, blue: 0.23)
        case .failed: Color(red: 0.89, green: 0.34, blue: 0.18)
        default: colors.accent
        }
    }

    static func finishText(live: PrinterSnapshot?, reading: PrinterReading?, now: Date = .now, calendar: Calendar = .current) -> String? {
        let finish: Date?
        if let s = live?.remainingSeconds, s > 0 {
            finish = now.addingTimeInterval(TimeInterval(s))
        } else if let m = reading?.remainingMinutes, m > 0, let measuredAt = reading?.time {
            let candidate = measuredAt.addingTimeInterval(TimeInterval(m * 60))
            finish = candidate > now ? candidate : nil
        } else {
            finish = nil
        }
        guard let finish else { return nil }
        let locale = AppLanguage.current.locale
        if calendar.isDate(finish, inSameDayAs: now) {
            let clock = finish.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar))
            return tr("Fertig um \(clock)")
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(finish, inSameDayAs: tomorrow) {
            let clock = finish.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar))
            return tr("Fertig morgen um \(clock)")
        }
        let dayAndTime = finish.formatted(Date.FormatStyle(locale: locale, calendar: calendar).day().month(.abbreviated).hour().minute())
        return tr("Fertig am \(dayAndTime)")
    }

    static func layerText(live: PrinterSnapshot?) -> String? {
        guard let current = live?.currentLayer, let total = live?.totalLayers, total > 0 else { return nil }
        return tr("Schicht \(current) von \(total)")
    }
}
#endif
