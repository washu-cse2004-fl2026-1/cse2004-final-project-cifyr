import SwiftUI

struct InkGestureGuide: View {
    let onTour: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTour) {
                HStack(spacing: 13) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(EtchTheme.accent)
                        .frame(width: 38, height: 38)
                        .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New here? Take the tour")
                            .font(.subheadline.weight(.semibold))
                        Text("Try each gesture once, with a short demo")
                            .font(.caption)
                            .foregroundStyle(EtchTheme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start the guided tour")
            .accessibilityIdentifier("start-tour")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss gesture guide")
            .accessibilityIdentifier("dismiss-gesture-guide")
        }
        .foregroundStyle(EtchTheme.ink)
        .padding(10)
        .padding(.leading, 2)
        .etchFloatingCard()
        .padding(.horizontal, 20)
        .frame(maxWidth: 560)
    }
}

struct EditorControlsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let notebookName: String
    let pages: [NotePage]
    let activePageID: UUID?
    let layoutMode: NotebookLayoutMode
    @Binding var tool: DrawingToolKind
    @Binding var colorIndex: Int
    @Binding var penWidth: Double
    let canUndo: Bool
    let canRedo: Bool
    let onSelectPage: (UUID) -> Void
    let onAddPage: () -> Void
    let onPaper: (PaperStyle) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onImportImage: () -> Void
    let onExportPNG: () -> Void
    let onExportPDF: () -> Void
    var onShareGestureTrace: () -> Void = {}
    var onEditPages: (() -> Void)?

    private let colors = InkNamedColor.palette

    var body: some View {
        NavigationStack {
            Form {
                // Writing hand, math, handwriting and diagnostics live on the settings page, the same one the index
                // opens, so there's one copy of each. First, so it's found without scrolling the half-height sheet.
                Section {
                    NavigationLink {
                        SettingsNotebookView(onShareGestureTrace: onShareGestureTrace)
                    } label: {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("controls-settings")
                }

                Section("Tool") {
                    Picker("Tool", selection: $tool) {
                        ForEach(DrawingToolKind.allCases) { tool in
                            Label(tool.title, systemImage: tool.symbol).tag(tool)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 16) {
                        ForEach(colors.indices, id: \.self) { index in
                            Button {
                                colorIndex = index
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: colors[index].uiColor))
                                    .frame(width: 36, height: 36)
                                    .overlay {
                                        if colorIndex == index {
                                            Circle().stroke(.white, lineWidth: 3).padding(4)
                                        }
                                    }
                                    .overlay { Circle().stroke(EtchTheme.ink.opacity(0.18)) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(colors[index].title)
                            .accessibilityValue(colorIndex == index ? "Selected" : "")
                        }
                    }

                    VStack(alignment: .leading) {
                        Text("Width: \(Int(penWidth)) point")
                        Slider(value: $penWidth, in: 1...40, step: 1)
                    }
                }

                Section("History") {
                    HStack {
                        Button("Undo", systemImage: "arrow.uturn.backward", action: onUndo)
                            .disabled(!canUndo)
                        Spacer()
                        Button("Redo", systemImage: "arrow.uturn.forward", action: onRedo)
                            .disabled(!canRedo)
                    }
                }

                Section("Paper") {
                    ForEach(PaperStyle.allCases) { paper in
                        Button {
                            onPaper(paper)
                        } label: {
                            Label(paper.title, systemImage: paper.symbol)
                        }
                    }
                }

                if layoutMode == .pages {
                    Section("Pages") {
                        ForEach(pages) { page in
                            Button {
                                onSelectPage(page.id)
                            } label: {
                                HStack {
                                    Label(page.title, systemImage: page.paper.symbol)
                                    Spacer()
                                    if page.id == activePageID { Image(systemName: "checkmark") }
                                }
                            }
                        }
                        Button("Add Page", systemImage: "plus", action: onAddPage)
                        if let onEditPages {
                            Button("Edit Pages", systemImage: "square.grid.2x2", action: onEditPages)
                                .accessibilityIdentifier("controls-edit-pages")
                        }
                    }
                }

                Section("Notebook") {
                    Button("Add Image as Page", systemImage: "photo", action: onImportImage)
                    Button("Export Current Page", systemImage: "photo.badge.arrow.down", action: onExportPNG)
                    Button("Export Notebook", systemImage: "doc.badge.arrow.up", action: onExportPDF)
                }

            }
            .accessibilityIdentifier("controls-form")
            .navigationTitle(notebookName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// The short confirmation after an action, lettered on a paper scrap. Color names show their ink as a pencil swatch.
struct StatusPill: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            if let color = InkColorCatalog.color(named: message) {
                PencilSwatch(color: color.uiColor, seed: "status-\(color.key)", diameter: 13)
                    .frame(width: 16, height: 16)
            }
            Text(message)
                .font(.graphiteLabel(size: 17, relativeTo: .subheadline))
                .foregroundStyle(GraphitePalette.graphite)
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .etchFloating(Capsule(), seed: "status-pill")
    }
}
