import OSLog
import SwiftUI

struct InkGestureOverlay: View {
    @ObservedObject var session: InkGestureSession
    @ObservedObject var viewport: NotebookCanvasViewport
    @ObservedObject var dragState: SelectionDragState
    @ObservedObject var shapeEdit: ShapeEditState
    let canvasController: NotebookCanvasController
    let showsDiagnostics: Bool
    @AppStorage(WritingHand.storageKey) private var writingHand = ""
    // The menu's real size, so placement keeps it clear of the rail whatever it holds.
    @State private var menuSize = InkMenuView.size
    var activePageID: () -> UUID? = { nil }
    var paper: (UUID) -> PaperStyle? = { _ in nil }
    var showsNewPage = true
    var onCapture: (InkGestureSelection) -> Void = { _ in }
    var onShare: (InkGestureSelection) -> Void = { _ in }
    // Copies a picture of a selection with no ink in it, which the session can't copy as ink.
    var onCopyPicture: (InkGestureSelection) -> Void = { _ in }
    // Set on the iPhone: a selected typed block can be edited.
    var onEditTyped: ((InkGestureSession.TypedBlock) -> Void)?
    // The island is docked on the left or right edge, so the menu it opens stands upright beside it.
    var islandIsVertical = true

    var body: some View {
        let _ = viewport.revision
        ZStack {
            if let dictation = session.dictation {
                let size = dictation.cursor.xHeight * canvasController.zoomScale
                if !dictation.ghost.isEmpty {
                    GhostAnswer(paths: canvasController.viewPaths(for: dictation.ghost, on: dictation.pageID), lineWidth: max(1.6, size * 0.16))
                        .allowsHitTesting(false)
                }
                // The breathing dot sits where the next word will be written: after what's heard, or at the cursor.
                let next = dictation.ghost.last?.last.map { CGPoint(x: $0.x + dictation.cursor.xHeight * 0.8, y: dictation.cursor.baseline - dictation.cursor.xHeight * 0.5) }
                    ?? CGPoint(x: dictation.cursor.x + (dictation.cursor.atLineStart ? 0 : dictation.cursor.xHeight * 0.8),
                               y: dictation.cursor.baseline - dictation.cursor.xHeight * 0.5)
                if let point = canvasController.viewPaths(for: [[next]], on: dictation.pageID).first?.first {
                    ListeningDot(center: point, diameter: max(7, size * 0.5))
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("dictation-listening")
                        .accessibilityLabel("Listening. Tap the page to stop.")
                }
            }
            if let proposal = session.proposal,
               let rect = canvasController.viewRect(for: proposal.proposal.bounds, on: proposal.pageID) {
                let tint = glowColor(proposal.proposal.glow)
                // An "=" only marches once it has been asked; offered or answered, its dashes hold still.
                MarchingInk(
                    paths: canvasController.viewPaths(for: proposal.outline, on: proposal.pageID),
                    tint: tint,
                    lineWidth: max(2.5, proposal.outlineWidth * canvasController.zoomScale),
                    marches: proposal.mathStage == nil || proposal.mathStage == .working
                )
                .id(proposal.proposal.id)
                .allowsHitTesting(false)
                if !proposal.ghost.isEmpty {
                    GhostAnswer(
                        paths: canvasController.viewPaths(for: proposal.ghost, on: proposal.pageID),
                        lineWidth: max(1.6, proposal.outlineWidth * canvasController.zoomScale * 0.9)
                    )
                    .allowsHitTesting(false)
                }
                if proposal.mathStage == .working, case .writeAnswer(_, let origin, let xHeight) = proposal.proposal.kind,
                   let start = canvasController.viewPaths(for: [[origin]], on: proposal.pageID).first?.first {
                    WorkingDots(start: start, spacing: max(7, xHeight * canvasController.zoomScale * 0.55))
                        .allowsHitTesting(false)
                }
                // Invisible, but gives tests and VoiceOver the proposal's place on screen.
                Color.clear
                    .frame(width: max(44, rect.width), height: max(44, rect.height))
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ink-proposal-glow")
                    .accessibilityLabel(proposal.proposal.kind.isSelection ? "Looped ink, tap to select" : proposal.label)

                // Every dashed line says what a tap will do; looped plain ink shows its selection and buttons instead.
                // Finger only: the label sits over the line above, and the Pencil writing there must reach the page.
                if proposal.mathStage == .offered {
                    // "Tap to solve" after a written "=": sliding up onto Explain asks for the steps too.
                    AskScrap(label: proposal.label, tint: tint, identifier: "ink-proposal",
                             onTap: { Task { await session.confirmProposal() } },
                             onExplain: { Task { await session.confirmProposal(explains: true) } })
                        .graphiteSketchIn(from: .leading, seed: "proposal")
                        .position(x: clampedX(rect.midX), y: max(92, rect.minY - 25))
                } else if !proposal.isReading || proposal.mathStage == .working, session.pendingSelection == nil || !proposal.proposal.kind.isSelection {
                    Button {
                        Task { await session.confirmProposal() }
                    } label: {
                        ProposalScrap(label: proposal.label, tint: tint)
                            // Looks 32 pt tall, takes a 44 pt tap.
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ink-proposal")
                    .accessibilityValue(proposal.label)
                    .tappedByFingerOrPencil { Task { await session.confirmProposal() } }
                    .graphiteSketchIn(from: .leading, seed: "proposal")
                    .position(x: clampedX(rect.midX), y: max(92, rect.minY - 25))
                }
            }

            // A loop around plain ink is selected right away: the dashed loop stays, fingers move it, the Pencil writes.
            if let selection = session.selection ?? session.pendingSelection,
               let rect = canvasController.viewRect(for: selection.bounds.applying(dragState.transform ?? .identity), on: selection.pageID) {
                let frame = Self.selectionFrame(for: rect)
                let dragging = dragState.transform != nil
                // A waiting loop is already drawn by the proposal; once it's adopted the selection draws its own.
                if session.selection != nil {
                    MarchingInk(
                        paths: selectionPaths(selection),
                        tint: GraphitePalette.pencilBlue,
                        lineWidth: 2
                    )
                    .allowsHitTesting(false)
                }
                Color.clear
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ink-selection")
                    .accessibilityLabel("Selected ink, drag to move, pinch to resize or turn")

                // While the loop is still being read it may turn out to be a command, so the buttons wait for that.
                // A circled command word waits on its own scrap ("Tap for red"); the bar would sit on top of it.
                let offersCommand = session.selection == nil && session.proposal.map { !$0.proposal.kind.isSelection } == true
                if !dragging, shapeEdit.preview == nil, session.proposal?.isReading != true, !offersCommand {
                    let fillable = session.fillableSelection
                    let style = session.selectionStyle
                    let isArea = session.selection?.isArea == true
                    let typed = onEditTyped == nil ? nil : session.selectedTypedBlock
                    let width = SelectionActionBar.width(isArea: isArea, restyles: style != nil, fillable: fillable != nil, edits: typed != nil)
                    let position = palettePosition(for: frame, width: width)
                    // Circled math waits here to be asked, so circling it never runs it and the ink can still be dragged.
                    if let ask = session.selectionAsk {
                        AskScrap(label: ask == .solve ? "Tap to solve" : ask == .define ? "Tap to define" : "Tap to answer", tint: GraphitePalette.pencilBlue, identifier: "selection-ask",
                                 onTap: { session.askSelection() },
                                 onExplain: ask == .solve ? { session.askSelection(explains: true) } : nil)
                            .graphiteSketchIn(from: .leading, seed: "selection-ask")
                            .position(x: clampedX(frame.midX), y: askY(frame: frame, barY: position.y))
                    }
                    SelectionActionBar(
                        isArea: isArea,
                        onCopy: {
                            act {
                                if let adopted = session.selection, adopted.strokeIDs.isEmpty {
                                    onCopyPicture(adopted)
                                } else {
                                    session.copySelection()
                                }
                            }
                        },
                        onDelete: { act(session.deleteSelection) },
                        onFan: { action in
                            act {
                                switch action {
                                case .duplicate: session.duplicateSelection()
                                case .picture: if let adopted = session.selection { onCapture(adopted) }
                                case .share: if let adopted = session.selection { onShare(adopted) }
                                }
                            }
                        },
                        ink: style.map { style in (style.ink, { ink in act { session.recolorSelection(to: ink) } }) },
                        weight: EtchDevice.isPhone ? nil : style.map { _ in { step in act { session.reweightSelection(by: step) } } },
                        fill: fillable.map { target in (target.ink, { ink in act { session.fillSelection(with: ink) } }) },
                        // Room above for the fan's captions, or it opens below.
                        fansDown: position.y - SelectionActionBar.height / 2 < 150,
                        onEdit: typed.flatMap { block in onEditTyped.map { edit in { edit(block) } } }
                    )
                    .graphiteSketchIn(from: .top, seed: "selection-palette")
                    .position(position)
                }
            }

            ShapeHandles(session: session, shapeEdit: shapeEdit, dragging: dragState.transform != nil, canvasController: canvasController,
                         revision: viewport.revision)

            if let menu = session.menu, let pageID = menu.pageID ?? activePageID() {
                let currentPaper = activePageID().flatMap(paper)
                let anchor = menu.pageID == nil ? menu.anchor : (canvasController.viewRect(for: menu.anchor, on: pageID) ?? menu.anchor)
                let upright = menu.beside && islandIsVertical
                // Upright, the pens column sits against the island; otherwise mirrored for left-handed writers, so
                // pen, marker and eraser sit next to the right-side rail.
                let mirrored = upright ? anchor.midX > canvasController.viewportSize.width / 2 : writingHand == WritingHand.left.rawValue
                InkMenuView(
                    tools: session.tools,
                    currentPaper: currentPaper,
                    showsNewPage: showsNewPage,
                    onAction: { session.performMenuAction($0, pageID: pageID) },
                    vertical: upright,
                    limit: menuLimit(anchor: anchor, beside: menu.beside)
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { menuSize = $0 }
                .environment(\.layoutDirection, mirrored ? .rightToLeft : .leftToRight)
                .position(menu.beside ? menuBeside(anchor) : menuPosition(anchor: anchor))
                .transition(.graphiteSketch(from: .top, seed: "ink-menu"))
            }

            if showsDiagnostics {
                GestureRejectionNote(state: session.rejection)
            }
        }
    }

    // A button on a loop that's still waiting makes it a real selection first.
    private func act(_ action: () -> Void) {
        session.adoptPendingSelection()
        action()
    }

    // The selection's box in view points: 14 pt clear of the ink, never smaller than a fingertip.
    static func selectionFrame(for rect: CGRect) -> CGRect {
        let padded = rect.insetBy(dx: -14, dy: -14)
        let width = max(44, padded.width), height = max(44, padded.height)
        return CGRect(x: padded.midX - width / 2, y: padded.midY - height / 2, width: width, height: height)
    }

    // The loop that made the selection, moved with the drag; a selection made another way gets its box.
    private func selectionPaths(_ selection: InkGestureSelection) -> [[CGPoint]] {
        let transform = dragState.transform ?? .identity
        let outline = selection.outline.map { $0.map { $0.applying(transform) } }
        if let outline, outline.count >= 3 {
            return canvasController.viewPaths(for: [outline + [outline[0]]], on: selection.pageID)
        }
        let box = selection.bounds.insetBy(dx: -10, dy: -10)
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY)]
        return canvasController.viewPaths(for: [corners.map { $0.applying(transform) }], on: selection.pageID)
    }

