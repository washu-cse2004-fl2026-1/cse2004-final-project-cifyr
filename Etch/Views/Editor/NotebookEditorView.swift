import OSLog
import PencilKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct NotebookEditorView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var inkblot: InkblotTransitionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let notebookID: UUID

    @StateObject private var canvasController = NotebookCanvasController()
    @StateObject private var history: EditorHistoryController
    @StateObject private var tools: InkToolState
    @StateObject private var session: InkGestureSession
    // Writing together in a shared notebook; inactive for everything else.
    @StateObject private var liveWriting = LiveWriting()
    @State private var sharingNotebook: Notebook?
    @State private var phoneMode: PhoneEditorMode = .read
    @State private var phoneText = ""
    // The typed block the composer is rewriting, when it was opened from Edit.
    @State private var editingTyped: (block: InkGestureSession.TypedBlock, pageID: UUID)?
    @State private var writeOn: (ink: WriteOnInk, started: Date)?
    // Each page's ink. A reference, so ink the canvas drew (and already shows) doesn't re-render the whole editor on
    // every stroke; changes the canvas must be handed bump `drawingsRevision` instead.
    @State private var drawings = PageDrawings()
    @State private var drawingsRevision: UInt64 = 0
    // Pages changed since the last flush; a reference so marking one doesn't re-render the editor.
    @State private var unsavedPages = PageIDSet()
    @State private var handedInk = HandedInk()
    // Names this editor's suspend hook in the store, so a closing editor never clears the next one's.
    @State private var editorID = UUID()
    @State private var assetURLs: [UUID: URL] = [:]
    // A reference, so pages scrolling past don't re-render the editor; read through `activePageID`.
    @State private var activePage = ActivePageState()
    @State private var showingControls = false
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportingNotebook = false
    @State private var exportError: AppError?
    @State private var typedText = ""
    @State private var isAddingPage = false
    @State private var statusMessage: String?
    @State private var showingSwitcher = false
    @State private var switcherFromKeyboard = false
    @State private var tourHint: String?
    @State private var railToolFrame: CGRect = .zero
    @State private var inkFan: IslandInkFan?
    // The island's area in window points, to place the ink fan from where the finger is.
    @State private var chromeFrame: CGRect = .zero
    @AppStorage(WritingHand.storageKey) private var writingHandRaw = ""
    // Empty until the island is thrown somewhere; then the edge it docked on and how far along it.
    @AppStorage("islandEdge") private var islandEdgeRaw = ""
    @AppStorage("islandPosition") private var islandPosition = 0.42
    @State private var islandDrag: CGSize = .zero
    @State private var islandSize: CGSize = CGSize(width: 54, height: 220)
    @State private var imageURLs: [String: URL] = [:]
    // Image frames ahead of the library: mid-drag frames, and saved ones until the store has them.
    @State private var liveImages: [UUID: [PageImage]] = [:]
    // Counted when ink changes, and only for UI tests: they read it, and each count re-renders the editor.
    @State private var strokeCounts: [UUID: Int] = [:]
    @State private var showingPageEditor = false
    // A circled "help" and a circled "rename" with no name after it.
    @State private var showingCommands = false
    @State private var renamingNotebook = false
    // A circled "image" waiting for the photo picker.
    @State private var choosingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var loadingPhoto = false
    // Off until the opening view is restored, so the page the canvas shows first isn't saved over where the writer was.
    @State private var viewportGate = ViewportGate()
    // A reference, so refreshing it while the body reads it doesn't re-render the editor.
    @State private var pagesCache = OrderedPagesCache()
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
                onShapePlaced: { pageID, name in session.shapePlaced(name, pageID: pageID) },
                onShapeHandleBegan: { pageID, point, reach in session.beginShapeHandleDrag(pageID: pageID, at: point, radius: reach) },
                onShapeHandleMoved: { point in session.moveShapeHandle(to: point) },
                onShapeHandleEnded: { cancelled in session.endShapeHandleDrag(cancelled: cancelled) },
                onRequestNextPage: requestNextPage,
                onActivePageChanged: setActivePage,
                onPencilAction: handlePencilAction,
                onFingerTap: { pageID, point in
                    guard !isReadOnly else { return }
                    Task { await session.fingerTap(pageID: pageID, point: point) }
                },
                onEraserTap: { time, began, location, page in
                    guard !isReadOnly else { return }
                    session.eraserTap(at: time, began: began, location: location, page: page)
                },
                history: CanvasHistoryActions(
                    undo: { session.undo() },
                    redo: { session.redo() },
                    canUndo: { history.canUndo },
                    canRedo: { history.canRedo }
                ),
                onEdgeSwipe: { setSwitcher(visible: true) },
                onPencilActivity: pencilActivity,
                selectionContains: selectionContains(_:),
                onSelectionDrag: dragSelection,
                onSelectionPinch: pinchSelection,
                onLivePoints: liveWriting.isActive && liveWriting.canWrite ? { page, points, ended in
                    liveWriting.points(page: page, points: points, ended: ended, color: tools.color, width: tools.penWidth)
                } : nil
            )
            .ignoresSafeArea()
            .accessibilityIdentifier(
                canvasMode == .canvas ? "notebook-canvas-workspace" : "notebook-pages-workspace"
            )
            .modifier(WorkspaceAccessibilityValue(
                activePage: activePage,
                pageIDs: orderedPages.map(\.id),
                // Only pages still in the notebook, so a test sees a deleted page's ink leave and come back.
                strokeCount: Self.countsStrokesForUITests ? orderedPages.reduce(0) { $0 + (strokeCounts[$1.id] ?? 0) } : nil
            ))
            // VoiceOver users get every ink glyph as a named action instead of drawing it.
            .accessibilityAction(named: "Open ink menu") { toggleToolMenu() }
            .accessibilityAction(named: "Undo") { session.undo() }
            .accessibilityAction(named: "Redo") { session.redo() }

            gestureOverlay
            .environment(\.colorScheme, .light)
            .ignoresSafeArea()

            if let live = liveWriting.live {
                LiveInkOverlay(live: live, viewport: canvasController.viewport, controller: canvasController)
                    .ignoresSafeArea()
            }
            if let writeOn {
                WriteOnOverlay(writing: writeOn.ink, started: writeOn.started, viewport: canvasController.viewport, controller: canvasController)
                    .ignoresSafeArea()
            }
            // The iPhone wears the iPad's chrome: the island, the binder title and the dog-ear, with the finger as the pen.
            livePresence
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 6)
                .padding(.trailing, 64)
                .environment(\.colorScheme, .light)
                .zIndex(1)
            // Paper is always light, so chrome that floats on it stays light too. Above the index's wash, so the
            // pens and undo stay in reach while it's open.
            // The phone's notebook list spans the screen, so the island steps aside while it's open.
            if !(EtchDevice.isPhone && showingSwitcher) {
                minimalChrome
                    .environment(\.colorScheme, .light)
                    .zIndex(2)
            }
            if EtchDevice.isPhone && phoneMode == .type {
                phoneComposer
                    .environment(\.colorScheme, .light)
                    .zIndex(4)
            }


            if let statusMessage {
                StatusPill(message: statusMessage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, statusBottomPadding)
                    // Written out left to right, like the word it says.
                    .transition(.graphiteSketch(from: .leading, seed: "status"))
            }

            binderMarks
                .environment(\.colorScheme, .light)

            if showingSwitcher {
                // The page fades back under the index rather than going dark.
                GraphitePalette.wash
                    .ignoresSafeArea()
                    .onTapGesture { setSwitcher(visible: false) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                GeometryReader { proxy in
                    NotebookSwitcherView(
                        currentNotebookID: notebookID,
                        onSwitch: switchNotebook,
                        onClose: { setSwitcher(visible: false) },
                        prepareExport: flushAllDrawings,
                        // Room left for the search line, crumb and footer, with the page still showing below.
                        maxListHeight: max(200, proxy.size.height - 260),
                        focusesSearch: switcherFromKeyboard,
                        onAddImagePage: addImagePageFromSettings
                    )
                    .environment(\.colorScheme, .light)
                    .padding(.top, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(.horizontal, 16)
                .transition(.graphiteSketch(from: .top, seed: "switcher"))
            }

            // Above the index, so the corner that opened it also closes it.
            BinderDogEar(indexOpen: showingSwitcher) { setSwitcher(visible: !showingSwitcher) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .environment(\.colorScheme, .light)

            if !EtchDevice.isPhone {
                // Above the notebook list, so the last tour step can be finished with the list open.
                onboardingLayer
                    .zIndex(3)
            }

            if isExporting {
                ProgressView("Preparing export")
                    .padding(.horizontal, 24)
                    .frame(height: 58)
                    .etchFloating(Capsule())
            }
        }
        .task(id: pageLoadKey) { await loadNotebookPages() }
        .task { await restoreViewportWhenReady() }
        .onAppear(perform: configureSession)
        .onChange(of: store.pageToReveal) { _, reveal in
            guard let reveal, reveal.notebookID == notebookID else { return }
            Task { await revealPage(reveal) }
        }
        .onChange(of: wantsRejections, initial: true) { _, wants in session.reportsRejections = wants }
        // Choosing a writing hand puts the island back under the other hand.
        .onChange(of: writingHandRaw) { _, _ in islandEdgeRaw = "" }
        .onChange(of: session.milestone) { _, event in
            if let event { handleTour(.gesture(event.milestone)) }
        }
        .background {
            GestureRejectionWatcher(state: session.rejection) { rejection in
                guard store.tour?.step?.explainsMisses == true else { return }
                tourHint = rejection.flatMap(GestureTour.hint(for:))
            }
        }
        #if DEBUG
        .task { await runSyntheticGestureScriptIfRequested() }
        .task { await runAutoScrollIfRequested() }
        .task { await showSwitcherIfRequested() }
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
                    activePage.id = pageID
                    store.setLastPageID(pageID, for: notebookID)
                    canvasController.scrollToPage(id: pageID)
                    showingControls = false
                },
                onAddPage: { Task { await addPage(scrollToNewPage: true) } },
                onPaper: applyPaper,
                onUndo: { session.undo() },
                onRedo: { session.redo() },
                onImportImage: {
                    guard canvasMode != .canvas else { return showStatus("A canvas can't hold image pages") }
                    importingImage = true
                },
                onExportPNG: { Task { await exportPagePNG() } },
                onExportPDF: {
                    showingControls = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        exportingNotebook = true
                    }
                },
                onShareGestureTrace: {
                    showingControls = false
                    InkGestureTrace.drain()
                    shareURL = session.trace.fileURL
                },
                onEditPages: {
                    showingControls = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        openPageEditor()
                    }
                }
            )
        }
        .sheet(isPresented: $showingPageEditor) {
            PageEditorSheet(
                notebookID: notebookID,
                startPageID: activePageID ?? store.lastPageID(for: notebookID),
                onDelete: { pageID in await deletePage(pageID) },
                onUndo: { session.undo() },
                onGoTo: { pageID in goToPage(pageID) }
            )
            .environmentObject(store)
        }
        .sheet(isPresented: $showingCommands) { InkCommandListSheet() }
        .sheet(isPresented: $renamingNotebook) {
            NameEntrySheet(title: "Rename Notebook", prompt: "Notebook name", initialValue: notebook?.name ?? "") { name in
                logger.info("Renaming notebook \(notebookID.uuidString, privacy: .public) to \(name, privacy: .public) from a circled rename")
                await store.renameNotebook(id: notebookID, name: name)
            }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task { await placePickedPhoto(item) }
        }
        .onChange(of: choosingPhoto) { _, open in
            guard !open else { return }
            // The picker closes before its pick arrives; only a close with nothing picked gives the word back to undo.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !choosingPhoto, photoItem == nil, !loadingPhoto, session.pendingImagePick != nil {
                    session.finishImagePick(nil)
                }
            }
        }
        .sheet(isPresented: shareSheetBinding) {
            if let shareURL { ShareSheet(items: [shareURL]) }
        }
        .sheet(isPresented: $exportingNotebook) {
            if let notebook { NotebookExportSheet(notebook: notebook, currentPageID: activePageID, prepare: flushAllDrawings) }
        }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            Task {
                switch result {
                case .success(let url):
                    if let pageID = await store.importImage(from: url, into: notebookID) {
                        await loadNotebookPages()
                        activePage.id = pageID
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
        // A circled "text": what's typed here is written on the page in the writer's hand.
        .alert("Write in your hand", isPresented: Binding(
            get: { session.typing != nil },
            set: { shown in if !shown, session.typing != nil { session.finishTyping(nil) } }
        )) {
            TextField("Type what to write", text: $typedText)
                .accessibilityIdentifier("type-text-field")
            Button("Write") {
                session.finishTyping(typedText)
                typedText = ""
            }
            .accessibilityIdentifier("type-text-write")
            Button("Cancel", role: .cancel) {
                session.finishTyping(nil)
                typedText = ""
            }
        }
        // Leaving the foreground is handled by the store's suspend save, which runs this editor's settle and flush
        // inside its background time (configureSession).
        .sheet(item: $sharingNotebook) { notebook in
            if let api = SyncController.current?.shared?.api {
                ShareNotebookSheet(notebook: notebook, api: api) { anyone in
                    await store.setNotebookShared(notebook.id, anyone)
                    if anyone { startLiveWriting() } else { liveWriting.stop() }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { liveWriting.live?.reconnectNow() }
        }
        .onDisappear {
            EventLog.shared.record("nav.notebook.close", ["notebook": notebookID.uuidString])
            liveWriting.stop()
            settleGestures()
            let editorID = editorID
            Task {
                await flushAllDrawings()
                store.clearSyncedInkHandler(owner: editorID)
                store.clearSuspendPreparation(owner: editorID)
                // The session's closures and undo steps hold this view; dropping them frees the notebook's ink.
                session.detachFromEditor()
            }
        }
    }

    private var activePageID: UUID? { activePage.id }

    private var notebook: Notebook? {
        pagesCache.lookup(notebookID, in: store.library).notebook
    }

    private var orderedPages: [NotePage] {
        pagesCache.lookup(notebookID, in: store.library).pages
    }

    private var canvasPages: [NotebookCanvasPage] {
        // Read so SwiftUI re-renders when drawings the canvas doesn't show yet change.
        _ = drawingsRevision
        let pages = canvasMode == .canvas ? Array(orderedPages.prefix(1)) : orderedPages
        return pages.map { page in
            NotebookCanvasPage(
                page: page,
                // One shared empty drawing: PKDrawing equality isn't by content, so a fresh one on every render would
                // make each still-loading page's canvas reset, even under a stroke being drawn.
                drawing: drawings[page.id] ?? PageDrawingLoad.empty,
                assetURL: assetURLs[page.id],
                imageURLs: imageURLs,
                liveImages: liveImages[page.id],
                isLoaded: drawings.isLoaded(page.id)
            )
        }
    }

    private var wantsRejections: Bool {
        gestureDiagnostics || store.tour?.step?.explainsMisses == true
    }

    private var canvasMode: NotebookCanvasMode {
        notebook?.layoutMode == .canvas ? .canvas : .pages
    }

    private var drawingConfiguration: DrawingToolConfiguration {
        DrawingToolConfiguration(
            kind: tools.tool,
            color: tools.color,
            width: tools.penWidth,
            // The iPhone has no Pencil: one finger writes, as the Pencil does on the iPad, and two scroll and zoom.
            fingerDrawing: Self.fingerDrawsForUITests || EtchDevice.isPhone,
            readOnly: isReadOnly
        )
    }

    // Shared with this account to view: the page takes no ink.
    private var isReadOnly: Bool {
        liveWriting.isActive ? !liveWriting.canWrite : notebook?.canEdit == false
    }

    // The iPhone's chrome: the notebook's name (the way to other notebooks) and who's here along the top, and the
    // bar for typing, drawing and undo along the bottom, above the keyboard while typing.
    // Typing on the iPhone: the composer rises over the page, and what's written lands in the learned hand.
    private var phoneComposer: some View {
        PhoneComposer(text: $phoneText, onWrite: writeTypedText, onCancel: {
            phoneText = ""
            editingTyped = nil
            phoneMode = .read
        })
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onAppear { settleGestures() }
        .onChange(of: isReadOnly) { _, readOnly in if readOnly { phoneMode = .read } }
    }

    // Lays the text out in the middle of the view, writes it and leaves it picked up to drag or pinch to size.
    private func writeTypedText() {
        let text = phoneText
        guard let pageID = activePageID ?? orderedPages.first?.id else {
            logger.notice("Typed text with no page on screen; nothing written")
            return
        }
        guard drawings.isLoaded(pageID) else {
            showStatus("This page is still opening")
            return
        }
        let ink = PKInk(DrawingToolConfiguration.penInk, color: tools.color)
        let editing = editingTyped
        let laid = editing.map { session.relayTyped(text, replacing: $0.block, pageID: $0.pageID) }
            ?? session.layTyped(text, pageID: pageID, ink: ink, width: CGFloat(tools.penWidth))
        guard let typed = laid else {
            showStatus(editing == nil ? "Couldn't fit that on this page" : "Couldn't rewrite that text")
            return
        }
        phoneText = ""
        editingTyped = nil
        phoneMode = .read
        // Placed and picked up at once, not after drawing it on, so it can be dragged or pinched straight away.
        session.placeTyped(typed)
        showStatus("Drag it where you want it")
    }

    // Who's here and the share button: shown for a shared notebook, and for one's own when signed in to sync.
    @ViewBuilder
    private var livePresence: some View {
        if let live = liveWriting.live {
            LivePresenceBar(live: live, role: liveWriting.role, onShare: liveWriting.role == nil ? { sharingNotebook = notebook } : nil)
        } else if canShare {
            Button { sharingNotebook = notebook } label: {
                GraphiteIcon(.share, size: 22, ink: .graphiteSoft, seed: "editor-share")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share notebook")
            .accessibilityIdentifier("editor-share")
        }
    }

    private var canShare: Bool {
        guard let notebook, notebook.sharedFrom == nil, !notebook.isQuickNote else { return false }
        return SyncController.current?.account?.session != nil && SyncController.current?.shared != nil
    }

    private func startLiveWriting() {
        guard let notebook else { return }
        let account = SyncController.current?.account
        liveWriting.start(notebook: notebook, baseURL: account?.config?.syncURL, userID: account?.session?.userID)
        guard liveWriting.isActive else { return }
        for pageID in drawings.loaded {
            if let drawing = drawings[pageID] { liveWriting.seen(drawing, pageID: pageID) }
        }
        if let page = activePageID { liveWriting.pageShown(page) }
    }

    // The simulator has no Pencil, so UI tests draw real PencilKit strokes with a finger instead.
    #if DEBUG
    private static let fingerDrawsForUITests = UserDefaults.standard.bool(forKey: "EtchUITestFingerDrawing")
    // Every UI test launch sets a library root; a Debug build on an iPad otherwise behaves like Release.
    static let countsStrokesForUITests = ProcessInfo.processInfo.environment["ETCH_UI_TEST_ROOT"] != nil
    #else
    private static let fingerDrawsForUITests = false
    static let countsStrokesForUITests = false
    #endif

    // A new background (from the page editor) reloads the page's picture too.
    private var pageLoadKey: String {
        orderedPages.map { "\($0.id.uuidString)-\($0.paper.rawValue)-\($0.backgroundAsset?.filename ?? "")" }.joined(separator: "|")
    }

    private var shareSheetBinding: Binding<Bool> {
        Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })
    }

    // The guided tour, or for a first-time writer the banner that offers it.
    @ViewBuilder
    private var onboardingLayer: some View {
        if writingHand == nil {
            HandQuestionView(onPick: pickHand)
                .transition(.graphiteSmudge)
        } else if let tour = store.tour {
            GestureTourCard(
                progress: tour,
                hint: tourHint,
                onBack: { moveTour { $0.back() } },
                onSkip: { moveTour { $0.advance() } },
                onEnd: endTour
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showingSwitcher ? .bottomTrailing : .bottom)
            .padding(.leading, showingSwitcher ? 344 : 0)
            .padding(.bottom, 20)
            .transition(.graphiteSketch(from: .bottom, seed: "tour"))
        } else if !hasCompletedInkGuide {
            InkGestureGuide(
                onTour: startTour,
                onDismiss: {
                    withAnimation(GraphiteMotion.motion(GraphiteMotion.lift, reduceMotion: reduceMotion)) {
                        hasCompletedInkGuide = true
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 24)
            .transition(.graphiteSketch(from: .bottom, seed: "ink-guide"))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ink-gesture-guide")
        }
    }

    private var statusBottomPadding: CGFloat {
        if EtchDevice.isPhone { return phoneMode == .type ? 150 : 24 }
        if store.tour != nil { return 210 }
        return hasCompletedInkGuide ? 24 : 112
    }

    private var writingHand: WritingHand? { WritingHand(rawValue: writingHandRaw) }
    // The rail goes under the free hand: the left edge for right-handed writers, the right edge for lefties.
    private var railOnLeft: Bool { writingHand != .left }

    private var gestureOverlay: InkGestureOverlay {
        let pages = orderedPages
        let activePage = activePage
        return InkGestureOverlay(
            session: session,
            viewport: canvasController.viewport,
            dragState: session.dragState,
            shapeEdit: session.shapeEdit,
            canvasController: canvasController,
            showsDiagnostics: gestureDiagnostics,
            // Read when the menu shows, so scrolling to another page doesn't re-render the editor.
            activePageID: { activePage.id ?? pages.first?.id },
            paper: { pageID in pages.first { $0.id == pageID }?.paper },
            showsNewPage: canvasMode == .pages,
            onCapture: captureSelection,
            onShare: shareSelection,
            onCopyPicture: copySelectionPicture,
            onEditTyped: EtchDevice.isPhone && !isReadOnly ? { block in
                guard let pageID = session.selection?.pageID else { return }
                logger.info("Editing \(block.text.count) typed characters on page \(pageID.uuidString, privacy: .public)")
                editingTyped = (block, pageID)
                phoneText = block.text
                session.endSelection()
                phoneMode = .type
            } : nil,
            islandIsVertical: islandEdge.isVertical
        )
    }

    private var minimalChrome: some View {
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size)
            let center = islandCenter(in: area)
            island(throwingFrom: center, in: area)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { islandSize = $0 }
                .position(x: center.x + islandDrag.width, y: center.y + islandDrag.height)
            if let inkFan {
                IslandInkFanView(fan: inkFan, current: tools.inkColor, reduceMotion: reduceMotion)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chromeFrame = $0 }
        .padding(12)
    }

    // The island docks on whichever edge it's thrown toward and stays there. Until it's moved it sits under the free
    // hand, a little above the middle.
    private var islandEdge: IslandEdge { IslandEdge(rawValue: islandEdgeRaw) ?? (railOnLeft ? .left : .right) }

    private func islandCenter(in area: CGRect) -> CGPoint {
        let half = CGSize(width: islandSize.width / 2, height: islandSize.height / 2)
        let along = islandEdgeRaw.isEmpty ? 0.42 : islandPosition
        switch islandEdge {
        case .left, .right:
            let y = min(max(area.height * along, half.height), max(half.height, area.height - half.height))
            return CGPoint(x: islandEdge == .left ? half.width : area.width - half.width, y: y)
        case .top, .bottom:
            let x = min(max(area.width * along, half.width), max(half.width, area.width - half.width))
            return CGPoint(x: x, y: islandEdge == .top ? half.height : area.height - half.height)
        }
    }

    // Uses where the flick was heading, not just where the finger let go, so a short throw still reaches the edge.
    private func throwIsland(from center: CGPoint, by value: DragGesture.Value, in area: CGRect) {
        let landing = CGPoint(x: center.x + value.predictedEndTranslation.width, y: center.y + value.predictedEndTranslation.height)
        let distances: [(IslandEdge, CGFloat)] = [
            (.left, landing.x), (.right, area.width - landing.x), (.top, landing.y), (.bottom, area.height - landing.y)
        ]
        let edge = distances.min { $0.1 < $1.1 }?.0 ?? islandEdge
        let along = edge.isVertical ? landing.y / max(area.height, 1) : landing.x / max(area.width, 1)
        logger.info("Island thrown to the \(edge.rawValue, privacy: .public) edge at \(along)")
        withAnimation(GraphiteMotion.motion(GraphiteMotion.settle, reduceMotion: reduceMotion)) {
            islandEdgeRaw = edge.rawValue
            islandPosition = min(max(along, 0.08), 0.92)
            islandDrag = .zero
        }
        if session.menu?.beside == true { session.closeMenu() }
    }

    // Everything reached for mid-sentence, in one island under the free hand: tools, then undo and redo. The
    // notebooks live behind the dog-ear in the top-right corner.
    private func island(throwingFrom center: CGPoint, in area: CGRect) -> some View {
        let layout = islandEdge.isVertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        return layout {
            FingerOnlyButton(action: toggleToolMenu, selected: session.menu?.beside == true, name: "Pens and paper", pressSlide: inkFanSlide) {
                ZStack(alignment: .bottomTrailing) {
                    GraphiteIcon(tools.tool.graphiteIcon, size: 30, seed: "island-tool-\(tools.tool.rawValue)")
                        .id(tools.tool)
                        .transition(.graphiteSketch(from: .leading, seed: "island-tool"))
                    // The ink in use, scribbled on like a swatch.
                    // The ink in use, as a solid swatch: a thin ring is too small to tell blue from black.
                    Circle()
                        .fill(Color(uiColor: tools.color))
                        .frame(width: 12, height: 12)
                        .overlay { Circle().stroke(GraphitePalette.sheet, lineWidth: 1.5) }
                        .offset(x: 3, y: 3)
                }
                .animation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion), value: tools.tool)
                .animation(GraphiteMotion.motion(GraphiteMotion.quick, reduceMotion: reduceMotion), value: tools.colorName)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { railToolFrame = $0 }
            .accessibilityLabel("Writing controls")
            .accessibilityValue("\(tools.tool.title), \(tools.colorName), \(inkWidthLabel(tools.penWidth)) point")

            // The iPhone's one addition: typing, written in the learned hand.
            if EtchDevice.isPhone && !isReadOnly {
                FingerOnlyButton(action: {
                    logger.info("Opening the composer from the island")
                    phoneMode = .type
                }, name: "Type") {
                    Text("Aa")
                        .font(.system(size: 20, weight: .medium, design: .serif))
                        .foregroundStyle(GraphitePalette.graphite)
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Type text")
                .accessibilityIdentifier("phone-type")
            }

            // An endless canvas is easy to get lost on; this flies back to the ink.
            if canvasMode == .canvas {
                FingerOnlyButton(action: { canvasController.recenter() }, name: "Recenter") {
                    GraphiteIcon(.recenter, size: 30, seed: "island-recenter")
                }
                .accessibilityLabel("Recenter")
                .accessibilityHint("Shows all the ink on the canvas")
                .accessibilityIdentifier("recenter")
            }

            SketchLine(from: islandEdge.isVertical ? .leading : .top, to: islandEdge.isVertical ? .trailing : .bottom,
                       seed: "island-divider", lineWidth: 1, ink: .faint, roughness: 0.4)
                .frame(width: islandEdge.isVertical ? 24 : 6, height: islandEdge.isVertical ? 6 : 24)
                // Only the divider carries the island, so a slip off undo or a hold on the pen never moves it. Taller
                // than the line so a finger can find it; measured on screen, since it moves with the finger.
                .frame(width: islandEdge.isVertical ? 44 : 18, height: islandEdge.isVertical ? 18 : 44)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { value in islandDrag = value.translation }
                        .onEnded { value in throwIsland(from: center, by: value, in: area) }
                )
                .accessibilityHidden(true)

            IslandUndoButton(pendingInk: session.pendingInk, canUndo: history.canUndo) {
                // Said out loud, since an undo of something off screen otherwise looks like nothing happened.
                let name = history.newestName
                session.undo()
                showStatus(name.map { "Undid \($0.lowercased())" } ?? "Undone")
            }

            // Redo appears only after an undo; most of the time there's nothing to redo, and it would sit greyed out.
            if history.canRedo {
                FingerOnlyButton(action: {
                    let name = history.newestRedoName
                    session.redo()
                    showStatus(name.map { "Redid \($0.lowercased())" } ?? "Redone")
                }, name: "Redo") {
                    GraphiteIcon(.redo, size: 30, seed: "island-redo")
                }
                .accessibilityLabel("Redo")
                .accessibilityIdentifier("redo")
                .transition(.graphiteSketch(from: islandEdge.isVertical ? .top : .leading, seed: "island-redo"))
            }
        }
        .animation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion), value: history.canRedo)
        .padding(5)
        // No weight line: under a capsule this narrow it read as a stray mark below the island.
        .etchFloating(Capsule(), seed: "island", weightLine: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tool-rail")
    }

    private func pencilActivity(_ down: Bool) {
        if !down { liveWriting.applyQueued() }
        // Writing straight away after a switch shouldn't wait for the ink to finish crossing the page.
        if down, inkblot.isActive {
            logger.debug("Pencil down during the inkblot; finishing it now")
            inkblot.cancel()
        }
    }

    private func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - chromeFrame.minX, y: point.y - chromeFrame.minY)
    }

    private var inkFanSlide: PressSlide {
        PressSlide(
            began: { _ in
                if session.menu != nil { session.closeMenu() }
                let button = CGPoint(x: railToolFrame.midX, y: railToolFrame.midY)
                inkFan = IslandInkFan(center: local(button), area: CGRect(origin: .zero, size: chromeFrame.size), activeTool: tools.tool)
                logger.debug("Ink fan opened from the island at \(button.debugDescription, privacy: .public)")
            },
            moved: { point in
                guard var fan = inkFan else { return }
                let index = fan.index(at: local(point))
                guard index != fan.highlighted else { return }
                fan.highlighted = index
                inkFan = fan
                if index != nil { UISelectionFeedbackGenerator().selectionChanged() }
            },
            ended: { point in
                defer { inkFan = nil }
                guard let fan = inkFan, let point, let index = fan.index(at: local(point)) else {
                    logger.debug("Ink fan closed without a pick")
                    return
                }
                switch fan.slots[index] {
                case .ink(let ink):
                    logger.info("Picked \(ink.name, privacy: .public) from the island ink fan")
                    pickPencilColor(ink)
                case .tool(let tool):
                    logger.info("Picked the \(tool.rawValue, privacy: .public) from the island ink fan, leaving the \(tools.tool.rawValue, privacy: .public)")
                    tools.switchTool(to: tool)
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    showStatus(tool.title)
                }
            }
        )
    }

    private func toggleToolMenu() {
        if session.menu != nil {
            session.closeMenu()
        } else {
            let anchor = railToolFrame == .zero
                ? CGRect(x: railOnLeft ? 12 : canvasController.viewportSize.width - 70, y: canvasController.viewportSize.height / 2 - 28, width: 58, height: 56)
                : railToolFrame
            session.openMenu(pageID: nil, anchor: anchor, beside: true)
        }
    }

    private func pickHand(_ hand: WritingHand) {
        withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { writingHandRaw = hand.rawValue }
        // The Start here notebook teaches every gesture on its own pages, so a first launch stays on it.
        if store.isStartHere(notebookID) {
            hasCompletedInkGuide = true
            return
        }
        // A first-time writer goes straight into the tour; the loop gesture is the app's core.
        if !hasCompletedInkGuide, store.tour == nil { startTour() }
    }

    private func configureSession() {
        EventLog.shared.setPlace(notebook: notebookID, page: activePageID)
        EventLog.shared.record("nav.notebook.open", ["notebook": notebookID.uuidString, "name": notebook?.name ?? "",
                                                     "pages": orderedPages.count, "layout": String(describing: notebook?.layoutMode),
                                                     "shared": notebook?.sharedFrom != nil || notebook?.isShared == true])
        // The iPhone's finger is the pen: its taps confirm and set down as the iPad's do, and a tap on writing is a dot
        // on an i, so writing is picked up by looping it, as on the iPad.
        session.fingerIsPen = EtchDevice.isPhone
        session.environment = InkGestureSession.Environment(
            drawing: { pageID in drawings[pageID] ?? PKDrawing() },
            applyDrawing: { drawing, pageID in applyDrawing(drawing, to: pageID) },
            paper: { pageID in orderedPages.first(where: { $0.id == pageID })?.paper ?? .blank },
            setPaper: { paper, pageID in
                Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
            },
            addPage: { Task { await addPage(scrollToNewPage: true) } },
            deletePage: { pageID in Task { await deletePage(pageID) } },
            showStatus: { message in
                EventLog.shared.record("ui.status", ["text": message])
                showStatus(message)
            },
            feedback: { UIImpactFeedbackGenerator(style: .soft).impactOccurred() },
            zoomScale: { canvasController.zoomScale },
            // The outer zoom, not the canvas's render zoom: that one is capped for PencilKit's tiles when zoomed far in,
            // while the hand moves by what's on screen.
            gestureScale: { InkGestureSession.gestureScale(forZoom: canvasController.zoomScale) },
            visibleRect: { pageID in canvasController.visibleRect(on: pageID) },
            dissolveInk: { strokes, pageID in canvasController.dissolveInk(strokes, on: pageID) },
            images: { pageID in liveImages[pageID] ?? orderedPages.first(where: { $0.id == pageID })?.images ?? [] },
            setImages: { images, pageID, persist in setImages(images, on: pageID, persist: persist) },
            liftInk: { strokes, images, pageID in canvasController.liftInk(strokes, images: images, on: pageID) },
            moveLiftedInk: { transform in canvasController.moveLiftedInk(transform) },
            dropLiftedInk: { canvasController.dropLiftedInk() },
            isInkInFlight: { PencilActivity.isDown || canvasController.hasInkInFlight },
            isLoaded: { [drawings] pageID in drawings.isLoaded(pageID) },
            pageUnder: { point, pageID in canvasController.page(under: point, of: pageID) },
            hasBackground: { pageID in orderedPages.first(where: { $0.id == pageID })?.backgroundAsset != nil },
            mathReader: { mathReader(explains: false) },
            explainingMathReader: { mathReader(explains: true) },
            prefetchesMath: { MathEngine.current().readsAhead },
            mathSecondLook: { MathEngine.current() == .ollama },
            warmMath: { warmMath() },
            handwriting: .shared,
            learner: .shared,
            makeDictation: { SpeechDictation() },
            pageBounds: { pageID in orderedPages.first(where: { $0.id == pageID }).map { CGRect(origin: .zero, size: $0.size.cgSize) } },
            sheetBounds: { pageID in
                canvasMode == .canvas ? nil : orderedPages.first(where: { $0.id == pageID }).map { CGRect(origin: .zero, size: $0.size.cgSize) }
            },
            pickImage: { pageID, area in pickImage(pageID: pageID, area: area) },
            openPageEditor: { openPageEditor() },
            showCommands: { showCommandList() },
            renameNotebook: { name in renameNotebook(to: name) },
            notebookName: { notebook?.name },
            newNotebook: { makeNotebookFromInk() }
        )
        canvasController.viewport.isWatched = { [weak session, weak liveWriting] in
            if let live = liveWriting?.live, !live.drawingNow.isEmpty || !live.recent.isEmpty { return true }
            guard let session else { return false }
            return session.proposal != nil || session.selection != nil || session.pendingSelection != nil || session.menu != nil
                || session.isDictating || session.shapeEdit.target != nil
        }
        session.environment.replayDrawing = { [liveWriting] target, source, pageID in
            guard liveWriting.isActive else { return applyDrawing(target, to: pageID) }
            applyDrawing(InkMerge.replay(to: target, from: source, onto: drawings[pageID] ?? PKDrawing()), to: pageID)
        }
        liveWriting.isBusy = { [weak session, canvasController] in
            if PencilActivity.isDown || canvasController.hasInkInFlight { return true }
            // Gesture windows ("||", a tap to confirm) close within about half a second of the lift.
            if ProcessInfo.processInfo.systemUptime - PencilActivity.lastLiftAt < 0.6 { return true }
            guard let session else { return false }
            // A stroke waiting to be read as a gesture is put back from a snapshot that would leave out ink applied
            // meanwhile, and then send its removal to everyone (found in review, 2026-11-23).
            return session.proposal != nil || session.selection != nil || session.pendingSelection != nil || session.menu != nil
                || session.isDictating || session.shapeEdit.target != nil || session.hasPendingInk
        }
        liveWriting.drawing = { [drawings] pageID in drawings.isLoaded(pageID) ? (drawings[pageID] ?? PKDrawing()) : nil }
        liveWriting.apply = { drawing, pageID in applyDrawing(drawing, to: pageID) }
        liveWriting.roleChanged = { role in logger.notice("This notebook is now shared here to \(role.rawValue, privacy: .public)") }
        liveWriting.taken = { [store, notebookID] pageID in store.syncedInkTaken(notebookID: notebookID, pageID: pageID) }
        liveWriting.peerSaved = { [store] in store.onPeerSaved() }
        store.setSyncedInkHandler(owner: editorID, notebookID: notebookID) { [weak liveWriting] pageID, added, erased in
            liveWriting?.absorb(page: pageID, strokes: added, erased: erased)
        }
        startLiveWriting()
        // Captures only references: the store outlives this view and must not keep it alive.
        store.setSuspendPreparation(owner: editorID) { [session, drawings, unsavedPages, handedInk, store, notebookID, canvasController, viewportGate] in
            Self.rememberViewport(canvasController, gate: viewportGate, store: store, notebookID: notebookID)
            Self.settle(session)
            await Self.flush(drawings, unsaved: unsavedPages, handed: handedInk, session: session, store: store, notebookID: notebookID)
        }
    }

    private func warmMath() {
        if MathEngine.current() == .gemini {
            MathWarmup.gemini.warmIfIdle {
                let key: String?
                do {
                    key = try GeminiMathReader.keyStore.load()
                } catch {
                    logger.error("Couldn't read the Gemini key from the Keychain to warm the connection: \(error.localizedDescription, privacy: .public)")
                    return nil
                }
                guard let key, !key.isEmpty else { return nil }
                let reader = GeminiMathReader(model: MathEngine.geminiModel(), key: key)
                return { try await reader.warm() }
            }
            return
        }
        MathWarmup.shared.warmIfIdle {
            guard MathEngine.current() == .ollama else { return nil }
            let token: String?
            do {
                token = try MathEngine.tokenStore.load()
            } catch {
                logger.error("Couldn't read the Ollama token from the Keychain to warm the model: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            guard let server = MathEngine.ollamaServer(token: token) else { return nil }
            return { try await OllamaMathReader(server: server).warm() }
        }
    }

    // Nil when the chosen engine isn't set up, so the "=" falls back to sums the iPad can do itself. `explains` asks for
    // the worked steps too, pitched by what the iPad has learned about the writer.
    private func mathReader(explains: Bool) -> InkGestureSession.MathRemoteReader? {
        let note = explains ? LearnerStore.shared.note + "\n" + ClaudeMathPrompt.explainNote : ClaudeMathPrompt.answerOnlyNote
        switch MathEngine.current() {
        case .claude:
            do {
                guard try MathKeyStore().hasKey() else { return nil }
            } catch {
                logger.error("Couldn't read the Anthropic key from the Keychain: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            let reader = ClaudeMathReader(learner: note)
            return { image, hint in try await reader.read(image: image, hint: hint) }
        case .ollama:
            let token: String?
            do {
                token = try MathEngine.tokenStore.load()
            } catch {
                logger.error("Couldn't read the Ollama token from the Keychain: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            guard let server = MathEngine.ollamaServer(token: token) else {
                logger.info("Math engine is Ollama but no https address is saved")
                return nil
            }
            let reader = OllamaMathReader(server: server, learner: note)
            return { image, hint in try await reader.read(image: image, hint: hint) }
        case .gemini:
            let key: String?
            do {
                key = try GeminiMathReader.keyStore.load()
            } catch {
                logger.error("Couldn't read the Gemini key from the Keychain: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            guard let key, !key.isEmpty else {
                logger.info("Math engine is Gemini but no key is saved")
                return nil
            }
            let reader = GeminiMathReader(model: MathEngine.geminiModel(), key: key, learner: note)
            return { image, hint in try await reader.read(image: image, hint: hint) }
        }
    }

    // Picked by holding the Pencil still and sliding onto an ink; one undo step, like a menu pick.
    private func pickPencilColor(_ color: InkNamedColor) {
        guard let pageID = activePageID ?? orderedPages.first?.id else { return }
        session.performMenuAction(.color(color), pageID: pageID)
    }

    private func selectionContains(_ point: CGPoint) -> Bool {
        guard let shown = session.selection ?? session.pendingSelection,
              let rect = canvasController.viewRect(for: shown.bounds, on: shown.pageID) else { return false }
        return InkGestureOverlay.grabs(point, selectionRect: rect)
    }

    // A finger on looped ink that's still waiting takes it as a selection and drags it in the same motion, once it
    // has clearly moved: a tap that jitters must still confirm what the loop offers.
    private func dragSelection(translation: CGPoint, phase: SelectionDragPhase) {
        if phase == .began {
            if session.selection == nil { session.grabPendingSelection() }
            return
        }
        if session.selection == nil {
            let zoom = max(canvasController.zoomScale, 0.1)
            guard phase == .changed, session.adoptGrabbedSelection(draggedBy: hypot(translation.x, translation.y) * zoom) else { return }
        }
        session.moveSelection(by: translation, finished: phase == .ended)
    }

    private func pinchSelection(_ pinch: SelectionPinch, phase: SelectionDragPhase) {
        if phase == .began {
            if session.selection == nil { session.adoptPendingSelection() }
            return
        }
        guard let selection = session.selection,
              let anchor = canvasController.pagePoint(for: pinch.anchor, pageID: selection.pageID) else { return }
        let zoom = max(canvasController.zoomScale, 0.1)
        session.transformSelection(
            scale: pinch.scale,
            rotation: pinch.rotation,
            anchor: anchor,
            translation: CGPoint(x: pinch.translation.x / zoom, y: pinch.translation.y / zoom),
            finished: phase == .ended
        )
    }

    private func setSwitcher(visible: Bool, fromKeyboard: Bool = false) {
        EventLog.shared.record("nav.switcher", ["visible": visible, "keyboard": fromKeyboard])
        if visible {
            switcherFromKeyboard = fromKeyboard
            settleGestures()
            // The list orders notebooks by when they were last written in; saves while writing leave that for later.
            Task { await store.recordSavedPages() }
        }
        withAnimation(GraphiteMotion.motion(visible ? GraphiteMotion.sketch : GraphiteMotion.lift, reduceMotion: reduceMotion)) {
            showingSwitcher = visible
        }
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
        hasCompletedInkGuide = true
        if showingSwitcher { setSwitcher(visible: false) }
        settleGestures()
        Task {
            await flushAllDrawings()
            await store.endTour()
        }
    }

    private func moveTour(_ change: (inout GestureTourProgress) -> Void) {
        guard var tour = store.tour else { return }
        change(&tour)
        tourHint = nil
        withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { store.tour = tour }
    }

    // A finished step shows its check for a moment, then the next step slides in.
    private func handleTour(_ event: GestureTourEvent) {
        guard var tour = store.tour, tour.handle(event) else { return }
        logger.info("Tour step \(tour.step?.id ?? "?", privacy: .public) done by \(String(describing: event), privacy: .public)")
        withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { store.tour = tour }
        tourHint = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let index = tour.index
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard var current = store.tour, current.index == index, current.completed else { return }
            current.advance()
            // The last step opens the notebook list; close it so "You're set" lands on a clean page.
            if current.isFinished, showingSwitcher { setSwitcher(visible: false) }
            withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { store.tour = current }
        }
    }

    // Saves this notebook's ink before the editor is replaced by the next one.
    private var binderMarks: some View {
        BinderMarks(
            section: notebook?.folderID.flatMap { id in store.library.folders.contains { $0.id == id } ? store.library.folderPath(id) : nil },
            title: notebook?.name ?? "",
            indexOpen: showingSwitcher,
            onOpenIndex: { setSwitcher(visible: true) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // A keyboard's Cmd-K opens and closes the index from anywhere in the notebook; Cmd-0 goes home.
            Button("Notebooks") { setSwitcher(visible: !showingSwitcher, fromKeyboard: true) }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            Button("Quick Notes", action: openQuickNotes)
                .keyboardShortcut("0", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func openQuickNotes() {
        logger.info("Going back to Quick Notes from \(notebookID.uuidString, privacy: .public)")
        if showingSwitcher { setSwitcher(visible: false) }
        settleGestures()
        // The ink starts from the corner at once; saving and opening happen under it.
        Task {
            await inkblot.sweep {
                await flushAllDrawings()
                await store.openQuickNote()
            }
        }
    }

    private func switchNotebook(to id: UUID) {
        settleGestures()
        Task {
            await inkblot.sweep {
                await flushAllDrawings()
                await store.openNotebook(id: id)
            }
        }
    }

    // Settings, opened from the index over this notebook, asks for a picture; the index (and the settings page it
    // holds) closes first, so the file picker isn't presented from a sheet that's going away.
    private func addImagePageFromSettings() {
        guard canvasMode != .canvas else {
            showStatus("A canvas can't hold image pages")
            return
        }
        logger.info("Adding an image page to \(notebookID.uuidString, privacy: .public) from settings")
        setSwitcher(visible: false)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            importingImage = true
        }
    }

    // Every way out of the notebook (another notebook, the index, a sheet) passes here, so where the writer was is kept.
    private func settleGestures() {
        Self.rememberViewport(canvasController, gate: viewportGate, store: store, notebookID: notebookID)
        Self.settle(session)
    }

    private static func rememberViewport(_ canvas: NotebookCanvasController, gate: ViewportGate, store: AppStore, notebookID: UUID) {
        guard gate.restored, let viewport = canvas.currentViewport else { return }
        store.setLastViewport(viewport, for: notebookID)
    }

    // Opens where the writer left the notebook: the same page, scrolled and zoomed as it was. A notebook with no saved
    // view opens on its last page. Waits for the canvas's first real layout, which comes after the editor appears.
    private func restoreViewportWhenReady() async {
        defer { viewportGate.restored = true }
        // Read first: the canvas reports its opening page as soon as it's laid out, which would replace these.
        let saved = store.lastViewport(for: notebookID)
        let lastPage = store.lastPageID(for: notebookID)
        if let reveal = store.pageToReveal, reveal.notebookID == notebookID {
            await revealPage(reveal)
            return
        }
        #if DEBUG
        // UI tests that open at a set zoom or spot mustn't be moved off it.
        let defaults = UserDefaults.standard
        if defaults.double(forKey: "EtchUITestZoom") > 0 || defaults.string(forKey: "EtchUITestCanvasCenter") != nil { return }
        #endif
        let pages = orderedPages
        guard let target = canvasMode == .canvas ? pages.first?.id : (saved?.pageID ?? lastPage),
              pages.contains(where: { $0.id == target }) else { return }
        guard await waitForCanvas(pageID: target) else {
            logger.error("Canvas wasn't laid out in time to reopen page \(target.uuidString, privacy: .public)")
            return
        }
        if let saved, saved.pageID == target, canvasController.restore(saved) {
            activePage.restored(target)
            return
        }
        guard canvasMode == .pages, target != pages.first?.id else { return }
        logger.info("Reopening notebook \(notebookID.uuidString, privacy: .public) on its last page \(target.uuidString, privacy: .public)")
        canvasController.scrollToPage(id: target, animated: false)
        activePage.restored(target)
    }

    private func waitForCanvas(pageID: UUID) async -> Bool {
        for _ in 0..<150 {
            if canvasController.isReadyForViewport(pageID: pageID) { return true }
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return false }
        }
        return false
    }

    // Pages a PDF added to this notebook while it was open (or as it opened): shown at the first of them.
    private func revealPage(_ reveal: PageReveal) async {
        guard store.pageToReveal == reveal else { return }
        store.pageToReveal = nil
        guard await waitForCanvas(pageID: reveal.pageID) else {
            logger.error("Page \(reveal.pageID.uuidString, privacy: .public) never appeared to be shown")
            return
        }
        logger.info("Showing added page \(reveal.pageID.uuidString, privacy: .public)")
        goToPage(reveal.pageID)
    }

    private func goToPage(_ pageID: UUID) {
        activePage.id = pageID
        store.setLastPageID(pageID, for: notebookID)
        canvasController.scrollToPage(id: pageID)
    }

    private func openPageEditor() {
        guard canvasMode == .pages else {
            showStatus("A canvas is one endless page")
            return
        }
        settleGestures()
        logger.info("Opening the page editor for \(notebookID.uuidString, privacy: .public)")
        // The thumbnails read each page from the store, so ink still on screen goes there first.
        Task {
            await flushAllDrawings()
            showingPageEditor = true
        }
    }

    private func showCommandList() {
        settleGestures()
        logger.info("Showing the list of commands for \(notebookID.uuidString, privacy: .public)")
        showingCommands = true
    }

    // "rename Biology" renames straight away; a bare "rename" asks for the name.
    private func renameNotebook(to name: String?) {
        guard let name else {
            settleGestures()
            renamingNotebook = true
            return
        }
        logger.info("Renaming notebook \(notebookID.uuidString, privacy: .public) to \(name, privacy: .public) as written")
        Task {
            await store.renameNotebook(id: notebookID, name: name)
            showStatus("Renamed \(name)")
        }
    }

    private func makeNotebookFromInk() {
        Task {
            guard let id = await store.createNotebook(besides: notebookID) else {
                logger.error("A circled new notebook made nothing beside \(notebookID.uuidString, privacy: .public)")
                showStatus("Couldn't make a notebook")
                return
            }
            switchNotebook(to: id)
        }
    }

    // A circled "image" was tapped: the photo picker opens, and the photo goes where the word was.
    private func pickImage(pageID: UUID, area: CGRect) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "EtchStubPhotoPick") {
            Task { await placePhoto(data: PickedImage.stubPhoto()) }
            return
        }
        #endif
        choosingPhoto = true
    }

    private func placePickedPhoto(_ item: PhotosPickerItem) async {
        loadingPhoto = true
        defer { loadingPhoto = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                logger.error("Picked photo had no data")
                showStatus("That photo couldn't be read")
                session.finishImagePick(nil)
                return
            }
            await placePhoto(data: data)
        } catch {
            logger.error("Loading the picked photo failed: \(String(reflecting: error), privacy: .public)")
            showStatus("That photo couldn't be read")
            session.finishImagePick(nil)
        }
    }

    private func placePhoto(data: Data) async {
        guard let pick = session.pendingImagePick,
              let page = orderedPages.first(where: { $0.id == pick.pageID }) else {
            logger.error("A photo arrived for a page that's gone")
            session.finishImagePick(nil)
            return
        }
        loadingPhoto = true
        defer { loadingPhoto = false }
        let prepared = await Task.detached(priority: .userInitiated) { PickedImage.prepare(data) }.value
        guard let prepared,
              let filename = await store.saveImageAsset(prepared.data, notebookID: notebookID, fileExtension: prepared.fileExtension) else {
            showStatus("That photo couldn't be read")
            session.finishImagePick(nil)
            return
        }
        imageURLs[filename] = await store.imageURL(notebookID: notebookID, filename: filename)
        let frame = PickedImage.frame(for: prepared.pixelSize, at: pick.area, on: page.size.cgSize)
        session.finishImagePick(PageImage(id: UUID(), filename: filename, frame: frame))
    }

    private static func settle(_ session: InkGestureSession) {
        // Leaving the notebook or the app ends listening, and the phrase still being said is written while the page is
        // here to take it; otherwise the mic stays on and later phrases go nowhere.
        session.stopDictation(reason: nil)
        session.flushDeferred()
        session.dismissProposal(reason: "editor left")
        session.endSelection()
    }

    // The canvas already shows this drawing, so no render is asked for.
    private func drawingChanged(pageID: UUID, drawing: PKDrawing) {
        drawings[pageID] = drawing
        liveWriting.publish(drawing, pageID: pageID)
        unsavedPages.ids.insert(pageID)
        countStrokes(drawing, on: pageID)
        scheduleSave(drawing, for: pageID)
    }

    // A page's stored ink, read again when sync wrote the page while it was being read.
    private func readStoredInk(_ pageID: UUID) async -> PKDrawing? {
        for _ in 0..<3 {
            let writes = store.syncedInkWriteCount(notebookID: notebookID, pageID: pageID)
            let stored = await store.readDrawing(notebookID: notebookID, pageID: pageID)
            guard store.syncedInkWriteCount(notebookID: notebookID, pageID: pageID) == writes else {
                logger.info("Sync wrote page \(pageID.uuidString, privacy: .public) while it loaded; reading it again")
                continue
            }
            return stored
        }
        return await store.readDrawing(notebookID: notebookID, pageID: pageID)
    }

    // A page whose stored ink hasn't loaded holds only part of its ink; saving it would overwrite the file. Its load
    // saves the two together instead. Ink a gesture holds off the page (glowing marks, a drag) is saved with it.
    private func scheduleSave(_ drawing: PKDrawing, for pageID: UUID) {
        guard drawings.isLoaded(pageID) else {
            logger.debug("Page \(pageID.uuidString, privacy: .public) changed before its stored ink loaded; saving after the load")
            return
        }
        let ink = session.persistableDrawing(for: pageID, shown: drawing)
        handedInk.record(ink, for: pageID)
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: ink)
    }

    private func strokeCommitted(pageID: UUID, before: PKDrawing, after: PKDrawing, penHold: TimeInterval) {
        Self.logInk("ink.stroke", page: pageID, before: before, after: after, extra: [
            "penHold": penHold, "tool": tools.tool.rawValue, "color": tools.inkColor.name, "width": tools.penWidth,
            "zoom": Double(canvasController.zoomScale), "fingerDrawing": session.fingerIsPen,
        ])
        session.strokeCommitted(pageID: pageID, before: before, after: after, penHold: penHold)
    }

    // A page's ink changed: the strokes it gained (in full, every point) and the ones it lost, by id.
    static func logInk(_ kind: String, page: UUID, before: PKDrawing, after: PKDrawing, extra: [String: Any] = [:]) {
        guard EventLog.shared.isEnabled else { return }
        let had = Set(before.strokes.map(\.id))
        let has = Set(after.strokes.map(\.id))
        let added = after.strokes.filter { !had.contains($0.id) }
        let removed = before.strokes.map(\.id).filter { !has.contains($0) }
        guard !added.isEmpty || !removed.isEmpty else { return }
        var event = extra
        event["page"] = page.uuidString
        event["added"] = added.map(EventLog.stroke)
        event["removed"] = removed.map(\.uuidString)
        event["count"] = after.strokes.count
        EventLog.shared.record(kind, event)
    }

    private func countStrokes(_ drawing: PKDrawing, on pageID: UUID) {
        guard Self.countsStrokesForUITests else { return }
        strokeCounts[pageID] = drawing.strokes.count
    }

    private func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        // Ink the app put on the page (a gesture's result, an answer, sync, live, undo), as opposed to a stroke written.
        Self.logInk("ink.applied", page: pageID, before: drawings[pageID] ?? PKDrawing(), after: drawing)
        drawings[pageID] = drawing
        liveWriting.publish(drawing, pageID: pageID)
        drawingsRevision &+= 1
        unsavedPages.ids.insert(pageID)
        countStrokes(drawing, on: pageID)
        canvasController.applyDrawing(drawing, to: pageID)
        scheduleSave(drawing, for: pageID)
    }

    private func setActivePage(_ pageID: UUID) {
        guard activePage.id != pageID else { return }
        activePage.id = pageID
        EventLog.shared.setPlace(notebook: notebookID, page: pageID)
        EventLog.shared.record("nav.page", ["page": pageID.uuidString, "index": orderedPages.firstIndex { $0.id == pageID } ?? -1,
                                            "pages": orderedPages.count])
        liveWriting.pageShown(pageID)
        logger.debug("Page on screen is now \(pageID.uuidString, privacy: .public)")
        let notebookID = notebookID
        activePage.remember { [store, canvasController, viewportGate] in
            store.setLastPageID(pageID, for: notebookID)
            Self.rememberViewport(canvasController, gate: viewportGate, store: store, notebookID: notebookID)
        }
    }

    private func requestNextPage(_ terminalPageID: UUID) {
        guard notebook?.layoutMode == .pages,
              orderedPages.last?.id == terminalPageID,
              !isAddingPage else { return }
        Task { await addPage(scrollToNewPage: true) }
    }

    private func addPage(scrollToNewPage: Bool) async {
        guard !isAddingPage else { return }
        // A canvas shows only its first page: a page added there would be invisible, and a later "delete" could then
        // remove the canvas itself.
        guard canvasMode != .canvas else {
            logger.notice("Not adding a page to canvas \(notebookID.uuidString, privacy: .public)")
            showStatus("A canvas has no pages to add")
            return
        }
        isAddingPage = true
        defer { isAddingPage = false }
        session.flushDeferred()
        session.dismissProposal(reason: "page added")
        guard let newPageID = await store.addPage(to: notebookID) else { return }
        // The page can show before this resumes; keep any ink already on it. The shared empty drawing is the one the
        // new page already shows, so its canvas isn't reset. A new page has nothing stored to wait for.
        if drawings[newPageID] == nil { drawings[newPageID] = PageDrawingLoad.empty }
        if !drawings.isLoaded(newPageID) {
            drawings.markLoaded(newPageID)
            drawingsRevision &+= 1
        }
        activePage.id = newPageID
        store.setLastPageID(newPageID, for: notebookID)
        if scrollToNewPage {
            try? await Task.sleep(for: .milliseconds(80))
            canvasController.scrollToPage(id: newPageID)
        }
        showStatus("New page")
    }

    @discardableResult
    private func deletePage(_ pageID: UUID) async -> Bool {
        guard canvasMode != .canvas else {
            logger.notice("Not deleting page \(pageID.uuidString, privacy: .public): it is canvas \(notebookID.uuidString, privacy: .public)")
            showStatus("A canvas can't be deleted from here")
            return false
        }
        guard orderedPages.count > 1 else {
            showStatus("A notebook keeps at least one page")
            return false
        }
        settleGestures()
        // An unloaded page's file already holds its ink; saving the partial drawing would empty it.
        if drawings.isLoaded(pageID) {
            await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawings[pageID] ?? PKDrawing())
        }
        guard let removed = await store.deletePage(notebookID: notebookID, pageID: pageID) else {
            showStatus("Couldn't delete this page")
            return false
        }
        logger.info("Deleted page \(pageID.uuidString, privacy: .public) at \(removed.index)")
        moveOffDeletedPage(pageID, index: removed.index)
        history.record(name: "Delete page") {
            Task {
                await store.restorePage(removed.page, at: removed.index, notebookID: notebookID)
                showStatus("Page restored")
            }
        } redo: {
            Task {
                guard let again = await store.deletePage(notebookID: notebookID, pageID: pageID) else { return }
                moveOffDeletedPage(pageID, index: again.index)
            }
        }
        showStatus("Page deleted")
        return true
    }

    private func moveOffDeletedPage(_ pageID: UUID, index: Int) {
        guard activePageID == pageID, !orderedPages.isEmpty else { return }
        setActivePage(orderedPages[min(index, orderedPages.count - 1)].id)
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
            session.togglePenEraser(fromTaps: false)
        @unknown default:
            break
        }
    }

    // The page the notebook opens on loads first, then the rest in order. Each page takes ink once its stored ink is
    // in (NotebookCanvasPage.isLoaded). Renders are batched, since each one updates every page and a long notebook
    // would otherwise re-render once per page while the first strokes are written.
    private func loadNotebookPages() async {
        let pages = canvasMode == .canvas ? Array(orderedPages.prefix(1)) : orderedPages
        let opening = activePageID ?? store.lastPageID(for: notebookID)
        let ordered = pages.filter { $0.id == opening } + pages.filter { $0.id != opening }
        var newAssetURLs: [UUID: URL] = [:]
        var newImageURLs: [String: URL] = [:]
        var renderedAt = -TimeInterval.infinity
        var needsRender = false
        func render() {
            if !newAssetURLs.isEmpty { assetURLs.merge(newAssetURLs) { $1 } }
            if !newImageURLs.isEmpty { imageURLs.merge(newImageURLs) { $1 } }
            newAssetURLs = [:]
            newImageURLs = [:]
            drawingsRevision &+= 1
            needsRender = false
            renderedAt = ProcessInfo.processInfo.systemUptime
        }
        // A notebook switch or a page change restarts the load; the old one stops at its next step, handing over
        // what it already read so the new one (which skips loaded pages) still shows it.
        for page in ordered {
            if Task.isCancelled { break }
            if !drawings.isLoaded(page.id) {
                // Unreadable ink leaves the page unloaded, taking no ink, so nothing overwrites its file.
                if let stored = await readStoredInk(page.id) {
                    if let loaded = drawings.finishLoading(page.id, stored: stored) {
                        liveWriting.seen(stored, pageID: page.id)
                        needsRender = true
                        countStrokes(loaded.drawing, on: page.id)
                        if loaded.keptLive > 0 {
                            // Saves wait for the load, so the page's ink is saved now, stored and new together.
                            logger.info("Page \(page.id.uuidString, privacy: .public) got ink while loading: kept \(loaded.keptLive) new strokes over \(stored.strokes.count) stored")
                            unsavedPages.ids.insert(page.id)
                            scheduleSave(loaded.drawing, for: page.id)
                        }
                    }
                } else {
                    logger.error("Page \(page.id.uuidString, privacy: .public) stays closed to ink: its stored ink couldn't be read")
                }
            }
            for image in page.images where imageURLs[image.filename] == nil && newImageURLs[image.filename] == nil {
                if Task.isCancelled { break }
                if let url = await store.imageURL(notebookID: notebookID, filename: image.filename) {
                    newImageURLs[image.filename] = url
                    needsRender = true
                }
            }
            if page.backgroundAsset == nil, assetURLs[page.id] != nil {
                assetURLs[page.id] = nil
                needsRender = true
            }
            // Read again when the page editor gave the page another background.
            if !Task.isCancelled, let asset = page.backgroundAsset, assetURLs[page.id]?.lastPathComponent != asset.filename,
               newAssetURLs[page.id] == nil,
               let url = await store.assetURL(notebookID: notebookID, asset: asset) {
                newAssetURLs[page.id] = url
                needsRender = true
            }
            if needsRender, ProcessInfo.processInfo.systemUptime - renderedAt >= 0.15 { render() }
        }
        if needsRender { render() }
        guard !Task.isCancelled else {
            logger.debug("Page load stopped early; \(self.drawings.loaded.count) of \(pages.count) pages hold their stored ink")
            return
        }
        logger.debug("Loaded \(pages.count) pages; \(self.drawings.loaded.count) hold their stored ink")
        if activePageID == nil {
            let saved = store.lastPageID(for: notebookID)
            activePage.id = pages.contains(where: { $0.id == saved }) ? saved : pages.first?.id
        }
        if let activePageID { store.setLastPageID(activePageID, for: notebookID) }
    }

    // Saves only pages changed since the last flush and since their ink was last handed to the store, each as it
    // stands when its turn comes, so ink written while an earlier page saves isn't overwritten by an older copy.
    private func flushAllDrawings() async {
        await Self.flush(drawings, unsaved: unsavedPages, handed: handedInk, session: session, store: store, notebookID: notebookID)
    }

    // Static so the store's suspend hook can run it without holding the view.
    // The library records the pages once at the end, not once per page.
    static func flush(_ drawings: PageDrawings, unsaved: PageIDSet, handed: HandedInk, session: InkGestureSession, store: AppStore, notebookID: UUID) async {
        let pageIDs = unsaved.ids
        unsaved.ids.removeAll()
        await store.recordingSavesTogether {
            for pageID in pageIDs {
                guard drawings.isLoaded(pageID) else {
                    // Saved with its stored ink once that loads.
                    unsaved.ids.insert(pageID)
                    continue
                }
                guard let drawing = drawings[pageID] else { continue }
                let ink = session.persistableDrawing(for: pageID, shown: drawing)
                guard !handed.isHanded(ink, for: pageID) else {
                    Logger(subsystem: "com.cadenwarren.etch", category: "editor").debug("Flush skips page \(pageID.uuidString, privacy: .public): unchanged since it was handed to the store")
                    continue
                }
                handed.record(ink, for: pageID)
                await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: ink)
            }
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
                drawing: session.persistableDrawing(for: pageID, shown: drawings[pageID] ?? PKDrawing()),
                store: store
            )
        } catch {
            exportError = AppError(title: "PNG export failed", message: error.localizedDescription)
        }
    }

    private func setImages(_ images: [PageImage], on pageID: UUID, persist: Bool) {
        liveImages[pageID] = images
        guard persist else { return }
        Task {
            await store.updatePageImages(notebookID: notebookID, pageID: pageID, images: images)
            if liveImages[pageID] == images { liveImages[pageID] = nil }
        }
    }

    // The selected area as a picture, cut to the loop's shape when it was looped, with the paper behind it. Drawn off
    // the main thread: a large loop over a PDF page held the editor for a frame or more. What it draws is taken now,
    // before the selection's ink can move.
    private func selectionImage(_ selection: InkGestureSelection) -> (render: Task<UIImage, Never>, area: CGRect, page: NotePage)? {
        guard let page = orderedPages.first(where: { $0.id == selection.pageID }) else { return nil }
        let pageBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let outlineBounds = selection.outline.map { points in
            points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
        let area = (outlineBounds ?? selection.bounds.insetBy(dx: -12, dy: -12)).intersection(pageBounds).integral
        guard !area.isNull, area.width >= 4, area.height >= 4 else {
            showStatus("Nothing to capture there")
            return nil
        }
        var current = page
        current.images = liveImages[page.id] ?? page.images
        let (drawing, assetURL, urls, outline) = (drawings[page.id] ?? PKDrawing(), assetURLs[page.id], imageURLs, selection.outline)
        let render = Task.detached(priority: .userInitiated) {
            ExportService.areaImage(page: current, drawing: drawing, assetURL: assetURL, imageURLs: urls, rect: area, outline: outline)
        }
        return (render, area, page)
    }

    private func shareSelection(_ selection: InkGestureSelection) {
        guard let (render, _, _) = selectionImage(selection) else { return }
        Task {
            let image = await render.value
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(notebook?.name ?? "Etch") capture.png")
            do {
                try await Task.detached(priority: .userInitiated) {
                    guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: url, options: .atomic)
                }.value
                logger.info("Sharing a \(Int(image.size.width))x\(Int(image.size.height)) capture from \(url.path, privacy: .public)")
                shareURL = url
            } catch {
                logger.error("Writing the capture to share at \(url.path, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
                exportError = AppError(title: "Share failed", message: "The selected area couldn't be saved as a picture: \(error.localizedDescription)")
            }
        }
    }

    private func copySelectionPicture(_ selection: InkGestureSelection) {
        guard let (render, _, _) = selectionImage(selection) else { return }
        Task {
            let image = await render.value
            UIPasteboard.general.image = image
            logger.info("Copied a \(Int(image.size.width))x\(Int(image.size.height)) picture of the selection")
            showStatus("Copied")
        }
    }

    // Saves exactly the selected area (the loop's shape when it was looped) as a picture on the page, beside the
    // original, and copies it so it can be pasted into other apps too.
    private func captureSelection(_ selection: InkGestureSelection) {
        guard let (render, area, page) = selectionImage(selection) else { return }
        Task {
            let image = await render.value
            UIPasteboard.general.image = image
            guard let data = await Task.detached(priority: .userInitiated, operation: { image.pngData() }).value else {
                exportError = AppError(title: "Capture failed", message: "The captured area could not be turned into a PNG.")
                return
            }
            guard let filename = await store.saveImageAsset(data, notebookID: notebookID) else { return }
            imageURLs[filename] = await store.imageURL(notebookID: notebookID, filename: filename)
            let frame = InkGestureSession.placement(for: area.size, beside: area, on: page.size.cgSize)
            session.placeImage(PageImage(id: UUID(), filename: filename, frame: frame), pageID: page.id)
            showStatus("Captured")
        }
    }

    private func showStatus(_ message: String) {
        withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { statusMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard statusMessage == message else { return }
            withAnimation(GraphiteMotion.motion(GraphiteMotion.lift, reduceMotion: reduceMotion)) { statusMessage = nil }
        }
    }

    #if DEBUG
    // Screenshot runs pass -EtchShowSwitcher YES (or a section name) to open the index on launch.
    private func showSwitcherIfRequested() async {
        if let name = UserDefaults.standard.string(forKey: "EtchSwitchTo"), notebook?.name.localizedStandardContains(name) != true,
           let target = store.library.notebooks.first(where: { $0.name.localizedStandardContains(name) }) {
            try? await Task.sleep(for: .milliseconds(2500))
            switchNotebook(to: target.id)
            return
        }
        if UserDefaults.standard.object(forKey: "EtchOpenInkMenu") != nil {
            try? await Task.sleep(for: .milliseconds(600))
            toggleToolMenu()
            return
        }
        guard UserDefaults.standard.object(forKey: "EtchShowSwitcher") != nil else { return }
        try? await Task.sleep(for: .milliseconds(600))
        setSwitcher(visible: true)
    }

    // UI tests pass -EtchSyntheticGesture "<words>" to write and circle synthesized handwriting through the real session and canvas.
    private func runAutoScrollIfRequested() async {
        guard UserDefaults.standard.bool(forKey: "EtchAutoScroll") else { return }
        let opened = ContinuousClock.now
        while drawings.loaded.count < orderedPages.count { try? await Task.sleep(for: .milliseconds(20)) }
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
        if words == "@square" || words == "@heldsquare" {
            // Centered on screen so a UI test can tap it without knowing the page layout. Held, it snaps clean.
            let visible = canvasController.visibleRect(on: pageID) ?? CGRect(x: 0, y: 0, width: 800, height: 800)
            let box = CGRect(x: visible.midX - 120, y: visible.midY - 120, width: 240, height: 240)
            injectSyntheticStroke(InkGestureSynthesizer.polyline([
                CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY + 2)
            ], hold: words == "@heldsquare" ? 0.4 : 0), pageID: pageID)
            session.flushDeferred()
            session.dismissProposal(reason: "test shape")
            if UserDefaults.standard.bool(forKey: "EtchDumpCanvas") {
                try? await Task.sleep(for: .seconds(2))
                canvasController.containerView?.dumpCanvasLayers(pageID: pageID)
            }
            return
        }
        if words == "@area" {
            // An empty loop on a PDF page; editors on plain paper skip it, so a test can import a PDF first.
            guard orderedPages.first(where: { $0.id == pageID })?.backgroundAsset != nil else { return }
            let visible = canvasController.visibleRect(on: pageID) ?? CGRect(x: 0, y: 0, width: 800, height: 800)
            let box = CGRect(x: visible.midX - 140, y: visible.midY - 100, width: 280, height: 200)
            injectSyntheticStroke(InkGestureSynthesizer.loop(around: box), pageID: pageID)
            return
        }
        if words == "@line" {
            injectSyntheticStroke(InkGestureSynthesizer.line(from: CGPoint(x: 240, y: 430), to: CGPoint(x: 560, y: 433)), pageID: pageID)
            return
        }
        var written = words
        if words == "@deletepage" {
            // A page to keep and writing on this one, so a test can see undo bring back the deleted page with its ink.
            if orderedPages.count < 2 { _ = await store.addPage(to: notebookID) }
            for stroke in InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 220, y: 560)) {
                injectSyntheticStroke(stroke, pageID: pageID)
                try? await Task.sleep(for: .milliseconds(40))
            }
            session.flushDeferred()
            written = "delete"
        }
        let text = InkGestureSynthesizer.handwriting(written, origin: CGPoint(x: 220, y: 320))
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
