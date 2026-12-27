import Foundation

public struct ProcessSetting: Identifiable, Sendable {
    public struct Choice: Identifiable, Sendable {
        public let id, label: String
    }

    public let entry: ProcessLayout.Entry
    public let definition: SettingDefinition
    public let value: SettingValue?
    public let enabled, changed: Bool
    public let title: String
    public let choices: [Choice]
    public var id: String { entry.id }
    private let enabledElements, visibleElements: [String: Bool]

    public init?(entry: ProcessLayout.Entry, settings: Settings, schema: [String: SettingDefinition],
                 applyingMode: Bool) {
        let key = entry.id
        guard let def = schema[key], settings.values.keys.contains(key),
              settings.visible[key] != false,
              !applyingMode || settings.mode.includes(def.mode) else { return nil }
        let index = entry.option.index
        let indexed = index.map { key + "#" + String($0) }
        if let indexed, settings.visible[indexed] == false { return nil }
        definition = def
        self.entry = entry
        enabledElements = settings.enabled
        visibleElements = settings.visible
        if let index, case .vector(let values)? = settings.values[key] ?? nil, values.indices.contains(index) {
            value = .scalar(values[index])
        } else {
            value = settings.values[key] ?? nil
        }
        enabled = settings.enabled[key] != false && indexed.flatMap { settings.enabled[$0] } != false
            && def.readonly != true && entry.option.readOnly != true && !entry.option.custom
        changed = settings.item == nil ? settings.isChanged(key, index: index) : settings.sysDiff.contains(key)
        let label = settings.labels[key] ?? def.label
        title = !label.isEmpty ? label : def.fullLabel.isEmpty ? key : def.fullLabel
        choices = (def.enumValues ?? []).enumerated().compactMap { index, value in
            guard settings.enums?[key]?.contains(value) != false else { return nil }
            let labels = def.enumLabels ?? []
            return Choice(id: value, label: labels.indices.contains(index) ? labels[index] : value)
        }
    }

    public var scalar: String? {
        if case .scalar(let scalar) = value { return scalar }
        return nil
    }

    public func elementVisible(_ index: Int) -> Bool { visibleElements[id + "#" + String(index)] != false }

    public func elementEnabled(_ index: Int) -> Bool {
        enabled && elementVisible(index) && enabledElements[id + "#" + String(index)] != false
    }

    public var boolean: Bool? {
        guard definition.type == .bool, let scalar else { return nil }
        switch scalar {
        case "1", "true": return true
        case "0", "false": return false
        default: return nil
        }
    }

    /// "mm o. %" describes what may be entered. A number without % is in the first unit.
    public var unit: String {
        definition.type == .percent || definition.type == .percents ? "%"
            : definition.sidetext.components(separatedBy: " ").first ?? definition.sidetext
    }

    public var display: String {
        if let boolean { return boolean ? tr("An") : tr("Aus") }
        if let scalar {
            if let choice = choices.first(where: { $0.id == scalar }) { return choice.label }
            guard definition.type.isNumeric else { return scalar.isEmpty ? tr("Leer") : scalar }
            return number(scalar)
        }
        if case .vector(let values) = value {
            // One value per nozzle and speed. Usually they are all the same.
            guard let first = values.first else { return tr("Leer") }
            if Set(values).count == 1 {
                if definition.type == .bools { return ["1", "true"].contains(first) ? tr("An") : tr("Aus") }
                if definition.type.isNumeric, choices.isEmpty { return number(first) }
            }
            return values.count == 1 ? first : tr("\(values.count) Werte")
        }
        return tr("Kein Wert")
    }

    private func number(_ text: String) -> String {
        let number = text.replacingOccurrences(of: ".", with: AppLanguage.current.decimalSeparator)
        return Double(text) == nil || unit.isEmpty ? number : "\(number) \(unit)"
    }
}

extension SettingDefinition.Kind {
    public var isNumeric: Bool {
        switch self {
        case .int, .float, .percent, .floatOrPercent, .ints, .floats, .percents, .floatsOrPercents: true
        default: false
        }
    }
}

public enum ProcessValueInput {
    public static func scalar(_ text: String, definition: SettingDefinition, choices: [ProcessSetting.Choice]) throws -> String {
        guard definition.type.isNumeric else {
            if definition.type == .enumeration || definition.type == .enums {
                guard choices.contains(where: { $0.id == text }) else { throw EngineError.invalidArgument }
            }
            return text
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        if definition.nullable == true && trimmed == "nil" { return trimmed }
        let hasPercent = trimmed.hasSuffix("%")
        let isPercent = definition.type == .percent || definition.type == .percents
        let allowsPercent = isPercent || definition.type == .floatOrPercent || definition.type == .floatsOrPercents
        let digits = hasPercent ? trimmed.dropLast().trimmingCharacters(in: .whitespaces) : trimmed
        let integer = definition.type == .int || definition.type == .ints
        let maximum = !hasPercent && allowsPercent && !isPercent ? definition.maxLiteral ?? definition.max : definition.max
        guard !hasPercent || allowsPercent,
              let value = Double(digits), value.isFinite,
              !integer || Int(digits) != nil,
              definition.min.map({ value >= $0 }) != false,
              maximum.map({ value <= $0 }) != false else { throw EngineError.invalidArgument }
        return isPercent || hasPercent ? digits + "%" : digits
    }

    // Nominal sum of line widths. When Orca must choose the width automatically,
    // or a per-object override applies, the UI only shows the wall count.
    public static func wallThickness(settings: Settings, nozzle: Double?) -> Double? {
        func scalar(_ key: String) -> String? {
            guard case .scalar(let text)? = settings.values[key] ?? nil else { return nil }
            return text
        }
        func width(_ key: String) -> Double? {
            guard var text = scalar(key) else { return nil }
            if Double(text) == 0 { text = scalar("line_width") ?? "" }
            let percent = text.hasSuffix("%")
            guard let raw = Double(percent ? String(text.dropLast()) : text), raw.isFinite, raw > 0 else { return nil }
            if percent {
                guard let nozzle, nozzle.isFinite, nozzle > 0 else { return nil }
                return raw / 100 * nozzle
            }
            return raw
        }
        guard let text = scalar("wall_loops"), let count = Int(text), count > 0,
              let outer = width("outer_wall_line_width") else { return nil }
        if count == 1 { return outer }
        guard let inner = width("inner_wall_line_width") else { return nil }
        return outer + Double(count - 1) * inner
    }
}