    // Where a finger grabs the selection: anywhere inside its box.
    static func grabs(_ point: CGPoint, selectionRect rect: CGRect) -> Bool {
        selectionFrame(for: rect).contains(point)
    }

    // Above the selection; below when there's no room. Always fully on screen and
    // off the tool rail.
    private func palettePosition(for frame: CGRect, width: CGFloat) -> CGPoint {
        let viewport = canvasController.viewportSize
        let half = width / 2
        // The iPhone's island is narrower room on a narrower screen.
        let railInset: CGFloat = EtchDevice.isPhone ? 80 : 82
        let minX = (writingHand == WritingHand.left.rawValue ? 16 : railInset) + half
        let maxX = viewport.width - (writingHand == WritingHand.left.rawValue ? railInset : 16) - half
        let x = min(max(frame.midX, minX), max(minX, maxX))
        let top: CGFloat = EtchDevice.isPhone ? 96 : 72
        let bottom: CGFloat = EtchDevice.isPhone ? 40 : 40
        let above = frame.minY - 58
        let y = above - SelectionActionBar.height / 2 >= top ? above : min(frame.maxY + 58, viewport.height - bottom)
        return CGPoint(x: x, y: y)
    }

    // On the side of the selection away from its bar: under it, or over it when the bar went below.
    private func askY(frame: CGRect, barY: CGFloat) -> CGFloat {
        let bottom: CGFloat = EtchDevice.isPhone ? 150 : 40
        let below = frame.maxY + 26
        if barY < frame.minY, below <= canvasController.viewportSize.height - bottom { return below }
        return max(EtchDevice.isPhone ? 96 : 72, frame.minY - 26)
    }

