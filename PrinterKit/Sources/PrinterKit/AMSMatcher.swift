import Foundation

public enum AMSMatcher {
    public struct Filament: Equatable, Sendable {
        public var material: String
        public var color: FilamentColor

        public init(material: String, color: FilamentColor) {
            self.material = material
            self.color = color
        }
    }

    public struct Slot: Equatable, Hashable, Sendable {
        public let unit: Int
        public let tray: Int

        public init(unit: Int, tray: Int) {
            self.unit = unit
            self.tray = tray
        }

        public var globalTrayID: Int? {
            if (0...25).contains(unit), (0...3).contains(tray) { return unit * 4 + tray }
            if (128...135).contains(unit), tray == 0 { return unit }
            return nil
        }
    }

    public enum Warning: Equatable, Sendable {
        case missingMaterial
        case emptySlot
        case incompatibleMaterial
        case unknownSlot
    }

    public struct Suggestion: Equatable, Sendable {
        public let slot: Slot?
        public let warnings: [Warning]
    }

    /// The output has the same order as the input. Multiple filaments may use the same spool.
    public static func suggest(_ filaments: [Filament], from state: BambuState) -> [Suggestion] {
        let slots = state.amsUnits.values.flatMap { unit in
            unit.trays.values.map { (slot: Slot(unit: unit.id, tray: $0.id), tray: $0) }
        }
        return filaments.map { filament in
            let material = normalized(filament.material)
            let matching = slots.filter { !material.isEmpty && normalized($0.tray.material) == material }
            let available = matching.filter { !isEmpty($0.tray) }
            let ranked = (available.isEmpty ? matching : available).min { first, second in
                let firstDistance = distance(filament.color, first.tray.color)
                let secondDistance = distance(filament.color, second.tray.color)
                if firstDistance != secondDistance { return firstDistance < secondDistance }
                if first.slot.unit != second.slot.unit { return first.slot.unit < second.slot.unit }
                return first.slot.tray < second.slot.tray
            }
            guard let ranked else {
                var warnings: [Warning] = [.missingMaterial]
                if !slots.isEmpty, slots.allSatisfy({ isEmpty($0.tray) }) { warnings.append(.emptySlot) }
                return Suggestion(slot: nil, warnings: warnings)
            }
            return Suggestion(slot: ranked.slot, warnings: isEmpty(ranked.tray) ? [.emptySlot] : [])
        }
    }

    /// Creates a replacement for one suggestion and reevaluates its warnings.
    public static func overriding(_ filament: Filament, with slot: Slot, from state: BambuState) -> Suggestion {
        guard let tray = state.amsUnits[slot.unit]?.trays[slot.tray] else {
            return Suggestion(slot: slot, warnings: [.unknownSlot])
        }
        var warnings: [Warning] = []
        let material = normalized(filament.material)
        if material.isEmpty || material != normalized(tray.material) { warnings.append(.incompatibleMaterial) }
        if isEmpty(tray) { warnings.append(.emptySlot) }
        return Suggestion(slot: slot, warnings: warnings)
    }

    private static func normalized(_ material: String?) -> String {
        material?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
    }

    private static func isEmpty(_ tray: BambuState.Tray) -> Bool {
        // Spools without RFID may report 0 remaining, so the printer's presence mask wins.
        if let isEmpty = tray.isEmpty { return isEmpty }
        return tray.remainingGrams.map { $0 == 0 } ?? (tray.remainingPercent == 0)
    }

    private static func distance(_ first: FilamentColor, _ second: FilamentColor?) -> Int {
        guard let second else { return .max }
        let red = Int(first.red) - Int(second.red)
        let green = Int(first.green) - Int(second.green)
        let blue = Int(first.blue) - Int(second.blue)
        return red * red + green * green + blue * blue
    }
}
