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
    @State private var toolbarOffset = CGSize.zero
    @State private var showingPages = false
    @State private var showingChrome = false
    @State private var inkSelection: InkCommandSelection?
    @State private var inkMutationUndo: InkMutationUndo?
    @State private var inkGuideStep: InkGuideStep?
    @State private var toolHUD: DrawingToolKind?
    @State private var statusMessage: String?
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportError: AppError?
    @AppStorage("favoriteColorIndex") private var colorIndex = 0
    @AppStorage("penWidth") private var penWidth = 7.0
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("hasCompletedInkGuide") private var hasCompletedInkGuide = false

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
                        if let selection = inkSelection {
                            let restored = updatedDrawing.appending(PKDrawing(strokes: [selection.commandStroke]))
                            inkSelection = nil
                            drawing = restored
                            store.scheduleDrawingSave(notebookID: notebookID, pageID: page.id, drawing: restored)
                            advanceInkGuide(after: restored)
                            return
                        }
                        if updatedDrawing != drawing { inkMutationUndo = nil }
                        drawing = updatedDrawing
                        store.scheduleDrawingSave(notebookID: notebookID, pageID: page.id, drawing: updatedDrawing)
                        advanceInkGuide(after: updatedDrawing)
                        updatePredictionContext()
                    },
                    onInkCommand: { selection in
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
                            showingChrome = false
                            drawing = selection.commandlessDrawing
                            inkSelection = selection
                            completeInkGuide()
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
                    .padding(.bottom, 92)
                }
            } else {
                HStack(spacing: 4) {
                    Button {
                        Task {
                            restorePendingCircle()
                            await flushCurrentPage()
                            store.closeNotebook()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("Return to library")

                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            showingChrome = true
                        }
                    } label: {
                        Image(systemName: tool.symbol)
                    }
                    .accessibilityLabel("Show controls")
                    .accessibilityHint("Reveals navigation and drawing tools")
                    .accessibilityIdentifier("show-controls")
                }
                .buttonStyle(EtchIconButtonStyle())
                .padding(4)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .opacity(0.82)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(18)
            }

            if let selection = inkSelection {
                GeometryReader { proxy in
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { restorePendingCircle() }

                    if let selectionRect = canvasHandle.viewRect(for: selection.drawingBounds) {
                        Ellipse()
                            .fill(EtchTheme.accent.opacity(0.08))
                            .overlay {
                                Ellipse()
                                    .stroke(EtchTheme.accent.opacity(0.72), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                            }
                            .frame(width: selectionRect.width, height: selectionRect.height)
                            .position(x: selectionRect.midX, y: selectionRect.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    InkActionPalette(
                        selectedCount: selection.strokeIndexes.count,
                        onDuplicate: { duplicateInk(selection) },
                        onCopy: { copyInkAsImage(selection) },
                        onDelete: { deleteInk(selection) },
                        onNewPage: {
                            commitPendingCircleAsCommand()
                            inkSelection = nil
                            Task { await handle(.addPage, record: true) }
                        },
                        onKeepCircle: { keepCommandCircle(selection) },
                        onCommandCenter: {
                            commitPendingCircleAsCommand()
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
                .foregroundStyle(EtchTheme.onAccent)
                .padding(.horizontal, 17)
                .frame(height: 48)
                .background(EtchTheme.ink, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let inkGuideStep {
                InkGuideCard(
                    step: inkGuideStep,
                    fingerDrawing: fingerDrawing,
                    onEnableFingerDrawing: { fingerDrawing = true },
                    onSkip: { completeInkGuide() }
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 28)
                    .transition(.opacity)
            }

            if let toolHUD {
                Label(toolHUD.title, systemImage: toolHUD.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.ink)
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: .black.opacity(0.1), radius: 12, y: 4)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.onAccent)
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .background(EtchTheme.ink, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 26)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
            if !hasCompletedInkGuide { inkGuideStep = .write }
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
            restorePendingCircle()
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
        .onKeyPress(.escape) {
            guard inkSelection != nil else { return .ignored }
            restorePendingCircle()
            return .handled
        }
    }

    private var editorHeader: some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    restorePendingCircle()
                    await flushCurrentPage()
                    store.closeNotebook()
                }
            } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Return to library")

            if previousPageID != nil {
                Button { Task { await handle(.previousPage, record: true) } } label: {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Previous page")
            }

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

            if nextPageID != nil {
                Button { Task { await handle(.nextPage, record: true) } } label: {
                    Image(systemName: "chevron.forward")
                }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("Next page")
            }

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
                Button {
                    hasCompletedInkGuide = false
                    inkGuideStep = drawing.strokes.isEmpty ? .write : .circle
                } label: { Label("Show Ink Guide", systemImage: "questionmark.circle") }
                Divider()
                Button { Task { await exportPagePNG() } } label: { Label("Export Page as PNG", systemImage: "photo.badge.arrow.down") }
                Button { Task { await exportNotebookPDF() } } label: { Label("Export Notebook as PDF", systemImage: "doc.badge.arrow.up") }
            } label: { Image(systemName: "ellipsis") }
                .buttonStyle(EtchIconButtonStyle())
                .accessibilityLabel("More notebook options")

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
        restorePendingCircle()
        await flushCurrentPage()
        pageID = newPageID
    }

    @MainActor
    private func handle(_ intent: EtchIntent, record: Bool = false) async {
        if store.pendingEditorIntent == intent { store.pendingEditorIntent = nil }
        if record { store.recordIntent(intent) }

        if inkSelection != nil { restorePendingCircle() }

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
            }
        case .ignore, .runSystemShortcut:
            break
        @unknown default:
            break
        }
        showToolHUD()
    }

    private func duplicateInk(_ selection: InkCommandSelection) {
        let strokes = selectedStrokes(for: selection)
        guard !strokes.isEmpty else { return }
        let duplicate = PKDrawing(strokes: strokes).transformed(
            using: CGAffineTransform(translationX: 28, y: 28)
        )
        applyInkMutation(drawing.appending(duplicate), message: "Duplicated \(strokes.count) marks")
    }

    private func copyInkAsImage(_ selection: InkCommandSelection) {
        let strokes = selectedStrokes(for: selection)
        guard !strokes.isEmpty else { return }
        let selectedDrawing = PKDrawing(strokes: strokes)
        UIPasteboard.general.image = selectedDrawing.image(
            from: selectedDrawing.bounds.insetBy(dx: -12, dy: -12),
            scale: 2
        )
        commitPendingCircleAsCommand()
        showStatus("Copied as image")
    }

    private func deleteInk(_ selection: InkCommandSelection) {
        let selectedIndexes = Set(selection.strokeIndexes)
        let remaining = drawing.strokes.enumerated().compactMap { index, stroke in
            selectedIndexes.contains(index) ? nil : stroke
        }
        guard remaining.count != drawing.strokes.count else { return }
        applyInkMutation(PKDrawing(strokes: remaining), message: "Removed \(selectedIndexes.count) marks")
    }

    private func keepCommandCircle(_ selection: InkCommandSelection) {
        restorePendingCircle()
    }

    private func selectedStrokes(for selection: InkCommandSelection) -> [PKStroke] {
        selection.strokeIndexes.compactMap { index in
            drawing.strokes.indices.contains(index) ? drawing.strokes[index] : nil
        }
    }

    private func applyInkMutation(_ updatedDrawing: PKDrawing, message: String) {
        let undo = InkMutationUndo(drawing: drawing, message: message)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            inkSelection = nil
            inkMutationUndo = undo
        }
        drawing = updatedDrawing
        canvasHandle.applyDrawing(updatedDrawing, actionName: message)
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard inkMutationUndo?.id == undo.id else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkMutationUndo = nil }
        }
    }

    private func undoInkMutation(_ undo: InkMutationUndo) {
        canvasHandle.undo()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkMutationUndo = nil }
    }

    private func inkPalettePosition(for selection: InkCommandSelection, in size: CGSize) -> CGPoint {
        let selectionRect = canvasHandle.viewRect(for: selection.drawingBounds)
            ?? CGRect(x: size.width / 2, y: size.height / 2, width: 1, height: 1)
        let endpoint = canvasHandle.viewRect(for: CGRect(origin: selection.strokeEndPoint, size: .zero))?.origin
            ?? CGPoint(x: selectionRect.midX, y: selectionRect.maxY)
        let paletteWidth: CGFloat = min(360, max(300, size.width - 32))
        let horizontalOffset: CGFloat = endpoint.x >= selectionRect.midX ? -28 : 28
        let x = min(max(selectionRect.midX + horizontalOffset, paletteWidth / 2 + 16), size.width - paletteWidth / 2 - 16)
        let placeAbove = endpoint.y >= selectionRect.midY
        let y = placeAbove ? selectionRect.minY - 40 : selectionRect.maxY + 40
        return CGPoint(x: x, y: min(max(y, 58), size.height - 58))
    }

    private func restorePendingCircle() {
        guard let selection = inkSelection else { return }
        drawing = selection.originalDrawing
        if let pageID {
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: selection.originalDrawing)
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkSelection = nil }
    }

    private func commitPendingCircleAsCommand() {
        guard let selection = inkSelection else { return }
        drawing = selection.commandlessDrawing
        if let pageID {
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: selection.commandlessDrawing)
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { inkSelection = nil }
    }

    private func advanceInkGuide(after updatedDrawing: PKDrawing) {
        guard !hasCompletedInkGuide, inkGuideStep == .write, !updatedDrawing.strokes.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { inkGuideStep = .circle }
    }

    private func completeInkGuide() {
        hasCompletedInkGuide = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { inkGuideStep = nil }
    }

    private func showToolHUD() {
        let shownTool = tool
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { toolHUD = shownTool }
        Task {
            try? await Task.sleep(for: .seconds(1.1))
            guard toolHUD == shownTool else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { toolHUD = nil }
        }
    }

    private func showStatus(_ message: String) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { statusMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard statusMessage == message else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { statusMessage = nil }
        }
    }

    private func flushCurrentPage() async {
        guard let pageID else { return }
        let drawingToSave = inkSelection?.originalDrawing ?? drawing
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawingToSave)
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

