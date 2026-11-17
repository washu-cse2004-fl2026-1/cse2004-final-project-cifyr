import PencilKit
import SwiftUI

enum GestureTourEvent: Equatable, Sendable {
    case gesture(InkGestureMilestone)
    case notebooksOpened
}

struct GestureTourStep: Identifiable, Sendable {
    let id: String
    let title: String
    let instruction: String
    let demo: TourDemo
    // Loop steps explain a missed loop or misread word; other steps would show noise from ordinary writing.
    var explainsMisses = false
    let accepts: @Sendable (GestureTourEvent) -> Bool
}

// One gesture at a time: a short drawn demo, then the writer does it for real and the step completes itself.
enum GestureTour {
    static let steps: [GestureTourStep] = [
        GestureTourStep(
            id: "loop",
            title: "Loop a word to use it",
            instruction: "Write red, loop it, then tap inside with a finger. Any color or size works, like 8\u{00A0}pt.",
            demo: TourDemo.command("red"),
            explainsMisses: true
        ) { event in
            switch event {
            case .gesture(.command(.color)), .gesture(.command(.width)): true
            default: false
            }
        },
        GestureTourStep(
            id: "eraser",
            title: "Switch to the eraser",
            instruction: "Tap the Pencil tip three times quickly on one spot.",
            demo: TourDemo(marks: [.pencilTaps(CGPoint(x: 100, y: 60), count: 3)])
        ) { event in
            event == .gesture(.toolSwitched(.eraser)) || event == .gesture(.command(.tool(.eraser)))
        },
        GestureTourStep(
            id: "pen",
            title: "And back to the pen",
            instruction: "Tap the tip twice. Anything those taps erased comes back.",
            demo: TourDemo(marks: [.pencilTaps(CGPoint(x: 100, y: 60), count: 2)])
        ) { event in
            switch event {
            case .gesture(.toolSwitched(let tool)): tool != .eraser
            case .gesture(.command(.tool(let tool))): tool != .eraser
            default: false
            }
        },
        GestureTourStep(
            id: "shape",
            title: "Clean up a shape",
            instruction: "Draw a rough box, then keep the Pencil still until it snaps straight.",
            demo: TourDemo(marks: [
                .ink(TourDemo.roughBox, .writing),
                .hold(TourDemo.roughBox.last ?? .zero),
                .ink(TourDemo.cleanBox, .result)
            ])
        ) { $0 == .gesture(.shapeCleaned) },
        GestureTourStep(
            id: "move",
            title: "Move or resize it",
            instruction: "Tap the box with one finger, then drag it. Pinch it with two fingers to resize or turn it.",
            demo: TourDemo(marks: [
                .ink(TourDemo.cleanBox, .writing),
                .fingerTap(CGPoint(x: 70, y: 32)),
                .swipe(from: CGPoint(x: 100, y: 60), to: CGPoint(x: 150, y: 60))
            ])
        ) { $0 == .gesture(.moved) || $0 == .gesture(.resized) },
        GestureTourStep(
            id: "scratch",
            title: "Scratch out",
            instruction: "Scribble loops or a zigzag over some ink and lift. A light zigzag needs a moment's hold first.",
            demo: TourDemo(marks: TourDemo.words("oops", at: CGPoint(x: 60, y: 72), role: .command) + [
                .ink(TourDemo.scribble, .gesture),
                .hold(TourDemo.scribble.last ?? .zero)
            ])
        ) { $0 == .gesture(.scratchedOut) },
        GestureTourStep(
            id: "menu",
            title: "Draw the menu",
            instruction: "Draw a long, flat line in open space, then tap it. Tap the page to close the menu.",
            demo: TourDemo(marks: [
                .ink([CGPoint(x: 28, y: 62), CGPoint(x: 172, y: 61)], .gesture),
                .fingerTap(CGPoint(x: 100, y: 61))
            ])
        ) { $0 == .gesture(.menuDrawn) },
        GestureTourStep(
            id: "colors",
            title: "Favorite colors",
            instruction: "In open space, draw two short lines, ||, then tap them to cycle black, red, and blue.",
            demo: TourDemo(marks: [
                .ink([CGPoint(x: 92, y: 40), CGPoint(x: 92, y: 82)], .gesture),
                .ink([CGPoint(x: 108, y: 40), CGPoint(x: 108, y: 82)], .gesture),
                .fingerTap(CGPoint(x: 100, y: 61))
            ])
        ) { $0 == .gesture(.colorCycled) },
        GestureTourStep(
            id: "math",
            title: "Solve math",
            instruction: "Write 12+7=, then tap the = to see the answer and tap again to write it. Keep writing to ignore it.",
            demo: TourDemo(marks: TourDemo.words("12+7", at: CGPoint(x: 34, y: 76), role: .writing)
                + TourDemo.words("=", at: CGPoint(x: 118, y: 76), role: .gesture)
                + [.fingerTap(CGPoint(x: 126, y: 66)), .fingerTap(CGPoint(x: 126, y: 66))]
                + TourDemo.words("19", at: CGPoint(x: 140, y: 76), role: .result))
        ) { $0 == .gesture(.answerWritten) },
        GestureTourStep(
            id: "undo",
            title: "Undo",
            instruction: "Tap the page with three fingers, or use undo on the island. Four fingers redo.",
            demo: TourDemo(marks: [.fingerTap(CGPoint(x: 100, y: 60), fingers: 2)])
        ) { $0 == .gesture(.undone) || $0 == .gesture(.command(.undo)) },
        GestureTourStep(
            id: "notebooks",
            title: "Switch notebooks",
            instruction: "Swipe in from the left edge with one finger to see every notebook.",
            demo: TourDemo(marks: [.swipe(from: CGPoint(x: 4, y: 60), to: CGPoint(x: 92, y: 60))])
        ) { $0 == .notebooksOpened }
    ]

