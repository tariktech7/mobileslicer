#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import EngineClient
import PrinterKit

@main @MainActor
struct MobileSlicer: App {
    var body: some Scene {
        WindowGroup { WorkspaceView() }
    }
}

enum Area: String, CaseIterable {
    case projects = "Projekte", edit = "Bearbeiten", settings = "Einstellungen"
    case preview = "Vorschau", printer = "Drucker"

    var icon: String {
        switch self {
        case .projects: "folder"
        case .edit: "cube"
        case .settings: "slider.horizontal.3"
        case .preview: "square.3.layers.3d"
        case .printer: "printer"
        }
    }
}

private enum Appearance: String, CaseIterable {
    case system = "System", light = "Hell", dark = "Dunkel"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@Observable @MainActor
final class Workspace {
    var area = Area.projects
    var sidebar = true
    var panel = "Prozess"
    var choosing = false
    var loading = false
    var fileName: String?
    var problem: String?
    var project: Project? {
        didSet {
            // The settings of a single object are addressed by its position. After adding or deleting objects the position
            // can belong to another object, and a change would go to the wrong one.
            if settings.scope != nil, oldValue?.objects.map(\.name) != project?.objects.map(\.name) { settings.projectChanged() }
        }
    }
    let printerSync = PrinterSyncStore()
    var printerReview: PrinterSyncReview?
    var pendingPrinterAction: PrinterSyncReview.Purpose?
    /// "Slicen" was tapped and the user is fixing something on the way there.
    var resumeSlicing = false
    var recheckSlice = false
    var syncDocumentID = UUID()
    var checkingPrinter = false
    var writingPrinterSettings = false
    var profileModel: String?
    var settingUpPrinter: String?
    var choosingPrinterModel = false
    var matchingPrinter = false
    var printerProfileOutdated = false
    var chosenModel: String?
    var engine: EngineClient?
    let editor = EditorState()
    let store = ProjectStore()
    /// A calibration test. A 3MF does not hold its values, so it would print wrong after opening again and is not kept.
    var calibrationDocument: UUID?
    /// A file from another app that waits for the answer: into the open project or as one of its own?
    var receivedFile: URL?
    var sliceHints: [SliceHint] = []

    // Kern-Start, Slicing, Vorschau & Export (Auftrag 11)
    let dialogs = EngineDialogCenter()
    var booting = false
    var bootMessage = ""
    var slicing = false
    var slicePercent = 0
    var sliceStatus = ""
    var lastSlice: SliceResult?
    /// A setting was changed while the plate was being sliced, so the result is already outdated.
    var changedWhileSlicing = false
    var renderToken = 0
    var shareURL: URL?
    var showShare = false
    var showSend = false
    /// The alert asking for a file name is open for this export.
    var namingFile: FileExport?
    var chosenFileName: (document: UUID, name: String)?
    var acceptedReview: PrinterSyncReview?
    var settings: SettingsStore

    init(engine: EngineClient? = nil) {
        self.engine = engine
        settings = SettingsStore(engine: engine)
        dialogs.onNotice = { [weak self] text in
            self?.problem = text
        }
    }

