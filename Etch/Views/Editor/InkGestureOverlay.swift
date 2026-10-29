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

    var body: some View {
        let _ = viewport.revision
        ZStack {
            if let proposal = session.proposal,
               let rect = canvasController.viewRect(for: proposal.proposal.bounds, on: proposal.pageID) {
                let tint = glowColor(proposal.proposal.glow)
                MarchingInk(
                    paths: canvasController.viewPaths(for: proposal.outline, on: proposal.pageID),
                    tint: tint,
                    filled: !proposal.proposal.kind.isSelection && !proposal.isReading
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
                    .overlay { MarchingBorder(tint: EtchTheme.selection) }
                    .contentShape(Rectangle())
                    .frame(width: max(44, frame.width), height: max(44, frame.height))
                    .position(x: frame.midX, y: frame.midY)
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

                SelectionActionPalette(
                    onCopy: session.copySelection,
                    onDuplicate: session.duplicateSelection,
                    onDelete: session.deleteSelection,
                    onCancel: session.endSelection
                )
                .position(x: clampedX(frame.midX), y: max(100, frame.minY - 34))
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
                .position(menuPosition(anchor: anchor))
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
    private func menuPosition(anchor: CGRect) -> CGPoint {
        let size = InkMenuView.size
        let viewport = canvasController.viewportSize
        let halfWidth = size.width / 2 + 16
        let x = min(max(anchor.midX, halfWidth), max(halfWidth, viewport.width - halfWidth))
        let below = anchor.maxY + 14 + size.height / 2
        let y = below + size.height / 2 + 24 <= viewport.height ? below : max(90 + size.height / 2, anchor.minY - 14 - size.height / 2)
        return CGPoint(x: x, y: y)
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

// Dashes that travel along the marks: the ink is waiting for a finger tap, not yet acted on.
private struct MarchingInk: View {
    let paths: [[CGPoint]]
    let tint: Color
    let filled: Bool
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
        ZStack {
            if filled { path.fill(tint.opacity(0.09)) }
            path.stroke(tint.opacity(0.18), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            path.stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [9, 7], dashPhase: phase))
        }
        .animation(.easeOut(duration: 0.16), value: filled)
        .onAppear {
            guard !reduceMotion, !InkMotion.isStill else { return }
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { phase = -32 }
        }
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
