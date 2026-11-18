import OSLog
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
        }
        .foregroundStyle(EtchTheme.ink)
        .padding(10)
        .padding(.leading, 2)
        .etchFloatingCard()
        .padding(.horizontal, 20)
        .frame(maxWidth: 560)
    }
}

struct SelectionActionPalette: View {
    // Only the background is selected: nothing to duplicate or delete.
    var isArea = false
    let onCopy: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    var onCapture: () -> Void = {}
    var onShare: () -> Void = {}
    // Set when one closed shape is selected: its fill inks follow the buttons, the current one marked.
    var fill: (current: InkNamedColor?, pick: (InkNamedColor) -> Void)?

    // Five 60 pt captioned buttons and the padding, plus the fill inks: the overlay keeps the whole bar on screen and
    // off the island.
    static func width(fillable: Bool) -> CGFloat { 316 + (fillable ? 13 + CGFloat(ShapeFill.inks.count) * 36 : 0) }
    static let height: CGFloat = 64

    var body: some View {
        HStack(spacing: 2) {
            paletteButton("Copy", caption: "copy", action: onCopy) { ChromeGlyph(.copy, size: 24, seed: "selection-copy") }
            if !isArea {
                paletteButton("Duplicate", caption: "duplicate", action: onDuplicate) { ChromeGlyph(.duplicate, size: 24, seed: "selection-duplicate") }
            }
            paletteButton("Capture", caption: "picture", action: onCapture) { ChromeGlyph(.capture, size: 24, seed: "selection-capture") }
            paletteButton("Share", caption: "share", action: onShare) { GraphiteIcon(.share, size: 24, seed: "selection-share") }
            if !isArea {
                paletteButton("Delete", caption: "delete", role: .destructive, action: onDelete) {
                    GraphiteIcon(.trash, size: 24, ink: .pencilRed, seed: "selection-delete")
                }
            }
            if let fill {
                SketchLine(from: .top, to: .bottom, seed: "selection-divider", lineWidth: 1, ink: .faint, roughness: 0.4)
                    .frame(width: 6, height: 26)
                    .padding(.horizontal, 3.5)
                    .accessibilityHidden(true)
                ForEach(ShapeFill.inks, id: \.key) { ink in
                    fillDot(ink, current: fill.current == ink) { fill.pick(ink) }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "selection-bar")
    }

    // A pencil circle scribbled in its ink as faintly as the fill will lie; the shape's current fill is circled in blue.
    private func fillDot(_ ink: InkNamedColor, current: Bool, action: @escaping () -> Void) -> some View {
        let title = current ? "Clear fill" : "Fill \(ink.name)"
        return Button(action: action) {
            PencilSwatch(color: ink.uiColor, seed: "fill-\(ink.key)", diameter: 20, fillOpacity: ShapeFill.opacity + 0.25)
                .frame(width: 26, height: 26)
                // Tighter than graphiteCircled's overhang: the fill inks sit only 34 pt apart.
                .overlay {
                    GraphiteCircleMark(isDrawn: current, seed: "fill-current-\(ink.key)", lineWidth: 1.6)
                        .padding(-4)
                }
                .frame(width: 34, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("fill-\(ink.key)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .namedOnHold(title, action: action)
    }

    private func paletteButton<Glyph: View>(
        _ title: String,
        caption: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void,
        @ViewBuilder glyph: () -> Glyph
    ) -> some View {
        let tapped = {
            Self.logger.debug("Selection bar: \(title, privacy: .public)")
            action()
        }
        // Each icon says what it does underneath: drawn glyphs alone left copy and duplicate looking alike.
        // The Pencil can tap them too: the bar only shows once ink is selected.
        return Button(role: role, action: tapped) {
            VStack(spacing: 1) {
                glyph()
                    .frame(width: 30, height: 30)
                Text(caption)
                    .font(.graphiteLabel(size: 14))
                    .foregroundStyle(role == .destructive ? GraphitePalette.pencilRed : GraphitePalette.graphiteSoft)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(width: 60, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .namedOnHold(title, action: tapped)
    }

    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "selection")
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
