import OSLog
import SwiftUI

struct InkGestureGuide: View {
    let onTour: () -> Void
    let onOpen: () -> Void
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

            Button("Gestures", action: onOpen)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(EtchTheme.accent)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)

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

struct GestureWalkthroughSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onComplete: () -> Void
    var onStartTour: (() -> Void)?
    var onOpenPractice: (() -> Void)?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    walkthroughHeader
                    if let onStartTour {
                        Button {
                            dismiss()
                            onStartTour()
                        } label: {
                            Label("Take the guided tour", systemImage: "hand.point.up.left")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(EtchTheme.accent)
                        .accessibilityIdentifier("start-tour-from-guide")
                        Text("One gesture at a time: watch a short demo, then try it on a clean page.")
                            .font(.footnote)
                            .foregroundStyle(EtchTheme.muted)
                            .padding(.bottom, 6)
                    }
                    if let onOpenPractice {
                        Button {
                            onComplete()
                            dismiss()
                            onOpenPractice()
                        } label: {
                            Label("Open the practice page", systemImage: "pencil.and.scribble")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(EtchTheme.accent)
                        .accessibilityIdentifier("open-practice")
                        Text("Every gesture drawn as an example, with space beside each one to try it.")
                            .font(.footnote)
                            .foregroundStyle(EtchTheme.muted)
                            .padding(.bottom, 6)
                    }
                    GestureWalkthroughCard(
                        number: "01",
                        symbol: "pencil.tip",
                        title: "Write with Pencil",
                        detail: "Apple Pencil writes. One finger moves the page, and a two-finger pinch zooms. The smallest zoom always shows one complete page."
                    )
                    GestureWalkthroughCard(
                        number: "02",
                        symbol: "scribble.variable",
                        title: "Turn words into controls",
                        detail: "Write a word and draw a loose loop around it. The loop turns into a moving dashed line; tap inside it with one finger and Etch applies the word and removes it. The loop can be wobbly, slightly open, or drawn in two strokes. If you tap before the word is read, Etch waits for it.",
                        examples: [
                            "Colors: any color name, such as red, navy, teal, or forest green",
                            "Tools: pen or p, eraser or e, marker, highlighter or h",
                            "Width: any size in pt, such as 12 pt, 0.5 pt, or 50 pt",
                            "Paper: blank, ruled, lined, grid, graph, dots, dotted",
                            "Also: paste, undo, redo, new page, menu"
                        ]
                    )
                    GestureWalkthroughCard(
                        number: "03",
                        symbol: "selection.pin.in.out",
                        title: "Act on existing ink",
                        detail: "Loop any ink, square or circle, and it's selected at once: drag it with a finger to move it, or choose Copy, Duplicate, Capture, Share, or Delete. Capture saves exactly the looped area, paper and all, as a picture beside it; Share sends that picture to another app. Tap the selection to let go. Keep writing instead and the loop simply stays as ink. Copied ink stays editable; write paste, loop it, and tap to place it."
                    )
                    GestureWalkthroughCard(
                        number: "04",
                        symbol: "menubar.rectangle",
                        title: "Draw the menu",
                        detail: "Draw a long straight line and tap it. In open space it turns dashed right away; near writing, tap it within a few seconds. A small menu opens right there with tools, colors, widths, paper, undo, and paste. Tap the page to close it. The tool button on the rail opens the same menu beside it."
                    )
                    GestureWalkthroughCard(
                        number: "05",
                        symbol: "eraser",
                        title: "Switch pen and eraser",
                        detail: "Tap the Pencil tip three times quickly on one spot to switch to the eraser. Two taps are not enough, so an = sign, a ; or the dot on an i never switches tools. In eraser mode two quick taps switch back, and ink they touched is put back. Squeezing or double-tapping the Pencil itself follows your system setting."
                    )
                    GestureWalkthroughCard(
                        number: "06",
                        symbol: "square.on.circle",
                        title: "Clean up a shape",
                        detail: "Draw a rough box, circle, triangle, or line and keep the Pencil still for a moment: it becomes the clean shape. Keep moving to adjust it before you lift. A line's end follows the tip and settles level, upright or diagonal; a box or circle grows and turns with it. Lift right away to keep the stroke as drawn."
                    )
                    GestureWalkthroughCard(
                        number: "07",
                        symbol: "scribble",
                        title: "Scratch out",
                        detail: "Scribble over ink with loops piled on top of each other, or hard back and forth like ////. The ink under it fades while you scribble and is erased when you lift. A lighter zigzag needs the Pencil held still for a moment first. Writing beside ink never erases it, and a held scribble on empty paper erases itself. Undo brings ink back."
                    )
                    GestureWalkthroughCard(
                        number: "08",
                        symbol: "dial.low",
                        title: "Tool dial",
                        detail: "Draw a loop and a straight line through it, in either order, then tap it. A flat line picks the pen, a \\ slant the eraser, a | line the highlighter, and a / slant undoes."
                    )
                    GestureWalkthroughCard(
                        number: "09",
                        symbol: "paintpalette",
                        title: "Cycle favorite colors",
                        detail: "In clear space, draw two short vertical lines: ||. When they turn dashed, tap them to cycle black, red, and blue. Add a third line, |||, to step back the other way. Lines that touch your writing are left alone. Or press the pen button in the island and slide: four inks fan out; let go on one to pick it. A tap opens the menu."
                    )
                    GestureWalkthroughCard(
                        number: "10",
                        symbol: "arrow.left.and.right",
                        title: "Undo and redo",
                        detail: "Use undo on the island (redo appears beside it after an undo), or tap the page with three fingers to undo or four to redo. Switching tools is never an undo step, so undo always takes back ink."
                    )
                    GestureWalkthroughCard(
                        number: "11",
                        symbol: "doc.badge.plus",
                        title: "Add the next page",
                        detail: "Scroll to the bottom, keep pulling until the indicator fills, then release. Etch creates one new page using the current paper style."
                    )
                    GestureWalkthroughCard(
                        number: "12",
                        symbol: "equal.square",
                        title: "Solve math",
                        detail: "Write a sum such as 12+7 and finish it with =. The = turns dashed with the answer above it; tap it to have the answer written in. Keep writing to ignore it."
                    )
                    GestureWalkthroughCard(
                        number: "13",
                        symbol: "arrow.up.left.and.arrow.down.right",
                        title: "Move, resize and fill shapes",
                        detail: "Tap a drawn shape, line, or captured picture with one finger to select it. Drag it with one finger to move it, or pinch and twist with two fingers to resize and turn it. The line keeps its thickness. A selected box or circle shows ink dots: tap one to fill it, or tap its own ink again to clear it."
                    )
                    GestureWalkthroughCard(
                        number: "14",
                        symbol: "sidebar.left",
                        title: "Switch notebooks",
                        detail: "Swipe in from the left edge with a finger, or tap the folded corner at the top right, to see every notebook, newest first. Tap one to jump straight to it."
                    )
                    GestureWalkthroughCard(
                        number: "15",
                        symbol: "hand.tap",
                        title: "Confirm with a finger",
                        detail: "Pencil marks propose actions and show as a moving dashed line. A finger tap inside confirms. Tapping elsewhere or writing on keeps the marks as ordinary ink."
                    )
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .background(EtchTheme.canvas)
            .navigationTitle("Gestures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onComplete()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("gesture-walkthrough")
    }

    private var walkthroughHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The page stays quiet until your ink asks for an action.")
                .font(.title2.weight(.semibold))
                .foregroundStyle(EtchTheme.ink)
            Text("Glowing marks are only proposals. Nothing changes until you tap with a finger.")
                .font(.subheadline)
                .foregroundStyle(EtchTheme.muted)
        }
        .padding(.bottom, 4)
    }
}

