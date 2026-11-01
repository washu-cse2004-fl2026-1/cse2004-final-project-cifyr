import OSLog
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

struct NotebookEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebookID: UUID

    @StateObject private var canvasController = NotebookCanvasController()
    @StateObject private var history: EditorHistoryController
    @StateObject private var tools: InkToolState
    @StateObject private var session: InkGestureSession
    @State private var drawings: [UUID: PKDrawing] = [:]
    @State private var assetURLs: [UUID: URL] = [:]
    @State private var activePageID: UUID?
    @State private var showingControls = false
    @State private var showingGestureGuide = false
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportError: AppError?
    @State private var isAddingPage = false
    @State private var statusMessage: String?
    @State private var showingSwitcher = false
    @State private var tourHint: String?
    #if DEBUG
    // Counted when ink changes, not on every redraw: UI tests read it, and counting walks every stroke.
    @State private var strokeCounts: [UUID: Int] = [:]
    #endif
    @AppStorage("hasCompletedInkGuide") private var hasCompletedInkGuide = false
    @AppStorage(InkGestureTrace.enabledKey) private var gestureDiagnostics = false
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "editor")

    init(notebookID: UUID) {
        self.notebookID = notebookID
        let history = EditorHistoryController()
        let tools = InkToolState()
        _history = StateObject(wrappedValue: history)
        _tools = StateObject(wrappedValue: tools)
        _session = StateObject(wrappedValue: InkGestureSession(
            tools: tools,
            history: history,
            recognizer: InkGestureTextRecognizer()
        ))
    }

    var body: some View {
        ZStack {
            PagedNotebookCanvasView(
                pages: canvasPages,
                mode: canvasMode,
                configuration: drawingConfiguration,
                controller: canvasController,
                onDrawingChanged: drawingChanged,
                onStrokeCommitted: strokeCommitted,
                onRequestNextPage: requestNextPage,
                onActivePageChanged: setActivePage,
                onPencilAction: handlePencilAction,
                onFingerTap: { pageID, point in Task { await session.fingerTap(pageID: pageID, point: point) } },
                onEraserTap: { time, location, page in session.eraserTap(at: time, location: location, page: page) },
                history: CanvasHistoryActions(
                    undo: { session.undo() },
                    redo: { session.redo() },
                    canUndo: { history.canUndo },
                    canRedo: { history.canRedo }
                ),
                onEdgeSwipe: { setSwitcher(visible: true) }
            )
            .ignoresSafeArea()
            .accessibilityIdentifier(
                canvasMode == .canvas ? "notebook-canvas-workspace" : "notebook-pages-workspace"
            )
            .accessibilityValue(workspaceAccessibilityValue)
            // VoiceOver users get every ink glyph as a named action instead of drawing it.
            .accessibilityAction(named: "Open ink menu") {
                session.openMenu(pageID: nil, anchor: CGRect(x: canvasController.viewportSize.width - 82, y: 36, width: 64, height: 56))
            }
            .accessibilityAction(named: "Undo") { session.undo() }
            .accessibilityAction(named: "Redo") { session.redo() }
            .accessibilityAction(named: "Gesture guide") { showingGestureGuide = true }

            InkGestureOverlay(
                session: session,
                viewport: canvasController.viewport,
                canvasController: canvasController,
                showsDiagnostics: gestureDiagnostics,
                activePageID: activePageID ?? orderedPages.first?.id,
                currentPaper: orderedPages.first(where: { $0.id == (activePageID ?? orderedPages.first?.id) })?.paper,
                showsNewPage: canvasMode == .pages,
                onMore: { showingControls = true },
                onScreenshot: screenshotArea
            )
            .environment(\.colorScheme, .light)
            .ignoresSafeArea()
            // Paper is always light, so chrome that floats on it stays light too.
            minimalChrome
                .environment(\.colorScheme, .light)


            if let statusMessage {
                Text(statusMessage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.onAccent)
                    .padding(.horizontal, 17)
                    .frame(height: 46)
                    .background(EtchTheme.ink, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, statusBottomPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showingSwitcher {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { setSwitcher(visible: false) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                NotebookSwitcherView(
                    currentNotebookID: notebookID,
                    onSwitch: switchNotebook,
                    onNewNotebook: createAndOpenNotebook,
                    onLibrary: {
                        settleGestures()
                        Task {
                            await flushAllDrawings()
                            store.closeNotebook()
                        }
                    },
                    onClose: { setSwitcher(visible: false) }
                )
                .padding(.leading, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .gesture(
                    DragGesture(minimumDistance: 20).onEnded { value in
                        if value.translation.width < -60 { setSwitcher(visible: false) }
                    }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            // Above the notebook list, so the last tour step can be finished with the list open.
            onboardingLayer

            if isExporting {
                ProgressView("Preparing export")
                    .padding(.horizontal, 24)
                    .frame(height: 58)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .task(id: pageLoadKey) { await loadNotebookPages() }
        .onAppear(perform: configureSession)
        .onChange(of: session.milestone) { _, event in
            if let event { handleTour(.gesture(event.milestone)) }
        }
        .onChange(of: session.lastRejection) { _, rejection in
            guard store.tour?.step?.explainsMisses == true else { return }
            tourHint = rejection.flatMap(GestureTour.hint(for:))
        }
        #if DEBUG
        .task { await runSyntheticGestureScriptIfRequested() }
        .task { await runAutoScrollIfRequested() }
        #endif
        .sheet(isPresented: $showingControls) {
            EditorControlsSheet(
                notebookName: notebook?.name ?? "Notebook",
                pages: orderedPages,
                activePageID: activePageID,
                layoutMode: notebook?.layoutMode ?? .pages,
                tool: $tools.tool,
                colorIndex: $tools.colorIndex,
                penWidth: $tools.penWidth,
                canUndo: history.canUndo,
                canRedo: history.canRedo,
                onSelectPage: { pageID in
                    activePageID = pageID
                    store.setLastPageID(pageID, for: notebookID)
                    canvasController.scrollToPage(id: pageID)
                    showingControls = false
                },
                onAddPage: { Task { await addPage(scrollToNewPage: true) } },
                onPaper: applyPaper,
                onUndo: { session.undo() },
                onRedo: { session.redo() },
                onImportImage: { importingImage = true },
                onExportPNG: { Task { await exportPagePNG() } },
                onExportPDF: { Task { await exportNotebookPDF() } },
                onShowGuide: {
                    showingControls = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        showingGestureGuide = true
                    }
                },
                onShareGestureTrace: {
                    showingControls = false
                    shareURL = session.trace.fileURL
                }
            )
        }
        .sheet(isPresented: $showingGestureGuide) {
            GestureWalkthroughSheet(
                onComplete: { hasCompletedInkGuide = true },
                onStartTour: tourStarter,
                onOpenPractice: openPractice
            )
        }
        .sheet(isPresented: shareSheetBinding) {
            if let shareURL { ShareSheet(items: [shareURL]) }
        }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            Task {
                switch result {
                case .success(let url):
                    if let pageID = await store.importImage(from: url, into: notebookID) {
                        await loadNotebookPages()
                        activePageID = pageID
                        canvasController.scrollToPage(id: pageID)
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
            settleGestures()
            Task { await flushAllDrawings() }
        }
        .onDisappear {
            settleGestures()
            Task { await flushAllDrawings() }
        }
    }

    private var notebook: Notebook? {
        store.library.notebooks.first { $0.id == notebookID }
    }

    private var orderedPages: [NotePage] {
        notebook?.pages.sorted { $0.order < $1.order } ?? []
    }

    private var canvasPages: [NotebookCanvasPage] {
        let pages = canvasMode == .canvas ? Array(orderedPages.prefix(1)) : orderedPages
        return pages.map { page in
            NotebookCanvasPage(page: page, drawing: drawings[page.id] ?? PKDrawing(), assetURL: assetURLs[page.id])
        }
    }

    private var canvasMode: NotebookCanvasMode {
        notebook?.layoutMode == .canvas ? .canvas : .pages
    }

    private var drawingConfiguration: DrawingToolConfiguration {
        DrawingToolConfiguration(
            kind: tools.tool,
            color: tools.color,
            width: tools.penWidth,
            fingerDrawing: Self.fingerDrawsForUITests
        )
    }

    // The simulator has no Pencil, so UI tests draw real PencilKit strokes with a finger instead.
    #if DEBUG
    private static let fingerDrawsForUITests = UserDefaults.standard.bool(forKey: "EtchUITestFingerDrawing")
    #else
    private static let fingerDrawsForUITests = false
    #endif

    private var pageLoadKey: String {
        orderedPages.map { "\($0.id.uuidString)-\($0.paper.rawValue)" }.joined(separator: "|")
    }

    private var shareSheetBinding: Binding<Bool> {
        Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })
    }

    // The guided tour, or for a first-time writer the banner that offers it.
    @ViewBuilder
    private var onboardingLayer: some View {
        if let tour = store.tour {
            GestureTourCard(
                progress: tour,
                hint: tourHint,
                onBack: { moveTour { $0.back() } },
                onSkip: { moveTour { $0.advance() } },
                onEnd: endTour,
                onOpenGuide: { showingGestureGuide = true }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showingSwitcher ? .bottomTrailing : .bottom)
            .padding(.leading, showingSwitcher ? 344 : 0)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !hasCompletedInkGuide {
            InkGestureGuide(
                onTour: startTour,
                onOpen: {
                    showingGestureGuide = true
                },
                onDismiss: {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        hasCompletedInkGuide = true
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ink-gesture-guide")
        }
    }

    private var tourStarter: (() -> Void)? {
        guard store.tour == nil else { return nil }
        return { startTour() }
    }

    private var statusBottomPadding: CGFloat {
        if store.tour != nil { return 210 }
        return hasCompletedInkGuide ? 24 : 112
    }

    private var minimalChrome: some View {
        HStack(spacing: 8) {
            Button {
                setSwitcher(visible: !showingSwitcher)
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Notebooks")
            .accessibilityHint("Shows every notebook to switch to, and the library")
            .accessibilityIdentifier("open-switcher")

            Button {
                session.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(EtchIconButtonStyle())
            .disabled(!history.canUndo)
            .opacity(history.canUndo ? 1 : 0.4)
            .accessibilityLabel("Undo")
            .accessibilityIdentifier("undo")

            Button {
                session.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(EtchIconButtonStyle())
            .disabled(!history.canRedo)
            .opacity(history.canRedo ? 1 : 0.4)
            .accessibilityLabel("Redo")
            .accessibilityIdentifier("redo")

            Spacer()

            Button {
                showingGestureGuide = true
            } label: {
                Image(systemName: "questionmark")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Gesture guide")

            Button {
                if session.menu != nil {
                    session.closeMenu()
                } else {
                    let width = canvasController.viewportSize.width
                    session.openMenu(pageID: nil, anchor: CGRect(x: width - 82, y: 36, width: 64, height: 56))
                }
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: tools.tool.symbol)
                        .contentTransition(.symbolEffect(.replace.downUp))
                    Circle()
                        .fill(Color(uiColor: tools.color))
                        .frame(width: 11, height: 11)
                        .overlay { Circle().stroke(Color.white, lineWidth: 1.5) }
                        .offset(x: 3, y: 3)
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: tools.tool)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: tools.colorName)
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Writing controls")
            .accessibilityValue("\(tools.tool.title), \(tools.colorName), \(formattedWidth) point")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var workspaceAccessibilityValue: String {
        let pageID = activePageID ?? orderedPages.first?.id
        let index = (orderedPages.firstIndex { $0.id == pageID } ?? 0) + 1
        var value = "Page \(index) of \(max(orderedPages.count, 1))"
        #if DEBUG
        value += ", \(strokeCounts.values.reduce(0, +)) strokes"
        #endif
        return value
    }

    private var formattedWidth: String {
        tools.penWidth.rounded() == tools.penWidth ? "\(Int(tools.penWidth))" : String(format: "%.1f", tools.penWidth)
    }

    private func configureSession() {
        session.environment = InkGestureSession.Environment(
            drawing: { pageID in drawings[pageID] ?? PKDrawing() },
            applyDrawing: { drawing, pageID in applyDrawing(drawing, to: pageID) },
            paper: { pageID in orderedPages.first(where: { $0.id == pageID })?.paper ?? .blank },
            setPaper: { paper, pageID in
                Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
            },
            addPage: { Task { await addPage(scrollToNewPage: true) } },
            showStatus: { message in showStatus(message) },
            feedback: { UIImpactFeedbackGenerator(style: .soft).impactOccurred() },
            zoomScale: { canvasController.zoomScale },
            visibleRect: { pageID in canvasController.visibleRect(on: pageID) },
            dissolveInk: { strokes, pageID in canvasController.dissolveInk(strokes, on: pageID) }
        )
    }

    private func setSwitcher(visible: Bool) {
        if visible { settleGestures() }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { showingSwitcher = visible }
        if visible { handleTour(.notebooksOpened) }
    }

    private func startTour() {
        settleGestures()
        tourHint = nil
        Task {
            await flushAllDrawings()
            await store.startTour()
        }
    }

    private func endTour() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { store.endTour() }
        hasCompletedInkGuide = true
    }

    private func moveTour(_ change: (inout GestureTourProgress) -> Void) {
        guard var tour = store.tour else { return }
        change(&tour)
        tourHint = nil
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { store.tour = tour }
    }

    // A finished step shows its check for a moment, then the next step slides in.
    private func handleTour(_ event: GestureTourEvent) {
        guard var tour = store.tour, tour.handle(event) else { return }
        logger.info("Tour step \(tour.step?.id ?? "?", privacy: .public) done by \(String(describing: event), privacy: .public)")
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { store.tour = tour }
        tourHint = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let index = tour.index
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard var current = store.tour, current.index == index, current.completed else { return }
            current.advance()
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { store.tour = current }
        }
    }

    // Saves this notebook's ink before the editor is replaced by the next one.
    private func switchNotebook(to id: UUID) {
        settleGestures()
        Task {
            await flushAllDrawings()
            await store.openNotebook(id: id)
        }
    }

    private func createAndOpenNotebook() {
        let number = store.library.notebooks.count + 1
        Task {
            await flushAllDrawings()
            if let id = await store.createNotebook(name: "Notebook \(number)", paper: .ruled) {
                await store.openNotebook(id: id)
            }
        }
    }

    private func openPractice() {
        settleGestures()
        Task {
            await flushAllDrawings()
            await store.openPracticeNotebook()
        }
    }

    private func settleGestures() {
        session.flushDeferred()
        session.dismissProposal(reason: "editor left")
        session.endSelection()
    }

    private func drawingChanged(pageID: UUID, drawing: PKDrawing) {
        drawings[pageID] = drawing
        countStrokes(drawing, on: pageID)
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: drawing)
    }

    private func strokeCommitted(pageID: UUID, before: PKDrawing, after: PKDrawing, penHold: TimeInterval) {
        session.strokeCommitted(pageID: pageID, before: before, after: after, penHold: penHold)
    }

    private func countStrokes(_ drawing: PKDrawing, on pageID: UUID) {
        #if DEBUG
        strokeCounts[pageID] = drawing.strokes.count
        #endif
    }

    private func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        drawings[pageID] = drawing
        countStrokes(drawing, on: pageID)
        canvasController.applyDrawing(drawing, to: pageID)
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: drawing)
    }

    private func setActivePage(_ pageID: UUID) {
        activePageID = pageID
        store.setLastPageID(pageID, for: notebookID)
    }

    private func requestNextPage(_ terminalPageID: UUID) {
        guard notebook?.layoutMode == .pages,
              orderedPages.last?.id == terminalPageID,
              !isAddingPage else { return }
        Task { await addPage(scrollToNewPage: true) }
    }

    private func addPage(scrollToNewPage: Bool) async {
        guard !isAddingPage else { return }
        isAddingPage = true
        defer { isAddingPage = false }
        session.flushDeferred()
        session.dismissProposal(reason: "page added")
        guard let newPageID = await store.addPage(to: notebookID) else { return }
        drawings[newPageID] = PKDrawing()
        activePageID = newPageID
        store.setLastPageID(newPageID, for: notebookID)
        if scrollToNewPage {
            try? await Task.sleep(for: .milliseconds(80))
            canvasController.scrollToPage(id: newPageID)
        }
        showStatus("New page")
    }

    private func applyPaper(_ paper: PaperStyle) {
        guard let pageID = activePageID ?? orderedPages.first?.id else { return }
        let oldPaper = orderedPages.first(where: { $0.id == pageID })?.paper ?? .blank
        guard oldPaper != paper else { return }
        Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
        history.record(name: "Change paper") {
            Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: oldPaper) }
        } redo: {
            Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
        }
        showStatus(paper.title)
    }

    private func handlePencilAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .switchPrevious:
            let oldTool = tools.tool
            tools.tool = tools.previousTool
            tools.previousTool = oldTool
            showStatus(tools.tool.title)
        case .showColorPalette, .showInkAttributes, .showContextualPalette:
            showingControls = true
        case .ignore, .runSystemShortcut:
            break
        case .switchEraser:
            session.togglePenEraser()
        @unknown default:
            break
        }
    }

    private func loadNotebookPages() async {
        let pages = canvasMode == .canvas ? Array(orderedPages.prefix(1)) : orderedPages
        for page in pages {
            if drawings[page.id] == nil {
                let drawing = await store.loadDrawing(notebookID: notebookID, pageID: page.id)
                drawings[page.id] = drawing
                countStrokes(drawing, on: page.id)
            }
            if let asset = page.backgroundAsset, assetURLs[page.id] == nil {
                assetURLs[page.id] = await store.assetURL(notebookID: notebookID, asset: asset)
            }
        }
        if activePageID == nil {
            let saved = store.lastPageID(for: notebookID)
            activePageID = pages.contains(where: { $0.id == saved }) ? saved : pages.first?.id
        }
        if let activePageID { store.setLastPageID(activePageID, for: notebookID) }
    }

    private func flushAllDrawings() async {
        for (pageID, drawing) in drawings {
            await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawing)
        }
    }

    private func exportPagePNG() async {
        guard let notebook,
              let pageID = activePageID ?? orderedPages.first?.id,
              let page = orderedPages.first(where: { $0.id == pageID }) else { return }
        isExporting = true
        showingControls = false
        defer { isExporting = false }
        do {
            await flushAllDrawings()
            shareURL = try await ExportService.pagePNG(
                notebook: notebook,
                page: page,
                drawing: drawings[pageID] ?? PKDrawing(),
                store: store
            )
        } catch {
            exportError = AppError(title: "PNG export failed", message: error.localizedDescription)
        }
    }

    private func exportNotebookPDF() async {
        guard let notebook else { return }
        isExporting = true
        showingControls = false
        defer { isExporting = false }
        do {
            await flushAllDrawings()
            shareURL = try await ExportService.notebookPDF(notebook: notebook, store: store)
        } catch {
            exportError = AppError(title: "PDF export failed", message: error.localizedDescription)
        }
    }

    // Copies the picture so it can be pasted anywhere, and offers the share sheet to save or send it.
    private func screenshotArea(pageID: UUID, rect: CGRect) {
        guard let page = orderedPages.first(where: { $0.id == pageID }) else { return }
        let image = ExportService.areaImage(
            page: page,
            drawing: drawings[pageID] ?? PKDrawing(),
            assetURL: assetURLs[pageID],
            rect: rect
        )
        UIPasteboard.general.image = image
        session.endSelection()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Etch Screenshot.png")
        do {
            guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
            try data.write(to: url, options: .atomic)
            shareURL = url
            showStatus("Screenshot copied")
        } catch {
            exportError = AppError(title: "Screenshot failed", message: "Could not write \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func showStatus(_ message: String) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { statusMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard statusMessage == message else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { statusMessage = nil }
        }
    }

    #if DEBUG
    // UI tests pass -EtchSyntheticGesture "<words>" to write and circle synthesized handwriting through the real session and canvas.
    private func runAutoScrollIfRequested() async {
        guard UserDefaults.standard.bool(forKey: "EtchAutoScroll") else { return }
        let opened = ContinuousClock.now
        while drawings.count < orderedPages.count { try? await Task.sleep(for: .milliseconds(20)) }
        print("ETCH-PERF opened \(orderedPages.count) pages in \(ContinuousClock.now - opened)")
        try? await Task.sleep(for: .seconds(3))
        canvasController.runAutoScroll()
    }

    private func runSyntheticGestureScriptIfRequested() async {
        guard let words = UserDefaults.standard.string(forKey: "EtchSyntheticGesture"), !words.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(900))
        guard let pageID = activePageID ?? orderedPages.first?.id else { return }
        if words.hasPrefix("@write:") {
            for stroke in InkGestureSynthesizer.handwriting(String(words.dropFirst(7)), origin: CGPoint(x: 220, y: 320)) {
                injectSyntheticStroke(stroke, pageID: pageID)
                try? await Task.sleep(for: .milliseconds(40))
            }
            session.flushDeferred()
            return
        }
        if words == "@square" {
            // Centered on screen so a UI test can tap it without knowing the page layout.
            let visible = canvasController.visibleRect(on: pageID) ?? CGRect(x: 0, y: 0, width: 800, height: 800)
            let box = CGRect(x: visible.midX - 120, y: visible.midY - 120, width: 240, height: 240)
            injectSyntheticStroke(InkGestureSynthesizer.polyline([
                CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY + 2)
            ]), pageID: pageID)
            session.flushDeferred()
            session.dismissProposal(reason: "test shape")
            return
        }
        if words == "@bar" {
            injectSyntheticStroke(
                InkGestureSynthesizer.loop(around: CGRect(x: 260, y: 420, width: 240, height: 26), padding: 12),
                pageID: pageID
            )
            return
        }
        let text = InkGestureSynthesizer.handwriting(words, origin: CGPoint(x: 220, y: 320))
        for stroke in text {
            injectSyntheticStroke(stroke, pageID: pageID)
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(900))
        injectSyntheticStroke(InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: text)), pageID: pageID)
        // -EtchSyntheticConfirm YES taps the proposal once it's read, for recording the confirm animation.
        guard UserDefaults.standard.bool(forKey: "EtchSyntheticConfirm") else { return }
        for _ in 0..<100 where session.proposal?.isReading != false { try? await Task.sleep(for: .milliseconds(30)) }
        try? await Task.sleep(for: .milliseconds(1200))
        await session.confirmProposal()
    }

    private func injectSyntheticStroke(_ stroke: PKStroke, pageID: UUID) {
        let before = drawings[pageID] ?? PKDrawing()
        let after = PKDrawing(strokes: before.strokes + [stroke])
        applyDrawing(after, to: pageID)
        session.strokeCommitted(pageID: pageID, before: before, after: after)
    }
    #endif
}