    // Plain words for the reasons a loop or a written command didn't work.
    static func hint(for rejection: String) -> String? {
        if rejection.hasPrefix("Read \"") {
            let read = rejection.dropFirst(6).prefix { $0 != "\"" }
            return read.isEmpty
                ? "Couldn't read that word. Try writing it a little larger."
                : "That read as \u{201C}\(read)\u{201D}. Try writing it a little larger."
        }
        guard rejection.hasPrefix("Loop: ") else { return nil }
        let reason = rejection.dropFirst(6)
        if reason.hasPrefix("loop open") { return "The loop was left open. Bring the end back near the start." }
        if reason.hasPrefix("too small") { return "Draw the loop a little bigger." }
        if reason.hasPrefix("no ink inside") { return "Draw the loop around the word." }
        if reason.hasPrefix("does not wrap") || reason.hasPrefix("encloses too little") { return "Go all the way around the word." }
        if reason.hasPrefix("too thin") { return "Make the loop a little rounder." }
        return nil
    }
}

// Where the tour is, and whether the current step was just done. Kept in the store so it survives switching notebooks.
struct GestureTourProgress: Equatable {
    var index = 0
    var completed = false

    var isFinished: Bool { index >= GestureTour.steps.count }
    var step: GestureTourStep? { isFinished ? nil : GestureTour.steps[index] }

    // True when the event finishes the current step; the caller advances after a short pause.
    mutating func handle(_ event: GestureTourEvent) -> Bool {
        guard !completed, let step, step.accepts(event) else { return false }
        completed = true
        return true
    }

    mutating func advance() {
        guard !isFinished else { return }
        index += 1
        completed = false
    }

    mutating func back() {
        guard index > 0 else { return }
        index -= 1
        completed = false
    }
}

// A tiny looping drawing of a gesture, in a 200 x 120 space.
struct TourDemo: Sendable {
    enum Role: Sendable {
        case writing
        // Command words and gesture marks disappear at the next finger tap or hold, as they do on the page.
        case command
        case gesture
        case result
    }

    enum Mark: Sendable {
        case ink([CGPoint], Role)
        case pencilTaps(CGPoint, count: Int)
        case fingerTap(CGPoint, fingers: Int = 1)
        case hold(CGPoint)
        case swipe(from: CGPoint, to: CGPoint)
    }

    static let size = CGSize(width: 200, height: 120)
    let marks: [Mark]

    struct Timed {
        let mark: Mark
        let start: TimeInterval
        let end: TimeInterval
    }

