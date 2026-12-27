#if os(iOS)
import Foundation
import Observation
import EngineClient

@Observable @MainActor
final class SettingsStore {
    let engine: EngineClient?
    private let defaults: UserDefaults

    private(set) var favorites: ProcessFavorites
    private(set) var layout: ProcessLayout?
    private(set) var schema: [String: SettingDefinition] = [:]
    private(set) var global: Settings?
    private(set) var overrides: Settings?
    private(set) var presets: Presets?
    private(set) var busy = false
    private(set) var contentRevision = 0
    /// Changes when the shown values are outdated. The visible settings view then loads them again.
    private(set) var reload = 0
    var scope: Selection?
    var problem: String?

    var current: Settings? { scope == nil ? global : overrides }

    func projectChanged() {
        scope = nil
        global = nil
        overrides = nil
        presets = nil
        problem = nil
        reload &+= 1
    }

    init(engine: EngineClient?, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        favorites = ProcessFavorites(defaults: defaults)
    }

    func toggleFavorite(_ key: String) {
        favorites.toggle(key)
        favorites.save(in: defaults)
    }

    func moveFavorite(_ key: String, by offset: Int, visible: Set<String>) {
        favorites.move(key, by: offset, visible: visible)
        favorites.save(in: defaults)
    }

    func load(force: Bool = false) async {
        guard let engine else { return }
        // Skipping the load while something else runs would leave the view waiting forever.
        while busy {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard force || global == nil else { return }
        busy = true
        problem = nil
        let started = reload
        defer {
            busy = false
            // The project changed meanwhile: these values belong to the old one.
            if started != reload { global = nil; reload &+= 1 }
        }
        do {
            if layout == nil { layout = try ProcessLayout.bundled() }
            if schema.isEmpty { schema = try await engine.schema() }
            try await refresh(engine)
        } catch is CancellationError {
            // The view went away. It loads again when it is back.
        } catch { problem = error.localizedDescription }
    }

    private func refresh(_ engine: EngineClient) async throws {
        let config = try await engine.settings(.process)
        let profiles = try await engine.presets()
        let object = if let scope { try await engine.objectSettings(scope) } else { nil as Settings? }
        global = config
        presets = profiles
        overrides = object
    }

    func chooseScope(_ selection: Selection?) async {
        guard let engine, !busy, scope != selection else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let item = if let selection { try await engine.objectSettings(selection) } else { nil as Settings? }
            overrides = item
            scope = selection
        } catch { problem = error.localizedDescription }
    }

    func selectPreset(_ kind: PresetKind, name: String, slot: Int?) async throws {
        guard let engine, !busy else { throw EngineError.unavailable }
        busy = true
        if kind == .process { EngineDialogCenter.chosenProcess.withLock { $0 = name } }
        defer { busy = false; EngineDialogCenter.chosenProcess.withLock { $0 = nil } }
        let result = try await engine.selectPreset(kind, name: name, slot: slot)
        if result.canceled == true { throw CancellationError() }
        contentRevision &+= 1
        // The printer can also change the compatible filament and process presets.
        presets = result
        do { try await refresh(engine) } catch {
            projectChanged()
            throw error
        }
    }

    /// The process has edits that are not saved in a profile yet.
    var processChanged: Bool { global?.dirty.isEmpty == false }
    var ownProcess: Bool { presets?.print.own == true }

    /// The values stay as they are, so a sliced plate stays valid.
    func saveProcess(name: String) async throws {
        guard let engine, !busy else { throw EngineError.unavailable }
        busy = true
        defer { busy = false }
        presets = try await engine.savePreset(.process, name: name)
        problem = nil
        try await refresh(engine)
    }

    func deleteOwnProcess() async throws {
        guard let engine, !busy, ownProcess else { throw EngineError.unavailable }
        busy = true
        defer { busy = false }
        let result = try await engine.deleteSelectedPreset(.process)
        if result.canceled == true { throw EngineError.core(tr("Das Profil konnte nicht gelöscht werden.")) }
        contentRevision &+= 1
        try await refresh(engine)
    }

    func setMode(_ mode: SettingsMode) async {
        guard let engine, !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await engine.setSettingsMode(mode)
            try await refresh(engine)
        } catch { problem = error.localizedDescription }
    }

    func write(_ setting: ProcessSetting, value: SettingValue) async throws {
        guard let engine, !busy, setting.enabled else { throw EngineError.invalidArgument }
        busy = true
        defer { busy = false }
        if let scope {
            overrides = try await engine.setObjectSetting(scope, key: setting.id, value: value,
                                                          index: setting.entry.option.index)
        } else {
            global = try await engine.set(.process, key: setting.id, value: value,
                                          index: setting.entry.option.index)
        }
        contentRevision &+= 1
    }

    func reset(_ setting: ProcessSetting) async throws {
        guard let engine, !busy, setting.enabled else { throw EngineError.invalidArgument }
        busy = true
        defer { busy = false }
        if let scope {
            overrides = try await engine.resetObjectSetting(scope, key: setting.id)
        } else {
            global = try await engine.reset(.process, key: setting.id)
        }
        contentRevision &+= 1
    }

    func field(_ entry: ProcessLayout.Entry, applyingMode: Bool = false) -> ProcessSetting? {
        current.flatMap { ProcessSetting(entry: entry, settings: $0, schema: schema, applyingMode: applyingMode) }
    }

    var wallThickness: Double? {
        guard let current else { return nil }
        return ProcessValueInput.wallThickness(settings: current,
                                               nozzle: presets?.extruders == 1 ? presets?.printer.nozzleDiameter : nil)
    }

    func presetDetail(_ kind: PresetKind) -> String? {
        guard let presets else { return nil }
        switch kind {
        case .printer:
            // Most profiles already carry the nozzle in their name.
            guard let diameter = presets.printer.nozzleDiameter, !presets.printer.label.contains("nozzle") else { return presets.printer.label }
            return presets.printer.label + " · " + diameter.formatted(.number.locale(AppLanguage.current.locale)) + " mm"
        case .filament:
            return presets.filaments.isEmpty ? presets.filament.label : presets.filaments.map(\.label).joined(separator: ", ")
        case .process: return presets.print.label
        }
    }
}
#endif