private struct GestureWalkthroughCard: View {
    let number: String
    let symbol: String
    let title: String
    let detail: String
    var examples: [String] = []

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 8) {
                Text(number)
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(EtchTheme.accent)
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(EtchTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(EtchTheme.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(EtchTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(examples, id: \.self) { example in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(EtchTheme.accent)
                            .frame(width: 5, height: 5)
                        Text(example)
                            .font(.caption)
                            .foregroundStyle(EtchTheme.ink)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(EtchTheme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(EtchTheme.line) }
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
    let onShowGuide: () -> Void
    var onShareGestureTrace: () -> Void = {}
    @AppStorage(InkGestureTrace.enabledKey) private var gestureDiagnostics = false
    @AppStorage(WritingHand.storageKey) private var writingHand = WritingHand.right.rawValue
    @State private var showingHandwritingLesson = false

    private let colors = InkNamedColor.palette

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
                    }
                }

                Section("Notebook") {
                    Button("Add Image as Page", systemImage: "photo", action: onImportImage)
                    Button("Export Current Page", systemImage: "photo.badge.arrow.down", action: onExportPNG)
                    Button("Export Notebook", systemImage: "doc.badge.arrow.up", action: onExportPDF)
                    Button("Gestures", systemImage: "questionmark.circle", action: onShowGuide)
                }

                Section {
                    Picker("Writing hand", selection: $writingHand) {
                        ForEach(WritingHand.allCases) { hand in
                            Text(hand.title).tag(hand.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("writing-hand-picker")
                } header: {
                    Text("Writing hand")
                } footer: {
                    Text("Tools, undo and redo sit on the side of your other hand.")
                }

                MathKeySection()

                HandwritingSection(store: .shared, lessonOpen: $showingHandwritingLesson)

                Section {
                    Toggle("Record gesture diagnostics", isOn: $gestureDiagnostics)
                        .accessibilityIdentifier("gesture-diagnostics-toggle")
                    if gestureDiagnostics {
                        Button("Share Gesture Trace", systemImage: "square.and.arrow.up", action: onShareGestureTrace)
                    }
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("Shows why a loop or command was not recognized and records each attempt for tuning.")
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
        .sheet(isPresented: $showingHandwritingLesson) { HandwritingLessonView(store: .shared) }
    }
}

// Where an "=" after an integral, a matrix or "x =" is worked out: Claude with an Anthropic key, or a vision model on
// the writer's own Ollama through a tunnel. Secrets stay in this iPad's Keychain and are never shown again once saved.
struct MathKeySection: View {
    @AppStorage(MathEngine.storageKey) private var engine = MathEngine.claude.rawValue
    @AppStorage(MathEngine.ollamaURLKey) private var ollamaURL = ""
    @AppStorage(MathEngine.ollamaModelKey) private var ollamaModel = OllamaMathReader.defaultModel
    @State private var hasKey = false
    @State private var hasToken = false
    @State private var draft = ""
    @State private var problem: String?
    private let keyStore = MathKeyStore()

    private var isOllama: Bool { engine == MathEngine.ollama.rawValue }
    private var store: MathKeyStore { isOllama ? MathEngine.tokenStore : keyStore }
    private var hasSecret: Bool { isOllama ? hasToken : hasKey }

    var body: some View {
        Section {
            Picker("Worked out by", selection: $engine) {
                ForEach(MathEngine.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("math-engine-picker")

            if isOllama {
                TextField("Mac address (name.ts.net or https://…)", text: $ollamaURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("math-ollama-url")
                TextField("Model", text: $ollamaModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("math-ollama-model")
                if !ollamaURL.isEmpty, MathEngine.normalizedURL(ollamaURL) == nil {
                    Text("Use the Mac's Tailscale name (….ts.net) or an https address.").foregroundStyle(GraphitePalette.pencilRed)
                }
            }

            if hasSecret {
                Label(isOllama ? "Token saved on this iPad" : "Key saved on this iPad", systemImage: "key")
                    .accessibilityIdentifier("math-key-saved")
                Button(isOllama ? "Remove Token" : "Remove Key", systemImage: "trash", role: .destructive, action: remove)
                    .accessibilityIdentifier("math-key-remove")
            } else {
                SecureField(isOllama ? "Tunnel token" : "Anthropic API key", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(save)
                    .accessibilityIdentifier("math-key-field")
                Button(isOllama ? "Save Token" : "Save Key", systemImage: "key", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("math-key-save")
            }
            if let problem {
                Text(problem).foregroundStyle(GraphitePalette.pencilRed)
            }
        } header: {
            Text("Math")
        } footer: {
            Text(isOllama
                 ? "Sums are worked out on this iPad. Integrals, derivatives, equations and matrices are sent as a picture of just that handwriting to the Ollama on your Mac, and an answer is offered only after the iPad checks it."
                 : "Sums are worked out on this iPad. With a key, integrals, derivatives, equations and matrices are sent to Anthropic as a picture of just that handwriting, and an answer is offered only after the iPad checks it.")
        }
        .onAppear(perform: refresh)
        .onChange(of: engine) {
            draft = ""
            problem = nil
        }
    }

    private func refresh() {
        do {
            hasKey = try keyStore.hasKey()
            hasToken = try MathEngine.tokenStore.hasKey()
        } catch {
            problem = "Couldn't read the Keychain: \(error.localizedDescription)"
        }
    }

    private func save() {
        let secret = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { return }
        do {
            try store.save(secret)
            draft = ""
            problem = nil
            refresh()
        } catch {
            problem = "Couldn't save: \(error.localizedDescription)"
        }
    }

    private func remove() {
        do {
            try store.delete()
            problem = nil
            refresh()
        } catch {
            problem = "Couldn't remove: \(error.localizedDescription)"
        }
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