    func startEngineIfAvailable() async {
        guard engine == nil, !booting,
              let transport = OrcaCoreFactory.makeTransport(),
              let resources = OrcaCoreFactory.bundledResourcesURL() else { return }
        booting = true
        let dataURL: URL
        do {
            dataURL = try OrcaCoreFactory.dataDirectoryURL()
        } catch {
            booting = false
            problem = error.localizedDescription
            return
        }
        let firstRun = OrcaCoreFactory.isFirstRun(dataURL: dataURL)
        bootMessage = firstRun ? tr("Profile werden beim ersten Start vorbereitet …") : tr("Engine wird gestartet …")
        let host = EngineHost(
            event: { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handle(event)
                }
            },
            ask: { [dialogs] question in
                dialogs.askBlocking(question)
            }
        )
        do {
            let client = try await EngineClient(
                transport: transport,
                resources: resources,
                data: dataURL,
                language: AppLanguage.current.rawValue,
                host: host
            )
            engine = client
            settings = SettingsStore(engine: client)
            booting = false
            bootMessage = ""
            if let loaded = try? await client.project() {
                project = loaded
                renderToken &+= 1
            }
        } catch {
            booting = false
            bootMessage = ""
            problem = error.localizedDescription
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .callAfter:
            if let engine { Task { try? await engine.drainCallbacks() } }
        case .projectSaved(let ok):
            dialogs.projectSaved(ok)
        case .project(let updated):
            // Opening can emit intermediate states before the core reports an error or cancellation.
            guard !loading else { return }
            project = updated
            renderToken &+= 1
        case .progress(let percent, let text):
            bootMessage = percent > 0 ? "\(text) (\(percent) %)" : text
        case .sliceStarted:
            slicing = true
            slicePercent = 0
            sliceHints = []
            sliceStatus = tr("Slicen …")
        case .sliceProgress(_, let percent, let text):
            slicing = true
            slicePercent = percent
            sliceStatus = text
        case .sliceWarning(let plate, let text, let needsSupport):
            addHint(SliceHint(plate: plate, text: text, needsSupport: needsSupport))
        case .sliceDone(let result):
            guard !changedWhileSlicing else { break }
            editor.slices.finished(result.plate)
            lastSlice = result
            for text in result.warnings ?? [] { addHint(SliceHint(plate: result.plate, text: text, needsSupport: false)) }
            if result.conflict?.isEmpty == false {
                addHint(SliceHint(plate: result.plate, text: tr("Zwei Objekte kommen sich beim Drucken in die Quere. Rücke sie auseinander."), needsSupport: false))
            }
            slicePercent = 100
            sliceStatus = tr("Fertig")
            renderToken &+= 1
        case .sliceError(_, let text), .sliceEmpty(_, let text):
            problem = text
            slicing = false
        case .sliceCanceled:
            slicing = false
            sliceStatus = tr("Abgebrochen")
        case .sliceFinished:
            slicing = false
            if let engine {
                let document = syncDocumentID
                Task {
                    guard let updated = try? await engine.project(), document == syncDocumentID, !loading else { return }
                    project = updated
                    renderToken &+= 1
                }
            }
        case .other(let kind, let data) where kind == "preview":
            guard !loading else { return }
            editor.preview = try? ToolpathPreview.decode(data)
        case .other(let kind, let data) where kind == "preview_error":
            let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String
            problem = tr("Die Vorschau kann nicht gezeichnet werden: \(text ?? tr("unbekannter Fehler"))")
        case .presets, .other:
            break
        }
    }

    private func addHint(_ hint: SliceHint) {
        guard !hint.text.isEmpty, !sliceHints.contains(where: { $0.plate == hint.plate && $0.text == hint.text }) else { return }
        sliceHints.append(hint)
    }

    /// Files from the picker. In the editor they join the open project, otherwise the first one is opened.
    func importChosen(_ urls: [URL]) async {
        guard let first = urls.first else {
            problem = tr("Es wurde keine Datei übergeben. Bitte noch einmal auswählen.")
            return
        }
        if area == .edit, project?.objects.isEmpty == false {
            await importAdditionalModels(urls)
        } else if await open(first), area == .edit, urls.count > 1 {
            await importAdditionalModels(Array(urls.dropFirst()))
        }
    }

