import PencilKit
import SwiftUI
import UniformTypeIdentifiers

struct NotebookEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebookID: UUID

    @StateObject private var canvasHandle = CanvasHandle()
    @State private var pageID: UUID?
    @State private var drawing = PKDrawing()
    @State private var assetURL: URL?
    @State private var tool = DrawingToolKind.pen
    @State private var previousTool = DrawingToolKind.highlighter
    @State private var toolbarCollapsed = false
    @State private var toolbarOffset = CGSize.zero
    @State private var showingPages = false
    @State private var showingChrome = false
    @State private var inkSelection: InkCommandSelection?
    @State private var inkMutationUndo: InkMutationUndo?
    @State private var showingInkHint = false
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportError: AppError?
    @AppStorage("favoriteColorIndex") private var colorIndex = 0
    @AppStorage("penWidth") private var penWidth = 7.0
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("hasSeenInkCommandHint") private var hasSeenInkCommandHint = false

    private let favoriteColors: [UIColor] = [
        UIColor(red: 0.10, green: 0.10, blue: 0.095, alpha: 1),
        UIColor(red: 0.69, green: 0.31, blue: 0.27, alpha: 1),
        UIColor(red: 0.12, green: 0.33, blue: 0.62, alpha: 1),
        UIColor(red: 0.19, green: 0.42, blue: 0.31, alpha: 1)
    ]

    var body: some View {
        ZStack {
            if let page = selectedPage {
                PencilCanvasView(
                    page: page,
                    assetURL: assetURL,
                    drawing: drawing,
                    configuration: DrawingToolConfiguration(
                        kind: tool,
                        color: favoriteColors[colorIndex % favoriteColors.count],
                        width: penWidth,
                        fingerDrawing: fingerDrawing
                    ),
                    handle: canvasHandle,
                    onDrawingChanged: { updatedDrawing in
                        if updatedDrawing != drawing { inkMutationUndo = nil }
                        drawing = updatedDrawing
                        store.scheduleDrawingSave(notebookID: notebookID, pageID: page.id, drawing: updatedDrawing)
                        updatePredictionContext()
                    },
                    onInkCommand: { selection in
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
                            showingChrome = false
                            inkSelection = selection
                        }
                    },
                    onPencilAction: { action in
                        handlePencilAction(action)
                    }
                )
                .ignoresSafeArea()
            } else {
                ProgressView("Opening page")
            }

            if showingChrome {
                editorHeader
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))

                DrawingToolbar(
                    tool: $tool,
                    colorIndex: $colorIndex,
                    width: $penWidth,
                    fingerDrawing: $fingerDrawing,
                    collapsed: $toolbarCollapsed,
                    favoriteColors: favoriteColors,
                    canvasHandle: canvasHandle
                )
                .offset(toolbarOffset)
                .gesture(
                    DragGesture()
                        .onChanged { toolbarOffset = $0.translation }
                        .onEnded { _ in
                            withAnimation(.snappy) {
                                toolbarOffset.width = min(max(toolbarOffset.width, -280), 280)
                                toolbarOffset.height = min(max(toolbarOffset.height, -220), 220)
                            }
                        }
                )
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 25)
                .transition(.move(edge: .bottom).combined(with: .opacity))

                if let suggestion = ambientSuggestion {
                    SuggestedActionPill(suggestion: suggestion) {
                        Task { await store.performIntent(suggestion.intent) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 22)
                    .padding(.bottom, toolbarCollapsed ? 92 : 104)
                }
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        showingChrome = true
                        showingInkHint = false
                    }
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Show controls")
                .accessibilityHint("Reveals navigation and drawing tools")
                .accessibilityIdentifier("show-controls")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(18)
            }

            if let selection = inkSelection {
                GeometryReader { proxy in
                    InkActionPalette(
                        selectedCount: selection.strokeIndexes.count,
                        onDuplicate: { duplicateInk(selection) },
                        onCopy: { copyInkAsImage(selection) },
                        onDelete: { deleteInk(selection) },
                        onNewPage: {
                            inkSelection = nil
                            Task { await handle(.addPage, record: true) }
                        },
                        onKeepCircle: { keepCommandCircle(selection) },
                        onCommandCenter: {
                            inkSelection = nil
                            store.isCommandCenterPresented = true
                        }
                    )
                    .position(inkPalettePosition(for: selection, in: proxy.size))
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
            }

            if let inkMutationUndo {
                HStack(spacing: 12) {
                    Text(inkMutationUndo.message)
                        .font(.subheadline.weight(.medium))
                    Button("Undo") { undoInkMutation(inkMutationUndo) }
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 17)
                .frame(height: 48)
                .background(EtchTheme.ink, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showingInkHint {
                Text("Write, then circle ink to act. Command-K opens anything.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(EtchTheme.ink)
                    .padding(.horizontal, 17)
                    .frame(height: 46)
                    .background(EtchTheme.panel.opacity(0.95), in: Capsule())
                    .overlay { Capsule().stroke(EtchTheme.line) }
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .accessibilityLabel("Tip. Write, then circle ink to act. Command K opens anything.")
            }

            if isExporting {
                ProgressView("Preparing export")
                    .padding(.horizontal, 24)
                    .frame(height: 58)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .task {
            await prepareInitialPage()
            await showInkHintIfNeeded()
        }
        .task(id: pageID) { await loadSelectedPage() }
        .sheet(isPresented: $showingPages) {
            PageOrganizerSheet(notebookID: notebookID, selectedPageID: $pageID, currentDrawing: drawing)
        }
        .sheet(item: $shareURL) { url in ShareSheet(items: [url]) }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            Task {
                switch result {
                case .success(let url):
                    if let newPage = await store.importImage(from: url, into: notebookID) {
                        await switchPage(to: newPage)
                    }
                case .failure(let error):
                    exportError = AppError(title: "Image import failed", message: error.localizedDescription)
                }
            }
        }
        .alert(item: $exportError) { error in
            Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            Task { await flushCurrentPage() }
        }
        .onChange(of: tool) { oldTool, newTool in
            if oldTool != newTool { previousTool = oldTool }
            updatePredictionContext()
        }
        .onChange(of: showingChrome) { _, _ in updatePredictionContext() }
        .onChange(of: store.pendingEditorIntent) { _, intent in
            guard let intent else { return }
            Task { await handle(intent) }
        }
    }

    private var editorHeader: some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    await flushCurrentPage()
                    store.closeNotebook()
                }
            } label: { Image(systemName: "chevron.left") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Return to library")

            Button { Task { await handle(.previousPage, record: true) } } label: {
                Image(systemName: "chevron.backward")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Previous page")
            .disabled(previousPageID == nil)

            Button { showingPages = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "rectangle.stack")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(notebook?.name ?? "Notebook")
                            .font(.subheadline.weight(.semibold))
                        if let page = selectedPage {
                            Text("Page \(page.order + 1) of \(notebook?.pages.count ?? 0)")
                                .font(.caption2)
                                .foregroundStyle(EtchTheme.muted)
                        }
                    }
                }
                .foregroundStyle(EtchTheme.ink)
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(Color.white.opacity(0.84), in: Capsule())
                .overlay { Capsule().stroke(EtchTheme.line) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Browse pages")
            .accessibilityValue(selectedPage.map { "Page \($0.order + 1) of \(notebook?.pages.count ?? 0)" } ?? "No page selected")

            Button { Task { await handle(.nextPage, record: true) } } label: {
                Image(systemName: "chevron.forward")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Next page")
            .disabled(nextPageID == nil)

            Spacer()

            Button { store.isCommandCenterPresented = true } label: { Image(systemName: "command") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Open Command Center")
                .accessibilityIdentifier("command-center-button")

            Button { canvasHandle.resetZoom() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Fit page")

            Menu {
                Toggle("Draw with Finger", isOn: $fingerDrawing)
                Menu("Paper") {
                    ForEach(PaperStyle.allCases) { paper in
                        Button {
                            guard let pageID else { return }
                            Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
                        } label: { Label(paper.title, systemImage: paper.symbol) }
                    }
                }
                Button { importingImage = true } label: { Label("Add Image as Page", systemImage: "photo") }
                Divider()
                Button { Task { await exportPagePNG() } } label: { Label("Export Page as PNG", systemImage: "photo.badge.arrow.down") }
                Button { Task { await exportNotebookPDF() } } label: { Label("Export Notebook as PDF", systemImage: "doc.badge.arrow.up") }
            } label: { Image(systemName: "ellipsis") }
                .buttonStyle(EtchIconButtonStyle())

            Button {
                withAnimation(reduceMotion ? nil : .snappy) { showingChrome = false }
            } label: { Image(systemName: "eye.slash") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Hide controls")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private var notebook: Notebook? {
        store.library.notebooks.first { $0.id == notebookID }
    }

    private var selectedPage: NotePage? {
        guard let pageID else { return nil }
        return notebook?.pages.first { $0.id == pageID }
    }

    private var orderedPages: [NotePage] {
        notebook?.pages.sorted(by: { $0.order < $1.order }) ?? []
    }

    private var selectedPageIndex: Int? {
        guard let pageID else { return nil }
        return orderedPages.firstIndex(where: { $0.id == pageID })
    }

    private var previousPageID: UUID? {
        guard let selectedPageIndex, selectedPageIndex > 0 else { return nil }
        return orderedPages[selectedPageIndex - 1].id
    }

    private var nextPageID: UUID? {
        guard let selectedPageIndex, selectedPageIndex < orderedPages.count - 1 else { return nil }
        return orderedPages[selectedPageIndex + 1].id
    }

    private var ambientSuggestion: EtchSuggestion? {
        store.suggestions(limit: 3).first { $0.score >= 70 }
    }

    private func prepareInitialPage() async {
        if pageID == nil {
            pageID = store.lastPageID(for: notebookID).flatMap { savedID in
                orderedPages.contains(where: { $0.id == savedID }) ? savedID : nil
            } ?? orderedPages.first?.id
        }
    }

    private func loadSelectedPage() async {
        guard let page = selectedPage else { return }
        drawing = await store.loadDrawing(notebookID: notebookID, pageID: page.id)
        if let asset = page.backgroundAsset {
            assetURL = await store.assetURL(notebookID: notebookID, asset: asset)
        } else {
            assetURL = nil
        }
        store.setLastPageID(page.id, for: notebookID)
        inkSelection = nil
        inkMutationUndo = nil
        updatePredictionContext()
    }

    private func switchPage(to newPageID: UUID) async {
        await flushCurrentPage()
        pageID = newPageID
    }

    @MainActor
    private func handle(_ intent: EtchIntent, record: Bool = false) async {
        if store.pendingEditorIntent == intent { store.pendingEditorIntent = nil }
        if record { store.recordIntent(intent) }

        switch intent {
        case .addPage:
            await flushCurrentPage()
            if let newPageID = await store.addPage(to: notebookID) { await switchPage(to: newPageID) }
        case .nextPage:
            if let nextPageID { await switchPage(to: nextPageID) }
        case .previousPage:
            if let previousPageID { await switchPage(to: previousPageID) }
        case .showPages:
            showingPages = true
        case .toggleFocus:
            withAnimation(reduceMotion ? nil : .snappy) { showingChrome.toggle() }
        case .fitPage:
            canvasHandle.resetZoom()
        case .pen:
            tool = .pen
        case .highlighter:
            tool = .highlighter
        case .eraser:
            tool = .eraser
        case .lasso:
            tool = .lasso
        case .toggleFingerDrawing:
            fingerDrawing.toggle()
        case .exportPDF:
            await exportNotebookPDF()
        case .exportPNG:
            await exportPagePNG()
        case .returnToLibrary:
            await flushCurrentPage()
            store.closeNotebook()
        case .importPDF:
            await flushCurrentPage()
            store.closeNotebook()
            store.pendingLibraryIntent = .importPDF
        default:
            break
        }
        updatePredictionContext()
    }

    private func updatePredictionContext() {
        guard let page = selectedPage, let selectedPageIndex else { return }
        let hasContent = !drawing.strokes.isEmpty
        store.updateEditorPredictionContext(PredictionContext(
            scope: .editor,
            pageIndex: selectedPageIndex,
            pageCount: orderedPages.count,
            drawingHasContent: hasContent,
            drawingNearPageEnd: hasContent && drawing.bounds.maxY >= page.size.height * 0.78,
            isPDF: notebook?.kind == .pdf,
            chromeVisible: showingChrome,
            currentTool: tool.rawValue
        ))
    }

    private func handlePencilAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .switchEraser:
            tool = tool == .eraser ? previousTool : .eraser
        case .switchPrevious:
            let nextTool = previousTool
            previousTool = tool
            tool = nextTool
        case .showColorPalette, .showInkAttributes, .showContextualPalette:
            withAnimation(reduceMotion ? nil : .snappy) {
                showingChrome = true
                toolbarCollapsed = false
            }
        case .ignore, .runSystemShortcut:
            break
        @unknown default:
            break
        }
    }

    private func duplicateInk(_ selection: InkCommandSelection) {
        let strokes = selectedStrokes(for: selection)
        guard !strokes.isEmpty else { return }
        let duplicate = PKDrawing(strokes: strokes).transformed(
            using: CGAffineTransform(translationX: 28, y: 28)
        )
        applyInkMutation(drawing.appending(duplicate), message: "Duplicated (strokes.count) marks")
    }

    private func copyInkAsImage(_ selection: InkCommandSelection) {
        let strokes = selectedStrokes(for: selection)
        guard !strokes.isEmpty else { return }
        let selectedDrawing = PKDrawing(strokes: strokes)
        UIPasteboard.general.image = selectedDrawing.image(
            from: selectedDrawing.bounds.insetBy(dx: -12, dy: -12),
            scale: 2
        )
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkSelection = nil }
    }

    private func deleteInk(_ selection: InkCommandSelection) {
        let selectedIndexes = Set(selection.strokeIndexes)
        let remaining = drawing.strokes.enumerated().compactMap { index, stroke in
            selectedIndexes.contains(index) ? nil : stroke
        }
        guard remaining.count != drawing.strokes.count else { return }
        applyInkMutation(PKDrawing(strokes: remaining), message: "Removed (selectedIndexes.count) marks")
    }

    private func keepCommandCircle(_ selection: InkCommandSelection) {
        let restored = drawing.appending(PKDrawing(strokes: [selection.commandStroke]))
        drawing = restored
        if let pageID {
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: restored)
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkSelection = nil }
    }

    private func selectedStrokes(for selection: InkCommandSelection) -> [PKStroke] {
        selection.strokeIndexes.compactMap { index in
            drawing.strokes.indices.contains(index) ? drawing.strokes[index] : nil
        }
    }

    private func applyInkMutation(_ updatedDrawing: PKDrawing, message: String) {
        let undo = InkMutationUndo(drawing: drawing, message: message)
        drawing = updatedDrawing
        if let pageID {
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: updatedDrawing)
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            inkSelection = nil
            inkMutationUndo = undo
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard inkMutationUndo?.id == undo.id else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkMutationUndo = nil }
        }
    }

    private func undoInkMutation(_ undo: InkMutationUndo) {
        drawing = undo.drawing
        if let pageID {
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: undo.drawing)
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkMutationUndo = nil }
    }

    private func inkPalettePosition(for selection: InkCommandSelection, in size: CGSize) -> CGPoint {
        let anchor = canvasHandle.viewPoint(for: selection.drawingBounds)
            ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let paletteWidth: CGFloat = min(390, max(300, size.width - 32))
        let x = min(max(anchor.x, paletteWidth / 2 + 16), size.width - paletteWidth / 2 - 16)
        let proposedBelow = anchor.y + 58
        let y = proposedBelow > size.height - 58 ? anchor.y - 58 : proposedBelow
        return CGPoint(x: x, y: min(max(y, 58), size.height - 58))
    }

    private func showInkHintIfNeeded() async {
        guard !hasSeenInkCommandHint else { return }
        hasSeenInkCommandHint = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showingInkHint = true }
        try? await Task.sleep(for: .seconds(5))
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showingInkHint = false }
    }

    private func flushCurrentPage() async {
        guard let pageID else { return }
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawing)
    }

    private func exportPagePNG() async {
        guard let notebook, let page = selectedPage else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            await flushCurrentPage()
            shareURL = try await ExportService.pagePNG(notebook: notebook, page: page, drawing: drawing, store: store)
        } catch {
            exportError = AppError(title: "PNG export failed", message: error.localizedDescription)
        }
    }

    private func exportNotebookPDF() async {
        guard let notebook else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            await flushCurrentPage()
            shareURL = try await ExportService.notebookPDF(notebook: notebook, store: store)
        } catch {
            exportError = AppError(title: "PDF export failed", message: error.localizedDescription)
        }
    }
}

