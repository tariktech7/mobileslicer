import Foundation

public enum SettingsMode: String, Decodable, CaseIterable, Sendable {
    case simple, advanced, expert

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self), (0...3).contains(n) {
            self = n == 0 ? .simple : n == 1 ? .advanced : .expert
        } else {
            let name = try c.decode(String.self)
            guard let mode = Self(rawValue: name == "develop" ? "expert" : name) else {
                throw EngineError.invalidResponse
            }
            self = mode
        }
    }

    public func includes(_ mode: String) -> Bool {
        switch mode {
        case "develop": false
        case "expert": self == .expert
        case "advanced": self != .simple
        default: true
        }
    }
}

public struct ProcessLayout: Decodable, Sendable {
    public struct Page: Decodable, Identifiable, Sendable {
        let german, sourceTitle: String
        public let groups: [Group]
        public var title: String { AppLanguage.current == .german ? german : sourceTitle }
        private enum CodingKeys: String, CodingKey { case german = "title", sourceTitle, groups }
        public var id: String { sourceTitle }
    }

    public struct Group: Decodable, Identifiable, Sendable {
        let german, sourceTitle: String
        public let options: [Option]
        public var title: String { AppLanguage.current == .german ? german : sourceTitle }
        private enum CodingKeys: String, CodingKey { case german = "title", sourceTitle, options }
        public var id: String { sourceTitle }
    }

    public struct Option: Decodable, Identifiable, Sendable {
        public let key: String
        public let custom: Bool
        public let index: Int?
        public let readOnly: Bool?
        public var id: String { key }
    }

    public struct Entry: Identifiable, Sendable {
        public let option: Option
        public let page, group: String
        public var id: String { option.key }
        public var path: String { page + " › " + group }

        public init(option: Option, page: String, group: String) {
            self.option = option
            self.page = page
            self.group = group
        }
    }

    public let pages: [Page]

    public static func bundled() throws -> Self {
        guard let url = Bundle.module.url(forResource: "ProcessLayout", withExtension: "json") else {
            throw EngineError.invalidResponse
        }
        let layout = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let keys = layout.entries.map(\.id)
        guard !keys.isEmpty, Set(keys).count == keys.count else {
            throw EngineError.invalidResponse
        }
        return layout
    }

    public var entries: [Entry] {
        pages.flatMap { page in
            page.groups.flatMap { group in
                group.options.map { Entry(option: $0, page: page.title, group: group.title) }
            }
        }
    }

    public func search(_ query: String, in schema: [String: SettingDefinition]) -> [Entry] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            let field = schema[entry.id]
            let text = [entry.id, entry.path, field?.label, field?.fullLabel, field?.tooltip,
                        ProcessFavorites.names[entry.id]].compactMap { $0 }.joined(separator: " ")
            return words.allSatisfy {
                text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}

public struct ProcessFavorites: Equatable, Sendable {
    private static let preferenceKey = "processSettings.favorites"
    public static let initial = [
        "layer_height", "wall_loops", "top_shell_layers", "bottom_shell_layers", "sparse_infill_density",
        "sparse_infill_pattern", "enable_support", "support_type", "brim_type", "seam_position"
    ]
    public static let names = [
        "layer_height": tr("Schichthöhe"), "wall_loops": tr("Wände"), "top_shell_layers": tr("Deckschichten"),
        "bottom_shell_layers": tr("Bodenschichten"), "sparse_infill_density": tr("Füllung"),
        "sparse_infill_pattern": tr("Füllmuster"), "enable_support": tr("Stützen"), "support_type": tr("Stützentyp"),
        "brim_type": tr("Haftung"), "seam_position": tr("Naht")
    ]
    public private(set) var keys: [String]

    public init(keys: [String] = Self.initial) {
        var seen = Set<String>()
        self.keys = keys.filter { seen.insert($0).inserted }
    }

    public init(defaults: UserDefaults) {
        self.init(keys: defaults.stringArray(forKey: Self.preferenceKey) ?? Self.initial)
    }

    public func save(in defaults: UserDefaults) {
        defaults.set(keys, forKey: Self.preferenceKey)
    }

    public mutating func toggle(_ key: String) {
        if let i = keys.firstIndex(of: key) { keys.remove(at: i) }
        else { keys.append(key) }
    }

    public mutating func move(_ key: String, by offset: Int, visible: Set<String>? = nil) {
        let slots = keys.indices.filter { visible?.contains(keys[$0]) != false }
        guard let i = slots.firstIndex(where: { keys[$0] == key }),
              slots.indices.contains(i + offset) else { return }
        keys.swapAt(slots[i], slots[i + offset])
    }
}
