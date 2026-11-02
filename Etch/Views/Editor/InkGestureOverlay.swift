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
                    .position(x: clampedX(rect.midX), y: max(92, rect.minY - 25))
                    .accessibilityIdentifier("ink-proposal")
                    .accessibilityValue(proposal.label)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }

            // A loop around plain ink looks selected right away; the canvas gives fingers the drag and the Pencil the page.
            if let selection = session.selection ?? session.pendingSelection,
               let rect = canvasController.viewRect(for: selection.bounds.applying(dragState.transform ?? .identity), on: selection.pageID) {
                let frame = Self.selectionFrame(for: rect)
                let dragging = dragState.transform != nil
                // Solid, unlike the dashed proposal: dashed means "waiting", solid means "yours to move".
                RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
                    .fill(EtchTheme.accent.opacity(0.05))
                    .overlay {
                        RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
                            .strokeBorder(EtchTheme.accent, lineWidth: 1.5)
                    }
                    .transition(.opacity)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ink-selection")
                    .accessibilityLabel("Selected ink, drag to move")

                ForEach(Self.handleCorners(for: frame, leftHanded: isLeftHanded), id: \.self) { corner in
                    ResizeHandle(tint: EtchTheme.accent)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                        .position(Self.cornerPoint(corner, of: frame))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if selection.imageIDs.isEmpty {
                    RotateHandle(tint: EtchTheme.accent)
                        .position(Self.rotateHandlePoint(of: frame))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if !dragging {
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
                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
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

    private var isLeftHanded: Bool { writingHand == WritingHand.left.rawValue }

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

    // Four corners have room on a big selection; on a small one their 44 pt targets would cover the whole thing and a
    // drag meant to move would resize, so only the corner nearest the Pencil hand gets a handle.
    static func handleCorners(for frame: CGRect, leftHanded: Bool) -> [InkGestureSelection.Corner] {
        guard min(frame.width, frame.height) < 120 else { return InkGestureSelection.Corner.allCases }
        return [leftHanded ? .bottomLeft : .bottomRight]
    }

    // Centered under the box, clear of the buttons above it.
    static func rotateHandlePoint(of frame: CGRect) -> CGPoint {
        CGPoint(x: frame.midX, y: frame.maxY + InkGestureSession.rotateHandleOffset - 14)
    }

    // What a finger touching `point` grabs: a handle within its 44 pt target first, then the box itself.
    static func grip(at point: CGPoint, selectionRect rect: CGRect, leftHanded: Bool, rotates: Bool = false) -> SelectionGrip? {
        let frame = selectionFrame(for: rect)
        if rotates, rotateHandlePoint(of: frame).distance(to: point) <= 22 { return .rotate }
        for corner in handleCorners(for: frame, leftHanded: leftHanded) where cornerPoint(corner, of: frame).distance(to: point) <= 22 {
            return .corner(corner)
        }
        return frame.contains(point) ? .body : nil
    }

    // Above the selection, clear of the top handles' targets; below when there's no room. Always fully on screen and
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

    static func cornerPoint(_ corner: InkGestureSelection.Corner, of frame: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: frame.minX, y: frame.minY)
        case .topRight: CGPoint(x: frame.maxX, y: frame.minY)
        case .bottomLeft: CGPoint(x: frame.minX, y: frame.maxY)
        case .bottomRight: CGPoint(x: frame.maxX, y: frame.maxY)
        }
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

// Turns the selection: a round arrow on a short stem below the box.
private struct RotateHandle: View {
    let tint: Color

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.white))
            .overlay { Circle().stroke(tint, lineWidth: 1.5) }
            .frame(width: 44, height: 44)
    }
}

// A small dot to see, with a finger-sized area to grab, by Pencil or finger.
private struct ResizeHandle: View {
    let tint: Color

    var body: some View {
        Circle()
            .fill(Color.white)
            .overlay { Circle().stroke(tint, lineWidth: 2) }
            .frame(width: 14, height: 14)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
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
