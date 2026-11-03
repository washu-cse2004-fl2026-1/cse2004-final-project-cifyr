import SwiftUI

struct InkGestureOverlay: View {
    @ObservedObject var session: InkGestureSession
    @ObservedObject var viewport: NotebookCanvasViewport
    @ObservedObject var dragState: SelectionDragState
    let canvasController: NotebookCanvasController
    let showsDiagnostics: Bool
    @AppStorage(WritingHand.storageKey) private var writingHand = ""
    // The menu's real size, so placement keeps it clear of the rail whatever it holds.
    @State private var menuSize = InkMenuView.size
    var activePageID: UUID?
    var currentPaper: PaperStyle?
    var showsNewPage = true
    var onMore: () -> Void = {}
    var onGuide: () -> Void = {}
    var onCapture: (InkGestureSelection) -> Void = { _ in }
    var onShare: (InkGestureSelection) -> Void = { _ in }

    var body: some View {
        let _ = viewport.revision
        ZStack {
            if let proposal = session.proposal,
               let rect = canvasController.viewRect(for: proposal.proposal.bounds, on: proposal.pageID) {
                let tint = glowColor(proposal.proposal.glow)
                MarchingInk(
                    paths: canvasController.viewPaths(for: proposal.outline, on: proposal.pageID),
                    tint: tint,
                    lineWidth: max(1.5, proposal.outlineWidth * canvasController.zoomScale)
                )
                .id(proposal.proposal.id)
                .allowsHitTesting(false)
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
                if !proposal.isReading, session.pendingSelection == nil {
                    Button {
                        Task { await session.confirmProposal() }
                    } label: {
                        Text(proposal.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(EtchTheme.elevatedPanel, in: Capsule())
                            .overlay { Capsule().strokeBorder(tint.opacity(0.6), lineWidth: 1) }
                            .shadow(color: EtchTheme.Elevation.floatingColor, radius: 10, y: 3)
                            // Looks 32 pt tall, takes a 44 pt tap.
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ink-proposal")
                    .accessibilityValue(proposal.label)
                    .fingerOnly { Task { await session.confirmProposal() } }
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
                        tint: EtchTheme.selection,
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
                if !dragging, session.proposal?.isReading != true {
                    SelectionActionPalette(
                        onCopy: { act(session.copySelection) },
                        onDuplicate: { act(session.duplicateSelection) },
                        onDelete: { act(session.deleteSelection) },
                        onCapture: {
                            act {
                                if let adopted = session.selection { onCapture(adopted) }
                            }
                        },
                        onShare: {
                            act {
                                if let adopted = session.selection { onShare(adopted) }
                            }
                        }
                    )
                    .position(palettePosition(for: frame))
                }
            }

            if let menu = session.menu, let pageID = menu.pageID ?? activePageID {
                let anchor = menu.pageID == nil ? menu.anchor : (canvasController.viewRect(for: menu.anchor, on: pageID) ?? menu.anchor)
                InkMenuView(
                    tools: session.tools,
                    currentPaper: currentPaper,
                    showsNewPage: showsNewPage,
                    onAction: { session.performMenuAction($0, pageID: pageID) },
                    onMore: {
                        session.closeMenu()
                        onMore()
                    },
                    onGuide: {
                        session.closeMenu()
                        onGuide()
                    }
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { menuSize = $0 }
                // Mirrored for left-handed writers, so pen, marker and eraser sit next to the right-side rail.
                .environment(\.layoutDirection, writingHand == WritingHand.left.rawValue ? .rightToLeft : .leftToRight)
                .position(menu.beside ? menuBeside(anchor) : menuPosition(anchor: anchor))
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }

            if showsDiagnostics, let note = session.lastRejection {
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
    private func palettePosition(for frame: CGRect) -> CGPoint {
        let viewport = canvasController.viewportSize
        let half = SelectionActionPalette.width / 2
        let railInset: CGFloat = 82
        let minX = (writingHand == WritingHand.left.rawValue ? 16 : railInset) + half
        let maxX = viewport.width - (writingHand == WritingHand.left.rawValue ? railInset : 16) - half
        let x = min(max(frame.midX, minX), max(minX, maxX))
        let above = frame.minY - 58
        let y = above - SelectionActionPalette.height / 2 >= 72 ? above : min(frame.maxY + 58, viewport.height - 40)
        return CGPoint(x: x, y: y)
    }

    // Next to the island, toward the middle of the screen, level with the button that opened it; below or above it
    // when the island sits on the top or bottom edge.
    private func menuBeside(_ anchor: CGRect) -> CGPoint {
        let size = menuSize
        let viewport = canvasController.viewportSize
        let nearTop = anchor.minY < 140, nearBottom = anchor.maxY > viewport.height - 140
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
        case .action: EtchTheme.accent
        case .selection: EtchTheme.selection
        case .destructive: EtchTheme.destructive
        }
    }
}

private extension InkGestureProposalKind {
    var isSelection: Bool {
        if case .selection = self { return true }
        return false
    }
}

// Dashes that travel along the marks at the width they were drawn: the ink is waiting for a finger tap, not yet acted on.
private struct MarchingInk: View {
    let paths: [[CGPoint]]
    let tint: Color
    let lineWidth: CGFloat
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let path = Path { path in
            for line in paths {
                guard let first = line.first else { continue }
                path.move(to: first)
                line.dropFirst().forEach { path.addLine(to: $0) }
            }
        }
        let dash = max(7, lineWidth * 3)
        path.stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [dash, dash * 0.8], dashPhase: phase))
            .onAppear {
                guard !reduceMotion, !InkMotion.isStill else { return }
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { phase = -dash * 1.8 * 2 }
            }
    }
}

enum InkMotion {
    // UI tests wait for the app to go idle, which never happens while dashes keep moving.
    #if DEBUG
    static let isStill = UserDefaults.standard.bool(forKey: "EtchStillMotion")
    #else
    static let isStill = false
    #endif
}