    // Next to the island, toward the middle of the screen, level with the button that opened it; below or above it
    // when the island sits on the top or bottom edge.
    private func menuBeside(_ anchor: CGRect) -> CGPoint {
        let size = menuSize
        let viewport = canvasController.viewportSize
        let nearTop = !islandIsVertical && anchor.midY < viewport.height / 2
        let nearBottom = !islandIsVertical && !nearTop
        if nearTop || nearBottom {
            let x = min(max(anchor.midX, size.width / 2 + 16), max(size.width / 2 + 16, viewport.width - size.width / 2 - 16))
            let y = nearTop ? anchor.maxY + 17 + size.height / 2 : anchor.minY - 17 - size.height / 2
            return CGPoint(x: x, y: y)
        }
        let onLeft = anchor.midX < viewport.width / 2
        // The anchor is the tool button; the rail capsule extends 5 pt past it, then a 12 pt gap.
        let x = onLeft ? anchor.maxX + 17 + size.width / 2 : anchor.minX - 17 - size.width / 2
        let y = min(max(anchor.midY, 90 + size.height / 2), max(90 + size.height / 2, viewport.height - size.height / 2 - 24))
        return CGPoint(x: x, y: y)
    }

    // The room menuBeside and menuPosition can place the menu in without it leaving the screen or covering the rail.
    private func menuLimit(anchor: CGRect, beside: Bool) -> CGSize {
        var limit = Self.menuLimit(anchor: anchor, beside: beside, islandIsVertical: islandIsVertical,
                                   viewport: canvasController.viewportSize)
        #if DEBUG
        // UI tests shrink the room to see the menu scroll on a screen where it would otherwise fit.
        let testHeight = UserDefaults.standard.double(forKey: "EtchInkMenuMaxHeight")
        if testHeight > 0 { limit.height = min(limit.height, testHeight) }
        #endif
        return limit
    }

