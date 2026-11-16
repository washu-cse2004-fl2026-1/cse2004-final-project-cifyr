import OSLog
import SwiftUI
import UIKit

enum EtchTheme {
    enum Space {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 24
        static let xl: CGFloat = 32
        static let xxl: CGFloat = 48
    }

    // Four radii: capsules for one-line pills, 22 for floating cards, 14 for tiles inside a card (22 less its
    // 8 pt inset, so corners stay concentric), 10 for small controls.
    enum Radius {
        static let control: CGFloat = 10
        static let panel: CGFloat = 14
        static let card: CGFloat = 22
    }

    enum Elevation {
        static let cardColor = Color.black.opacity(0.07)
        static let cardRadius: CGFloat = 12
        static let cardY: CGFloat = 5
        static let floatingColor = Color.black.opacity(0.10)
        static let floatingRadius: CGFloat = 20
        static let floatingY: CGFloat = 6
    }

    static let canvas = adaptive(
        light: RGB(0.973, 0.976, 0.976),
        dark: RGB(0.086, 0.082, 0.102)
    )
    // The paper shade around a page, a step greyer than the sheet.
    static let shell = adaptive(
        light: RGB(0.827, 0.843, 0.855),
        dark: RGB(0.110, 0.102, 0.094)
    )
    static let panel = adaptive(
        light: RGB(0.984, 0.988, 0.988),
        dark: RGB(0.137, 0.125, 0.157)
    )
    static let elevatedPanel = adaptive(
        light: RGB(0.984, 0.988, 0.988),
        dark: RGB(0.169, 0.157, 0.188)
    )
    static let ink = adaptive(
        light: RGB(0.227, 0.227, 0.227),
        dark: RGB(0.961, 0.949, 0.969)
    )
    static let muted = adaptive(
        light: RGB(0.502, 0.518, 0.537),
        dark: RGB(0.731, 0.698, 0.757)
    )
    static let line = adaptive(
        light: RGB(0.847, 0.859, 0.867),
        dark: RGB(0.255, 0.239, 0.220)
    )
    // The blue pencil the sketchbook circles things with (GraphitePalette.pencilBlue).
    static let accent = adaptive(
        light: RGB(0.243, 0.373, 0.549),
        dark: RGB(0.561, 0.678, 0.839)
    )
    static let accentFill = adaptive(
        light: RGB(0.243, 0.373, 0.549),
        dark: RGB(0.243, 0.373, 0.549)
    )
    static let onAccent = Color.white
    static let accentSoft = adaptive(
        light: RGB(0.890, 0.914, 0.945),
        dark: RGB(0.165, 0.200, 0.255)
    )
    static let destructive = adaptive(
        light: RGB(0.610, 0.216, 0.192),
        dark: RGB(0.890, 0.431, 0.400)
    )
    // One interactive hue: selections use the accent too.
    static let selection = accent
    static let moss = adaptive(
        light: RGB(0.255, 0.365, 0.302),
        dark: RGB(0.224, 0.341, 0.278)
    )
    static let plum = adaptive(
        light: RGB(0.345, 0.235, 0.337),
        dark: RGB(0.302, 0.204, 0.294)
    )

    static func coverColor(_ style: CoverStyle) -> Color {
        switch style {
        case .clay:
            adaptive(light: RGB(0.588, 0.267, 0.235), dark: RGB(0.475, 0.204, 0.180))
        case .moss:
            moss
        case .ink:
            adaptive(light: RGB(0.137, 0.145, 0.161), dark: RGB(0.102, 0.110, 0.125))
        case .sand:
            adaptive(light: RGB(0.475, 0.373, 0.251), dark: RGB(0.392, 0.298, 0.196))
        case .plum:
            plum
        }
    }

    private struct RGB {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat

        init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
    }

    private static func adaptive(light: RGB, dark: RGB) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark.uiColor : light.uiColor
        })
    }
}

extension View {
    // Every surface that floats over the page: solid, a hairline edge, one shadow. Material read grey over cream paper.
    // Anything floating over the page is a scrap of the same paper, outlined in pencil.
    func etchFloating<S: InsettableShape>(_ shape: S, seed: String = "floating") -> some View {
        let geometry: SketchGeometry = shape is Capsule ? .capsule : .roundedRect(cornerRadius: EtchTheme.Radius.card)
        // No blur: a pencil weight line under the scrap stands in for a shadow, as in the sketchbook.
        return background(GraphitePalette.sheet, in: shape)
            .overlay { GraphiteStroke(geometry, seed: seed, lineWidth: 1.5, ink: .graphiteSoft) }
            .background(alignment: .bottom) {
                SketchLine(seed: "\(seed)-weight", lineWidth: 1.4, ink: .faint, roughness: 0.4)
                    .frame(height: 4)
                    .padding(.horizontal, 18)
                    .offset(y: 4)
            }
    }

