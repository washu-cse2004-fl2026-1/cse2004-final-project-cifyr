import PencilKit
import SwiftUI

@MainActor
enum EtchDevice {
    // The iPhone wears the iPad's chrome; with no Pencil, one finger writes and text can also be typed.
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
}

// Whether the iPhone's composer is up, typing text to write in the writer's hand.
enum PhoneEditorMode: Equatable {
    case read, type
}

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
