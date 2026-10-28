import SwiftUI

struct InkGestureGuide: View {
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "scribble.variable")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(EtchTheme.accent)
                .frame(width: 38, height: 38)
                .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text("Write red, loop it, tap it")
                    .font(.subheadline.weight(.semibold))
                Text("Etch turns your handwriting into a temporary control.")
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss gesture guide")
        }
        .foregroundStyle(EtchTheme.ink)
        .padding(10)
        .padding(.leading, 2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(EtchTheme.line) }
        .shadow(color: .black.opacity(0.1), radius: 16, y: 6)
        .padding(.horizontal, 20)
        .frame(maxWidth: 560)
    }
}

struct SelectionActionPalette: View {
    let onCopy: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            paletteButton("Copy", symbol: "doc.on.doc", action: onCopy)
            paletteButton("Duplicate", symbol: "plus.square.on.square", action: onDuplicate)
            paletteButton("Delete", symbol: "trash", role: .destructive, action: onDelete)
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .frame(width: 42, height: 42)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Keep ink")
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().stroke(EtchTheme.line) }
        .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
    }

    private func paletteButton(
        _ title: String,
        symbol: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 42)
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? EtchTheme.destructive : EtchTheme.ink)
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
    let onShowGuide: () -> Void

    private let colors = [
        Color(red: 0.10, green: 0.10, blue: 0.095),
        Color(red: 0.76, green: 0.18, blue: 0.16),
        Color(red: 0.12, green: 0.33, blue: 0.72)
    ]

    var body: some View {
        NavigationStack {
            Form {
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
                                    .fill(colors[index])
                                    .frame(width: 36, height: 36)
                                    .overlay {
                                        if colorIndex == index {
                                            Circle().stroke(.white, lineWidth: 3).padding(4)
                                        }
                                    }
                                    .overlay { Circle().stroke(EtchTheme.ink.opacity(0.18)) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(["Black", "Red", "Blue"][index])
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
                    }
                }

                Section("Notebook") {
                    Button("Add Image as Page", systemImage: "photo", action: onImportImage)
                    Button("Export Current Page", systemImage: "photo.badge.arrow.down", action: onExportPNG)
                    Button("Export Notebook", systemImage: "doc.badge.arrow.up", action: onExportPDF)
                    Button("Show Gesture Guide", systemImage: "questionmark.circle", action: onShowGuide)
                }
            }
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