    func etchFloatingCard() -> some View {
        etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous))
    }

    // The one text field look in sheets, matching the folder picker beside it.
    func etchField(minHeight: CGFloat = 48) -> some View {
        padding(.horizontal, EtchTheme.Space.md)
            .frame(minHeight: minHeight)
            .background(EtchTheme.panel, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
            .overlay { SketchRoundedRect(cornerRadius: EtchTheme.Radius.control, seed: "field", lineWidth: 1.2, ink: .graphiteSoft) }
            .font(.graphiteLabel(size: 18))
    }
}

// Buttons inside the tool rail: no circle of their own, a soft fill when pressed or showing an open menu.
struct RailButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .semibold))
            // Graphite icons draw their own ink, so dimming the whole control is what shows "unavailable".
            .opacity(isEnabled ? 1 : 0.55)
            .frame(width: 48, height: 48)
            .background(configuration.isPressed ? GraphitePalette.paperShade.opacity(0.4) : Color.clear, in: Circle())
            // Chosen, it gets circled in pencil the way the index circles the open notebook.
            .graphiteCircled(selected, seed: "rail-selected", lineWidth: 1.6)
            .contentShape(Circle())
    }
}

// The one filled button shape in the app: primary actions in the library, sheets and the tour.
struct EtchPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(EtchTheme.onAccent)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(EtchTheme.accentFill.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

// The primary button's quieter partner: same capsule, no fill.
struct EtchSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(EtchTheme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(configuration.isPressed ? EtchTheme.accentSoft : EtchTheme.elevatedPanel, in: Capsule())
            .overlay { Capsule().strokeBorder(EtchTheme.line) }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

// An island button: a finger or the Pencil presses it. A palm resting on it while writing never does. Keeps the
// wrapped view's look and VoiceOver action.
struct FingerOnlyButton<Label: View>: View {
    let action: () -> Void
    var isEnabled = true
    var selected = false
    // Shown while a finger holds the button, since the button itself is only an icon.
    var name: String?
    // Pressing the button and sliding reports the finger instead of showing the name.
    var pressSlide: PressSlide?
    @ViewBuilder let label: () -> Label
    @State private var isPressed = false
    @State private var showsName = false

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(RailButtonStyle(selected: selected || isPressed))
            .disabled(!isEnabled)
            .allowsHitTesting(false)
            .overlay {
                FingerTouchArea(isPressed: $isPressed, onTap: {
                    if isEnabled { action() }
                }, onHold: name == nil || pressSlide != nil ? nil : { showsName = $0 }, pressSlide: pressSlide, allowsPencil: true, answersRightAfterWriting: true)
                .hoverEffect(.highlight)
            }
            .overlay(alignment: .top) { HeldName(name: name, shown: showsName) }
    }
}

extension View {
    // Any control answers fingers only; the Pencil passes through to the page. VoiceOver still activates the control.
    // With a name, holding the control shows what it does instead of doing it.
    func fingerOnly(_ action: @escaping () -> Void, name: String? = nil) -> some View {
        modifier(FingerOnlyModifier(action: action, name: name, allowsPencil: false))
    }

    // A tap by finger or Pencil acts.
    func tappedByFingerOrPencil(_ action: @escaping () -> Void) -> some View {
        modifier(FingerOnlyModifier(action: action, name: nil, allowsPencil: true))
    }

    // A tap by finger or Pencil acts; holding shows the name instead.
    func namedOnHold(_ name: String, action: @escaping () -> Void) -> some View {
        modifier(FingerOnlyModifier(action: action, name: name, allowsPencil: true))
    }
}

private struct FingerOnlyModifier: ViewModifier {
    let action: () -> Void
    let name: String?
    let allowsPencil: Bool
    @State private var showsName = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(false)
            .overlay {
                FingerTouchArea(isPressed: .constant(false), onTap: action, onHold: name == nil ? nil : { showsName = $0 }, allowsPencil: allowsPencil)
            }
            .overlay(alignment: .top) { HeldName(name: name, shown: showsName) }
    }
}

// A finger pressed on a control that slides off it at once: where it started, where it is (window points), and where
// it let go, or nil when the touch was cancelled. Pressing and letting go without sliding is still a tap.
struct PressSlide {
    // Past a tap's wobble, so a press that lifts still opens what the tap opens.
    static let start: CGFloat = 6
    let began: (CGPoint) -> Void
    let moved: (CGPoint) -> Void
    let ended: (CGPoint?) -> Void
}

// A small label above an icon while it's held, clear of the finger on it.
private struct HeldName: View {
    let name: String?
    let shown: Bool