private enum InkGuideStep {
    case write
    case circle

    var title: String {
        switch self {
        case .write: "Write something"
        case .circle: "Circle your ink"
        }
    }

    var detail: String {
        switch self {
        case .write: "Use Apple Pencil, or turn on finger drawing."
        case .circle: "Draw one closed circle around it to reveal actions."
        }
    }

    var symbol: String {
        switch self {
        case .write: "pencil.tip"
        case .circle: "circle.dashed"
        }
    }
}

private struct InkGuideCard: View {
    let step: InkGuideStep
    let fingerDrawing: Bool
    let onEnableFingerDrawing: () -> Void
    let onSkip: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: step.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(EtchTheme.accent)
                .frame(width: 38, height: 38)
                .background(EtchTheme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.subheadline.weight(.semibold))
                Text(step.detail)
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }

            if step == .write, !fingerDrawing {
                Button("Use finger", action: onEnableFingerDrawing)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
            }

            Button(action: onSkip) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip ink guide")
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

private struct InkMutationUndo: Identifiable {
    let id = UUID()
    let drawing: PKDrawing
    let message: String
}

private struct InkActionPalette: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let selectedCount: Int
    let onDuplicate: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onNewPage: () -> Void
    let onKeepCircle: () -> Void
    let onCommandCenter: () -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Selected \(selectedCount) \(selectedCount == 1 ? "mark" : "marks")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EtchTheme.muted)
                        .padding(.horizontal, 10)
                    labeledButton("Duplicate", symbol: "plus.square.on.square", primary: true, action: onDuplicate)
                    labeledButton("Copy image", symbol: "doc.on.doc", action: onCopy)
                    labeledButton("Remove", symbol: "trash", destructive: true, action: onDelete)
                    labeledButton("Keep circle as ink", symbol: "pencil.line", action: onKeepCircle)
                }
            } else {
                HStack(spacing: 5) {
                    Text("\(selectedCount) \(selectedCount == 1 ? "mark" : "marks")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EtchTheme.muted)
                        .padding(.horizontal, 7)

                    labeledButton("Duplicate", symbol: "plus.square.on.square", primary: true, action: onDuplicate)
                    paletteButton("Copy image", symbol: "doc.on.doc", action: onCopy)
                    paletteButton("Remove", symbol: "trash", destructive: true, action: onDelete)
                    paletteButton("Keep circle as ink", symbol: "pencil.line", action: onKeepCircle)

                    Menu {
                        Button(action: onNewPage) { Label("New page", systemImage: "plus.rectangle.on.rectangle") }
                        Divider()
                        Button(action: onCommandCenter) { Label("Open Command Center", systemImage: "command") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More circle actions")
                }
            }
        }
        .padding(7)
        .foregroundStyle(EtchTheme.ink)
        .background(EtchTheme.panel.opacity(0.97), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.72)) }
        .shadow(color: .black.opacity(0.15), radius: 24, y: 9)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions for circled ink")
    }

    private func paletteButton(
        _ label: String,
        symbol: String,
        primary: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 48, height: 48)
                .background(primary ? EtchTheme.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .foregroundStyle(primary ? EtchTheme.onAccent : destructive ? EtchTheme.destructive : EtchTheme.ink)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func labeledButton(
        _ label: String,
        symbol: String,
        primary: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
                .background(primary ? EtchTheme.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .foregroundStyle(primary ? EtchTheme.onAccent : destructive ? EtchTheme.destructive : EtchTheme.ink)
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
    let favoriteColors: [UIColor]
    @ObservedObject var canvasHandle: CanvasHandle

    private let colorNames = ["Ink", "Clay", "Blue", "Forest"]

    var body: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(DrawingToolKind.allCases) { item in
                    Button { tool = item } label: {
                        Label(item.title, systemImage: tool == item ? "checkmark" : item.symbol)
                    }
                }
            } label: {
                Label(tool.title, systemImage: tool.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(EtchTheme.ink, in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Drawing tool")
            .accessibilityValue(tool.title)

            Menu {
                Picker("Ink color", selection: $colorIndex) {
                    ForEach(favoriteColors.indices, id: \.self) { index in
                        Text(colorNames[index]).tag(index)
                    }
                }
                Picker("Stroke width", selection: $width) {
                    Text("Fine").tag(3.0)
                    Text("Regular").tag(7.0)
                    Text("Bold").tag(13.0)
                }
                Toggle("Draw with Finger", isOn: $fingerDrawing)
            } label: {
                Circle()
                    .fill(Color(uiColor: favoriteColors[colorIndex % favoriteColors.count]))
                    .frame(width: min(width + 8, 24), height: min(width + 8, 24))
                    .overlay { Circle().stroke(Color.white, lineWidth: 2) }
                    .frame(width: 48, height: 48)
                    .background(Color.white.opacity(0.86), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).stroke(EtchTheme.line) }
            }
            .accessibilityLabel("Ink settings")
            .accessibilityValue("\(colorNames[colorIndex % colorNames.count]), width \(Int(width))")

        Button { canvasHandle.undo() } label: { Image(systemName: "arrow.uturn.backward") }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Undo")

            Menu {
                Button { canvasHandle.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                Toggle("Draw with Finger", isOn: $fingerDrawing)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("More drawing options")
        }
        .padding(7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(Color.white.opacity(0.7)) }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 7)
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