    var timeline: (marks: [Timed], duration: TimeInterval) {
        var clock: TimeInterval = 0.3
        var timed: [Timed] = []
        var previousWasWriting = false
        for mark in marks {
            let length: TimeInterval
            switch mark {
            case .ink(let points, let role):
                let isWriting = role == .writing || role == .command || role == .result
                if !(isWriting && previousWasWriting) { clock += 0.25 }
                previousWasWriting = isWriting
                length = max(0.12, TimeInterval(InkShapeRecognizer.pathLength(points) / 300))
            case .pencilTaps(_, let count):
                clock += 0.3
                previousWasWriting = false
                length = 0.24 * TimeInterval(count)
            case .fingerTap:
                clock += 0.45
                previousWasWriting = false
                length = 0.45
            case .hold:
                previousWasWriting = false
                length = 0.8
            case .swipe:
                clock += 0.3
                previousWasWriting = false
                length = 0.75
            }
            timed.append(Timed(mark: mark, start: clock, end: clock + length))
            clock += length + 0.04
        }
        return (timed, clock + 1.6)
    }

    // The moment shown when motion is reduced: just before the confirming tap, or the end.
    var stillTime: TimeInterval {
        let line = timeline
        if let confirm = line.marks.first(where: {
            if case .fingerTap = $0.mark { return true }
            if case .hold = $0.mark { return true }
            return false
        }) {
            return confirm.start - 0.01
        }
        return line.marks.last?.end ?? 0
    }

    static func command(_ word: String) -> TourDemo {
        let writing = words(word, at: CGPoint(x: 62, y: 72), role: .command)
        let points = writing.flatMap { mark -> [CGPoint] in
            if case .ink(let points, _) = mark { return points }
            return []
        }
        let bounds = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        return TourDemo(marks: writing + [
            .ink(loop(around: bounds), .gesture),
            .fingerTap(CGPoint(x: bounds.midX, y: bounds.midY))
        ])
    }

    static func words(_ text: String, at origin: CGPoint, role: Role) -> [Mark] {
        let style = InkGestureSynthesizer.Style(xHeight: 18, jitter: 0.02)
        return InkGestureSynthesizer.handwriting(text, origin: origin, style: style).map { stroke in
            .ink(stroke.path.map { $0.location.applying(stroke.transform) }, role)
        }
    }

    static func loop(around rect: CGRect) -> [CGPoint] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width / 2 + 14, ry = rect.height / 2 + 12
        return (0...48).map { index in
            let angle = -CGFloat.pi * 0.6 - 2 * .pi * 0.97 * CGFloat(index) / 48
            let wobble = 1 + 0.04 * sin(CGFloat(index) * 0.7)
            return CGPoint(x: center.x + cos(angle) * rx * wobble, y: center.y + sin(angle) * ry * wobble)
        }
    }

    static let roughBox = [
        CGPoint(x: 64, y: 30), CGPoint(x: 100, y: 27), CGPoint(x: 137, y: 33),
        CGPoint(x: 134, y: 62), CGPoint(x: 139, y: 90), CGPoint(x: 101, y: 92),
        CGPoint(x: 62, y: 88), CGPoint(x: 66, y: 60), CGPoint(x: 63, y: 34)
    ]

    static let cleanBox = [
        CGPoint(x: 63, y: 30), CGPoint(x: 138, y: 30), CGPoint(x: 138, y: 91),
        CGPoint(x: 63, y: 91), CGPoint(x: 63, y: 30)
    ]

    static let scribble: [CGPoint] = (0...12).map { index in
        CGPoint(x: 54 + CGFloat(index) * 8, y: index.isMultiple(of: 2) ? 50 : 76)
    }
}