    var body: some View {
        if let name, shown {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(EtchTheme.ink)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(EtchTheme.elevatedPanel, in: Capsule())
                .shadow(color: EtchTheme.Elevation.floatingColor, radius: 8, y: 2)
                .offset(y: -40)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// When the Pencil last wrote, for controls outside the canvas: a thumb or palm resting on one while writing isn't a tap.
@MainActor
enum PencilActivity {
    private(set) static var isDown = false
    private(set) static var lastBeganAt: TimeInterval = -.infinity
    private(set) static var lastLiftAt: TimeInterval = -.infinity

    static func began(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        isDown = true
        lastBeganAt = time
    }

    static func ended(at time: TimeInterval) {
        isDown = false
        lastLiftAt = time
    }

    // The same rule the canvas uses for its own taps: nothing lands while the Pencil is down, and a palm-sized touch
    // within 3 s of writing is the hand. UI tests' synthetic taps read large but never follow Pencil use.
    // Larger than any fingertip or finger pad: only a palm or the side of the hand reads this big.
    static let palmOnlyRadius: CGFloat = 60

    // The island answers a finger pad right after writing, even while it's faded; only the Pencil on the glass or a
    // palm holds it off.
    static func isHandOnIsland(radius: CGFloat, pencilDown: Bool) -> Bool {
        pencilDown || radius > palmOnlyRadius
    }

    static func isWritingHand(radius: CGFloat, at time: TimeInterval) -> Bool {
        isWritingHand(radius: radius, at: time, pencilDown: isDown, lastLiftAt: lastLiftAt)
    }

    static func isWritingHand(radius: CGFloat, at time: TimeInterval, pencilDown: Bool, lastLiftAt: TimeInterval) -> Bool {
        pencilDown || (radius > PagedNotebookCanvasContainerView.palmRadius && time - lastLiftAt < 3)
    }

    // The Pencil wrote while a finger was down, so that finger was the hand resting, not a tap.
    static func wroteDuringTouch(since began: TimeInterval) -> Bool {
        isDown || lastBeganAt >= began
    }
}

private struct FingerTouchArea: UIViewRepresentable {
    @Binding var isPressed: Bool
    let onTap: () -> Void
    var onHold: ((Bool) -> Void)?
    var pressSlide: PressSlide?
    var allowsPencil = false
    // The island sits under the free hand: a finger reaching for it straight after writing means it, faded or not.
    var answersRightAfterWriting = false

    func makeUIView(context: Context) -> UIView {
        let view = allowsPencil ? UIView() : PencilPassthroughView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0
        press.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ] + (allowsPencil ? [NSNumber(value: UITouch.TouchType.pencil.rawValue)] : [])
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: FingerTouchArea
        private var began: (time: TimeInterval, point: CGPoint)?
        private var holdTask: Task<Void, Never>?
        private var held = false
        init(parent: FingerTouchArea) { self.parent = parent }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let hand = parent.answersRightAfterWriting
                ? PencilActivity.isHandOnIsland(radius: touch.majorRadius, pencilDown: PencilActivity.isDown)
                : PencilActivity.isWritingHand(radius: touch.majorRadius, at: touch.timestamp)
            guard touch.type == .direct, hand else { return true }
            Logger(subsystem: "com.cadenwarren.etch", category: "controls").debug("Ignoring a \(touch.majorRadius) pt touch on a control while writing")
            return false
        }

        // A tap, not a resting thumb: short and nearly still. The rail sits where the free thumb rests.
        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let point = recognizer.location(in: view)
            // Movement is measured on screen: when the whole island is being dragged, the button moves with the
            // finger and the touch never seems to leave it.
            let screenPoint = recognizer.location(in: nil)
            let inside = view.bounds.insetBy(dx: -12, dy: -12).contains(point)
            switch recognizer.state {
            case .began:
                began = (ProcessInfo.processInfo.systemUptime, screenPoint)
                parent.isPressed = true
                held = false
                holdTask?.cancel()
                if parent.pressSlide == nil, parent.onHold != nil {
                    holdTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(400))
                        guard let self, !Task.isCancelled else { return }
                        self.held = true
                        self.parent.onHold?(true)
                    }
                }
            case .changed:
                if let slide = parent.pressSlide, let began {
                    if !held, began.point.distance(to: screenPoint) >= PressSlide.start {
                        held = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        slide.began(began.point)
                    }
                    if held {
                        slide.moved(screenPoint)
                        return
                    }
                }
                parent.isPressed = inside
                if let began, began.point.distance(to: screenPoint) >= 10 { holdTask?.cancel() }
            case .ended:
                parent.isPressed = false
                holdTask?.cancel()
                // A press that never slid is a tap however long it was held, when it can slide.
                let isTap = began.map {
                    (parent.pressSlide != nil || ProcessInfo.processInfo.systemUptime - $0.time < 0.5) &&
                        $0.point.distance(to: screenPoint) < 10 && !PencilActivity.wroteDuringTouch(since: $0.time)
                } ?? false
                began = nil
                if held {
                    held = false
                    if let slide = parent.pressSlide { slide.ended(screenPoint) } else { parent.onHold?(false) }
                } else if inside, isTap {
                    parent.onTap()
                }
            default:
                parent.isPressed = false
                holdTask?.cancel()
                if held {
                    held = false
                    if let slide = parent.pressSlide { slide.ended(nil) } else { parent.onHold?(false) }
                }
            }
        }
    }
}

// Lets a Pencil touch fall through to the page under the rail, so a line can start there; fingers still land.
private final class PencilPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.allTouches?.contains(where: { $0.type == .pencil && $0.phase == .began }) == true { return nil }
        return super.hitTest(point, with: event)
    }
}
