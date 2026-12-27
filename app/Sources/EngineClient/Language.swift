import Foundation

/// English unless the user chose German. Fixed for one run of the app, because the engine loads its texts only at the start.
public enum AppLanguage: String, CaseIterable, Sendable {
    case english = "en", german = "de"

    public static let preferenceKey = "language"
    public static let current = AppLanguage(rawValue: UserDefaults.standard.string(forKey: preferenceKey) ?? "") ?? .english

    public var name: String { self == .german ? "Deutsch" : "English" }
    public var locale: Locale { Locale(identifier: self == .german ? "de_DE" : "en_US") }
    public var decimalSeparator: String { self == .german ? "," : "." }

    /// German text to English text, "%@" stands for an inserted value.
    static let translations: [String: String] = {
        guard let url = Bundle.module.url(forResource: "English", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()
}

/// A German text with its inserted values kept apart, so that the text can be looked up.
public struct Phrase: ExpressibleByStringInterpolation {
    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var values: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation(_ value: some CustomStringConvertible) {
            key += "%@"
            values.append(value.description)
        }
    }

    let key: String
    let values: [String]

    public init(stringLiteral value: String) { (key, values) = (value, []) }
    public init(stringInterpolation: StringInterpolation) { (key, values) = (stringInterpolation.key, stringInterpolation.values) }

    func text(in language: AppLanguage) -> String {
        let pieces = (language == .german ? key : AppLanguage.translations[key] ?? key).components(separatedBy: "%@")
        var result = pieces[0]
        for (index, piece) in pieces.dropFirst().enumerated() { result += (index < values.count ? values[index] : "%@") + piece }
        return result
    }
}

/// The text in the language of the app. The German text in the code is the key for `Resources/English.json`.
public func tr(_ phrase: Phrase) -> String { phrase.text(in: .current) }

/// The same for a text that is only known at run time, such as the name of a tab.
public func tr(name: String) -> String { AppLanguage.current == .german ? name : AppLanguage.translations[name] ?? name }

public enum LicenseFile {
    /// The AGPL has to come with the app itself, a link is not enough.
    public static var text: String {
        guard let url = Bundle.module.url(forResource: "LICENSE", withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}