    /// Waits until the engine has started and other work is done, so that a chosen file is never dropped silently.
    func readyForFile() async -> Bool {
        while booting || loading || writingPrinterSettings || editor.busy || settingUpPrinter != nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return false }
        }
        if slicing {
            problem = tr("Während des Slicens kann keine Datei geöffnet werden.")
            return false
        }
        if engine == nil {
            problem = tr("Die Engine ist nicht gestartet. Bitte die App neu öffnen.")
            return false
        }
        return true
    }

    /// Copies a file from another app or iCloud into the app. The core reads it with plain file access, which fails for
    /// files that are not downloaded yet.
    nonisolated static func localCopy(of url: URL) async throws -> URL {
        try await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let files = FileManager.default
            let folder = files.temporaryDirectory.appendingPathComponent("Import/\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(url.lastPathComponent)
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { source in
                do { try files.copyItem(at: source, to: copy) } catch { failure = error }
            }
            if let error = failure ?? coordination {
                try? files.removeItem(at: folder)
                throw error
            }
            return copy
        }.value
    }

    @discardableResult
    func open(_ url: URL, as saved: SavedProject? = nil) async -> Bool {
        guard ModelFormat(file: url) != nil else {
            problem = EngineError.invalidFile.errorDescription
            return false
        }
        guard await readyForFile(), let engine else { return false }
        loading = true
        defer { loading = false }
        editor.transform = nil
        await closeEditorGizmo()
        let previous = area
        area = .projects
        problem = nil
        await saveNow(beforeReplacing: true)
        let name = saved.map { $0.name + ".3mf" } ?? url.lastPathComponent
        var beforeOpen: Project?
        do {
            let file = try await Self.localCopy(of: url)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            beforeOpen = try await engine.project()
            let loaded = try await engine.open(file, name: name)
            guard loaded.canceled != true else {
                await recoverAfterOpen(engine, before: beforeOpen, area: previous)
                if problem == nil { problem = tr("Das Öffnen von „\(name)“ wurde abgebrochen.") }
                return false
            }
            await installDocument(loaded, name: name, id: saved?.id ?? UUID())
            area = .edit
            if saved == nil {
                await checkInstalledPlate(ask: ModelFormat(file: url) == .threeMF)
                projectEdited()
            }
            return true
        } catch {
            await recoverAfterOpen(engine, before: beforeOpen, area: previous)
            problem = tr("„\(name)“ konnte nicht geöffnet werden: \(error.localizedDescription)")
            return false
        }
    }

    private func recoverAfterOpen(_ engine: EngineClient, before: Project?, area previous: Area) async {
        // A copy or snapshot error happened before project.load could change anything.
        guard let before else { area = previous; return }
        let current = try? await engine.project()
        if before.matchesDocument(current) {
            project = current
            area = previous
            renderToken &+= 1
        } else {
            // Even if project.state failed, never save an unknown document under the previous ID.
            await installDocument(current)
            editor.slices.invalidate()
        }
    }

    func refreshProfileModel() async {
        let document = syncDocumentID
        let model = try? await engine?.activePrinterModel()
        guard document == syncDocumentID else { return }
        profileModel = model
    }

    /// A changed setting makes the sliced plate outdated, a changed profile can also change the printer.
    func settingsChanged() async {
        invalidateEditorPreview()
        renderToken &+= 1
        guard let engine else { return }
        let document = syncDocumentID
        if let updated = try? await engine.project(), document == syncDocumentID { project = updated }
        await refreshProfileModel()
        renderToken &+= 1
    }

    func startSlice(checked: Bool = false) async {
        guard let engine, !slicing, !loading, !writingPrinterSettings, !editor.busy, !checkingPrinter else { return }
        guard editor.transform == nil, editor.gizmo == .none else {
            problem = tr("Beende zuerst das offene Werkzeug mit „Fertig“ oder „Abbrechen“.")
            return
        }
        guard !matchingPrinter else {
            problem = tr("Der Drucker wird gerade eingerichtet. Danach kannst du slicen.")
            return
        }
        // Without a real printer profile Orca only reports a cryptic G-code error.
        if let ready = try? await engine.printerIsSetUp(), !ready {
            choosingPrinterModel = true
            return
        }
        if !checked {
            acceptedReview = nil
            if await needsPrinterReview(.slice) { return }
        }
        // A second quick tap may have passed the checks above while this one was waiting.
        guard !slicing, !loading, !editor.busy else { return }
        changedWhileSlicing = false
        slicing = true
        slicePercent = 0
        sliceStatus = tr("Slicen …")
        // Slicing needs the most memory, this is where iOS is most likely to end the app.
        await saveNow()
        do {
            let state = try await engine.slice(plate: project?.currentPlate ?? 0)
            if state != .started { slicing = false }
        } catch {
            slicing = false
            problem = error.localizedDescription
        }
    }

    /// Bambu printers want the G-code packed into a 3MF, all others the plain file.
    var slicedEnding: String { usesBambuFiles ? ".gcode.3mf" : ".gcode" }
    var usesBambuFiles: Bool { profileModel?.hasPrefix("Bambu Lab") ?? true }

    /// A Bambu Lab printer takes files for Bambu Lab, the others get plain G-code and can print it right away.
    var printsDirectly: Bool { printerSync.selected?.host != nil }
    var canStartPrint: Bool {
        guard let host = printerSync.selected?.host else { return false }
        return host.canStart(model: printerSync.selected?.model ?? profileModel)
    }
    /// These printers cannot start a file that was uploaded before.
    var startsWithUpload: Bool { printerSync.selected?.host?.startsWithUpload ?? false }
    var sendButtonTitle: String {
        printsDirectly ? (canStartPrint ? tr("Drucken") : tr("Hochladen")) : tr("An Drucker senden")
    }
    var sendButtonIcon: String {
        printsDirectly ? (canStartPrint ? "printer.fill" : "arrow.up.doc.fill") : "paperplane.fill"
    }
    var canSend: Bool { usesBambuFiles || printsDirectly }

    func cancelSlice() async {
        guard let engine, slicing else { return }
        _ = try? await engine.cancelSlice()
    }

    func exportSliced3MF(checked: Bool = false) async {
        guard engine != nil, !slicing, !loading, !writingPrinterSettings, !editor.busy, hasToolpaths else { return }
        if !checked, await needsPrinterReview(.export) { return }
        await dialogs.untilNoSheet()
        namingFile = .sliced
    }

    func exportSliced3MF(named name: String) async {
        guard let engine, !slicing, !loading, !writingPrinterSettings, !editor.busy, hasToolpaths else { return }
        let plate = project?.currentPlate ?? 0
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name + slicedEnding)
        try? FileManager.default.removeItem(at: dest)
        do {
            try await engine.export(usesBambuFiles ? .sliced3MF(plate: plate) : .gcode(plate: plate), to: dest)
            shareURL = dest
            await dialogs.untilNoSheet()
            showShare = true
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Closes a sheet. As a symbol it is narrow, so that the title stays in the middle.
struct CloseButton: View {
    let label: String
    let action: () -> Void

    init(_ label: String = tr("Schließen"), action: @escaping () -> Void) {
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(systemName: "xmark") }.accessibilityLabel(label)
    }
}

