import Foundation

public struct ToolpathPreview: Decodable, Sendable {
    public struct Legend: Decodable, Sendable {
        public struct ViewType: Decodable, Identifiable, Sendable { public let id: Int; public let name: String }
        public struct Section: Decodable, Sendable {
            public struct Row: Decodable, Sendable {
                public let color: [Int]?
                public let cols: [String]
                public let toggle: [String: Int]?
                public let visible: Bool?
            }
            public let headers: [String]?
            public let title, button: String?
            public let timeMode: Int?
            public let pairs: [[String]]?
            public let rows: [Row]?
        }
        public let viewTypes: [ViewType]
        public let sections: [Section]

        /// The value of every colour, highest first. Views like filament or line type have a table instead.
        public var scale: (title: String, rows: [Section.Row])? {
            for (index, section) in sections.enumerated().dropFirst() {
                guard let title = sections[index - 1].title, let rows = section.rows, !rows.isEmpty,
                      rows.allSatisfy({ $0.toggle == nil && ($0.color?.count ?? 0) >= 3 }) else { continue }
                return (title, rows)
            }
            return nil
        }
    }

    public let loaded: Bool
    public let plate: Int?
    public let layers: [Double]?
    public let layerRange, viewRange, fullRange: [Int]?
    public let viewType: Int?
    public let time: Double?
    public let legend: Legend?

    public static func decode(_ data: Data) throws -> Self { try engineDecoder().decode(Self.self, from: data) }
}

public enum ViewportAction: Sendable {
    case orientation(String), wholePlate
    case layers(ClosedRange<Int>), moves(ClosedRange<Int>), colorMode(Int)
    case role(Int), option(Int), timeMode(Int)

    public func previewJSON() throws -> String? {
        let options: [String: JSONValue] = switch self {
        case .orientation, .wholePlate: [:]
        case .layers(let range): ["layer_range": .array([.integer(range.lowerBound), .integer(range.upperBound)])]
        case .moves(let range): ["view_range": .array([.integer(range.lowerBound), .integer(range.upperBound)])]
        case .colorMode(let id): ["view_type": .integer(id)]
        case .role(let id): ["toggle_role": .integer(id)]
        case .option(let id): ["toggle_option": .integer(id)]
        case .timeMode(let id): ["time_mode": .integer(id)]
        }
        return options.isEmpty ? nil : String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
    }
}

public struct ViewportCommand: Identifiable, Sendable {
    public let id = UUID()
    public let action: ViewportAction
    public init(_ action: ViewportAction) { self.action = action }
}