private struct InkMutationUndo: Identifiable {
    let id = UUID()
    let drawing: PKDrawing
    let message: String
}

private struct InkActionPalette: View {
    let selectedCount: Int
    let onDuplicate: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onNewPage: () -> Void
    let onKeepCircle: () -> Void
    let onCommandCenter: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text("\(selectedCount) \(selectedCount == 1 ? "mark" : "marks")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(EtchTheme.muted)
                .padding(.horizontal, 9)

            Divider().frame(height: 28)

            paletteButton("Duplicate", symbol: "plus.square.on.square", primary: true, action: onDuplicate)
            paletteButton("Copy image", symbol: "doc.on.doc", action: onCopy)
            paletteButton("Remove", symbol: "trash", action: onDelete)

            Menu {
                Button(action: onNewPage) { Label("Move on to a new page", systemImage: "plus.rectangle.on.rectangle") }
                Button(action: onKeepCircle) { Label("Keep circle as ink", systemImage: "pencil.line") }
                Divider()
                Button(action: onCommandCenter) { Label("Open Command Center", systemImage: "command") }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More circle actions")
        }
        .padding(7)
        .foregroundStyle(EtchTheme.ink)
        .background(EtchTheme.panel.opacity(0.97), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.72)) }
        .shadow(color: .black.opacity(0.15), radius: 24, y: 9)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions for circled ink")
    }

    private func paletteButton(
        _ label: String,
        symbol: String,
        primary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 44, height: 44)
                .background(primary ? EtchTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .foregroundStyle(primary ? Color.white : EtchTheme.ink)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct DrawingToolbar: View {
    @Binding var tool: DrawingToolKind
    @Binding var colorIndex: Int
    @Binding var width: Double
    @Binding var fingerDrawing: Bool
    @Binding var collapsed: Bool
    let favoriteColors: [UIColor]
    @ObservedObject var canvasHandle: CanvasHandle

    private let colorNames = ["Ink", "Clay", "Blue", "Forest"]

    var body: some View {
        HStack(spacing: 7) {
            Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                Image(systemName: collapsed ? "paintbrush.pointed.fill" : "chevron.down")
            }
            .buttonStyle(EtchIconButtonStyle(selected: collapsed))
            .accessibilityLabel(collapsed ? "Show drawing tools" : "Hide drawing tools")

            if !collapsed {
                ViewThatFits(in: .horizontal) {
                    expandedControls
                    compactControls
                }
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().stroke(Color.white.opacity(0.6)) }
        .shadow(color: .black.opacity(0.16), radius: 22, y: 9)
    }

    private var expandedControls: some View {
        HStack(spacing: 7) {
            toolbarDivider
            toolButtons
            toolbarDivider
            colorButtons
            widthMenu
            toolbarDivider
            historyButtons
        }
    }

    private var compactControls: some View {
        HStack(spacing: 5) {
            toolbarDivider
            toolButtons
            toolbarDivider
            colorMenu
            widthMenu
            historyButtons
        }
    }

    @ViewBuilder private var toolButtons: some View {
        ForEach(DrawingToolKind.allCases) { item in
            Button { tool = item } label: { Image(systemName: item.symbol) }
                .buttonStyle(EtchIconButtonStyle(selected: tool == item))
                .accessibilityLabel(item.title)
                .accessibilityValue(tool == item ? "Selected" : "")
        }
    }

    private var colorButtons: some View {
        HStack(spacing: 2) {
            ForEach(favoriteColors.indices, id: \.self) { index in
                Button { selectColor(index) } label: {
                    Circle()
                        .fill(Color(uiColor: favoriteColors[index]))
                        .frame(width: colorIndex == index ? 22 : 18, height: colorIndex == index ? 22 : 18)
                        .overlay { Circle().stroke(.white, lineWidth: colorIndex == index ? 2.5 : 1.5) }
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
                .accessibilityLabel(colorNames[index])
                .accessibilityValue(colorIndex == index ? "Selected" : "")
            }
        }
    }

    private var colorMenu: some View {
        Menu {
            ForEach(favoriteColors.indices, id: \.self) { index in
                Button { selectColor(index) } label: {
                    Label(colorNames[index], systemImage: colorIndex == index ? "checkmark.circle.fill" : "circle")
                }
            }
            Toggle("Draw with Finger", isOn: $fingerDrawing)
        } label: {
            Circle()
                .fill(Color(uiColor: favoriteColors[colorIndex % favoriteColors.count]))
                .frame(width: 25, height: 25)
                .overlay { Circle().stroke(.white, lineWidth: 2.5) }
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.82), in: Circle())
                .overlay { Circle().stroke(EtchTheme.line) }
        }
        .accessibilityLabel("Ink color")
        .accessibilityValue(colorNames[colorIndex % colorNames.count])
    }

    private var widthMenu: some View {
        Menu {
            Picker("Stroke width", selection: $width) {
                Text("Fine").tag(3.0)
                Text("Regular").tag(7.0)
                Text("Bold").tag(13.0)
            }
        } label: {
            Circle()
                .fill(EtchTheme.ink)
                .frame(width: min(width + 5, 22), height: min(width + 5, 22))
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.82), in: Circle())
                .overlay { Circle().stroke(EtchTheme.line) }
        }
        .accessibilityLabel("Stroke width")
        .accessibilityValue(width == 3 ? "Fine" : width == 13 ? "Bold" : "Regular")
    }

    @ViewBuilder private var historyButtons: some View {
        Button { canvasHandle.undo() } label: { Image(systemName: "arrow.uturn.backward") }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Undo")
        Button { canvasHandle.redo() } label: { Image(systemName: "arrow.uturn.forward") }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Redo")
    }

    private var toolbarDivider: some View {
        Divider().frame(height: 28).padding(.horizontal, 3)
    }

    private func selectColor(_ index: Int) {
        colorIndex = index
        if tool == .eraser || tool == .lasso { tool = .pen }
    }
}

