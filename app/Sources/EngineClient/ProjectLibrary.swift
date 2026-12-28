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
    enum StoreStep: Sendable { case beforeMoveFile, beforeMoveInfo, beforeMovePicture }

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
        try await store(project, isolation: isolation, beforeStep: nil, write: write)
    }

    func store(_ project: SavedProject, isolation: isolated (any Actor)? = #isolation,
               beforeStep: ((StoreStep) throws -> Void)?,
               write: (_ file: URL, _ picture: URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let home = home(project.id), existedBefore = fm.fileExists(atPath: home.path)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let newFile = home.appendingPathComponent("new.3mf"), newPicture = home.appendingPathComponent("new.png")
        let newInfo = home.appendingPathComponent("new.json"), oldFile = home.appendingPathComponent("old.3mf")
        let target = file(project.id)
        // Also what an ended app left behind.
        func tidy() { for part in [newFile, newPicture, newInfo, oldFile] { try? fm.removeItem(at: part) } }
        tidy()
        var done = false
        defer {
            tidy()
            if !done, !existedBefore { try? fm.removeItem(at: home) }
        }

        try await write(newFile, newPicture)
        guard Self.isNonEmptyFile(newFile) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path]) }
        try JSONEncoder().encode(project).write(to: newInfo)

        // The old file keeps a second name until the details are in place. At no moment the project is without a complete 3MF.
        try beforeStep?(.beforeMoveFile)
        let replaces = fm.fileExists(atPath: target.path)
        if replaces { try fm.linkItem(at: target, to: oldFile) }
        try Self.move(newFile, to: target)
        do {
            try beforeStep?(.beforeMoveInfo)
            try Self.move(newInfo, to: home.appendingPathComponent("info.json"))
        } catch {
            if replaces { try? Self.move(oldFile, to: target) } else { try? fm.removeItem(at: target) }
            throw error
        }
        done = true

        // Without a new picture the old one stays, that is no reason to call the project unsaved.
        guard Self.isNonEmptyFile(newPicture) else { return }
        do {
            try beforeStep?(.beforeMovePicture)
            try Self.move(newPicture, to: picture(project.id))
        } catch {}
    }

    /// Only the shown name changes, the date and with it the order stay.
    public func setName(of id: UUID, to name: String) throws {
        guard var project = projects().first(where: { $0.id == id }) else { return }
        project.name = name
        try JSONEncoder().encode(project).write(to: home(id).appendingPathComponent("info.json"), options: .atomic)
    }

    public func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: home(id)) }

    private static func isNonEmptyFile(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    /// Replaces in one step, so the target is never half written.
    private static func move(_ source: URL, to target: URL) throws {
        guard rename(source.path, target.path) == 0 else {
            let code = errno
            if code == ENOSPC || code == EDQUOT {
                throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: target.path])
            }
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSFilePathErrorKey: target.path,
                NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            ])
        }
    }
}
