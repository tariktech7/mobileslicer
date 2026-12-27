import Foundation

public enum FileNaming {
    /// „Neues Projekt“, „Neues Projekt 2“ and so on, whatever is still free.
    public static func unused(_ name: String, among taken: [String]) -> String {
        guard taken.contains(name) else { return name }
        return name + " \((2...).first { !taken.contains("\(name) \($0)") }!)"
    }

    /// A name the user typed, usable on the phone, in a share sheet and on the printer's USB stick (FAT).
    /// Returns it without extension; an unusable name becomes `fallback`.
    public static func clean(_ text: String, fallback: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for ending in [".gcode.3mf", ".3mf", ".gcode"] where name.lowercased().hasSuffix(ending) {
            name = String(name.dropLast(ending.count))
            break
        }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        name = name.components(separatedBy: forbidden).joined(separator: "-")
        while name.utf8.count > 120 { name.removeLast() }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return name.isEmpty ? fallback : name
    }
}
