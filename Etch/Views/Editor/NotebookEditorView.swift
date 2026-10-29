import PencilKit
import SwiftUI
import UniformTypeIdentifiers

struct NotebookEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebookID: UUID

    @StateObject private var canvasController = NotebookCanvasController()
    @StateObject private var history = EditorHistoryController()
    @State private var drawings: [UUID: PKDrawing] = [:]
    @State private var assetURLs: [UUID: URL] = [:]
    @State private var activePageID: UUID?
    @State private var tool = DrawingToolKind.pen
    @State private var previousTool = DrawingToolKind.pen
    @State private var proposal: EditorInkProposal?
    @State private var selectionActionsVisible = false
    @State private var deferredInteraction: DeferredInkInteraction?
    @State private var deferredFlushTask: Task<Void, Never>?
    @State private var recognitionTask: Task<Void, Never>?
    @State private var gestureGeneration: UInt64 = 0
    @State private var showingControls = false
    @State private var showingGestureGuide = false
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportError: AppError?
    @State private var isAddingPage = false
    @State private var statusMessage: String?
    @State private var textRecognizer = InkGestureTextRecognizer()
    @AppStorage("favoriteColorIndex") private var colorIndex = 0
    @AppStorage("penWidth") private var penWidth = 7.0
    @AppStorage("hasCompletedInkGuide") private var hasCompletedInkGuide = false

    private let favoriteColors: [UIColor] = [
        UIColor(red: 0.10, green: 0.10, blue: 0.095, alpha: 1),
        UIColor(red: 0.76, green: 0.18, blue: 0.16, alpha: 1),
        UIColor(red: 0.12, green: 0.33, blue: 0.72, alpha: 1)
    ]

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
                onFingerTap: handleFingerTap
            )
            .ignoresSafeArea()
            .accessibilityIdentifier(
                canvasMode == .canvas ? "notebook-canvas-workspace" : "notebook-pages-workspace"
            )

            proposalOverlay
            minimalChrome

            if !hasCompletedInkGuide {
                InkGestureGuide(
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
                .accessibilityIdentifier("ink-gesture-guide")
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.onAccent)
                    .padding(.horizontal, 17)
                    .frame(height: 46)
                    .background(EtchTheme.ink, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, hasCompletedInkGuide ? 24 : 112)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isExporting {
                ProgressView("Preparing export")
                    .padding(.horizontal, 24)
                    .frame(height: 58)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .task(id: pageLoadKey) { await loadNotebookPages() }
        .sheet(isPresented: $showingControls) {
            EditorControlsSheet(
                notebookName: notebook?.name ?? "Notebook",
                pages: orderedPages,
                activePageID: activePageID,
                layoutMode: notebook?.layoutMode ?? .pages,
                tool: $tool,
                colorIndex: $colorIndex,
                penWidth: $penWidth,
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
                onUndo: { history.undo() },
                onRedo: { history.redo() },
                onImportImage: { importingImage = true },
                onExportPNG: { Task { await exportPagePNG() } },
                onExportPDF: { Task { await exportNotebookPDF() } },
                onShowGuide: {
                    showingControls = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        showingGestureGuide = true
                    }
                }
            )
        }
        .sheet(isPresented: $showingGestureGuide) {
            GestureWalkthroughSheet {
                hasCompletedInkGuide = true
            }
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
            commitDeferredInteraction()
            commitProposalAsInk()
            Task { await flushAllDrawings() }
        }
        .onDisappear {
            deferredFlushTask?.cancel()
            recognitionTask?.cancel()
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
            kind: tool,
            color: favoriteColors[colorIndex % favoriteColors.count],
            width: penWidth,
            fingerDrawing: false
        )
    }

    private var pageLoadKey: String {
        orderedPages.map { "\($0.id.uuidString)-\($0.paper.rawValue)" }.joined(separator: "|")
    }

    private var shareSheetBinding: Binding<Bool> {
        Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })
    }

    private var minimalChrome: some View {
        HStack(spacing: 8) {
            Button {
                commitDeferredInteraction()
                commitProposalAsInk()
                Task {
                    await flushAllDrawings()
                    store.closeNotebook()
                }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Return to library")

            Spacer()

            Button {
                showingGestureGuide = true
            } label: {
                Image(systemName: "questionmark")
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Gesture guide")

            Button {
                showingControls = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: tool.symbol)
                    Circle()
                        .fill(Color(uiColor: favoriteColors[colorIndex % favoriteColors.count]))
                        .frame(width: 11, height: 11)
                        .overlay { Circle().stroke(Color.white, lineWidth: 1.5) }
                        .offset(x: 3, y: 3)
                }
            }
            .buttonStyle(EtchIconButtonStyle())
            .accessibilityLabel("Writing controls")
            .accessibilityValue("\(tool.title), \(colorName), \(Int(penWidth)) point")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var proposalOverlay: some View {
        if let proposal, let viewRect = canvasController.viewRect(for: proposal.proposal.bounds, on: proposal.pageID) {
            ZStack {
                RoundedRectangle(cornerRadius: max(14, min(viewRect.width, viewRect.height) * 0.18), style: .continuous)
                    .fill(glowColor(for: proposal.proposal.glow).opacity(0.10))
                    .overlay {
                        RoundedRectangle(cornerRadius: max(14, min(viewRect.width, viewRect.height) * 0.18), style: .continuous)
                            .stroke(
                                glowColor(for: proposal.proposal.glow).opacity(0.86),
                                style: StrokeStyle(lineWidth: 3, dash: [8, 6])
                            )
                    }
                    .shadow(color: glowColor(for: proposal.proposal.glow).opacity(0.32), radius: 16)
                    .frame(width: max(44, viewRect.width), height: max(44, viewRect.height))
                    .position(x: viewRect.midX, y: viewRect.midY)
                    .allowsHitTesting(false)

                if selectionActionsVisible {
                    SelectionActionPalette(
                        onCopy: copySelection,
                        onDuplicate: duplicateSelection,
                        onDelete: deleteSelection,
                        onCancel: commitProposalAsInk
                    )
                    .position(x: paletteX(for: viewRect), y: max(62, viewRect.minY - 38))
                } else {
                    Text(proposal.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(.regularMaterial, in: Capsule())
                        .overlay { Capsule().stroke(glowColor(for: proposal.proposal.glow).opacity(0.5)) }
                        .position(x: paletteX(for: viewRect), y: max(44, viewRect.minY - 25))
                        .allowsHitTesting(false)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }

    private var colorName: String {
        ["Black", "Red", "Blue"][colorIndex % 3]
    }

    private func drawingChanged(pageID: UUID, drawing: PKDrawing) {
        drawings[pageID] = drawing
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: drawing)
    }

    private func strokeCommitted(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        guard !history.isReplaying else { return }
        if proposal != nil { commitProposalAsInk() }

        let commit = NotebookStrokeCommit(pageID: pageID, before: before, after: after)
        guard !commit.addedStrokes.isEmpty || !commit.removedStrokeIDs.isEmpty else { return }

        if let deferredInteraction {
            deferredFlushTask?.cancel()
            self.deferredInteraction = nil
            if recognizeTwoStrokeGesture(previous: deferredInteraction, current: commit) { return }
            recordDrawingChange(
                pageID: deferredInteraction.pageID,
                before: deferredInteraction.before,
                after: deferredInteraction.after,
                name: "Write"
            )
        }
        processSingleInteraction(commit)
    }

    private func processSingleInteraction(_ commit: NotebookStrokeCommit) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        let records = commit.addedStrokes.map { strokeRecord(for: $0, at: timestamp) }

        if commit.addedStrokes.count == 1, let record = records.first {
            if let enclosure = InkGestureEnclosureRecognizer.match(
                enclosure: record,
                content: commit.before.strokes.map { strokeRecord(for: $0, at: timestamp - 1) }
            ) {
                proposeEnclosure(commit: commit, match: enclosure)
                return
            }
            if let direction = InkGestureClassifier.arrowDirection(record) {
                setProposal(
                    kind: direction == .left ? .undo : .redo,
                    label: direction == .left ? "Tap to undo" : "Tap to redo",
                    bounds: record.bounds,
                    triggerStrokeIDs: Set(commit.addedStrokeIDs),
                    selectedStrokeIDs: [],
                    pageID: commit.pageID,
                    before: commit.before,
                    after: commit.after
                )
                return
            }
        }

        if commit.addedStrokes.count == 1, let record = records.first, isDeferredCandidate(record) {
            deferInteraction(commit, record: record)
            return
        }
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Write")
    }

    private func recognizeTwoStrokeGesture(previous: DeferredInkInteraction, current: NotebookStrokeCommit) -> Bool {
        guard previous.pageID == current.pageID,
              current.addedStrokes.count == 1,
              let currentStroke = current.addedStrokes.first else { return false }

        let currentRecord = strokeRecord(for: currentStroke, at: ProcessInfo.processInfo.systemUptime)
        let records = [previous.record, currentRecord]
        let triggerIDs = Set(records.map(\.id))
        let taps = records.map {
            InkGestureTapRecord(location: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), timestamp: $0.endedAt)
        }

        if records.allSatisfy(isTapMark), InkGestureClassifier.isQuickDoubleTap(taps) {
            applyDrawing(removingStrokeIDs(triggerIDs, from: current.after), to: current.pageID)
            togglePenEraser(recordHistory: true)
            showStatus(tool == .eraser ? "Eraser" : "Pen")
            return true
        }

        if InkGestureClassifier.isColorCycleMark(records) {
            let bounds = records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) }
            setProposal(
                kind: .cycleColor,
                label: "Tap to use the next color",
                bounds: bounds,
                triggerStrokeIDs: triggerIDs,
                selectedStrokeIDs: [],
                pageID: current.pageID,
                before: previous.before,
                after: current.after
            )
            return true
        }
        return false
    }

    private func proposeEnclosure(commit: NotebookStrokeCommit, match: InkGestureEnclosureMatch) {
        setProposal(
            kind: .selection(match.selectedStrokeIDs),
            label: "Tap for actions",
            bounds: match.bounds,
            triggerStrokeIDs: Set(commit.addedStrokeIDs),
            selectedStrokeIDs: match.selectedStrokeIDs,
            pageID: commit.pageID,
            before: commit.before,
            after: commit.after
        )

        guard let proposalID = proposal?.proposal.id else { return }
        recognitionTask?.cancel()
        recognitionTask = Task {
            guard let result = await textRecognizer.recognize(
                drawing: commit.after,
                strokeIDs: match.selectedStrokeIDs
            ), let action = result.action, !Task.isCancelled,
                  proposal?.proposal.id == proposalID else { return }
            proposal?.proposal = InkGestureProposal(
                id: proposalID,
                kind: .semantic(action),
                bounds: match.bounds,
                triggerStrokeIDs: Set(commit.addedStrokeIDs),
                generation: proposal?.proposal.generation ?? 0,
                createdAt: ProcessInfo.processInfo.systemUptime,
                glow: .action
            )
            proposal?.label = semanticLabel(action)
        }
    }

    private func setProposal(
        kind: InkGestureProposalKind,
        label: String,
        bounds: CGRect,
        triggerStrokeIDs: Set<UUID>,
        selectedStrokeIDs: Set<UUID>,
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing
    ) {
        gestureGeneration &+= 1
        let glow: InkGestureGlow = if case .selection = kind { .selection } else { .action }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            proposal = EditorInkProposal(
                proposal: InkGestureProposal(
                    kind: kind,
                    bounds: bounds,
                    triggerStrokeIDs: triggerStrokeIDs,
                    generation: gestureGeneration,
                    createdAt: ProcessInfo.processInfo.systemUptime,
                    glow: glow
                ),
                pageID: pageID,
                selectedStrokeIDs: selectedStrokeIDs,
                beforeGesture: before,
                drawingWithGesture: after,
                label: label
            )
            selectionActionsVisible = false
        }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func handleFingerTap(pageID: UUID?, point: CGPoint) {
        commitDeferredInteraction()
        guard let proposal else { return }
        guard pageID == proposal.pageID, proposal.proposal.acceptsFingerTap(at: point) else {
            commitProposalAsInk()
            return
        }

        switch proposal.proposal.kind {
        case .semantic(let action):
            confirmSemantic(action, proposal: proposal)
        case .selection:
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { selectionActionsVisible = true }
        case .cycleColor:
            let cleaned = removingStrokeIDs(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
            applyDrawing(cleaned, to: proposal.pageID)
            let oldIndex = colorIndex
            let newIndex = (colorIndex + 1) % favoriteColors.count
            colorIndex = newIndex
            history.record(name: "Change color") { colorIndex = oldIndex } redo: { colorIndex = newIndex }
            clearProposal()
            showStatus(colorName)
        case .undo:
            applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            clearProposal()
            history.undo()
            showStatus("Undone")
        case .redo:
            applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            clearProposal()
            history.redo()
            showStatus("Redone")
        case .togglePenEraser:
            applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            clearProposal()
            togglePenEraser(recordHistory: true)
        }
    }

    private func confirmSemantic(_ action: InkGestureSemanticAction, proposal: EditorInkProposal) {
        let removedIDs = proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs)
        let cleaned = removingStrokeIDs(removedIDs, from: proposal.drawingWithGesture)
        applyDrawing(cleaned, to: proposal.pageID)

        switch action {
        case .color(let color):
            let newIndex = InkGestureColor.allCases.firstIndex(of: color) ?? 0
            let oldIndex = colorIndex
            colorIndex = newIndex
            history.record(name: "Set color") {
                colorIndex = oldIndex
                applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            } redo: {
                colorIndex = newIndex
                applyDrawing(cleaned, to: proposal.pageID)
            }
            showStatus(color.rawValue.capitalized)
        case .tool(let gestureTool):
            let newTool: DrawingToolKind = switch gestureTool {
            case .pen: .pen
            case .eraser: .eraser
            case .marker: .highlighter
            }
            let oldTool = tool
            tool = newTool
            history.record(name: "Set tool") {
                tool = oldTool
                applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            } redo: {
                tool = newTool
                applyDrawing(cleaned, to: proposal.pageID)
            }
            showStatus(newTool.title)
        case .width(let width):
            let oldWidth = penWidth
            penWidth = width
            history.record(name: "Set width") {
                penWidth = oldWidth
                applyDrawing(proposal.beforeGesture, to: proposal.pageID)
            } redo: {
                penWidth = width
                applyDrawing(cleaned, to: proposal.pageID)
            }
            showStatus("\(Int(width)) point")
        case .paper(let gesturePaper):
            let newPaper: PaperStyle = switch gesturePaper {
            case .blank: .blank
            case .ruled: .ruled
            case .grid: .grid
            case .dotted: .dotted
            }
            let oldPaper = orderedPages.first(where: { $0.id == proposal.pageID })?.paper ?? .blank
            Task { await store.updatePagePaper(notebookID: notebookID, pageID: proposal.pageID, paper: newPaper) }
            history.record(name: "Set paper") {
                applyDrawing(proposal.beforeGesture, to: proposal.pageID)
                Task { await store.updatePagePaper(notebookID: notebookID, pageID: proposal.pageID, paper: oldPaper) }
            } redo: {
                applyDrawing(cleaned, to: proposal.pageID)
                Task { await store.updatePagePaper(notebookID: notebookID, pageID: proposal.pageID, paper: newPaper) }
            }
            showStatus(newPaper.title)
        }
        clearProposal()
    }

    private func copySelection() {
        guard let proposal else { return }
        let selected = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let drawing = PKDrawing(strokes: selected)
        UIPasteboard.general.image = drawing.image(from: drawing.bounds.insetBy(dx: -12, dy: -12), scale: 2)
        let cleaned = removingStrokeIDs(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
        applyDrawing(cleaned, to: proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Select ink")
        clearProposal()
        showStatus("Copied as image")
    }

    private func duplicateSelection() {
        guard let proposal else { return }
        let selected = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let base = removingStrokeIDs(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
        let duplicate = PKDrawing(strokes: selected).transformed(using: CGAffineTransform(translationX: 32, y: 32))
        let updated = base.appending(duplicate)
        applyDrawing(updated, to: proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: updated, name: "Duplicate ink")
        clearProposal()
        showStatus("Duplicated")
    }

    private func deleteSelection() {
        guard let proposal else { return }
        let removed = proposal.selectedStrokeIDs.union(proposal.proposal.triggerStrokeIDs)
        let updated = removingStrokeIDs(removed, from: proposal.drawingWithGesture)
        applyDrawing(updated, to: proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: updated, name: "Delete ink")
        clearProposal()
        showStatus("Deleted")
    }

    private func commitProposalAsInk() {
        guard let proposal else { return }
        recordDrawingChange(
            pageID: proposal.pageID,
            before: proposal.beforeGesture,
            after: proposal.drawingWithGesture,
            name: "Write"
        )
        clearProposal()
    }

    private func clearProposal() {
        recognitionTask?.cancel()
        Task { await textRecognizer.invalidate() }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
            proposal = nil
            selectionActionsVisible = false
        }
    }

    private func deferInteraction(_ commit: NotebookStrokeCommit, record: InkGestureStrokeRecord) {
        let interaction = DeferredInkInteraction(
            id: UUID(),
            pageID: commit.pageID,
            before: commit.before,
            after: commit.after,
            record: record
        )
        deferredInteraction = interaction
        deferredFlushTask?.cancel()
        deferredFlushTask = Task {
            try? await Task.sleep(for: .milliseconds(720))
            guard !Task.isCancelled, deferredInteraction?.id == interaction.id else { return }
            commitDeferredInteraction()
        }
    }

    private func commitDeferredInteraction() {
        deferredFlushTask?.cancel()
        guard let deferredInteraction else { return }
        self.deferredInteraction = nil
        recordDrawingChange(
            pageID: deferredInteraction.pageID,
            before: deferredInteraction.before,
            after: deferredInteraction.after,
            name: "Write"
        )
    }

    private func recordDrawingChange(pageID: UUID, before: PKDrawing, after: PKDrawing, name: String) {
        guard before != after else { return }
        history.record(name: name) { applyDrawing(before, to: pageID) } redo: { applyDrawing(after, to: pageID) }
    }

    private func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        drawings[pageID] = drawing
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
        commitDeferredInteraction()
        commitProposalAsInk()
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

    private func togglePenEraser(recordHistory: Bool) {
        let oldTool = tool
        let newTool: DrawingToolKind
        if tool == .eraser {
            newTool = previousTool == .eraser ? .pen : previousTool
        } else {
            previousTool = tool
            newTool = .eraser
        }
        tool = newTool
        if recordHistory {
            history.record(name: "Toggle eraser") { tool = oldTool } redo: { tool = newTool }
        }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func handlePencilAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .switchPrevious:
            let oldTool = tool
            tool = previousTool
            previousTool = oldTool
            showStatus(tool.title)
        case .showColorPalette, .showInkAttributes, .showContextualPalette:
            showingControls = true
        case .ignore, .runSystemShortcut:
            break
        case .switchEraser:
            togglePenEraser(recordHistory: true)
            showStatus(tool.title)
        @unknown default:
            break
        }
    }

    private func loadNotebookPages() async {
        let pages = canvasMode == .canvas ? Array(orderedPages.prefix(1)) : orderedPages
        for page in pages {
            if drawings[page.id] == nil {
                drawings[page.id] = await store.loadDrawing(notebookID: notebookID, pageID: page.id)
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

    private func strokeRecord(for stroke: PKStroke, at timestamp: TimeInterval) -> InkGestureStrokeRecord {
        let points = stroke.path.interpolatedPoints(by: .distance(8)).map { $0.location.applying(stroke.transform) }
        let duration = max(stroke.path.last?.timeOffset ?? 0, 0.01)
        return InkGestureStrokeRecord(
            id: stroke.id,
            points: points,
            beganAt: timestamp - duration,
            endedAt: timestamp
        )
    }

    private func isDeferredCandidate(_ record: InkGestureStrokeRecord) -> Bool {
        isTapMark(record) || (
            record.bounds.height >= 28 &&
            record.bounds.width <= max(10, record.bounds.height * 0.28) &&
            record.pathLength <= record.bounds.height * 1.35
        )
    }

    private func isTapMark(_ record: InkGestureStrokeRecord) -> Bool {
        max(record.bounds.width, record.bounds.height) <= 20 && record.pathLength <= 30
    }

    private func removingStrokeIDs(_ ids: Set<UUID>, from drawing: PKDrawing) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.filter { !ids.contains($0.id) })
    }

    private func semanticLabel(_ action: InkGestureSemanticAction) -> String {
        switch action {
        case .color(let color): "Tap to use \(color.rawValue)"
        case .tool(let tool): "Tap to use \(tool.rawValue)"
        case .width(let width): "Tap for \(Int(width)) point"
        case .paper(let paper): "Tap for \(paper.rawValue) paper"
        }
    }

    private func glowColor(for glow: InkGestureGlow) -> Color {
        switch glow {
        case .action: EtchTheme.accent
        case .selection: Color(red: 0.20, green: 0.50, blue: 0.58)
        case .destructive: EtchTheme.destructive
        }
    }

    private func paletteX(for rect: CGRect) -> CGFloat {
        let width = max(canvasController.viewportSize.width, 320)
        return min(max(rect.midX, 160), width - 160)
    }

    private func showStatus(_ message: String) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { statusMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard statusMessage == message else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { statusMessage = nil }
        }
    }
}

private struct EditorInkProposal {
    var proposal: InkGestureProposal
    let pageID: UUID
    let selectedStrokeIDs: Set<UUID>
    let beforeGesture: PKDrawing
    let drawingWithGesture: PKDrawing
    var label: String
}

private struct DeferredInkInteraction {
    let id: UUID
    let pageID: UUID
    let before: PKDrawing
    let after: PKDrawing
    let record: InkGestureStrokeRecord
}
