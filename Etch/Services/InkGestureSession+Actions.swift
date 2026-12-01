import OSLog
import PencilKit
import SwiftUI

extension InkGestureSession {
    func confirmSemantic(_ action: InkGestureSemanticAction, proposal: InkGestureActiveProposal) {
        learnConfirmedWriting(proposal)
        if case .convert(let conversion) = action {
            confirmConversion(conversion, proposal: proposal)
            return
        }
        // Kept before the word leaves: dictation and typing start where it was written, at its size and in its ink, and
        // "steps" and "define" look for the writing around it.
        let word = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        if action == .dictate || action == .typeText {
            let placement = wordPlacement(word)
            let area = word.reduce(CGRect.null) { $0.union(renderBounds(of: $1)) }
            let cleaned = takeOff(proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs), of: proposal)
            environment.applyDrawing(cleaned, proposal.pageID)
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            reach(.command(action))
            let at = area.isNull ? proposal.proposal.bounds : area
            if action == .typeText {
                askForTyping(pageID: proposal.pageID, at: at, xHeight: placement.line.xHeight, ink: placement.ink, width: placement.width)
            } else {
                startDictation(pageID: proposal.pageID, at: at, xHeight: placement.line.xHeight, ink: placement.ink, width: placement.width)
            }
            return
        }
        let cleaned = takeOff(proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs), of: proposal)
        environment.applyDrawing(cleaned, proposal.pageID)
        if case .menu = action {
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            openMenu(pageID: proposal.pageID, anchor: proposal.proposal.bounds)
            reach(.menuDrawn)
            return
        }
        reach(.command(action))
        apply(action, pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, anchor: proposal.proposal.bounds, word: word)
    }

    // Tapping what a circled reading proposed confirms the reading, so the words become samples of the writer's hand
    // with no lesson: over time every command and conversion they circle teaches its letters, digits and symbols.
    private func learnConfirmedWriting(_ proposal: InkGestureActiveProposal) {
        guard let store = environment.handwriting, let text = proposal.recognizedText,
              InkGestureSemanticParser.isLiteral(text) else { return }
        let words = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        guard !words.isEmpty else { return }
        logger.info("Learning the writer's hand from \(words.count) confirmed strokes")
        store.teach(strokes: words, text: text, source: .confirmed)
    }

    // The circled words stay as they were written; only the circle goes, and the result follows them on their line in
    // their ink, width and the writer's learned hand.
    private func confirmConversion(_ conversion: UnitConversion, proposal: InkGestureActiveProposal) {
        let cleaned = takeOff(proposal.proposal.triggerStrokeIDs, of: proposal)
        let placement = wordPlacement(proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) })
        let strokes = MathAnswerWriter.strokes(lines: [conversion.answer], origin: placement.line.origin, xHeight: placement.line.xHeight,
                                               ink: placement.ink, width: placement.width, hand: environment.handwriting?.hand)
        let updated = PKDrawing(strokes: cleaned.strokes + strokes)
        environment.applyDrawing(updated, proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: updated, name: "Convert")
        logger.info("Wrote the conversion \(conversion.summary, privacy: .public) as \(strokes.count) strokes at \(Self.describe(CGRect(origin: placement.line.origin, size: .zero)), privacy: .public)")
        reach(.command(.convert(conversion)))
        reach(.answerWritten)
    }

    // Where circled words sit and how they were written, so what follows them matches: their line, ink and pen width.
    private func wordPlacement(_ words: [PKStroke]) -> (line: ConversionPlacement, ink: PKInk, width: CGFloat) {
        let line = ConversionPlacement(words: words.map { (bounds: renderBounds(of: $0), widths: $0.path.map(\.size.width)) })
        return (line, words.first?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color),
                line.penWidth ?? CGFloat(tools.penWidth))
    }

    // The proposal is used up: its marks (and `ids`) leave the page as dissolving ink. Returns the page without them.
    private func takeOff(_ ids: Set<UUID>, of proposal: InkGestureActiveProposal) -> PKDrawing {
        clearProposal()
        dissolve(ids, of: proposal)
        return removing(ids, from: proposal.drawingWithGesture)
    }

    // Menu picks reuse the same actions and history as circled words, with no command ink to restore.
    func performMenuAction(_ action: InkGestureSemanticAction, pageID: UUID) {
        // A pick records the page as it stands; ink still waiting or lifted for a drag must land first, or undoing
        // the pick would bring back ink that was undone before it.
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu action") }
        finishDrag()
        // An unloaded page's `drawing` is only part of it: pasting onto it, or a step that later puts it back, would
        // replace the stored ink. Picks that only change tools record no ink (recordStateChange).
        if case .paste = action, !environment.isLoaded(pageID) {
            logger.info("Paste refused: page \(pageID.uuidString, privacy: .public) is still loading its ink")
            closeMenu()
            environment.showStatus("This page is still opening")
            return
        }
        logger.info("Menu action \(String(describing: action), privacy: .public)")
        trace.log("menu-action", pageID: pageID, fields: ["action": String(describing: action)])
        let current = environment.drawing(pageID)
        let anchor: CGRect = if let menu, menu.pageID == pageID {
            menu.anchor
        } else {
            environment.visibleRect(pageID) ?? .zero
        }
        switch action {
        case .undo, .redo, .newPage, .deletePage, .menu, .paste, .image, .pages:
            closeMenu()
        default:
            break
        }
        apply(action, pageID: pageID, before: current, after: current, anchor: anchor)
    }

    func openMenu(pageID: UUID?, anchor: CGRect, beside: Bool = false) {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu opened") }
        if selection != nil { endSelection() }
        logger.info("Ink menu opened at \(Self.describe(anchor), privacy: .public)")
        trace.log("menu-open", pageID: pageID, fields: ["anchor": Self.describe(anchor)])
        withAnimation(Self.motion(GraphiteMotion.sketch)) { menu = InkMenuState(pageID: pageID, anchor: anchor, beside: beside) }
        environment.feedback()
    }

    func closeMenu() {
        guard menu != nil else { return }
        withAnimation(Self.motion(.easeOut(duration: 0.14))) { menu = nil }
    }

    private func apply(_ action: InkGestureSemanticAction, pageID: UUID, before: PKDrawing, after cleaned: PKDrawing, anchor: CGRect,
                       word: [PKStroke] = []) {
        switch action {
        case .color(let color):
            let oldColor = tools.inkColor
            tools.inkColor = color
            recordStateChange(name: "Set color", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.inkColor = undo ? oldColor : color
            }
            environment.showStatus(color.title)
        case .tool(let gestureTool):
            let newTool: DrawingToolKind = switch gestureTool {
            case .pen: .pen
            case .eraser: .eraser
            case .marker: .highlighter
            }
            let oldTool = tools.tool
            if newTool != oldTool { tools.previousTool = oldTool }
            tools.tool = newTool
            // A tool switch is never an undo step; only the circled word's ink leaving the page is.
            if before.strokes.map(\.id) != cleaned.strokes.map(\.id) {
                recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            }
            environment.showStatus(newTool.title)
        case .width(let width):
            let oldWidth = tools.penWidth
            tools.penWidth = Double(width)
            recordStateChange(name: "Set width", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.penWidth = undo ? oldWidth : Double(width)
            }
            // PencilKit caps each ink's width, so say so instead of silently drawing thinner than asked.
            let penLimit = DrawingToolConfiguration.penInk.validWidthRange
            if tools.tool == .pen, !penLimit.contains(width) {
                let shown = min(max(width, penLimit.lowerBound), penLimit.upperBound)
                environment.showStatus("\(inkWidthLabel(width)) point, pen draws \(inkWidthLabel((shown * 10).rounded() / 10))")
            } else {
                environment.showStatus("\(inkWidthLabel(width)) point")
            }
        case .paper(let gesturePaper):
            let newPaper: PaperStyle = switch gesturePaper {
            case .blank: .blank
            case .ruled: .ruled
            case .grid: .grid
            case .dotted: .dotted
            }
            let oldPaper = environment.paper(pageID)
            environment.setPaper(newPaper, pageID)
            recordStateChange(name: "Set paper", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.environment.setPaper(undo ? oldPaper : newPaper, pageID)
            }
            environment.showStatus(newPaper.title)
        case .paste:
            paste(at: CGPoint(x: anchor.midX, y: anchor.midY), pageID: pageID, base: cleaned, before: before)
        case .undo:
            if environment.isLoaded(pageID) { environment.applyDrawing(before, pageID) }
            history.undo()
            environment.showStatus("Undone")
        case .redo:
            if environment.isLoaded(pageID) { environment.applyDrawing(before, pageID) }
            history.redo()
            environment.showStatus("Redone")
        case .newPage:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.addPage()
        case .deletePage:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.deletePage(pageID)
        case .clearPage:
            guard environment.isLoaded(pageID) else {
                logger.notice("Clear asked for page \(pageID.uuidString, privacy: .public) before its ink loaded; clearing nothing")
                environment.showStatus("The page is still loading")
                return
            }
            let cleared = PKDrawing()
            environment.applyDrawing(cleared, pageID)
            // From the page as it was with the word on it, so one undo brings back everything, the word too.
            recordDrawingChange(pageID: pageID, before: before, after: cleared, name: "Clear page")
            logger.info("Cleared \(cleaned.strokes.count) strokes from page \(pageID.uuidString, privacy: .public)")
            trace.log("clear-page", pageID: pageID, fields: ["strokes": "\(cleaned.strokes.count)"])
            environment.showStatus("Page cleared")
        case .menu:
            openMenu(pageID: pageID, anchor: anchor)
        case .convert:
            // Only a circle around written words asks for one (confirmConversion); the menu has no conversions.
            logger.notice("A conversion reached apply(); nothing to do without the circled words")
        case .dictate:
            startDictation(pageID: pageID, at: anchor, xHeight: 14, ink: PKInk(DrawingToolConfiguration.penInk, color: tools.color),
                           width: writtenWidth(on: pageID) ?? CGFloat(tools.penWidth))
        case .typeText:
            askForTyping(pageID: pageID, at: anchor, xHeight: 14, ink: PKInk(DrawingToolConfiguration.penInk, color: tools.color),
                         width: writtenWidth(on: pageID) ?? CGFloat(tools.penWidth))
        case .image:
            // Recorded once the photo is placed or the picker is closed, so the word and the photo are one undo step.
            pendingImagePick = ImagePick(pageID: pageID, area: anchor, before: before, after: cleaned)
            logger.info("Asking for a photo for \(Self.describe(anchor), privacy: .public)")
            environment.pickImage(pageID, anchor)
        case .pages:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.openPageEditor()
        case .help:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            logger.info("Opening the list of commands and gestures")
            trace.log("help", pageID: pageID, fields: [:])
            environment.showCommands()
        case .rename(let name):
            if let name {
                // One undo step puts back both the circled word and the old name (asked for 2026-11-24).
                let oldName = environment.notebookName()
                logger.info("Renaming the notebook from \(oldName ?? "?", privacy: .public) to \(name, privacy: .public), as written")
                recordStateChange(name: "Rename", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                    guard let self else { return }
                    if undo, let oldName { environment.renameNotebook(oldName) } else if !undo { environment.renameNotebook(name) }
                }
            } else {
                recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
                logger.info("Asking for the notebook's new name")
            }
            trace.log("rename", pageID: pageID, fields: ["name": name ?? "<ask>"])
            environment.renameNotebook(name)
        case .newNotebook:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            logger.info("Making a new notebook from a circled word on page \(pageID.uuidString, privacy: .public)")
            trace.log("new-notebook", pageID: pageID, fields: [:])
            environment.newNotebook()
        case .explainSteps:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            explainProblem(near: word.map(cachedRecord), fallback: anchor, pageID: pageID)
        case .define:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            defineWord(before: word.map(cachedRecord), fallback: anchor, pageID: pageID)
        }
    }

    // The photo picked for a circled "image", placed and selected; nil when the picker closed without one. Either way
    // the word is gone, and one undo brings it back (and takes the photo away).
    func finishImagePick(_ image: PageImage?) {
        guard let pick = pendingImagePick else {
            logger.notice("A picked image arrived with no circled image waiting for it")
            return
        }
        pendingImagePick = nil
        guard let image else {
            logger.info("Photo picker closed without a photo")
            recordDrawingChange(pageID: pick.pageID, before: pick.before, after: pick.after, name: "Write")
            return
        }
        flushDeferred()
        if selection != nil { endSelection() }
        let images = environment.images(pick.pageID)
        let updated = images + [image]
        environment.setImages(updated, pick.pageID, true)
        recordPageChange(pageID: pick.pageID, before: pick.before, after: pick.after, imagesBefore: images, imagesAfter: updated, name: "Place image")
        selection = InkGestureSelection(pageID: pick.pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
        logger.info("Placed picked image \(image.filename, privacy: .public) at \(Self.describe(image.frame), privacy: .public)")
        if let view = environment.visibleRect(pick.pageID), !view.intersects(image.frame) {
            logger.notice("Placed image at \(Self.describe(image.frame), privacy: .public) is outside the view \(Self.describe(view), privacy: .public)")
            environment.showStatus("Image placed out of view")
        } else {
            environment.showStatus("Image placed")
        }
    }

    private func paste(at center: CGPoint, pageID: UUID, base: PKDrawing, before: PKDrawing) {
        guard let data = UIPasteboard.general.data(forPasteboardType: Self.inkPasteboardType) else {
            logger.info("Paste requested but the pasteboard has no Etch ink")
            recordDrawingChange(pageID: pageID, before: before, after: base, name: "Write")
            environment.showStatus("Nothing to paste")
            return
        }
        do {
            let pasted = try PKDrawing(data: data)
            let offset = CGPoint(x: center.x - pasted.bounds.midX, y: center.y - pasted.bounds.midY)
            let copies = pasted.strokes.map { Self.copy($0, translatedBy: offset) }
            let updated = PKDrawing(strokes: base.strokes + copies)
            environment.applyDrawing(updated, pageID)
            recordDrawingChange(pageID: pageID, before: before, after: updated, name: "Paste ink")
            selection = Self.selection(of: Set(copies.map(\.id)), in: updated, pageID: pageID, bounds: renderBounds(of:))
            environment.showStatus("Pasted")
        } catch {
            logger.error("Pasteboard ink could not be decoded (\(data.count) bytes): \(String(reflecting: error), privacy: .public)")
            recordDrawingChange(pageID: pageID, before: before, after: base, name: "Write")
            environment.showStatus("Paste failed: copied ink is unreadable")
        }
    }

    func beginSelection(_ ids: Set<UUID>, from proposal: InkGestureActiveProposal) {
        clearProposal()
        let cleaned = removing(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
        environment.applyDrawing(cleaned, proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Select ink")
        let loop = Self.loopOutline(of: proposal)
        let images = environment.images(proposal.pageID)
        let enclosedImages = Self.images(images, enclosedBy: loop)
        selection = Self.selection(of: ids, images: enclosedImages, in: cleaned, placed: images, pageID: proposal.pageID, bounds: renderBounds(of:))
            ?? Self.areaSelection(outline: loop, pageID: proposal.pageID)
        selection?.outline = loop.count >= 3 ? loop : nil
        selection?.recognizedText = proposal.recognizedText
        logger.info("Selection started with \(ids.count) strokes and \(enclosedImages.count) images")
        reach(.selected)
    }
}
