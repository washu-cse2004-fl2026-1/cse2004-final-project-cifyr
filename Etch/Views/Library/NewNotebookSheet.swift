import SwiftUI

// What the new-notebook sheet has chosen so far. Every notebook made from the UI goes through it,
// so each one is asked where it lives and whether it's pages or a canvas.
struct NewNotebookForm: Equatable {
    enum FolderChoice: Equatable {
        case none
        case existing(UUID)
        case new
    }

    var name = ""
    var folder: FolderChoice
    var newFolderName = ""
    var layoutMode = NotebookLayoutMode.pages
    var paper = PaperStyle.blank
    var cover = CoverStyle.clay
    let suggestedName: String

    // Starts in the folder in view (when it still exists) so filing a notebook where you are is one tap.
    init(library: LibrarySnapshot, folderInView: UUID?) {
        if let folderInView, library.folders.contains(where: { $0.id == folderInView }) {
            folder = .existing(folderInView)
        } else {
            folder = .none
        }
        let taken = Set(library.notebooks.map(\.name))
        var number = library.notebooks.filter { !$0.isQuickNote }.count + 1
        while taken.contains("Notebook \(number)") { number += 1 }
        suggestedName = "Notebook \(number)"
    }

    // An empty name takes the suggestion shown as the placeholder, so Create works straight away.
    var resolvedName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? suggestedName : trimmed
    }

    var trimmedNewFolderName: String { newFolderName.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canCreate: Bool { folder != .new || !trimmedNewFolderName.isEmpty }
}

