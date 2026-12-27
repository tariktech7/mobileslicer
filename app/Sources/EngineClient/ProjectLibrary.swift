import Foundation

/// A project the app keeps by itself, so that nothing is lost when iOS ends the app.
public struct SavedProject: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var printer: String?
    public var plates: Int
    public var changed: Date

    public init(id: UUID, name: String, printer: String?, plates: Int, changed: Date = Date()) {
        self.id = id; self.name = name; self.printer = printer; self.plates = plates; self.changed = changed
    }
}

/// One folder per project with the 3MF, its picture and the details for the list. Only relative names are stored, because
/// iOS moves the app's folder with every update.
public struct ProjectLibrary: Sendable {
    let folder: URL

    public init(folder: URL) { self.folder = folder }

    private func home(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func file(_ id: UUID) -> URL { home(id).appendingPathComponent("project.3mf") }
    public func picture(_ id: UUID) -> URL { home(id).appendingPathComponent("picture.png") }

    /// Newest first. A folder without a complete project is left out.
    public func projects() -> [SavedProject] {
        let homes = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return homes.compactMap { home in
            guard let data = try? Data(contentsOf: home.appendingPathComponent("info.json")),
                  let project = try? JSONDecoder().decode(SavedProject.self, from: data),
                  project.id.uuidString == home.lastPathComponent,
                  FileManager.default.fileExists(atPath: file(project.id).path) else { return nil }
            return project
        }.sorted { $0.changed > $1.changed }
    }

    /// `write` puts the new 3MF and its picture at the given places. The last good version is replaced only after that worked.
    public func store(_ project: SavedProject, isolation: isolated (any Actor)? = #isolation,
                      write: (_ file: URL, _ picture: URL) async throws -> Void) async throws {
        let home = home(project.id)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let newFile = home.appendingPathComponent("new.3mf"), newPicture = home.appendingPathComponent("new.png")
        defer {
            try? FileManager.default.removeItem(at: newFile)
            try? FileManager.default.removeItem(at: newPicture)
        }
        try await write(newFile, newPicture)
        try Self.move(newFile, to: file(project.id))
        try? Self.move(newPicture, to: picture(project.id))
        try JSONEncoder().encode(project).write(to: home.appendingPathComponent("info.json"), options: .atomic)
    }

    /// Only the shown name changes, the date and with it the order stay.
    public func setName(of id: UUID, to name: String) throws {
        guard var project = projects().first(where: { $0.id == id }) else { return }
        project.name = name
        try JSONEncoder().encode(project).write(to: home(id).appendingPathComponent("info.json"), options: .atomic)
    }

    public func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: home(id)) }

    /// Replaces in one step, so the target is never half written.
    private static func move(_ source: URL, to target: URL) throws {
        guard rename(source.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
    }
}
