#if os(iOS)
import EngineClient
import UIKit

/// A hint of the slicer about the sliced plate.
struct SliceHint: Equatable, Identifiable {
    let plate: Int
    let text: String
    let needsSupport: Bool
    var id: String { text }
}

/// Keeps every project by itself: a few seconds after a change, before slicing, before another file opens and when the
/// app goes to the background.
@Observable @MainActor
final class ProjectStore {
    private(set) var projects: [SavedProject] = []
    fileprivate(set) var saving = false
    fileprivate var unsaved = false
    fileprivate var editRevision: UInt64 = 0
    fileprivate var timer: Task<Void, Never>?
    fileprivate var lastDuration = Duration.zero
    fileprivate var reported = false
    fileprivate var backgroundTask = UIBackgroundTaskIdentifier.invalid
    let library: ProjectLibrary?

    init() {
        library = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            .map { ProjectLibrary(folder: $0.appendingPathComponent("MobileSlicer/Projects", isDirectory: true)) }
        refresh()
    }

    func refresh() { projects = library?.projects() ?? [] }
}

@MainActor
extension Workspace {
    /// Call after every change of the project or its settings.
    func projectEdited() {
        store.unsaved = true
        store.editRevision &+= 1
        store.timer?.cancel()
        // Large projects take longer to write, so they are written less often.
        let pause = max(.seconds(3), store.lastDuration * 8)
        store.timer = Task { [weak self] in
            while true {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self else { return }
                // Not while something else is running. An open tool can still be taken back.
                if self.slicing || self.loading || self.editor.busy || self.writingPrinterSettings || self.editor.transform != nil { continue }
                // Its own task, because the next change cancels this one.
                Task { await self.saveNow() }
                return
            }
        }
    }

    /// Writes the open project if it has changes. Waits for a running save.
    func saveNow(beforeReplacing: Bool = false, allowPictures: Bool = true) async {
        while store.saving { try? await Task.sleep(for: .milliseconds(50)) }
        // Scene changes and a queued timer can arrive while project.load is replacing the core's document.
        guard !loading || beforeReplacing, store.unsaved, calibrationDocument != syncDocumentID,
              let engine, let library = store.library, let project,
              project.shouldAutosave(alreadySaved: store.projects.contains { $0.id == syncDocumentID }) else { return }
        store.timer?.cancel()
        store.saving = true
        let savedRevision = store.editRevision
        let saved = SavedProject(id: syncDocumentID, name: suggestedFileName, printer: profileModel, plates: project.plates.count)
        let pictures = allowPictures && UIApplication.shared.applicationState == .active
        let clock = ContinuousClock(), start = clock.now
        defer {
            store.lastDuration = clock.now - start
            store.saving = false
        }
        do {
            try await library.store(saved) { file, picture in
                try await engine.saveCopy(to: file, pictures: pictures)
                if pictures && !project.objects.isEmpty { _ = try? await engine.writePicture(of: file, to: picture) }
            }
            if project.objects.isEmpty { try? FileManager.default.removeItem(at: library.picture(saved.id)) }
            _ = try? await engine.markSaved()
            if store.editRevision == savedRevision { store.unsaved = false }
            store.reported = false
            store.refresh()
        } catch {
            store.unsaved = true
            if !store.reported {
                problem = Self.isOutOfSpace(error, at: library.file(saved.id).deletingLastPathComponent().deletingLastPathComponent())
                    ? tr("Nicht genug Speicherplatz, um das Projekt zu sichern. Gib Speicher frei, damit keine Änderungen verloren gehen.")
                    : tr("Das Projekt konnte nicht automatisch gesichert werden: \(error.localizedDescription)")
            }
            store.reported = true
        }
    }

    /// The core only says that writing failed, so the free space counts too.
    private static func isOutOfSpace(_ error: any Error, at folder: URL) -> Bool {
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return true }
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return (free ?? .max) < 50_000_000
    }

    private func endBackgroundSaveTask() {
        guard store.backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(store.backgroundTask)
        store.backgroundTask = .invalid
    }

    /// iOS may end the app any time after it left the screen.
    func saveForBackground() {
        guard store.unsaved || store.saving, !slicing else { return }
        endBackgroundSaveTask()
        store.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Projekt sichern") { [weak self] in
            self?.endBackgroundSaveTask()
        }
        let taskID = store.backgroundTask
        Task { [weak self] in
            defer {
                if let self, self.store.backgroundTask == taskID { self.endBackgroundSaveTask() }
            }
            await self?.saveNow(allowPictures: false)
        }
    }

    func resume(_ saved: SavedProject) async {
        if saved.id == syncDocumentID, project != nil { area = .edit; return }
        guard let library = store.library else { return }
        await open(library.file(saved.id), as: saved)
    }

    /// Switch all document-specific state together before awaiting the new profile.
    func installDocument(_ current: Project?, name: String? = nil, id: UUID = UUID()) async {
        store.timer?.cancel()
        store.unsaved = false
        store.reported = false
        syncDocumentID = id
        fileName = name
        chosenFileName = nil
        if name == nil {
            chosenFileName = (id, FileNaming.unused(tr("Neues Projekt"), among: store.projects.map(\.name)))
        }
        printerReview = nil
        acceptedReview = nil
        pendingPrinterAction = nil
        resumeSlicing = false
        recheckSlice = false
        project = current
        lastSlice = nil
        sliceHints = []
        editor.preview = nil
        editor.slices = PlateSlices()
        settings.projectChanged()
        profileModel = nil
        renderToken &+= 1
        await refreshProfileModel()
    }

    /// An empty plate. The project before it is saved first and stays in the list.
    func startNewProject() async {
        guard await readyForFile(), let engine else { return }
        loading = true
        defer { loading = false }
        editor.transform = nil
        await closeEditorGizmo()
        await saveNow(beforeReplacing: true)
        // Only when saving failed Orca has to ask.
        let alreadySaved = store.projects.contains { $0.id == syncDocumentID }
        let mustAsk = store.unsaved && project?.shouldAutosave(alreadySaved: alreadySaved) == true && calibrationDocument != syncDocumentID
        do {
            let empty = try await (mustAsk ? engine.newProject() : engine.discardProject())
            guard empty.canceled != true else { return }
            await installDocument(empty)
            area = .edit
        } catch { problem = error.localizedDescription }
    }

    func rename(_ saved: SavedProject, to text: String) async {
        let name = FileNaming.clean(text, fallback: saved.name)
        while store.saving { try? await Task.sleep(for: .milliseconds(50)) }
        if saved.id == syncDocumentID { chosenFileName = (saved.id, name) }
        do { try store.library?.setName(of: saved.id, to: name) } catch { problem = error.localizedDescription }
        store.refresh()
    }

    func delete(_ saved: SavedProject) {
        do { try store.library?.delete(saved.id) } catch { problem = error.localizedDescription }
        store.refresh()
    }

    /// A file from another app. It must never push the open project aside without asking.
    func receive(_ url: URL) async {
        guard ModelFormat(file: url) != nil, await readyForFile(), project?.objects.isEmpty == false,
              project?.onlyGcode != true else { await open(url); return }
        editor.panel = nil
        await dialogs.untilNoSheet()
        receivedFile = url
    }

    /// Turns supports on and slices again.
    func addSupports() async {
        guard editingAvailable, let engine else { return }
        do {
            _ = try await engine.set(.process, key: "enable_support", value: .scalar("1"))
        } catch { problem = error.localizedDescription; return }
        settings.projectChanged()
        await settingsChanged()
        await startSlice()
    }
}
#endif