struct NewNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    let onCreated: (UUID) -> Void
    @State private var form: NewNotebookForm
    @State private var isCreating = false
    @FocusState private var newFolderFocused: Bool
    @FocusState private var nameFocused: Bool

    init(library: LibrarySnapshot, folderInView: UUID?, name: String = "", onCreated: @escaping (UUID) -> Void) {
        self.onCreated = onCreated
        var form = NewNotebookForm(library: library, folderInView: folderInView)
        form.name = name
        _form = State(initialValue: form)
    }

    private var folders: [(id: UUID, path: String)] {
        store.library.folders
            .map { ($0.id, store.folderPath($0.id)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private var folderTitle: String {
        switch form.folder {
        case .none: BinderIndex.looseTitle
        case .existing(let id): store.folderPath(id)
        case .new: "New section"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EtchTheme.Space.lg) {
                    HStack(alignment: .bottom, spacing: EtchTheme.Space.lg) {
                        // The spine sits on the page itself, so it follows the page as the type changes its shape.
                        PaperSample(style: form.paper)
                            .overlay(alignment: .leading) {
                                EtchTheme.coverColor(form.cover).frame(width: 5)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
                            .frame(width: form.layoutMode == .canvas ? 112 : 66, height: 86)
                            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
                            .animation(.snappy(duration: 0.2), value: form.layoutMode)
                            .accessibilityHidden(true)

                        field("Name") {
                            TextField(form.suggestedName, text: $form.name)
                                .focused($nameFocused)
                                .textInputAutocapitalization(.words)
                                .etchField()
                                .submitLabel(.done)
                                .accessibilityIdentifier("new-notebook-name")
                        }
                    }

                    field("Type") {
                        HStack(spacing: EtchTheme.Space.md) {
                            ForEach([NotebookLayoutMode.pages, .canvas]) { mode in
                                NotebookModeOption(mode: mode, isSelected: form.layoutMode == mode) {
                                    form.layoutMode = mode
                                }
                            }
                        }
                    }

                    field("Section") { folderPicker }

                    field("Paper") { paperPicker }

                    // Label and swatches share one line, so the whole sheet fits without scrolling.
                    HStack {
                        Text("spine").font(.graphiteLabel(size: 17)).foregroundStyle(GraphitePalette.graphiteSoft)
                        Spacer(minLength: EtchTheme.Space.md)
                        spinePicker
                    }
                }
                .padding(EtchTheme.Space.xl)
            }
            .graphitePaper(color: GraphitePalette.sheet)
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .disabled(!form.canCreate || isCreating)
                        .accessibilityIdentifier("new-notebook-create")
                }
            }
        }
        // Typing the name is the first thing to do, so a new notebook doesn't end up as "Notebook 19".
        .onAppear { nameFocused = true }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isCreating)
        .accessibilityIdentifier("new-notebook-sheet")
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.sm) {
            Text(title.lowercased()).font(.graphiteLabel(size: 17)).foregroundStyle(GraphitePalette.graphiteSoft)
            content()
        }
    }

    private var folderPicker: some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.sm) {
            Menu {
                Button {
                    choose(.none)
                } label: {
                    Label(BinderIndex.looseTitle, systemImage: form.folder == .none ? "checkmark" : "tray")
                }
                ForEach(folders, id: \.id) { folder in
                    Button {
                        choose(.existing(folder.id))
                    } label: {
                        Label(folder.path, systemImage: form.folder == .existing(folder.id) ? "checkmark" : "folder")
                    }
                }
                Divider()
                Button {
                    form.folder = .new
                    newFolderFocused = true
                } label: {
                    Label("New Section", systemImage: "folder.badge.plus")
                }
            } label: {
                HStack(spacing: EtchTheme.Space.sm) {
                    Image(systemName: form.folder == .none ? "tray" : "folder")
                        .foregroundStyle(EtchTheme.accent)
                    Text(folderTitle)
                        .foregroundStyle(EtchTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: EtchTheme.Space.sm)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EtchTheme.muted)
                }
                .padding(.horizontal, EtchTheme.Space.md)
                .frame(minHeight: 48)
                .background(EtchTheme.panel, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
                .overlay { SketchRoundedRect(cornerRadius: EtchTheme.Radius.control, seed: "new-notebook-section", lineWidth: 1.2, ink: .graphiteSoft) }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Section")
            .accessibilityValue(folderTitle)
            .accessibilityIdentifier("new-notebook-folder")

            if form.folder == .new {
                HStack(spacing: EtchTheme.Space.sm) {
                    Image(systemName: "folder.badge.plus")
                        .foregroundStyle(EtchTheme.accent)
                    TextField("Section name", text: $form.newFolderName)
                        .etchField(minHeight: 44)
                        .textInputAutocapitalization(.words)
                        .focused($newFolderFocused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("new-notebook-new-folder")
                }
            }
        }
    }

    private var paperPicker: some View {
        HStack(spacing: EtchTheme.Space.sm) {
            ForEach(PaperStyle.allCases) { style in
                Button {
                    form.paper = style
                } label: {
                    VStack(spacing: EtchTheme.Space.xs) {
                        PaperSample(style: style)
                            .frame(height: 64)
                        Text(style.title)
                            .font(.caption.weight(.medium))
                    }
                    .padding(6)
                    .background(
                        form.paper == style ? EtchTheme.accentSoft : EtchTheme.panel,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(form.paper == style ? EtchTheme.accent : EtchTheme.line, lineWidth: form.paper == style ? 2 : 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(form.paper == style ? "Selected" : "")
            }
        }
    }

    private var spinePicker: some View {
        HStack(spacing: EtchTheme.Space.md) {
            ForEach(CoverStyle.allCases) { style in
                Button {
                    form.cover = style
                } label: {
                    Circle()
                        .fill(EtchTheme.coverColor(style))
                        .frame(width: 38, height: 38)
                        .overlay { if form.cover == style { Circle().stroke(.white, lineWidth: 3).padding(4) } }
                        // Ink is light in dark mode, so the ring keeps the black spine visible on a dark sheet.
                        .overlay { Circle().strokeBorder(EtchTheme.ink.opacity(0.25), lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style.rawValue.capitalized + " cover")
                .accessibilityValue(form.cover == style ? "Selected" : "")
            }
        }
    }

    private func choose(_ folder: NewNotebookForm.FolderChoice) {
        form.folder = folder
        form.newFolderName = ""
        newFolderFocused = false
    }

    private func create() {
        guard form.canCreate, !isCreating else { return }
        isCreating = true
        let chosen = form
        Task {
            defer { isCreating = false }
            guard let id = await store.createNotebook(from: chosen) else { return }
            dismiss()
            onCreated(id)
        }
    }
}

struct NotebookModeOption: View {
    let mode: NotebookLayoutMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: EtchTheme.Space.sm) {
                Image(systemName: mode.symbol)
                    .font(.title3.weight(.semibold))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title).font(.headline)
                    Text(mode.detail)
                        .font(.caption)
                        .foregroundStyle(EtchTheme.muted)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(EtchTheme.ink)
            .padding(EtchTheme.Space.md)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .background(isSelected ? EtchTheme.accentSoft : EtchTheme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? EtchTheme.accent : EtchTheme.line, lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("notebook-layout-\(mode.rawValue)")
        .accessibilityValue(isSelected ? "Selected" : "")
    }
}
