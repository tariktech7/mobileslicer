#if os(iOS)
import SwiftUI
import EngineClient

extension PresetKind {
    var title: String {
        switch self {
        case .printer: tr("Drucker")
        case .filament: "Filament"
        case .process: tr("Prozess")
        }
    }
}

extension SettingsMode {
    var title: String {
        switch self {
        case .simple: tr("Einfach")
        case .advanced: tr("Erweitert")
        case .expert: tr("Experte")
        }
    }
}

@MainActor
struct ProcessSettingsView: View {
    private enum Sheet: Identifiable {
        case preset(PresetKind)
        case saveProcess
        case field(ProcessSetting)

        var id: String {
            switch self {
            case .preset(let kind): "preset." + kind.rawValue
            case .saveProcess: "save"
            case .field(let field): "field." + field.id
            }
        }
    }

    private struct RejectedEdit {
        let field: ProcessSetting
        let value: SettingValue
        let scope: Selection?
        let preset: String?
    }

    let store: SettingsStore
    let project: Project?
    var sidebar = false
    @Environment(\.colorScheme) private var scheme
    @State private var frequent = true
    @State private var arranging = false
    @State private var query = ""
    @State private var page: ProcessLayout.Page?
    @State private var sheet: Sheet?
    @State private var failedChange: RejectedEdit?
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        Group {
            if store.engine == nil {
                ContentUnavailableView(tr("Engine nicht enthalten"), systemImage: "slider.horizontal.3",
                                       description: Text(tr("Die Einstellungen sind mit eingebauter Engine verfügbar.")))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !insidePage { presets }
                        if !insidePage, sidebar || store.scope != nil || project?.objects.isEmpty == false { scopeMenu }
                        if let problem = store.problem { failure(problem) }
                        if store.current != nil {
                            if !insidePage { tabSwitch }
                            if frequent { favorites }
                            else { allFields }
                        } else if store.busy || store.problem == nil {
                            ProgressView(tr("Einstellungen werden geladen …"))
                                .frame(maxWidth: .infinity, minHeight: 88)
                        }
                    }
                    .padding(14)
                }
                .id(insidePage ? page?.title : nil)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(colors.background)
        .task(id: store.reload) { await store.load() }
        .sheet(item: $sheet) { item in
            switch item {
            case .preset(let kind): PresetPicker(store: store, kind: kind)
            case .saveProcess: SaveProcessView(store: store)
            case .field(let field): SettingEditor(store: store, field: field)
            }
        }
    }

    /// A group of settings gets the whole screen and starts at its top.
    private var insidePage: Bool { !frequent && page != nil && store.current != nil }

    private var presets: some View {
        VStack(spacing: 0) {
            ForEach(PresetKind.allCases, id: \.self) { kind in
                if kind != .printer { Divider() }
                Button {
                    sheet = .preset(kind)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(kind.title).font(.headline).foregroundStyle(colors.ink)
                            Text(store.presetDetail(kind) ?? tr("Profil nicht geladen"))
                                .font(.subheadline).foregroundStyle(colors.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if kind == .filament, let filaments = store.presets?.filaments {
                            HStack(spacing: 4) {
                                ForEach(Array(filaments.prefix(6).enumerated()), id: \.offset) { _, filament in
                                    Circle().fill(Color(filamentHex: filament.color) ?? .clear).stroke(colors.border)
                                        .frame(width: 14, height: 14)
                                }
                            }.accessibilityHidden(true)
                        }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                            .foregroundStyle(colors.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(minHeight: 60).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.busy)
            }
            if store.current != nil {
                Divider()
                saveRow
            }
        }
        .settingsCard(colors)
    }

    /// Saving always concerns the whole process, so it sits right below it.
    private var saveRow: some View {
        HStack(spacing: 16) {
            if store.ownProcess, store.processChanged, let name = store.presets?.print.name {
                Button(tr("Speichern")) { Task { await saveChanges(to: name) } }.fontWeight(.semibold)
            }
            Button(tr("Als eigenes Profil speichern")) { sheet = .saveProcess }
            Spacer(minLength: 0)
            if store.processChanged {
                Text(tr("Geändert")).font(.footnote).foregroundStyle(colors.secondary)
            }
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 14).frame(minHeight: 48)
        .disabled(store.busy)
    }

    private func saveChanges(to name: String) async {
        do { try await store.saveProcess(name: name) } catch { store.problem = error.localizedDescription }
    }

    private var scopeMenu: some View {
        Menu {
            Button("Global") { Task { await store.chooseScope(nil) } }
            Menu(tr("Objekte")) {
                if let project, !project.objects.isEmpty {
                    ForEach(Array(project.objects.indices), id: \.self) { index in
                        Button(project.objects[index].name) {
                            Task { await store.chooseScope(Selection(object: index)) }
                        }
                        // Modifiers only make sense with settings of their own.
                        let parts = project.objects[index].volumes
                        ForEach(parts.indices, id: \.self) { part in
                            if parts.count > 1, parts[part].kind == .part || parts[part].kind == .modifier {
                                Button("    " + parts[part].name, systemImage: parts[part].kind?.symbol ?? "puzzlepiece") {
                                    Task { await store.chooseScope(Selection(object: index, volume: part)) }
                                }
                            }
                        }
                    }
                } else {
                    Text(tr("Kein Objekt geöffnet"))
                }
            }
        } label: {
            let name = store.scope.flatMap { selection in
                project.flatMap { project -> String? in
                    guard project.objects.indices.contains(selection.obj) else { return nil }
                    let object = project.objects[selection.obj]
                    return object.volumes.indices.contains(selection.vol) ? object.volumes[selection.vol].name : object.name
                }
            }
            Label(name.map { tr("Objekte · ") + $0 } ?? "Global", systemImage: "line.3.horizontal.decrease")
                .lineLimit(1).frame(minHeight: 44)
        }
        .disabled(store.busy || store.global == nil)
        .accessibilityLabel(tr("Geltungsbereich der Prozesseinstellungen"))
    }

    private var tabSwitch: some View {
        settingsSegments([true, false], selected: frequent, title: { $0 ? tr("Häufig") : tr("Alle") }) {
            frequent = $0
        }.accessibilityLabel(tr("Einstellungen"))
    }

    private var favorites: some View {
        let entries = Dictionary(uniqueKeysWithValues: (store.layout?.entries ?? []).map { ($0.id, $0) })
        let fields = store.favorites.keys.compactMap { entries[$0].flatMap { store.field($0) } }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tr("Häufig genutzt")).font(.headline).foregroundStyle(colors.secondary)
                Spacer()
                Button(arranging ? tr("Fertig") : tr("Reihenfolge")) { arranging.toggle() }
                    .font(.subheadline).frame(minHeight: 44)
                    .disabled(fields.count < 2 && !arranging)
            }
            if fields.isEmpty {
                Text(tr("Unter „Alle“ kannst du Einstellungen mit dem Stern hinzufügen."))
                    .foregroundStyle(colors.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(fields) { field in
                        if field.id != fields.first?.id { Divider() }
                        row(field, shortName: true, favoriteOrder: fields.map(\.id))
                    }
                }
                .settingsCard(colors)
            }
        }
    }

    private var allFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !insidePage {
            HStack {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(tr("Einstellung suchen …"), text: $query)
                    .autocorrectionDisabled().accessibilityLabel(tr("Alle Einstellungen durchsuchen"))
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .settingsCard(colors)
            if let mode = store.current?.mode {
                settingsSegments(SettingsMode.allCases, selected: mode, title: { $0.title }) { value in
                    Task { await store.setMode(value) }
                }
                .disabled(store.busy).accessibilityLabel(tr("Detailgrad"))
            }
            }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResults
            } else if let page {
                Button { self.page = nil } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.left").font(.headline)
                        Text(page.title).font(.title3.weight(.semibold))
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel(tr("Zurück zu allen Gruppen"))
                ForEach(page.groups) { group in
                    let fields = group.options.compactMap { option in
                        store.field(ProcessLayout.Entry(option: option, page: page.title, group: group.title),
                                    applyingMode: true)
                    }
                    if !fields.isEmpty {
                        Text(group.title).font(.headline).foregroundStyle(colors.secondary)
                        VStack(spacing: 0) {
                            ForEach(fields) { field in
                                if field.id != fields.first?.id { Divider() }
                                row(field)
                            }
                        }.settingsCard(colors)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(store.layout?.pages ?? []) { page in
                        if page.id != store.layout?.pages.first?.id { Divider() }
                        Button {
                            self.page = page
                        } label: {
                            HStack {
                                Text(page.title).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(colors.secondary)
                            }
                            .padding(.horizontal, 14).frame(minHeight: 52).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.settingsCard(colors)
            }
        }
    }

    private func settingsSegments<Item: Hashable>(_ items: [Item], selected: Item,
                                                   title: @escaping (Item) -> String, action: @escaping (Item) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                Button { action(item) } label: {
                    Text(title(item)).font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(item == selected ? colors.ink : colors.secondary)
                        .background(item == selected ? colors.surface : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item == selected ? .isSelected : [])
            }
        }
        .padding(3).background(colors.control, in: RoundedRectangle(cornerRadius: 10))
        // Without this a label for the whole group would replace the names of its buttons in VoiceOver.
        .accessibilityElement(children: .contain)
    }

    private var searchResults: some View {
        let fields = store.layout?.search(query, in: store.schema).compactMap { store.field($0) } ?? []
        return Group {
            if fields.isEmpty { Text(tr("Keine passenden Einstellungen")).foregroundStyle(colors.secondary) }
            else {
                LazyVStack(spacing: 0) {
                    ForEach(fields) { field in
                        if field.id != fields.first?.id { Divider() }
                        row(field, showPath: true)
                    }
                }.settingsCard(colors)
            }
        }
    }

    private func row(_ field: ProcessSetting, shortName: Bool = false, showPath: Bool = false,
                     favoriteOrder: [String] = []) -> some View {
        SettingsRow(field: field, title: shortName ? ProcessFavorites.names[field.id] ?? field.title : field.title,
                    showPath: showPath, favorite: store.favorites.keys.contains(field.id),
                    ordering: shortName && arranging,
                    canMoveUp: favoriteOrder.first != field.id, canMoveDown: favoriteOrder.last != field.id,
                    thickness: field.id == "wall_loops" ? store.wallThickness : nil,
                    busy: store.busy, colors: colors,
                    open: { sheet = .field(field) },
                    toggleFavorite: { store.toggleFavorite(field.id) },
                    move: { store.moveFavorite(field.id, by: $0, visible: Set(favoriteOrder)) },
                    change: { value in
                        Task { await change(field, value) }
                    })
    }

    private func change(_ field: ProcessSetting, _ value: SettingValue) async {
        store.problem = nil
        let edit = RejectedEdit(field: field, value: value, scope: store.scope, preset: store.global?.preset)
        do {
            try await store.write(field, value: value)
            failedChange = nil
        } catch {
            failedChange = edit
            store.problem = error.localizedDescription
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(message, systemImage: "exclamationmark.circle").font(.subheadline)
            if let edit = failedChange {
                Text("\(edit.field.title) · \(edit.value.summary)").font(.subheadline)
                HStack {
                    Button(tr("Erneut versuchen")) {
                        guard edit.scope == store.scope, edit.preset == store.global?.preset,
                              let current = store.field(edit.field.entry) else { return }
                        Task { await change(current, edit.value) }
                    }
                    .disabled(edit.scope != store.scope || edit.preset != store.global?.preset)
                    Button(tr("Eingabe verwerfen")) { failedChange = nil; store.problem = nil }
                }.frame(minHeight: 44)
            } else {
                Button(tr("Neu laden")) { Task { await store.load(force: true) } }.frame(minHeight: 44)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard(colors)
        .disabled(store.busy)
    }
}

extension View {
    func settingsCard(_ colors: Palette) -> some View {
        background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension Color {
    init?(filamentHex text: String) {
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

extension SettingValue {
    var summary: String {
        switch self {
        case .scalar(let text): text
        case .vector(let values): values.joined(separator: ", ")
        }
    }
}
#endif
