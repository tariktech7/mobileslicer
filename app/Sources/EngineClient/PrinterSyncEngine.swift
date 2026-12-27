import Foundation

public struct SyncBedTypes: Decodable, Sendable {
    public struct Choice: Codable, Equatable, Identifiable, Sendable {
        public let value: Int
        public let label: String
        public var id: Int { value }

        public init(value: Int, label: String) {
            self.value = value
            self.label = label
        }
    }
    public let value: Int
    public let types: [Choice]
    public let enabled: Bool
}

public struct SyncEngineProject: Sendable {
    public let project: Project
    public let printer: Preset
    public let sourceFilaments: [Presets.Filament]
    public let filaments: [SyncProjectFilament]
    public let nozzleDiameters: [Int: Double]
    public let bed: Int?
    public let bedOverride: String?
    public let singleExtruderMultiMaterial: Bool
    public let toolCount: Int
    /// 0-based filament slots actually referenced by objects or volumes on the project.
    public let usedFilamentSlots: Set<Int>

    public var excessFilaments: [Int] {
        guard !singleExtruderMultiMaterial, toolCount > 1, filaments.count > toolCount else { return [] }
        return Array(toolCount..<filaments.count)
    }

    public var excessUsedFilaments: [Int] {
        excessFilaments.filter { usedFilamentSlots.contains($0) }
    }

    public init(project: Project, printer: Preset, sourceFilaments: [Presets.Filament],
                filaments: [SyncProjectFilament], nozzleDiameters: [Int: Double],
                bed: Int?, bedOverride: String?,
                singleExtruderMultiMaterial: Bool = true, toolCount: Int = 1,
                usedFilamentSlots: Set<Int> = []) {
        self.project = project
        self.printer = printer
        self.sourceFilaments = sourceFilaments
        self.filaments = filaments
        self.nozzleDiameters = nozzleDiameters
        self.bed = bed
        self.bedOverride = bedOverride
        self.singleExtruderMultiMaterial = singleExtruderMultiMaterial
        self.toolCount = toolCount
        self.usedFilamentSlots = usedFilamentSlots
    }
}

public struct SyncProfileCatalog: Sendable {
    public let ids: SyncFilamentIDs
    public let profiles: [SyncProfile]

    public func profileNames(for reportedID: String) -> [String] {
        let keys = ids.candidates(for: reportedID)
        return profiles.filter { !$0.presetIDs.isDisjoint(with: keys) }.map(\.label).sorted()
    }
}

public enum SyncApplyError: LocalizedError, Sendable {
    case projectChanged
    case incompatiblePlate
    case partial(Int, String)

    public var errorDescription: String? {
        switch self {
        case .projectChanged: tr("Das Projekt hat sich geändert. Öffne den Abgleich erneut.")
        case .incompatiblePlate: tr("Das aktuelle Druckerprofil unterstützt die eingetragene Platte nicht.")
        case .partial(let count, let reason):
            tr("Übernahme unterbrochen. \(count) Zuordnungen sind vollständig übernommen. Teile der nächsten Zuordnung können bereits geändert sein. \(reason)")
        }
    }
}

extension EngineClient {
    private struct PlateConfig: Decodable, Sendable { let config: [String: String] }
    private struct AddedFilament: Decodable, Sendable { let presets: Presets }

    public func syncProfileCatalog() async throws -> SyncProfileCatalog {
        let available = try await listPresets(.filament)
        let resources = resourcesURL
        let lookup = Task.detached(priority: .utility) {
            let ids = try SyncFilamentIDs.load(resources: resources)
            let profiles = Self.syncProfiles(available, resources: resources, ids: ids)
            try Task.checkCancellation()
            return SyncProfileCatalog(ids: ids, profiles: profiles)
        }
        return try await withTaskCancellationHandler { try await lookup.value } onCancel: { lookup.cancel() }
    }

