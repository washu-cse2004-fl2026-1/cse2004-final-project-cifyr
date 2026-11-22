import PencilKit
import SwiftUI

@MainActor
enum EtchDevice {
    // The iPhone gets its own chrome: no Pencil, so drawing is a mode a finger turns on, and text is typed.
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
}

// What the bottom bar on the iPhone is doing: reading (a finger scrolls and picks up writing), drawing (a finger
// writes, two scroll), or typing text to write in the writer's hand.
enum PhoneEditorMode: Equatable {
    case read, draw, type
}

struct PhoneTopBar: View {
    let title: String
    let subtitle: String?
    let onNotebooks: () -> Void
    let presence: AnyView

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onNotebooks) {
                HStack(spacing: 8) {
                    GraphiteIcon(.notebooks, size: 24, ink: .graphite, seed: "phone-notebooks")
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title.isEmpty ? "Notebook" : title)
                            .font(.graphiteLabel(size: 19, relativeTo: .headline))
                            .foregroundStyle(GraphitePalette.graphite)
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .font(.graphiteLabel(size: 13, relativeTo: .caption))
                                .foregroundStyle(GraphitePalette.graphiteSoft)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 16)
                .frame(minHeight: 48)
                .etchFloating(Capsule(), seed: "phone-title", weightLine: false)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Notebooks, \(title)")
            .accessibilityIdentifier("phone-notebooks")
            Spacer(minLength: 8)
            presence
        }
        .padding(.horizontal, 12)
    }
}