    static func menuLimit(anchor: CGRect, beside: Bool, islandIsVertical: Bool, viewport: CGSize) -> CGSize {
        // The same margins the placements keep: 90 pt under the title, 24 above the bottom, 16 from a side, 82 off the
        // rail, and the 17 pt gap beside or above the island.
        let fullHeight = viewport.height - 90 - 24
        guard beside else { return CGSize(width: max(0, viewport.width - 16 - 82), height: max(0, fullHeight)) }
        if islandIsVertical {
            let onLeft = anchor.midX < viewport.width / 2
            let width = onLeft ? viewport.width - anchor.maxX - 17 - 16 : anchor.minX - 17 - 16
            return CGSize(width: max(0, width), height: max(0, fullHeight))
        }
        let nearTop = anchor.midY < viewport.height / 2
        let height = nearTop ? viewport.height - anchor.maxY - 17 - 24 : anchor.minY - 17 - 24
        return CGSize(width: max(0, viewport.width - 32), height: max(0, height))
    }

    private func menuPosition(anchor: CGRect) -> CGPoint {
        let size = menuSize
        let viewport = canvasController.viewportSize
        // Clear of the tool rail on the free-hand side.
        let lefty = writingHand == WritingHand.left.rawValue
        let minX = size.width / 2 + (lefty ? 16 : 82)
        let maxX = viewport.width - size.width / 2 - (lefty ? 82 : 16)
        let x = min(max(anchor.midX, minX), max(minX, maxX))
        // Above the line first: the writing hand's palm rests below and to the side of where it just drew.
        let above = anchor.minY - 14 - size.height / 2
        let y = above - size.height / 2 >= 90 ? above : min(anchor.maxY + 14 + size.height / 2, viewport.height - size.height / 2 - 24)
        return CGPoint(x: x, y: y)
    }

    private func clampedX(_ x: CGFloat) -> CGFloat {
        let width = max(canvasController.viewportSize.width, 320)
        return min(max(x, 170), width - 170)
    }