struct Palette {
    let scheme: ColorScheme
    private func tone(_ light: Int, _ dark: Int) -> Color {
        let rgb = scheme == .dark ? dark : light
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
    var background: Color { tone(0xF3F4F2, 0x0E110F) }
    var surface: Color { tone(0xFFFFFF, 0x171B18) }
    var canvas: Color { tone(0xE6EAE5, 0x121614) }
    var ink: Color { tone(0x121613, 0xEFF3F0) }
    var secondary: Color { tone(0x4B544D, 0xA4AEA6) }
    var accent: Color { tone(0x1B7F4B, 0x2EAD6B) }
    var onAccent: Color { tone(0xFFFFFF, 0x08170F) }
    var soft: Color { tone(0xE1F1E8, 0x162E21) }
    var control: Color { tone(0xEAEDE9, 0x212722) }
    var border: Color { tone(0xD5DBD4, 0x2C342E) }
}

/// The filled button for the main action. Without this the text would take the ink colour of the page.
private struct ProminentButton: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        let colors = Palette(scheme: scheme)
        content.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: 14)).foregroundStyle(enabled ? colors.onAccent : colors.secondary)
    }
}

/// Opaque and in the colours of the app. The system lets the 3D view shine through half sheets.
private struct SheetColors: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.buttonBorderShape(.roundedRectangle(radius: 14)).presentationBackground(Palette(scheme: scheme).background) }
}

private struct ListColors: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.contentMargins(.top, 8, for: .scrollContent).scrollContentBackground(.hidden).background(Palette(scheme: scheme).background.ignoresSafeArea())
    }
}

extension View {
    func prominentButton() -> some View { modifier(ProminentButton()) }
    func sheetColors() -> some View { modifier(SheetColors()) }
    func listColors() -> some View { modifier(ListColors()) }
}