struct PhoneBottomBar: View {
    @Binding var mode: PhoneEditorMode
    @ObservedObject var tools: InkToolState
    let canWrite: Bool
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if !canWrite {
                Text("View only")
                    .font(.graphiteSmall)
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 56)
                    .accessibilityIdentifier("phone-view-only")
            } else if mode == .draw {
                drawControls
            } else {
                readControls
            }
        }
        .padding(.horizontal, 6)
        .etchFloating(Capsule(), seed: "phone-bar")
        .animation(GraphiteMotion.motion(GraphiteMotion.quick), value: mode)
    }

    @ViewBuilder
    private var readControls: some View {
        barButton("phone-type", label: "Write text") { mode = .type } content: {
            Text("Aa")
                .font(.graphiteLabel(size: 24, relativeTo: .title3))
                .foregroundStyle(GraphitePalette.graphite)
        }
        barButton("phone-draw", label: "Draw with your finger") {
            if tools.tool == .eraser { tools.switchTool(to: .pen) }
            mode = .draw
        } content: {
            GraphiteIcon(.pencil, size: 28, ink: .graphite, accent: GraphiteInk(tools.inkColor), seed: "phone-pencil")
        }
        divider
        historyButtons
    }

    @ViewBuilder
    private var drawControls: some View {
        ForEach(Array(InkNamedColor.palette.enumerated()), id: \.offset) { _, ink in
            let picked = tools.tool == .pen && tools.inkColor == ink
            Button {
                tools.inkColor = ink
                tools.switchTool(to: .pen)
            } label: {
                Circle()
                    .fill(Color(uiColor: ink.uiColor))
                    .frame(width: picked ? 26 : 20, height: picked ? 26 : 20)
                    .overlay { if picked { Circle().stroke(GraphitePalette.paper, lineWidth: 2).padding(3) } }
                    .frame(width: 44, height: 56)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(ink.title) ink")
            .accessibilityAddTraits(picked ? .isSelected : [])
            .accessibilityIdentifier("phone-ink-\(ink.key)")
        }
        barButton("phone-eraser", label: "Eraser", selected: tools.tool == .eraser) {
            tools.switchTool(to: tools.tool == .eraser ? .pen : .eraser)
        } content: {
            GraphiteIcon(.eraser, size: 28, ink: tools.tool == .eraser ? .pencilBlue : .graphite, seed: "phone-eraser")
        }
        divider
        historyButtons
        Button {
            if tools.tool == .eraser { tools.switchTool(to: .pen) }
            mode = .read
        } label: {
            Text("Done")
                .font(.graphiteLabel(size: 18, relativeTo: .body))
                .foregroundStyle(GraphitePalette.graphite)
                .frame(minWidth: 56, minHeight: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("phone-draw-done")
    }

    @ViewBuilder
    private var historyButtons: some View {
        barButton("phone-undo", label: "Undo", action: onUndo) {
            GraphiteIcon(.undo, size: 26, ink: canUndo ? .graphite : .faint, seed: "phone-undo")
        }
        .disabled(!canUndo)
        barButton("phone-redo", label: "Redo", action: onRedo) {
            GraphiteIcon(.redo, size: 26, ink: canRedo ? .graphite : .faint, seed: "phone-redo")
        }
        .disabled(!canRedo)
    }

    private var divider: some View {
        Rectangle()
            .fill(GraphitePalette.graphiteSoft.opacity(0.25))
            .frame(width: 1, height: 28)
            .padding(.horizontal, 2)
    }

    private func barButton<Content: View>(_ id: String, label: String, selected: Bool = false, action: @escaping () -> Void,
                                          @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(width: 52, height: 56)
                .background {
                    if selected { Circle().fill(GraphitePalette.paperShade).frame(width: 44, height: 44) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// The keyboard's companion: what's typed here is written on the page in the writer's hand when they tap Write.
struct PhoneComposer: View {
    @Binding var text: String
    let onWrite: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("phone-type-cancel")
            TextField("Type to write it in your hand", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .font(.system(size: 17))
                .focused($focused)
                .submitLabel(.done)
                .padding(.vertical, 11)
                .accessibilityIdentifier("phone-type-field")
            Button(action: onWrite) {
                Text("Write")
                    .font(.graphiteLabel(size: 18, relativeTo: .body))
                    .foregroundStyle(canWrite ? GraphitePalette.paper : GraphitePalette.graphiteSoft)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(canWrite ? GraphitePalette.graphite : GraphitePalette.paperShade))
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
            .padding(.bottom, 2)
            .accessibilityIdentifier("phone-type-write")
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "phone-composer")
        .onAppear { focused = true }
    }

    private var canWrite: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

// Typed text drawn on stroke by stroke, the way a hand would write it, before it lands on the page as ink.
struct WriteOnInk: Identifiable {
    let id = UUID()
    let typed: InkGestureSession.TypedInk
    let color: UIColor
    let width: CGFloat
    let paths: [[CGPoint]]
    let duration: Double

    @MainActor
    init(typed: InkGestureSession.TypedInk, color: UIColor, width: CGFloat) {
        self.typed = typed
        self.color = color
        self.width = width
        paths = typed.strokes.map { InkGestureSession.finePoints(of: $0) }
        let points = paths.reduce(0) { $0 + $1.count }
        duration = min(1.4, max(0.45, Double(points) / 900))
    }
}

struct WriteOnOverlay: View {
    let writing: WriteOnInk
    let started: Date
    @ObservedObject var viewport: NotebookCanvasViewport
    let controller: NotebookCanvasController

    var body: some View {
        let _ = viewport.revision
        TimelineView(.animation) { context in
            Canvas { graphics, _ in
                let progress = min(1, context.date.timeIntervalSince(started) / writing.duration)
                var budget = Int(Double(writing.paths.reduce(0) { $0 + $1.count }) * progress)
                let scale = max(controller.zoomScale, 0.2)
                for path in writing.paths where budget > 0 {
                    let shown = Array(path.prefix(budget))
                    budget -= path.count
                    guard let view = controller.viewPaths(for: [shown], on: writing.typed.pageID).first else { continue }
                    var line = Path()
                    if view.count == 1 {
                        line.addEllipse(in: CGRect(x: view[0].x - 1, y: view[0].y - 1, width: 2, height: 2))
                    } else {
                        line.addLines(view)
                    }
                    graphics.stroke(line, with: .color(Color(uiColor: writing.color)),
                                    style: StrokeStyle(lineWidth: max(1, writing.width * scale * 0.8), lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension GraphiteInk {
    // The pencil icon's dot in the ink it will write with, near enough.
    init(_ ink: InkNamedColor) {
        switch ink.key {
        case "red": self = .pencilRed
        case "blue": self = .pencilBlue
        default: self = .graphite
        }
    }
}