struct TourDemoView: View {
    let demo: TourDemo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    var body: some View {
        let isStill = reduceMotion || InkMotion.isStill
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isStill)) { context in
            let line = demo.timeline
            let time = isStill
                ? demo.stillTime
                : context.date.timeIntervalSince(startedAt).truncatingRemainder(dividingBy: line.duration)
            Canvas { graphics, size in
                draw(line, at: time, in: &graphics, size: size)
            }
        }
        .background(Color(uiColor: PaperBackgroundView.paperColor), in: RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous).strokeBorder(EtchTheme.line, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }

    private func draw(_ line: (marks: [TourDemo.Timed], duration: TimeInterval), at time: TimeInterval, in graphics: inout GraphicsContext, size: CGSize) {
        let scale = min(size.width / TourDemo.size.width, size.height / TourDemo.size.height)
        let offset = CGPoint(
            x: (size.width - TourDemo.size.width * scale) / 2,
            y: (size.height - TourDemo.size.height * scale) / 2
        )
        func place(_ point: CGPoint) -> CGPoint {
            CGPoint(x: offset.x + point.x * scale, y: offset.y + point.y * scale)
        }
        // The whole scene fades before the loop restarts.
        graphics.opacity = min(1, max(0, (line.duration - time) / 0.35))
        let ink = Color(red: 0.1, green: 0.1, blue: 0.11)

        for (index, timed) in line.marks.enumerated() where time >= timed.start {
            let progress = min(1, (time - timed.start) / max(timed.end - timed.start, 0.001))
            switch timed.mark {
            case .ink(let points, let role):
                let confirm = line.marks[(index + 1)...].first { later in
                    if case .fingerTap = later.mark { return true }
                    if case .hold = later.mark { return true }
                    return false
                }
                var opacity: Double = 1
                if role == .command || role == .gesture, let confirm {
                    opacity = 1 - min(1, max(0, (time - confirm.end) / 0.3))
                }
                guard opacity > 0 else { continue }
                var path = Path()
                path.addLines(points.map(place))
                let drawn = path.trimmedPath(from: 0, to: progress)
                let isProposal: Bool = {
                    guard role == .gesture, progress >= 1, let confirm, case .fingerTap = confirm.mark else { return false }
                    return true
                }()
                let color: Color = role == .result ? EtchTheme.accent : (isProposal ? EtchTheme.accent : ink)
                let dash: [CGFloat] = isProposal ? [5, 4] : []
                let phase = isProposal ? CGFloat(-time * 18) : 0
                graphics.stroke(
                    drawn,
                    with: .color(color.opacity(opacity)),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dash, dashPhase: phase)
                )
            case .pencilTaps(let point, let count):
                let center = place(point)
                for tap in 0..<count {
                    let tapTime = timed.start + 0.24 * TimeInterval(tap)
                    guard time >= tapTime else { continue }
                    let ring = min(1, (time - tapTime) / 0.24)
                    let radius = 4 + 9 * ring
                    graphics.stroke(
                        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                        with: .color(EtchTheme.accent.opacity(1 - ring)),
                        lineWidth: 1.5
                    )
                }
                pencilTip(at: center, lifted: progress >= 1, in: &graphics)
            case .fingerTap(let point, let fingers):
                let visible = time <= timed.end + 0.25
                guard visible else { continue }
                let press = progress < 0.5 ? progress * 2 : 2 - progress * 2
                for finger in 0..<fingers {
                    let center = place(CGPoint(x: point.x + CGFloat(finger) * 26 - CGFloat(fingers - 1) * 13, y: point.y))
                    fingerDot(at: center, pressed: press, in: &graphics)
                }
            case .hold(let point):
                guard time <= timed.end + 0.2 else { continue }
                let center = place(point)
                let ring = Path { path in
                    path.addArc(center: center, radius: 12, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * progress), clockwise: false)
                }
                graphics.stroke(ring, with: .color(EtchTheme.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                pencilTip(at: center, lifted: false, in: &graphics)
            case .swipe(let from, let to):
                guard time <= timed.end + 0.25 else { continue }
                let eased = 1 - pow(1 - progress, 2)
                let current = CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)
                var trail = Path()
                trail.move(to: place(from))
                trail.addLine(to: place(current))
                graphics.stroke(trail, with: .color(EtchTheme.accent.opacity(0.35)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                fingerDot(at: place(current), pressed: 1, in: &graphics)
            }
        }
    }

    private func fingerDot(at center: CGPoint, pressed: Double, in graphics: inout GraphicsContext) {
        let radius = 10 + 2 * (1 - pressed)
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        graphics.fill(Path(ellipseIn: rect), with: .color(Color.black.opacity(0.12 + 0.1 * pressed)))
        graphics.stroke(Path(ellipseIn: rect), with: .color(.white), lineWidth: 1.5)
    }

    private func pencilTip(at point: CGPoint, lifted: Bool, in graphics: inout GraphicsContext) {
        let tip = CGPoint(x: point.x, y: point.y - (lifted ? 6 : 0))
        var body = Path()
        body.move(to: tip)
        body.addLine(to: CGPoint(x: tip.x + 7, y: tip.y - 12))
        body.addLine(to: CGPoint(x: tip.x + 30, y: tip.y - 52))
        body.addLine(to: CGPoint(x: tip.x + 38, y: tip.y - 47))
        body.addLine(to: CGPoint(x: tip.x + 15, y: tip.y - 7))
        body.closeSubpath()
        graphics.fill(body, with: .color(Color(white: 0.93)))
        graphics.stroke(body, with: .color(Color.black.opacity(0.35)), lineWidth: 1)
    }
}

