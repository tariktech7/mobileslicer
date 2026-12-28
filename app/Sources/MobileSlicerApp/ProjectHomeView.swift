#if os(iOS)
import EngineClient
import SwiftUI

/// The start page: continue where you stopped, below it the projects before.
@MainActor
struct ProjectHomeView: View {
    let model: Workspace
    @State private var deleting: SavedProject?
    @State private var renaming: SavedProject?
    @State private var name = ""
    @Environment(\.colorScheme) private var scheme
    private var colors: Palette { Palette(scheme: scheme) }

    var body: some View {
        let projects = model.store.projects
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 480), spacing: 10)], spacing: 10) {
                if let first = projects.first {
                    Section {
                        card(first, large: true)
                    } header: { header(isOpen(first) ? tr("Gerade offen") : tr("Weitermachen")) }
                }
                if projects.count > 1 {
                    Section {
                        ForEach(projects.dropFirst()) { card($0, large: false) }
                    } header: { header(tr("Zuletzt geöffnet")) }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .alert(tr("Projekt umbenennen"), isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { project in
            TextField("Name", text: $name)
            Button(tr("Abbrechen"), role: .cancel) {}
            Button(tr("Sichern")) { let text = name; Task { await model.rename(project, to: text) } }
        }
        .confirmationDialog(tr("Projekt löschen?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { project in
            Button(tr("Löschen"), role: .destructive) { model.delete(project) }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: { project in
            Text(tr("„\(project.name)“ wird aus der App entfernt. Das lässt sich nicht rückgängig machen."))
        }
    }

    private func isOpen(_ project: SavedProject) -> Bool {
        project.id == model.syncDocumentID && model.project?.objects.isEmpty == false
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14)
            .accessibilityAddTraits(.isHeader)
    }

    private func card(_ project: SavedProject, large: Bool) -> some View {
        HStack(spacing: 0) {
            Button { Task { await model.resume(project) } } label: {
                HStack(spacing: 12) {
                    ProjectPicture(url: model.store.library?.picture(project.id), changed: project.changed)
                        .frame(width: large ? 92 : 60, height: large ? 92 : 60)
                        .background(colors.canvas, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.name).font(large ? .title3.weight(.semibold) : .body.weight(.medium)).lineLimit(2)
                        Text(details(project)).font(.footnote).foregroundStyle(colors.secondary).lineLimit(1)
                        Text(large ? tr("Automatisch gesichert \(when(project))") : when(project))
                            .font(.footnote).foregroundStyle(colors.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button(tr("Umbenennen"), systemImage: "pencil") { name = project.name; renaming = project }
                if !isOpen(project) {
                    Button(tr("Löschen"), systemImage: "trash", role: .destructive) { deleting = project }
                }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(colors.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(tr("Optionen für \(project.name)"))
        }
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { if large { RoundedRectangle(cornerRadius: 14).strokeBorder(colors.accent, lineWidth: 1.5) } }
        .disabled(model.engine == nil || model.slicing || model.editor.busy)
    }

    private func details(_ project: SavedProject) -> String {
        let plates = project.plates == 1 ? tr("1 Platte") : tr("\(project.plates) Platten")
        return project.printer.map { plates + " · " + $0 } ?? plates
    }

    private func when(_ project: SavedProject) -> String {
        let locale = AppLanguage.current.locale
        if Calendar.current.isDateInToday(project.changed) {
            return project.changed.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
        }
        return project.changed.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
    }
}

private struct ProjectPicture: View {
    let url: URL?
    let changed: Date
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "cube").font(.title2).foregroundStyle(.secondary) }
        }
        .accessibilityHidden(true)
        // The picture changes under the same name.
        .task(id: changed) {
            guard let url else { return }
            image = await UIImage(contentsOfFile: url.path)?.byPreparingThumbnail(ofSize: CGSize(width: 276, height: 276))
        }
    }
}

/// What the slicer warns about, with the way out right next to it.
@MainActor
struct SliceHintCard: View {
    let model: Workspace
    @State private var all = false
    @State private var truncated = false
    private var hints: [SliceHint] { model.shownHints }
    private var canExpand: Bool { truncated || hints.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel(tr("Hinweis"))
                VStack(alignment: .leading, spacing: 6) {
                    if all {
                        ForEach(hints) { Text($0.text) }
                    } else if let first = hints.first {
                        Text(first.text)
                            .lineLimit(3)
                            .background {
                                GeometryReader { shown in
                                    Text(first.text)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(width: shown.size.width, alignment: .leading)
                                        .background {
                                            GeometryReader { full in
                                                Color.clear
                                                    .onAppear { truncated = full.size.height > shown.size.height + 1 }
                                                    .onChange(of: full.size.height) { _, height in truncated = height > shown.size.height + 1 }
                                                    .onChange(of: shown.size.height) { _, height in truncated = full.size.height > height + 1 }
                                            }
                                        }
                                        .hidden()
                                }
                            }
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture {
                    if canExpand { all.toggle() }
                }
                .accessibilityAction(named: all ? tr("Weniger") : tr("Mehr")) {
                    if canExpand { all.toggle() }
                }
                Spacer(minLength: 0)
                Button { model.sliceHints = [] } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                }.padding(.top, -12).padding(.trailing, -10).accessibilityLabel(tr("Hinweis schließen"))
            }
            if hints.contains(where: \.needsSupport) || canExpand {
                HStack(spacing: 10) {
                    if hints.contains(where: \.needsSupport) {
                        Button(tr("Stützen einschalten und neu slicen")) { Task { await model.addSupports() } }
                            .buttonStyle(.bordered).disabled(!model.editingAvailable)
                    }
                    if canExpand {
                        Button(all ? tr("Weniger") : (hints.count > 1 ? tr("\(hints.count - 1) weitere") : tr("Mehr"))) {
                            all.toggle()
                        }.frame(minHeight: 44)
                    }
                }.font(.subheadline.weight(.medium))
            }
        }
        .padding(12).frame(maxWidth: 620)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16).padding(.top, 8)
        .frame(maxWidth: .infinity)
    }
}
#endif
