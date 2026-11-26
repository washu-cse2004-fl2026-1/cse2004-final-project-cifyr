import OSLog
import SwiftUI

// Where the island's pen button and the whole chrome sit, in window points. Read only on a tap or a press, so a
// reference: measuring them as the island moves re-renders nothing.
@MainActor
final class IslandFrames {
    var tool: CGRect = .zero
    var chrome: CGRect = .zero
}

extension IslandEdge {
    // The edge the island was last thrown to; until it's moved, under the free hand.
    static func docked(_ raw: String, railOnLeft: Bool) -> IslandEdge {
        IslandEdge(rawValue: raw) ?? (railOnLeft ? .left : .right)
    }
}

// Everything reached for mid-sentence, in one island under the free hand: tools, then undo and redo. The notebooks
// live behind the dog-ear in the top-right corner. Its own view, so a drag or the ink fan re-renders only the island.
struct EditorIsland: View {
    @ObservedObject var tools: InkToolState
    @ObservedObject var history: EditorHistoryController
    let session: InkGestureSession
    let frames: IslandFrames
    let railOnLeft: Bool
    let showsRecenter: Bool
    // Set on the iPhone while the page takes ink: typing, written in the learned hand.
    let onType: (() -> Void)?
    let onToolMenu: () -> Void
    let onRecenter: () -> Void
    let onPickInk: (InkNamedColor) -> Void
    let showStatus: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Empty until the island is thrown somewhere; then the edge it docked on and how far along it.
    @AppStorage("islandEdge") private var islandEdgeRaw = ""
    @AppStorage("islandPosition") private var islandPosition = 0.42
    // A drag that ends without a throw eases back to where the island was.
    @GestureState(resetTransaction: Transaction(animation: GraphiteMotion.motion(GraphiteMotion.settle))) private var drag = CGSize.zero
    @State private var size = CGSize(width: 54, height: 220)
    @State private var inkFan: IslandInkFan?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "editor")

    var body: some View {
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size)
            let center = center(in: area)
            island(throwingFrom: center, in: area)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .position(x: center.x + drag.width, y: center.y + drag.height)
            if let inkFan {
                IslandInkFanView(fan: inkFan, current: tools.inkColor, reduceMotion: reduceMotion)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.chrome = $0 }
        .padding(12)
    }

    private var edge: IslandEdge { .docked(islandEdgeRaw, railOnLeft: railOnLeft) }

    // A little above the middle until it's moved.
    private func center(in area: CGRect) -> CGPoint {
        let half = CGSize(width: size.width / 2, height: size.height / 2)
        let along = islandEdgeRaw.isEmpty ? 0.42 : islandPosition
        switch edge {
        case .left, .right:
            let y = min(max(area.height * along, half.height), max(half.height, area.height - half.height))
            return CGPoint(x: edge == .left ? half.width : area.width - half.width, y: y)
        case .top, .bottom:
            let x = min(max(area.width * along, half.width), max(half.width, area.width - half.width))
            return CGPoint(x: x, y: edge == .top ? half.height : area.height - half.height)
        }
    }

    // Uses where the flick was heading, not just where the finger let go, so a short throw still reaches the edge.
    private func throwIsland(from center: CGPoint, by value: DragGesture.Value, in area: CGRect) {
        let landing = CGPoint(x: center.x + value.predictedEndTranslation.width, y: center.y + value.predictedEndTranslation.height)
        let distances: [(IslandEdge, CGFloat)] = [
            (.left, landing.x), (.right, area.width - landing.x), (.top, landing.y), (.bottom, area.height - landing.y)
        ]
        let edge = distances.min { $0.1 < $1.1 }?.0 ?? self.edge
        let along = edge.isVertical ? landing.y / max(area.height, 1) : landing.x / max(area.width, 1)
        logger.info("Island thrown to the \(edge.rawValue, privacy: .public) edge at \(along)")
        withAnimation(GraphiteMotion.motion(GraphiteMotion.settle, reduceMotion: reduceMotion)) {
            islandEdgeRaw = edge.rawValue
            islandPosition = min(max(along, 0.08), 0.92)
        }
        if session.menu?.beside == true { session.closeMenu() }
    }

    private func island(throwingFrom center: CGPoint, in area: CGRect) -> some View {
        let vertical = edge.isVertical
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        return layout {
            IslandToolButton(session: session, tools: tools, reduceMotion: reduceMotion, action: onToolMenu, pressSlide: inkFanSlide)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.tool = $0 }
                .accessibilityLabel("Writing controls")
                .accessibilityValue("\(tools.tool.title), \(tools.colorName), \(inkWidthLabel(tools.penWidth)) point")

            if let onType {
                FingerOnlyButton(action: {
                    logger.info("Opening the composer from the island")
                    onType()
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
            if showsRecenter {
                FingerOnlyButton(action: onRecenter, name: "Recenter") {
                    GraphiteIcon(.recenter, size: 30, seed: "island-recenter")
                }
                .accessibilityLabel("Recenter")
                .accessibilityHint("Shows all the ink on the canvas")
                .accessibilityIdentifier("recenter")
            }

            SketchLine(from: vertical ? .leading : .top, to: vertical ? .trailing : .bottom,
                       seed: "island-divider", lineWidth: 1, ink: .faint, roughness: 0.4)
                .frame(width: vertical ? 24 : 6, height: vertical ? 6 : 24)
                // Only the divider carries the island, so a slip off undo or a hold on the pen never moves it. Taller
                // than the line so a finger can find it; measured on screen, since it moves with the finger.
                .frame(width: vertical ? 44 : 18, height: vertical ? 18 : 44)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .updating($drag) { value, drag, _ in drag = value.translation }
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
                .transition(.graphiteSketch(from: vertical ? .top : .leading, seed: "island-redo"))
            }
        }
        .animation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion), value: history.canRedo)
        .padding(5)
        // No weight line: under a capsule this narrow it read as a stray mark below the island.
        .etchFloating(Capsule(), seed: "island", weightLine: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tool-rail")
    }

    private func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - frames.chrome.minX, y: point.y - frames.chrome.minY)
    }

    private var inkFanSlide: PressSlide {
        PressSlide(
            began: { _ in
                if session.menu != nil { session.closeMenu() }
                let button = CGPoint(x: frames.tool.midX, y: frames.tool.midY)
                inkFan = IslandInkFan(center: local(button), area: CGRect(origin: .zero, size: frames.chrome.size), activeTool: tools.tool)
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
                    onPickInk(ink)
                case .tool(let tool):
                    logger.info("Picked the \(tool.rawValue, privacy: .public) from the island ink fan, leaving the \(tools.tool.rawValue, privacy: .public)")
                    tools.switchTool(to: tool)
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    showStatus(tool.title)
                }
            }
        )
    }
}

// The pen button watches the session itself, so the menu opening lights it without re-rendering the island or editor.
private struct IslandToolButton: View {
    @ObservedObject var session: InkGestureSession
    @ObservedObject var tools: InkToolState
    let reduceMotion: Bool
    let action: () -> Void
    let pressSlide: PressSlide

    var body: some View {
        FingerOnlyButton(action: action, selected: session.menu?.beside == true, name: "Pens and paper", pressSlide: pressSlide) {
            ZStack(alignment: .bottomTrailing) {
                GraphiteIcon(tools.tool.graphiteIcon, size: 30, seed: "island-tool-\(tools.tool.rawValue)")
                    .id(tools.tool)
                    .transition(.graphiteSketch(from: .leading, seed: "island-tool"))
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
    }
}