struct GestureTourCard: View {
    let progress: GestureTourProgress
    let hint: String?
    let onBack: () -> Void
    let onSkip: () -> Void
    let onEnd: () -> Void
    let onOpenGuide: () -> Void
    @State private var firstStepNextShown = InkMotion.isStill

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let step = progress.step {
                HStack(alignment: .top, spacing: 16) {
                    TourDemoView(demo: step.demo)
                        .id(step.id)
                        .frame(width: 176, height: 106)
                        .overlay(alignment: .topTrailing) {
                            if progress.completed {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundStyle(EtchTheme.onAccent, EtchTheme.accentFill)
                                    .padding(6)
                                    .transition(.graphiteSketch(from: .leading, seed: "tour-check"))
                            }
                        }
                    VStack(alignment: .leading, spacing: 5) {
                        // Step count, then the quiet controls: the gesture on the page is the real "next".
                        HStack(spacing: 0) {
                            Text("Step \(progress.index + 1) of \(GestureTour.steps.count)")
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(EtchTheme.accent)
                            Spacer(minLength: 8)
                            if progress.index > 0 {
                                Button("Back", action: onBack)
                                    .foregroundStyle(EtchTheme.muted)
                                    .accessibilityIdentifier("tour-back")
                            }
                            // Step 1 is the gesture everything else builds on, so Next waits for an attempt or 10 s.
                            if progress.index > 0 || hint != nil || firstStepNextShown {
                                Button(progress.index == GestureTour.steps.count - 1 ? "Finish" : "Next", action: onSkip)
                                    .foregroundStyle(EtchTheme.accent)
                                    .accessibilityIdentifier("tour-skip")
                                    .transition(.opacity)
                            }
                            Button(action: onEnd) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(EtchTheme.muted)
                                    .frame(width: 36, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("End tour")
                            .accessibilityIdentifier("tour-end")
                        }
                        .buttonStyle(TourTextButtonStyle())
                        .frame(height: 30)
                        Text(progress.completed ? "Nice, that's it." : step.title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(EtchTheme.ink)
                            .accessibilityIdentifier("tour-step-title")
                        Text(step.instruction)
                            .font(.system(size: 15))
                            .foregroundStyle(EtchTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if let hint, !progress.completed {
                            Label(hint, systemImage: "lightbulb")
                                .font(.system(size: 13))
                                .foregroundStyle(EtchTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("tour-hint")
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(EtchTheme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("You're set")
                            .font(.headline)
                            .foregroundStyle(EtchTheme.ink)
                            .accessibilityIdentifier("tour-step-title")
                        Text("Every gesture is under the ? button whenever you need a reminder.")
                            .font(.subheadline)
                            .foregroundStyle(EtchTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Gestures", action: onOpenGuide)
                        .foregroundStyle(EtchTheme.accent)
                        .buttonStyle(TourTextButtonStyle())
                    Button("Done", action: onEnd)
                        .accessibilityIdentifier("tour-done")
                        .buttonStyle(EtchPrimaryButtonStyle())
                }
            }
        }
        .padding(16)
        .etchFloatingCard()
        .task(id: progress.index) {
            guard progress.index == 0, !firstStepNextShown else { return }
            try? await Task.sleep(for: .seconds(10))
            withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch)) { firstStepNextShown = true }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 600)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gesture-tour")
    }
}

private struct TourTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