@MainActor
private struct WorkspaceView: View {
    @State private var model = Workspace()
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var showAbout = false
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.current.rawValue
    @State private var languageChanged = false
    @AppStorage(ModelFilePicker.filterKey) private var importFilter = true
    @AppStorage("editor.pin.area") private var pinArea = ""
    @AppStorage("editor.pin.large") private var pinLarge = false
    @AppStorage("editor.pin.corner") private var pinCorner = 1
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var fileNameDraft = ""
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                if widthClass == .regular && proxy.size.width >= 760 {
                    tablet
                } else {
                    phone
                }
            }
        }
        .background(DialogWindowHost(model: model, visible: model.dialogs.active != nil || model.problem != nil,
                                     scheme: scheme, tint: colors.accent).frame(width: 0, height: 0))
        .background(colors.background.ignoresSafeArea())
        .foregroundStyle(colors.ink)
        .preferredColorScheme(appearance.scheme)
        .task { await model.startEngineIfAvailable() }
        .task(id: PreviewVisibility(engine: model.engine.map { ObjectIdentifier($0) }, visible: previewIsVisible)) {
            guard let engine = model.engine, !Task.isCancelled else { return }
            do { try await engine.setPreviewVisible(previewIsVisible) }
            catch { if !Task.isCancelled { model.editor.problem = error.localizedDescription } }
        }
        .onChange(of: model.settings.contentRevision) { _, _ in Task { await model.settingsChanged() } }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.printerSync.setActive(true) }
            // Leaving active must not draw a new preview picture.
            if phase == .inactive, !model.slicing { Task { await model.saveNow(allowPictures: false) } }
            if phase == .background { model.printerSync.setActive(false); model.saveForBackground() }
        }
        .onChange(of: model.printerSetupKey, initial: true) { _, _ in model.matchPrinterProfile() }
        .task(id: "\(model.engine != nil) \(scheme == .dark)") {
            guard let engine = model.engine else { return }
            try? await engine.setDarkMode(scheme == .dark)
            model.renderToken &+= 1
        }
        .sheet(isPresented: $model.choosingPrinterModel) {
            if let engine = model.engine {
                PrinterModelSheet(engine: engine, selected: model.profileModel, bambuOnly: model.printerSync.selected.map { $0.host == nil } ?? false) { model.choosePrinterModel($0) }
            }
        }
        .onAppear { if scenePhase == .active { model.printerSync.setActive(true) } }
        .onDisappear { model.printerSync.setActive(false) }
        .sheet(item: $model.printerReview, onDismiss: { model.continueAfterPrinterReview() }) { review in
            PrinterSyncReviewView(review: review) { decision in
                try await model.finishPrinterReview(review, decision: decision)
            }
        }
        .sheet(isPresented: $model.choosing) {
            ModelFilePicker(multiple: model.editor.partImport == nil && model.area == .edit && model.project?.objects.isEmpty == false) { urls in
                model.choosing = false
                let part = model.editor.partImport
                model.editor.partImport = nil
                Task {
                    if let part, let file = urls.first { await model.importPart(file, as: part) }
                    else { await model.importChosen(urls) }
                }
            } cancel: {
                model.choosing = false
                model.editor.partImport = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: Binding(get: { model.editor.panel }, set: { model.editor.panel = $0 })) { panel in
            EditorSheetView(model: model, panel: panel)
        }
        .sheet(isPresented: $model.showSend) { PrinterSendSheet(model: model) }
        .alert(tr("Dateiname"), isPresented: Binding(
            get: { model.namingFile != nil }, set: { if !$0 { model.namingFile = nil } }
        ), presenting: model.namingFile) { file in
            TextField("Name", text: $fileNameDraft)
            Button(tr("Abbrechen"), role: .cancel) {}
            Button(file == .sliced ? tr("Exportieren") : tr("Sichern")) {
                let name = model.rememberFileName(fileNameDraft)
                Task {
                    if file == .sliced { await model.exportSliced3MF(named: name) } else { await model.saveProject(named: name) }
                }
            }
        } message: { file in
            Text(tr("Wird als \(file == .sliced ? model.slicedEnding : ".3mf") gesichert."))
        }
        .onChange(of: model.namingFile) { _, file in
            if file != nil { fileNameDraft = model.suggestedFileName }
        }
        .sheet(isPresented: $model.showShare) {
            if let url = model.shareURL {
                ShareSheet(items: [url])
            }
        }
        .onOpenURL { url in Task { await model.receive(url) } }
        .confirmationDialog(tr("Datei öffnen"), isPresented: Binding(
            get: { model.receivedFile != nil }, set: { if !$0 { model.receivedFile = nil } }
        ), titleVisibility: .visible, presenting: model.receivedFile) { url in
            Button(tr("Zum offenen Projekt hinzufügen")) { Task { await model.importAdditionalModels([url]) } }
            Button(tr("Als eigenes Projekt öffnen")) { Task { await model.open(url) } }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: { url in
            Text(tr("Was soll mit „\(url.lastPathComponent)“ passieren? Dein offenes Projekt bleibt gesichert."))
        }
        // Last, so that the sheets above get the colour as well.
        .tint(colors.accent)
        .buttonBorderShape(.roundedRectangle(radius: 14))
    }

    private var phone: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tr(name: model.area.rawValue)).font(.title2.bold())
                Spacer()
                if model.area == .projects { options }
                if model.area == .edit { editorHistory }
            }
            // The icons are centred in 44 points, so less padding puts them in line with the content below.
            .frame(minHeight: 52).padding(.leading, 16).padding(.trailing, 6).background(colors.surface)
            bootBanner
            if model.area == .settings {
                Divider()
                pinnedPlacement(ProcessSettingsView(store: model.settings, project: model.project)
                    .id(ObjectIdentifier(model.settings)))
                if model.engine != nil, model.slicing || model.project?.objects.isEmpty == false { Divider(); actionBar }
            } else {
                pinnedPlacement(content())
            }
            Divider()
            HStack(spacing: 0) {
                ForEach(Area.allCases, id: \.self) { area in
                    navigation(area, compact: true)
                }
            }
            .background(colors.surface.ignoresSafeArea(edges: .bottom))
        }
    }

    private var tablet: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.sidebar.toggle() } label: {
                    Image(systemName: "sidebar.left").frame(width: 44, height: 44)
                }.accessibilityLabel(tr("Seitenleiste umschalten"))
                ForEach([Area.edit, .preview, .printer, .projects], id: \.self) { area in
                    navigation(area, compact: false)
                }
                Spacer(minLength: 0)
                // Editor and preview have the same actions in the bar below the 3D view.
                if model.area != .edit && model.area != .preview {
                Group {
                    if model.slicing {
                        Button(tr("Abbrechen")) { Task { await model.cancelSlice() } }
                    } else {
                        Button(tr("Slicen")) { Task { await model.startSlice() } }
                            .disabled(model.engine == nil || (model.project?.objects.isEmpty ?? true))
                    }
                    Button("Export") { Task { await model.exportSliced3MF() } }
                        .disabled(model.engine == nil || !model.hasToolpaths)
                }.buttonStyle(.bordered).fixedSize()
                if model.canSend {
                    Button { Task { await model.startSending() } } label: {
                        Label(model.printsDirectly ? (model.canStartPrint ? tr("Drucken") : tr("Hochladen")) : tr("Senden"),
                              systemImage: model.sendButtonIcon)
                    }
                        .prominentButton().fixedSize().accessibilityLabel(model.sendButtonTitle)
                        .disabled(model.engine == nil || !model.hasToolpaths || model.checkingPrinter)
                }
                }
                options
            }
            .padding(.horizontal, 12).frame(minHeight: 56).background(colors.surface)
            Divider()
            bootBanner
            HStack(spacing: 0) {
                if model.sidebar {
                    VStack(alignment: .leading, spacing: 0) {
                        Picker(tr("Seitenleiste"), selection: $model.panel) {
                            ForEach(["Drucker", "Prozess", "Objekte"], id: \.self) { Text(tr(name: $0)) }
                        }.pickerStyle(.segmented).frame(minHeight: 44).padding(.horizontal, 12)
                        Divider()
                        if model.panel == "Prozess" {
                            ProcessSettingsView(store: model.settings, project: model.project, sidebar: true)
                                .id(ObjectIdentifier(model.settings))
                        } else if model.panel == "Drucker" {
                            printerView
                        } else {
                            EditorObjectList(model: model)
                        }
                    }
                    .frame(width: 350).background(colors.surface)
                    Divider()
                }
                pinnedPlacement(content(tablet: true))
            }
        }
        .onChange(of: model.area, initial: true) { _, _ in
            if model.area == .settings {
                model.sidebar = true
                model.panel = "Prozess"
                model.area = .edit
            }
        }
    }

    @ViewBuilder
    private var bootBanner: some View {
        if model.booting {
            HStack(spacing: 10) {
                ProgressView()
                Text(model.bootMessage.isEmpty ? tr("Engine wird gestartet …") : model.bootMessage)
                    .font(.subheadline)
                    .foregroundStyle(colors.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(colors.soft)
        } else if let printer = model.settingUpPrinter {
            HStack(spacing: 10) {
                ProgressView()
                Text(tr("\(printer) wird eingerichtet. Das dauert beim ersten Mal etwas."))
                    .font(.subheadline)
                    .foregroundStyle(colors.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(colors.soft)
        }
    }

    private var options: some View {
        Menu {
            Picker(tr("Darstellung"), selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text(tr(name: $0.rawValue)) }
            }
            Picker(tr("Sprache"), selection: Binding(get: { language }, set: { language = $0; languageChanged = $0 != AppLanguage.current.rawValue })) {
                ForEach(AppLanguage.allCases, id: \.rawValue) { Text($0.name) }
            }.pickerStyle(.menu)
            if ModelFilePicker.runsInContainer { Toggle(tr("Nur passende Dateien beim Import"), isOn: $importFilter) }
            Button(tr("Über MobileSlicer"), systemImage: "info.circle") { showAbout = true }
            Link(destination: AboutView.issues) { Label(tr("Problem melden"), systemImage: "exclamationmark.bubble") }
        } label: {
            Image(systemName: "gearshape").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(tr("App-Optionen"))
        .sheet(isPresented: $showAbout) { AboutView() }
        .alert(tr("Sprache geändert"), isPresented: $languageChanged) { Button("OK") {} } message: {
            Text(tr("Schließe die App ganz und öffne sie neu, dann gilt die neue Sprache. Dein Projekt wird automatisch gesichert."))
        }
    }

    private func navigation(_ area: Area, compact: Bool) -> some View {
        let selected = model.area == area
        return Button { navigate(area) } label: {
            VStack(spacing: 3) {
                if compact { Image(systemName: area.icon).font(.system(size: 21)).frame(height: 26) }
                Text(tr(name: area.rawValue)).font(.system(size: compact ? 11 : 15, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .foregroundStyle(selected ? colors.accent : colors.secondary)
            .padding(.horizontal, compact ? 0 : 10)
            .frame(maxWidth: compact ? .infinity : nil, minHeight: compact ? 54 : 44)
            .background(selected && !compact ? colors.soft : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.editor.busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private struct PreviewVisibility: Equatable {
        let engine: ObjectIdentifier?
        let visible: Bool
    }

    private var showsFullViewport: Bool {
        model.engine != nil && OrcaViewportBridge.isAvailable &&
            (model.area == .edit || (model.area == .preview && model.hasToolpaths))
    }

    private var previewIsVisible: Bool {
        model.hasToolpaths && (model.area == .preview || (!showsFullViewport && pinArea == Area.preview.rawValue))
    }

    private func navigate(_ area: Area) {
        guard model.area != area else { return }
        Task {
            if model.area == .edit {
                model.editor.transform = nil
                await model.closeEditorGizmo()
                guard model.editor.gizmo == .none else { return }
            }
            model.area = area
            if !pinArea.isEmpty && (area == .edit || (area == .preview && model.hasToolpaths)) {
                pinArea = area.rawValue
            }
        }
    }

    private var editorHistory: some View {
        HStack(spacing: 0) {
            Button { Task { await model.editProject { try await $0.undo() } } } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Rückgängig")).disabled(model.project?.canUndo != true)
            Button { Task { await model.editProject { try await $0.redo() } } } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Wiederholen")).disabled(model.project?.canRedo != true)
        }.disabled(!model.editingAvailable || model.editor.transform != nil || model.editor.gizmo != .none)
    }

    @ViewBuilder
    private func pinnedPlacement<V: View>(_ view: V) -> some View {
        let preview = pinArea == Area.preview.rawValue
        if !showsFullViewport, model.area != .preview, model.engine != nil, OrcaViewportBridge.isAvailable,
           pinArea == Area.edit.rawValue || (preview && model.hasToolpaths) {
            view.safeAreaInset(edge: (pinCorner & 2) == 0 ? .top : .bottom, spacing: 0) {
                PinnedEditorViewport(model: model, preview: preview, large: pinLarge, resize: { pinLarge.toggle() }, corner: $pinCorner,
                                     open: { navigate(preview ? .preview : .edit) }, close: { pinArea = "" })
                    .frame(maxWidth: .infinity, alignment: (pinCorner & 1) == 0 ? .leading : .trailing)
                    .padding(6)
            }
        } else {
            view
        }
    }

    private func editorSurface(tablet: Bool) -> some View {
        let preview = model.area == .preview
        let inspector = model.editor.transform != nil || model.editor.gizmo != .none
        let toolbar = ViewportToolbar(model: model, pinned: pinArea == model.area.rawValue, togglePin: {
            pinArea = pinArea == model.area.rawValue ? "" : model.area.rawValue
        })
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if tablet && !preview && !inspector {
                    EditorToolsView(model: model, vertical: true).background(colors.surface)
                }
                EditorViewport(model: model, preview: preview)
                    .overlay(alignment: .topTrailing) {
                        if preview { ToolpathControls(model: model, toolbar: toolbar) }
                        else { toolbar.padding(8) }
                    }
                    .overlay(alignment: .topLeading) {
                        // Leaves room for the three buttons on the right.
                        if !preview && !inspector { SelectionChip(model: model).padding(8).padding(.trailing, 148) }
                    }
            }
            if !preview && inspector {
                ScrollView { EditorInspector(model: model) }
                    .frame(maxHeight: 250).background(colors.surface)
            } else {
                if !tablet && !preview { EditorToolsView(model: model).background(colors.surface) }
                if preview { ToolpathBar(model: model).background(colors.surface) }
                actionBar
            }
            if let problem = model.editor.problem, model.editor.panel == nil {
                HStack {
                    Label(problem, systemImage: "exclamationmark.circle").font(.footnote)
                    Spacer(minLength: 0)
                    Button { model.editor.problem = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel(tr("Hinweis schließen"))
                }.padding(.leading, 12).background(colors.surface)
            }
        }
    }

    private var printerView: some View {
        PrinterSyncView(store: model.printerSync, engine: model.engine, profileModel: model.profileModel,
                        settingUp: model.matchingPrinter, chooseModel: { model.choosePrinterModel($0) }) {
            Task { _ = await model.needsPrinterReview(.filaments) }
        }
    }

    private func content(tablet: Bool = false) -> some View {
        VStack(spacing: 0) {
            if model.area == .printer {
                printerView
            } else if showsFullViewport {
                editorSurface(tablet: tablet)
            } else if model.area == .projects, !model.loading, !model.store.projects.isEmpty {
                ProjectHomeView(model: model)
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        if model.loading {
                            ProgressView(tr("Datei wird geöffnet …"))
                        } else if model.area == .preview && model.slicing {
                            ProgressView(model.sliceStatus)
                        } else {
                            Image(systemName: model.area.icon).font(.system(size: 42, weight: .light))
                                .foregroundStyle(colors.accent).frame(width: 84, height: 84)
                                .background(colors.soft, in: RoundedRectangle(cornerRadius: 18))
                                .accessibilityHidden(true)
                            Text(headline).font(.title2.bold())
                            Text(detail).font(.body).foregroundStyle(colors.secondary)
                            if model.engine == nil && !model.booting {
                                Label(tr("Engine nicht enthalten"), systemImage: "info.circle")
                                    .font(.subheadline).foregroundStyle(colors.secondary)
                            }
                        }
                    }
                    .multilineTextAlignment(.center).frame(maxWidth: 480).padding(24)
                    .frame(maxWidth: .infinity).containerRelativeFrame(.vertical)
                }
            }
            if model.area == .preview, !showsFullViewport, model.engine != nil,
               model.slicing || model.project?.objects.isEmpty == false {
                actionBar
            }
            if model.area == .projects {
                Button { model.editor.panel = .calibration } label: {
                    Label(tr("Drucker kalibrieren"), systemImage: "slider.horizontal.3").frame(minHeight: 44)
                }.disabled(!model.editingAvailable)
                HStack(spacing: 10) {
                    Button { Task { await model.startNewProject() } } label: {
                        Label(tr("Neues Projekt"), systemImage: "plus").font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(colors.accent)
                            .background(colors.soft, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .keyboardShortcut("n").disabled(!model.editingAvailable)
                    Button { model.editor.partImport = nil; model.choosing = true } label: {
                        Label(tr("Importieren"), systemImage: "square.and.arrow.down").font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(colors.onAccent)
                            .background(colors.accent, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .keyboardShortcut("o").disabled(model.loading)
                }.frame(maxWidth: 480).padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(showsFullViewport ? colors.canvas : colors.background)
    }

    private var actionBar: some View {
        VStack(spacing: 0) {
            if !model.shownHints.isEmpty { SliceHintCard(model: model) }
            HStack(spacing: 12) {
                if model.slicing {
                    ProgressView(value: Double(model.slicePercent), total: 100)
                    Text("\(model.slicePercent) %").monospacedDigit().font(.subheadline)
                    Button(tr("Abbrechen")) { Task { await model.cancelSlice() } }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                } else if model.checkingPrinter {
                    ProgressView()
                    Text(tr("Drucker wird geprüft …")).font(.subheadline)
                    Spacer(minLength: 0)
                } else if model.hasToolpaths {
                    // Slicing again would give the same result. The button returns as soon as something changes.
                    if model.area != .preview {
                        sideAction(tr("Vorschau")) { navigate(.preview) }
                    } else if model.canSend {
                        sideAction("Export") { Task { await model.exportSliced3MF() } }
                    }
                    if model.canSend {
                        mainAction(model.sendButtonTitle, model.sendButtonIcon) { Task { await model.startSending() } }
                    } else {
                        mainAction(tr("G-Code exportieren"), "square.and.arrow.up") { Task { await model.exportSliced3MF() } }
                    }
                } else {
                    mainAction(tr("Slicen"), "scissors") { Task { await model.startSlice() } }
                        .disabled((model.project?.objects.isEmpty ?? true) || model.editor.busy)
                }
            }
            .frame(maxWidth: 620, minHeight: 50)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .background(colors.surface)
    }

    private func sideAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).lineLimit(1).frame(minHeight: 34) }
            .buttonStyle(.bordered).fixedSize()
    }

    private func mainAction(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 34)
        }.prominentButton()
    }

    private var headline: String {
        switch model.area {
        case .projects: model.fileName ?? tr("Modell importieren")
        case .edit: model.project == nil ? tr("Kein Modell geöffnet") : model.suggestedFileName
        case .settings: model.engine == nil ? tr("Keine Profile geladen") : tr("Profile geladen")
        case .preview: tr("Noch keine Vorschau")
        case .printer: tr("Kein Drucker verbunden")
        }
    }

    private var detail: String {
        switch model.area {
        case .projects: model.fileName == nil ? tr("STL, 3MF, STEP/STP, OBJ, AMF, GLB, FBX, DRC oder SVG auswählen.") : (model.engine == nil ? tr("Datei ausgewählt. Zum Öffnen wird die Engine benötigt.") : tr("Datei bereit."))
        case .edit: model.engine == nil ? tr("Die Engine startet noch.") : tr("Öffne unter Projekte eine Datei zum Bearbeiten.")
        case .settings: tr("Hier wählst du Drucker, Filament und Prozess.")
        case .preview: tr("Nach dem Slicen siehst du hier die Werkzeugwege.")
        case .printer: tr("Hier erscheinen Druckstatus und Filamente.")
        }
    }
}
#endif