    private func glowColor(_ glow: InkGestureGlow) -> Color {
        switch glow {
        case .action, .selection: GraphitePalette.pencilBlue
        case .destructive: GraphitePalette.pencilRed
        }
    }
}

// Small rings on a clean shape's ends and corners while the Pencil can drag them, and the shape as a drag would leave
// it, drawn in its own ink while the stroke itself is off the page.
private struct ShapeHandles: View {
    @ObservedObject var session: InkGestureSession
    @ObservedObject var shapeEdit: ShapeEditState
    let dragging: Bool
    let canvasController: NotebookCanvasController
    // Changes as the page scrolls or zooms, so the handles are placed again.
    let revision: UInt64

    var body: some View {
        if let preview = shapeEdit.preview {
            let zoom = canvasController.zoomScale
            Path(MarchingInk.path(canvasController.viewPaths(for: [preview.shape.outline()], on: preview.pageID)))
                .stroke(Color(uiColor: preview.color), style: StrokeStyle(lineWidth: max(1, preview.width * zoom), lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            rings(preview.shape.handles, on: preview.pageID, active: preview.handle)
        } else if !dragging, let target = session.editableShape {
            rings(target.shape.handles, on: target.pageID, active: nil)
        }
    }

    private func rings(_ handles: [CGPoint], on pageID: UUID, active: Int?) -> some View {
        let points = canvasController.viewPaths(for: [handles], on: pageID).first ?? []
        return ZStack {
            ForEach(points.indices, id: \.self) { index in
                Circle()
                    .fill(index == active ? GraphitePalette.pencilBlue : GraphitePalette.sheet)
                    .overlay { Circle().stroke(GraphitePalette.pencilBlue, lineWidth: 1.6) }
                    .frame(width: 11, height: 11)
                    .position(points[index])
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Shape handle \(index + 1), drag with the Pencil")
                    .accessibilityIdentifier("shape-handle-\(index)")
            }
        }
        .allowsHitTesting(false)
    }
}

// What a tap on the dashed loop will do, lettered on a torn-off scrap of the same paper.
private struct ProposalScrap: View {
    let label: String
    let tint: Color

    var body: some View {
        let seed = "proposal-\(label)"
        Text(label)
            .font(.graphiteLabel(size: 16, relativeTo: .subheadline))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(GraphitePalette.sheet, in: RoundedRectangle(cornerRadius: 3))
            .overlay { GraphiteStroke(.roundedRect(cornerRadius: 3), seed: seed, lineWidth: 1.1, ink: .graphiteSoft) }
            // A pencil weight line under the scrap, as under the island, instead of a blurred shadow.
            .background(alignment: .bottom) {
                SketchLine(seed: "\(seed)-weight", lineWidth: 1, ink: .faint, roughness: 0.4)
                    .frame(height: 4)
                    .padding(.horizontal, 10)
                    .offset(y: 3.5)
            }
            .rotationEffect(.degrees(-0.8))
    }
}

private extension InkGestureProposalKind {
    var isSelection: Bool {
        if case .selection = self { return true }
        return false
    }
}

// Dashes that travel along the marks at the width they were drawn: the ink is waiting for a finger tap, not yet acted on.
// A shape layer whose dash phase Core Animation moves on the render server, so the dashes cost the main thread nothing
// per frame, even while the next word is written.
// A scrap that asks: a tap acts, and pressing and sliding up raises "Explain" over it to let go on.
private struct AskScrap: View {
    let label: String
    let tint: Color
    let identifier: String
    let onTap: () -> Void
    var onExplain: (() -> Void)?
    // How far the finger has risen since it started sliding, in view points; nil when it isn't sliding.
    @State private var rise: CGFloat?
    @State private var start: CGPoint = .zero

    // A finger's width up: far enough that a wobbly tap never picks it.
    static let explainRise: CGFloat = 30

    // Sliding up onto Explain was found by no one in simulated first use (2026-11-23), so the steps also wait on a
    // scrap of their own beside the ask; the slide stays as the quick way.
    var body: some View {
        HStack(spacing: 8) {
            ask
            if let onExplain {
                ProposalScrap(label: "steps", tint: GraphitePalette.graphiteSoft)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .opacity(rise == nil ? 1 : 0)
                    .tappedByFingerOrPencil { onExplain() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Show steps")
                    .accessibilityIdentifier("\(identifier)-steps")
            }
        }
    }

    private var ask: some View {
        let picked = (rise ?? 0) >= Self.explainRise
        return ProposalScrap(label: label, tint: tint)
            // Looks 32 pt tall, takes a 44 pt tap.
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .opacity(picked ? 0.45 : 1)
            .overlay(alignment: .top) {
                if rise != nil, onExplain != nil {
                    ProposalScrap(label: "Explain", tint: picked ? tint : GraphitePalette.graphiteSoft)
                        .scaleEffect(picked ? 1.08 : 1)
                        .offset(y: -42)
                        .allowsHitTesting(false)
                        .transition(.graphiteSketch(from: .bottom, seed: "explain"))
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.12), value: picked)
            .tappedOrSlid(onTap, slide: PressSlide(
                began: { point in
                    guard onExplain != nil else { return }
                    start = point
                    rise = 0
                },
                moved: { point in
                    guard let was = rise else { return }
                    let now = start.y - point.y
                    if (was >= Self.explainRise) != (now >= Self.explainRise) { UISelectionFeedbackGenerator().selectionChanged() }
                    rise = now
                },
                ended: { point in
                    let chose = point != nil && (rise ?? 0) >= Self.explainRise
                    rise = nil
                    if chose { onExplain?() }
                }
            ))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityValue(label)
            .accessibilityIdentifier(identifier)
            .accessibilityAction { onTap() }
            .accessibilityAction(named: "Explain") { onExplain?() }
    }
}

// The answer to an "=", shown in light graphite where it will be written until a tap makes it ink.
private struct GhostAnswer: View {
    let paths: [[CGPoint]]
    let lineWidth: CGFloat

    var body: some View {
        Path(MarchingInk.path(paths))
            .stroke(GraphitePalette.graphite.opacity(0.34), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
    }
}

// One graphite dot breathing where dictated words will be written, while the iPad is listening.
private struct ListeningDot: View {
    let center: CGPoint
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { context in
            let wave = reduceMotion ? 0.5 : (sin(context.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2
            Circle()
                .fill(GraphitePalette.pencilBlue.opacity(0.35 + 0.45 * wave))
                .frame(width: diameter * (0.85 + 0.3 * wave), height: diameter * (0.85 + 0.3 * wave))
                .position(center)
        }
        .accessibilityHidden(true)
    }
}

// Three graphite dots after an "=" that has been asked, filling in one after another while the answer is worked out.
private struct WorkingDots: View {
    let start: CGPoint
    let spacing: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate * 1.6
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    let wave = (sin((phase - Double(index) * 0.7) * .pi) + 1) / 2
                    Circle()
                        .fill(GraphitePalette.graphite.opacity(reduceMotion ? 0.5 : 0.2 + 0.6 * wave))
                        .frame(width: spacing * 0.42, height: spacing * 0.42)
                        .position(x: start.x + spacing * (0.4 + CGFloat(index)), y: start.y)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct MarchingInk: UIViewRepresentable {
    let paths: [[CGPoint]]
    let tint: Color
    let lineWidth: CGFloat
    var marches = true

    func makeUIView(context: Context) -> MarchingInkView {
        let view = MarchingInkView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.overrideUserInterfaceStyle = .light
        return view
    }

    func updateUIView(_ view: MarchingInkView, context: Context) {
        let moves = marches && !context.environment.accessibilityReduceMotion && !InkMotion.isStill
        view.update(path: Self.path(paths), color: UIColor(tint), lineWidth: lineWidth, moves: moves)
    }

    static func path(_ lines: [[CGPoint]]) -> CGPath {
        let path = CGMutablePath()
        for line in lines {
            guard let first = line.first else { continue }
            path.move(to: first)
            line.dropFirst().forEach { path.addLine(to: $0) }
        }
        return path
    }

    static func dash(forLineWidth lineWidth: CGFloat) -> CGFloat { max(7, lineWidth * 3) }
}

// Drawn as blue pencil: the dashes, a lighter second pass a hair off them, and paper specks showing through, all
// marching together on the render server.
final class MarchingInkView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    private var shape: CAShapeLayer { layer as! CAShapeLayer }
    // The lighter pass a hand leaves going over a line twice.
    private let secondPass = CAShapeLayer()
    // Paper-coloured specks, masked to the dashes, so the line has graphite's tooth instead of a flat vector edge.
    private let grain = CALayer()
    private let grainMask = CAShapeLayer()
    private var animatedDash: CGFloat?
    private static let secondPassOffset = CGAffineTransform(translationX: 0.7, y: 0.55)
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "proposal")

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        for layer in [shape, secondPass, grainMask] {
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineJoin = .round
        }
        secondPass.opacity = 0.42
        grainMask.strokeColor = UIColor.black.cgColor
        grain.backgroundColor = Self.speckle?.cgColor
        grain.mask = grainMask
        shape.addSublayer(secondPass)
        // Left off: on a dash only a couple of points wide, paper specks cost more contrast than they add tooth.
        grain.isHidden = true
        shape.addSublayer(grain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        secondPass.frame = bounds
        grain.frame = bounds
        grainMask.frame = grain.bounds
        CATransaction.commit()
    }

    func update(path: CGPath, color: UIColor, lineWidth: CGFloat, moves: Bool) {
        let dash = MarchingInk.dash(forLineWidth: lineWidth)
        // Scrolling moves the path every frame; implicit animations would make it trail behind the page.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = path
        shape.strokeColor = color.resolvedColor(with: traitCollection).cgColor
        shape.lineWidth = lineWidth
        var offset = Self.secondPassOffset
        secondPass.path = path.copy(using: &offset)
        secondPass.strokeColor = shape.strokeColor
        secondPass.lineWidth = lineWidth * 0.6
        grainMask.path = path
        grainMask.lineWidth = lineWidth
        let pattern = [NSNumber(value: Double(dash)), NSNumber(value: Double(dash * 0.8))]
        if shape.lineDashPattern != pattern {
            shape.lineDashPattern = pattern
            // The second pass starts each dash a little late and stops a little short, like a quick retrace.
            secondPass.lineDashPattern = [NSNumber(value: Double(dash * 0.7)), NSNumber(value: Double(dash * 1.1))]
            secondPass.lineDashPhase = -dash * 0.15
            grainMask.lineDashPattern = pattern
        }
        CATransaction.commit()
        guard moves else {
            for layer in [shape, secondPass, grainMask] { layer.removeAnimation(forKey: "march") }
            animatedDash = nil
            return
        }
        // The same travel as before: two dash periods every 0.8 s.
        guard animatedDash != dash || shape.animation(forKey: "march") == nil else { return }
        for layer in [shape, secondPass, grainMask] {
            let march = CABasicAnimation(keyPath: "lineDashPhase")
            march.fromValue = layer.lineDashPhase
            march.toValue = layer.lineDashPhase - dash * 1.8 * 2
            march.duration = 0.8
            march.repeatCount = .infinity
            march.isRemovedOnCompletion = false
            layer.add(march, forKey: "march")
        }
        animatedDash = dash
    }

    // Paper showing through where the graphite tile is thin: its alpha inverted and pushed toward the specks.
    private static let speckle: UIColor? = {
        guard let tile = GraphiteTexture.tile(for: .pencilBlue) else {
            logger.error("No graphite tile for the proposal dashes; they draw as flat colour")
            return nil
        }
        let size = CGSize(width: CGFloat(tile.width) / GraphiteTexture.scale, height: CGFloat(tile.height) / GraphiteTexture.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = GraphiteTexture.scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(GraphitePalette.paper).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            // Keeps the paper only where the tile is thin: destination-out by the tile, then fade the rest.
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            cg.setBlendMode(.destinationOut)
            cg.draw(tile, in: CGRect(origin: .zero, size: size))
        }
        logger.debug("Built the proposal dash speckle tile at \(size.width) pt")
        return UIColor(patternImage: image)
    }()
}

enum InkMotion {
    // UI tests wait for the app to go idle, which never happens while dashes keep moving.
    #if DEBUG
    static let isStill = UserDefaults.standard.bool(forKey: "EtchStillMotion")
    #else
    static let isStill = false
    #endif
}

// The diagnostics line naming why the last loop wasn't taken; it alone re-renders when a new one comes.
private struct GestureRejectionNote: View {
    @ObservedObject var state: GestureRejectionState

    var body: some View {
        if let note = state.message {
            Text(note)
                .font(.caption.monospaced())
                .foregroundStyle(EtchTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
                .allowsHitTesting(false)
                .accessibilityIdentifier("gesture-diagnostics-note")
        }
    }
}
