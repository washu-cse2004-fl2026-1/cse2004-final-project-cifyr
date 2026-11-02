import SwiftUI

struct InkGestureOverlay: View {
    @ObservedObject var session: InkGestureSession
    @ObservedObject var viewport: NotebookCanvasViewport
    let canvasController: NotebookCanvasController
    let showsDiagnostics: Bool
    var activePageID: UUID?
    var currentPaper: PaperStyle?
    var showsNewPage = true
    var onMore: () -> Void = {}
    var onCapture: (InkGestureSelection) -> Void = { _ in }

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
                    .accessibilityLabel(proposal.proposal.kind.isSelection ? "Circled ink, tap to select" : proposal.label)

                if !proposal.isReading, !proposal.proposal.kind.isSelection {
                    Button {
                        Task { await session.confirmProposal() }
                    } label: {
                        Text(proposal.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(EtchTheme.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(.regularMaterial, in: Capsule())
                            .overlay { Capsule().stroke(tint.opacity(0.5)) }
                    }
                    .buttonStyle(.plain)
                    .position(x: clampedX(rect.midX), y: max(92, rect.minY - 25))
                    .accessibilityIdentifier("ink-proposal")
                    .accessibilityValue(proposal.label)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }

            if let selection = session.selection,
               let rect = canvasController.viewRect(for: selection.bounds, on: selection.pageID) {
                let frame = rect.insetBy(dx: -10, dy: -10)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(EtchTheme.selection.opacity(0.06))
                    .transition(.opacity)
                    .overlay { MarchingBorder(tint: EtchTheme.selection) }
                    .contentShape(Rectangle())
                    .frame(width: max(44, frame.width), height: max(44, frame.height))
                    .position(x: frame.midX, y: frame.midY)
                    // Tapping what's already selected lets it go, the same as tapping anywhere else.
                    .onTapGesture { session.endSelection() }
                    .gesture(
                        DragGesture(minimumDistance: 3, coordinateSpace: .global)
                            .onChanged { value in
                                session.moveSelection(by: pageTranslation(value.translation), finished: false)
                            }
                            .onEnded { value in
                                session.moveSelection(by: pageTranslation(value.translation), finished: true)
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ink-selection")
                    .accessibilityLabel("Selected ink, drag to move")

                ForEach(InkGestureSelection.Corner.allCases, id: \.self) { corner in
                    ResizeHandle(tint: EtchTheme.selection)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                        .position(cornerPoint(corner, of: frame))
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    session.resizeSelection(corner: corner, translation: pageTranslation(value.translation), finished: false)
                                }
                                .onEnded { value in
                                    session.resizeSelection(corner: corner, translation: pageTranslation(value.translation), finished: true)
                                }
                        )
                        .accessibilityHidden(true)
                }

                SelectionActionPalette(
                    onCopy: session.copySelection,
                    onDuplicate: session.duplicateSelection,
                    onDelete: session.deleteSelection,
                    onCapture: { onCapture(selection) },
                    onCancel: session.endSelection
                )
                .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                .position(x: clampedX(frame.midX), y: max(100, frame.minY - 46))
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
                    }
                )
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

    // Below the drawn bar when it fits, otherwise above it; always fully on screen.
    // Next to the tool rail, toward the middle of the screen, level with the button that opened it.
    private func menuBeside(_ anchor: CGRect) -> CGPoint {
        let size = InkMenuView.size
        let viewport = canvasController.viewportSize
        let onLeft = anchor.midX < viewport.width / 2
        let x = onLeft ? anchor.maxX + 14 + size.width / 2 : anchor.minX - 14 - size.width / 2
        let y = min(max(anchor.midY, 90 + size.height / 2), max(90 + size.height / 2, viewport.height - size.height / 2 - 24))
        return CGPoint(x: x, y: y)
    }

    private func menuPosition(anchor: CGRect) -> CGPoint {
        let size = InkMenuView.size
        let viewport = canvasController.viewportSize
        let halfWidth = size.width / 2 + 16
        let x = min(max(anchor.midX, halfWidth), max(halfWidth, viewport.width - halfWidth))
        let below = anchor.maxY + 14 + size.height / 2
        let y = below + size.height / 2 + 24 <= viewport.height ? below : max(90 + size.height / 2, anchor.minY - 14 - size.height / 2)
        return CGPoint(x: x, y: y)
    }

    private func cornerPoint(_ corner: InkGestureSelection.Corner, of frame: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: frame.minX, y: frame.minY)
        case .topRight: CGPoint(x: frame.maxX, y: frame.minY)
        case .bottomLeft: CGPoint(x: frame.minX, y: frame.maxY)
        case .bottomRight: CGPoint(x: frame.maxX, y: frame.maxY)
        }
    }

    private func pageTranslation(_ translation: CGSize) -> CGPoint {
        let scale = max(canvasController.zoomScale, 0.1)
        return CGPoint(x: translation.width / scale, y: translation.height / scale)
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

private struct MarchingBorder: View {
    let tint: Color
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [6, 5], dashPhase: phase))
            .onAppear {
                guard !reduceMotion, !InkMotion.isStill else { return }
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { phase = -22 }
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