private struct PageOrganizerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    let notebookID: UUID
    @Binding var selectedPageID: UUID?
    let currentDrawing: PKDrawing

    private var notebook: Notebook? { store.library.notebooks.first { $0.id == notebookID } }

    var body: some View {
        NavigationStack {
            List {
                ForEach(notebook?.pages.sorted(by: { $0.order < $1.order }) ?? []) { page in
                    Button {
                        Task {
                            if let selectedPageID {
                                await store.saveDrawingImmediately(notebookID: notebookID, pageID: selectedPageID, drawing: currentDrawing)
                            }
                            self.selectedPageID = page.id
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 14) {
                            PageMiniature(paper: page.paper, selected: page.id == selectedPageID)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(page.title).font(.headline)
                                Text(page.updatedAt, format: .relative(presentation: .named))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if page.id == selectedPageID { Image(systemName: "checkmark.circle.fill").foregroundStyle(EtchTheme.accent) }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onMove { source, destination in
                    Task { await store.reorderPages(notebookID: notebookID, from: source, to: destination) }
                }
            }
            .navigationTitle("Pages")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if let selectedPageID {
                                await store.saveDrawingImmediately(
                                    notebookID: notebookID,
                                    pageID: selectedPageID,
                                    drawing: currentDrawing
                                )
                            }
                            if let newPage = await store.addPage(to: notebookID) {
                                selectedPageID = newPage
                                dismiss()
                            }
                        }
                    } label: { Label("New Page", systemImage: "plus") }
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PageMiniature: View {
    let paper: PaperStyle
    let selected: Bool

    var body: some View {
        ZStack {
            Color(red: 0.992, green: 0.978, blue: 0.941)
            Image(systemName: paper.symbol)
                .font(.title3)
                .foregroundStyle(EtchTheme.muted.opacity(0.55))
        }
        .frame(width: 48, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).stroke(selected ? EtchTheme.accent : EtchTheme.line, lineWidth: selected ? 2 : 1) }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