    private static func syncProfiles(_ available: [Preset], resources: URL, ids: SyncFilamentIDs) -> [SyncProfile] {
        struct Resource: Decodable { let name, filamentId: String? }
        let systemProfiles = available.filter { $0.compatible && $0.system && !$0.project }
        let installedNames = Set(systemProfiles.map(\.name))
        var known: [String: Set<String>] = [:]
        let files = FileManager.default.enumerator(at: resources.appendingPathComponent("profiles"),
                                                    includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let decoder = engineDecoder()
        while let url = files?.nextObject() as? URL {
            if Task.isCancelled { break }
            guard url.pathExtension == "json", url.deletingLastPathComponent().lastPathComponent == "filament",
                  installedNames.contains(url.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: url), let profile = try? decoder.decode(Resource.self, from: data),
                  let title = profile.name, let key = profile.filamentId, !key.isEmpty else { continue }
            known[title, default: []].insert(key)
        }
        return available.filter(\.compatible).map { preset in
            // Some variants inherit the ID. The mapping catalog names the system family.
            let family = preset.name.components(separatedBy: " @").first ?? preset.name
            let familyKeys = ids.filaments.filter { $0.value.name == family }.map(\.key)
            let isSystem = preset.system && !preset.project
            let keys = isSystem ? known[preset.name] ?? Set(familyKeys) : []
            return SyncProfile(name: preset.name, label: preset.label, presetIDs: keys, material: preset.filamentType)
        }
    }

    public func syncProject() async throws -> SyncEngineProject {
        let project = try await self.project()
        let presets = try await self.presets()
        let config = try await settings(.printer)
        let physicalExtruderMap: [Int]
        if case .vector(let values)? = config.values["physical_extruder_map"] ?? nil {
            physicalExtruderMap = try values.map { entry in
                guard let id = Int(entry.trimmingCharacters(in: .whitespaces)), id >= 0 else {
                    throw EngineError.invalidResponse
                }
                return id
            }
        } else {
            physicalExtruderMap = []
        }
        let diameters: [Int: Double]
        if case .vector(let values)? = config.values["nozzle_diameter"] ?? nil {
            diameters = PrinterSync.mapNozzleDiameters(values, physicalExtruderMap: physicalExtruderMap)
        } else {
            diameters = [:]
        }
        let singleExtruderMultiMaterial: Bool
        if case .scalar(let raw)? = config.values["single_extruder_multi_material"] ?? nil {
            singleExtruderMultiMaterial = raw == "1" || raw.lowercased() == "true"
        } else {
            singleExtruderMultiMaterial = true
        }
        let toolCount = max(1, presets.extruders)
        var usedSlots: Set<Int> = []
        for obj in project.objects {
            if obj.extruder > 0 { usedSlots.insert(obj.extruder - 1) }
            for vol in obj.volumes where vol.extruder > 0 { usedSlots.insert(vol.extruder - 1) }
        }
        let plate: PlateConfig = try await call("plate.get", ["plate": .integer(project.currentPlate)])
        let rawBed = plate.config["curr_bed_type"]
        let bedType = if let rawBed, rawBed != "Default", !rawBed.isEmpty {
            try await schema()["curr_bed_type"]?.enumValues?.firstIndex(of: rawBed).map { $0 + 1 }
        } else {
            presets.printer.bedType?.value
        }

        // filament_map is 1-based Orca extruder index (mapped via physical_extruder_map[v - 1]).
        // filament_nozzle_map is 0-based and counts nozzle groups, so it is not used with `- 1`.
        // In automatic modes, filament_map holds a resolved assignment only when the plate is sliced.
        let sliced = project.plates.indices.contains(project.currentPlate) && project.plates[project.currentPlate].sliced
        let mapMode = plate.config["filament_map_mode"]
        let filamentMap = plate.config["filament_map"].map(PrinterSync.filamentMap)
        let filaments = presets.filaments.enumerated().map { index, filament in
            let nozzle = PrinterSync.resolveFilamentNozzleID(
                slot: index,
                extruderCount: toolCount,
                sliced: sliced,
                filamentMapMode: mapMode,
                filamentMap: filamentMap,
                physicalExtruderMap: physicalExtruderMap,
                singleExtruderMultiMaterial: singleExtruderMultiMaterial
            )
            return SyncProjectFilament(slot: index, profileName: filament.name, material: filament.type,
                                       color: SyncColor(hex: filament.color), nozzleID: nozzle, mixed: filament.mixed == true)
        }
        return SyncEngineProject(project: project, printer: presets.printer, sourceFilaments: presets.filaments,
                                 filaments: filaments, nozzleDiameters: diameters, bed: bedType, bedOverride: rawBed,
                                 singleExtruderMultiMaterial: singleExtruderMultiMaterial, toolCount: toolCount,
                                 usedFilamentSlots: usedSlots)
    }

    @discardableResult
    public func applyInstalledBed(_ bed: Int, expected: SyncEngineProject) async throws -> Project {
        let current = try await syncProject()
        guard current.project.project == expected.project.project, current.project.currentPlate == expected.project.currentPlate,
              current.printer.name == expected.printer.name, current.bed == expected.bed else {
            throw SyncApplyError.projectChanged
        }
        guard let options = current.printer.bedType, options.types.contains(where: { $0.value == bed }) else {
            throw SyncApplyError.incompatiblePlate
        }
        if options.value != bed {
            guard options.enabled else { throw SyncApplyError.incompatiblePlate }
            let _: Presets = try await call("presets.bed_type", ["value": .integer(bed)])
        }
        if current.bedOverride != nil, current.bed != bed {
            return try await call("plate.set", ["plate": .integer(current.project.currentPlate),
                                               "config": .object(["curr_bed_type": .null])])
        }
        return try await project()
    }

    public func applyPrinterFilaments(_ rows: [PrinterSyncMatch], expected: SyncEngineProject,
                                      fillingEmptyProject: Bool = false) async throws -> Project {
        let current = try await presets()
        let model = try await project()
        guard current.filaments == expected.sourceFilaments, current.printer.name == expected.printer.name,
              model.project == expected.project.project, model.currentPlate == expected.project.currentPlate,
              model.objects.count == expected.project.objects.count else { throw SyncApplyError.projectChanged }
        let edits = rows.filter(\.canApply).sorted { $0.id < $1.id }
        guard !edits.isEmpty, Set(edits.map(\.id)).count == edits.count else { throw EngineError.invalidArgument }
        var actual = current.filaments
        var completed = 0
        do {
            for (position, row) in edits.enumerated() {
                try Task.checkCancellation()
                let slot = fillingEmptyProject ? position : row.id
                guard let name = row.profile?.id, let color = row.spool?.color,
                      slot >= 0, slot <= actual.count else { throw EngineError.invalidArgument }
                if fillingEmptyProject && (!model.objects.isEmpty || actual.contains(where: { $0.mixed == true })) {
                    throw EngineError.invalidArgument
                }
                if slot == actual.count {
                    // New slots are only offered for an empty project without mixed filaments.
                    guard model.objects.isEmpty, actual.allSatisfy({ $0.mixed != true }) else {
                        throw EngineError.invalidArgument
                    }
                    let added: AddedFilament = try await call("filaments.add")
                    actual = added.presets.filaments
                    guard slot < actual.count else { throw EngineError.invalidResponse }
                }
                guard actual[slot].mixed != true else { throw EngineError.invalidArgument }
                if actual[slot].name != name {
                    let chosen = try await selectPreset(.filament, name: name, slot: slot)
                    guard chosen.canceled != true, chosen.filaments.indices.contains(slot),
                          chosen.filaments[slot].name == name else { throw EngineError.invalidResponse }
                    actual = chosen.filaments
                }
                let colored: Presets = try await call("presets.filament_color", [
                    "slot": .integer(slot), "color": .string(color.hex)
                ])
                guard colored.filaments.indices.contains(slot),
                      SyncColor(hex: colored.filaments[slot].color) == color else { throw EngineError.invalidResponse }
                actual = colored.filaments
                completed += 1
            }
        } catch { throw SyncApplyError.partial(completed, error.localizedDescription) }
        return try await project()
    }
}
