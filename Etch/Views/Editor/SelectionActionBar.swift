import OSLog
import SwiftUI

// What the bar's one sharing button does: a tap duplicates; held, all three fan out from it to slide onto.
enum SelectionFanAction: String, CaseIterable, Sendable {
    case duplicate, picture, share
    // The copy button's two choices: editable strokes (PKDrawing data) or a PNG.
    case copyInk, copyImage

    static let allCases: [SelectionFanAction] = [.duplicate, .picture, .share]
    static let copyChoices: [SelectionFanAction] = [.copyInk, .copyImage]

    var caption: String {
        switch self {
        case .picture: "picture"
        case .copyInk: "ink"
        case .copyImage: "image"
        default: rawValue
        }
    }

    var title: String {
        switch self {
        case .copyInk: "Copy as ink"
        case .copyImage: "Copy as image"

        case .duplicate: "Duplicate"
        case .picture: "Capture as picture"
        case .share: "Share"
        }
    }
}

// The bar over selected ink: copy, the duplicate/picture/share fan, delete, then the inks and pen weights to restyle the
// ink with, and for one closed shape its fill inks.
struct SelectionActionBar: View {
    // Only the background is selected: nothing to duplicate, delete or restyle.
    var isArea = false
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onFan: (SelectionFanAction) -> Void
    // Set when the selection holds ink: the ink it shares is marked, and a pick recolors it.
    var ink: (current: InkNamedColor?, pick: (InkNamedColor) -> Void)?
    // Set with `ink`: -1 for a step thinner, +1 for thicker.
    var weight: ((Int) -> Void)?
    // Set when one closed shape is selected: its fill inks follow the buttons, the current one marked.
    var fill: (current: InkNamedColor?, pick: (InkNamedColor) -> Void)?
    // The bar sits near the top of the screen, so the fan opens below it.
    var fansDown = false
    // Ink is selected: copy holds a choice of ink or image instead of one fixed copy.
    var copyChoices = false
    // Typed text on the iPhone: its words open in the composer again.
    var onEdit: (() -> Void)?

    static let inks = IslandInkFan.inks

    // Captioned 60 pt buttons, the dot and weight groups after their dividers, and the padding: the overlay keeps the
    // whole bar on screen and off the island.
    static func width(isArea: Bool, restyles: Bool, fillable: Bool, edits: Bool = false) -> CGFloat {
        let buttons: CGFloat = (isArea ? 2 : 3) + (edits ? 1 : 0)
        // The iPhone's bar leaves out the weights and puts the swatches on their own row, under the actions.
        let restyle: CGFloat = restyles ? (EtchDevice.isPhone ? 0 : 13) + CGFloat(inks.count) * 34 + (EtchDevice.isPhone ? 0 : 2 * 36) : 0
        let fills: CGFloat = fillable ? 13 + CGFloat(ShapeFill.inks.count) * 34 : 0
        if EtchDevice.isPhone { return 16 + max(buttons * 60 + 4, restyle + fills) }
        return 16 + buttons * 60 + 4 + restyle + fills
    }

    // The iPhone is too narrow for one row: the swatches go on a second row under the actions.
    static var height: CGFloat { EtchDevice.isPhone ? 108 : 64 }

    var body: some View {
        Group {
            if EtchDevice.isPhone {
                VStack(spacing: 0) {
                    HStack(spacing: 2) { actions }
                    if ink != nil || fill != nil {
                        HStack(spacing: 2) { swatches(divided: false) }
                            .frame(height: 40)
                    }
                }
            } else {
                HStack(spacing: 2) {
                    actions
                    swatches(divided: true)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "selection-bar")
    }

    @ViewBuilder
    private var actions: some View {
        if let onEdit {
            paletteButton("Edit text", caption: "edit", identifier: "selection-edit-text", action: onEdit) {
                Text("Aa")
                    .font(.system(size: 19, weight: .medium, design: .serif))
                    .foregroundStyle(GraphitePalette.graphite)
            }
        }
        if copyChoices {
            SelectionFanButton(actions: SelectionFanAction.copyChoices, fansDown: fansDown, onPick: onFan, identifier: "selection-copy", caption: "copy")
        } else {
            paletteButton("Copy", caption: "copy", identifier: "selection-copy", action: onCopy) {
                ChromeGlyph(.copy, size: 24, seed: "selection-copy")
            }
        }
        SelectionFanButton(actions: isArea ? [.picture, .share] : SelectionFanAction.allCases, fansDown: fansDown, onPick: onFan)
        if !isArea {
            paletteButton("Delete", caption: "delete", identifier: "selection-delete", role: .destructive, action: onDelete) {
                GraphiteIcon(.trash, size: 24, ink: .pencilRed, seed: "selection-delete")
            }
        }
    }

    @ViewBuilder
    private func swatches(divided: Bool) -> some View {
        if let ink {
            if divided { divider("restyle") }
            ForEach(Self.inks, id: \.key) { color in
                inkDot(color, current: ink.current == color) { ink.pick(color) }
            }
            if let weight {
                weightButton(thicker: false) { weight(-1) }
                weightButton(thicker: true) { weight(1) }
            }
        }
        if let fill {
            divider("fill")
            ForEach(ShapeFill.inks, id: \.key) { ink in
                fillDot(ink, current: fill.current == ink) { fill.pick(ink) }
            }
        }
    }

    private func divider(_ name: String) -> some View {
        SketchLine(from: .top, to: .bottom, seed: "selection-divider-\(name)", lineWidth: 1, ink: .faint, roughness: 0.4)
            .frame(width: 6, height: 26)
            .padding(.horizontal, 3.5)
            .accessibilityHidden(true)
    }

    // The ink as written: a dense pencil scribble, the ink the selection shares circled in blue.
    private func inkDot(_ ink: InkNamedColor, current: Bool, action: @escaping () -> Void) -> some View {
        let title = "Recolor \(ink.name)"
        return Button(action: logged(title, action)) {
            PencilSwatch(color: ink.uiColor, seed: "recolor-\(ink.key)", diameter: 18)
                .frame(width: 26, height: 26)
                .overlay {
                    GraphiteCircleMark(isDrawn: current, seed: "recolor-current-\(ink.key)", lineWidth: 1.6)
                        .padding(-4)
                }
                .frame(width: 34, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("recolor-\(ink.key)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .namedOnHold(title, action: logged(title, action))
    }

    // A short pencil line at a fine or a heavy weight, so the pair reads as thinner and thicker.
    private func weightButton(thicker: Bool, action: @escaping () -> Void) -> some View {
        let title = thicker ? "Thicker" : "Thinner"
        return Button(action: logged(title, action)) {
            PencilWidthStroke(color: UIColor(GraphitePalette.graphite), weight: PencilWidthStroke.weight(for: thicker ? 9 : 1.5),
                              seed: "selection-weight-\(thicker)")
                .frame(width: 26, height: 22)
                .frame(width: 36, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(thicker ? "weight-thicker" : "weight-thinner")
        .namedOnHold(title, action: logged(title, action))
    }

    // A pencil circle scribbled in its ink as faintly as the fill will lie; the shape's current fill is circled in blue.
    private func fillDot(_ ink: InkNamedColor, current: Bool, action: @escaping () -> Void) -> some View {
        let title = current ? "Clear fill" : "Fill \(ink.name)"
        return Button(action: logged(title, action)) {
            PencilSwatch(color: ink.uiColor, seed: "fill-\(ink.key)", diameter: 20, fillOpacity: ShapeFill.opacity + 0.25)
                .frame(width: 26, height: 26)
                // Tighter than graphiteCircled's overhang: the fill inks sit only 34 pt apart.
                .overlay {
                    GraphiteCircleMark(isDrawn: current, seed: "fill-current-\(ink.key)", lineWidth: 1.6)
                        .padding(-4)
                }
                .frame(width: 34, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("fill-\(ink.key)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .namedOnHold(title, action: logged(title, action))
    }

    private func paletteButton<Glyph: View>(
        _ title: String,
        caption: String,
        identifier: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void,
        @ViewBuilder glyph: @escaping () -> Glyph
    ) -> some View {
        let tapped = logged(title, action)
        // Each icon says what it does underneath: drawn glyphs alone left copy and duplicate looking alike.
        // The Pencil can tap them too: the bar only shows once ink is selected.
        return Button(role: role, action: tapped) {
            SelectionButtonFace(caption: caption, destructive: role == .destructive, glyph: glyph)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .namedOnHold(title, action: tapped)
    }

    private func logged(_ title: String, _ action: @escaping () -> Void) -> () -> Void {
        {
            Self.logger.debug("Selection bar: \(title, privacy: .public)")
            action()
        }
    }

    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "selection")
}

// A glyph with its caption under it, 60 by 56.
private struct SelectionButtonFace<Glyph: View>: View {
    let caption: String
    var destructive = false
    @ViewBuilder let glyph: () -> Glyph

    var body: some View {
        VStack(spacing: 1) {
            glyph()
                .frame(width: 30, height: 30)
            Text(caption)
                .font(.graphiteLabel(size: 14))
                .foregroundStyle(destructive ? GraphitePalette.pencilRed : GraphitePalette.graphiteSoft)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 60, height: 56)
        .contentShape(Rectangle())
    }
}

// One button for duplicate, picture and share. A tap does the first; pressing and holding, or sliding off at once, fans
// them out like the island's inks, and letting go on one picks it. Letting go near the button picks nothing.
struct SelectionFanButton: View {
    let actions: [SelectionFanAction]
    var fansDown = false
    let onPick: (SelectionFanAction) -> Void
    var identifier = "selection-fan-button"
    var caption: String?
    @State private var fan: SelectionFanGeometry?
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Further out than the island's inks: each option carries a caption.
    static let radius: CGFloat = 104
    static let itemSize: CGFloat = 50
    private static let size = CGSize(width: 60, height: 56)

    var body: some View {
        let first = actions.first ?? .duplicate
        SelectionButtonFace(caption: caption ?? (first == .duplicate ? "duplicate" : "picture")) {
            ZStack(alignment: .top) {
                glyph(for: first, size: 24)
                // Three specks over the glyph: more waits under a hold.
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(GraphitePalette.faint).frame(width: 2.6, height: 2.6) }
                }
                .offset(y: -5)
            }
        }
        .scaleEffect(isPressed && fan == nil ? 0.94 : 1)
        .overlay {
            HoldFanTouchArea(
                onPress: { isPressed = $0 },
                onTap: { pick(first, how: "tap") },
                onOpen: openFan,
                onMove: { point in
                    guard var opened = fan else { return }
                    let index = opened.index(at: point)
                    guard index != opened.highlighted else { return }
                    opened.highlighted = index
                    fan = opened
                    if index != nil { UISelectionFeedbackGenerator().selectionChanged() }
                },
                onRelease: { point in
                    defer { fan = nil }
                    guard let opened = fan, let point, let index = opened.index(at: point) else {
                        SelectionActionBar.logger.debug("Selection fan closed without a pick")
                        return
                    }
                    pick(actions[index], how: "fan")
                }
            )
        }
        .overlay {
            if let fan {
                ZStack {
                    ForEach(actions.indices, id: \.self) { index in
                        SelectionFanItem(action: actions[index], lit: fan.highlighted == index, captionBelow: fansDown)
                            .position(itemPosition(fan, index))
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.14), value: fan)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(first.title)
        .accessibilityIdentifier(identifier)
        .accessibilityHint("Hold to choose \(actions.dropFirst().map(\.title).joined(separator: " or ").lowercased())")
        .accessibilityAction { pick(first, how: "VoiceOver") }
        .accessibilityAction(named: Text(actions.dropFirst().first?.title ?? "")) { if let second = actions.dropFirst().first { pick(second, how: "VoiceOver") } }
        .accessibilityAction(named: Text(actions.dropFirst(2).first?.title ?? "")) { if let third = actions.dropFirst(2).first { pick(third, how: "VoiceOver") } }
    }

    private func openFan() {
        let center = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        // Far above (or below) the button, so the fan faces straight up (or down) from it.
        let toward = CGRect(x: center.x - 1, y: fansDown ? center.y + 1_000 : center.y - 1_001, width: 2, height: 2)
        fan = SelectionFanGeometry(center: center, toward: toward, count: actions.count)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        SelectionActionBar.logger.debug("Selection fan opened \(fansDown ? "down" : "up", privacy: .public) with \(actions.count) options")
    }

    // Picked by angle as the island's fan is, drawn further out so the captions clear each other.
    private func itemPosition(_ fan: SelectionFanGeometry, _ index: Int) -> CGPoint {
        let at = fan.position(of: index), scale = Self.radius / SelectionFanGeometry.radius
        return CGPoint(x: fan.center.x + (at.x - fan.center.x) * scale, y: fan.center.y + (at.y - fan.center.y) * scale)
    }

    private func pick(_ action: SelectionFanAction, how: String) {
        SelectionActionBar.logger.info("Selection \(action.rawValue, privacy: .public) by \(how, privacy: .public)")
        onPick(action)
    }

    @ViewBuilder fileprivate func glyph(for action: SelectionFanAction, size: CGFloat) -> some View {
        SelectionFanItem.glyph(for: action, size: size)
    }
}

// One option of the fan: its glyph on a scrap of paper with what it does lettered beside it.
private struct SelectionFanItem: View {
    let action: SelectionFanAction
    let lit: Bool
    var captionBelow = false

    var body: some View {
        Self.glyph(for: action, size: 24)
            .frame(width: SelectionFanButton.itemSize, height: SelectionFanButton.itemSize)
            .background(GraphitePalette.sheet, in: Circle())
            .overlay { SketchCircle(seed: "selection-fan-edge-\(action.rawValue)", lineWidth: lit ? 1.6 : 1.3, ink: lit ? .graphite : .graphiteSoft) }
            .overlay(alignment: captionBelow ? .bottom : .top) {
                Text(action.caption)
                    .font(.graphiteLabel(size: 13))
                    .foregroundStyle(lit ? GraphitePalette.graphite : GraphitePalette.graphiteSoft)
                    .fixedSize()
                    .offset(y: captionBelow ? 17 : -17)
            }
            .scaleEffect(lit ? 1.18 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("selection-fan-\(action.rawValue)")
    }

    @ViewBuilder static func glyph(for action: SelectionFanAction, size: CGFloat) -> some View {
        switch action {
        case .duplicate: ChromeGlyph(.duplicate, size: size, seed: "selection-duplicate")
        case .picture: ChromeGlyph(.capture, size: size, seed: "selection-capture")
        case .share: GraphiteIcon(.share, size: size, seed: "selection-share")
        case .copyInk: ChromeGlyph(.copy, size: size, seed: "selection-copy-ink")
        case .copyImage: ChromeGlyph(.capture, size: size, seed: "selection-copy-image")
        }
    }
}

// Reports a tap, or a hold (0.3 s still, or sliding off at once) and then where the touch goes and lets go, in the
// button's own points (or the window's). A palm resting while writing is ignored, as on the island.
struct HoldFanTouchArea: UIViewRepresentable {
    let onPress: (Bool) -> Void
    let onTap: () -> Void
    let onOpen: () -> Void
    let onMove: (CGPoint) -> Void
    // nil when the touch was cancelled.
    let onRelease: (CGPoint?) -> Void
    // Window points, for options laid out away from the button (the ink menu's recent inks).
    var reportsWindowPoints = false

    static let holdDelay: Duration = .milliseconds(300)

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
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
        var parent: HoldFanTouchArea
        private var began: (time: TimeInterval, point: CGPoint)?
        private var holdTask: Task<Void, Never>?
        private var opened = false

        init(parent: HoldFanTouchArea) { self.parent = parent }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard touch.type == .direct, PencilActivity.isWritingHand(radius: touch.majorRadius, at: touch.timestamp) else { return true }
            SelectionActionBar.logger.debug("Ignoring a \(touch.majorRadius) pt touch on the selection fan while writing")
            return false
        }

        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let local = recognizer.location(in: view)
            let point = parent.reportsWindowPoints ? recognizer.location(in: nil) : local
            switch recognizer.state {
            case .began:
                began = (ProcessInfo.processInfo.systemUptime, point)
                opened = false
                parent.onPress(true)
                holdTask?.cancel()
                holdTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: HoldFanTouchArea.holdDelay)
                    guard let self, !Task.isCancelled, !self.opened, self.began != nil else { return }
                    self.open()
                }
            case .changed:
                guard let began else { return }
                if !opened, began.point.distance(to: point) >= PressSlide.start { open() }
                if opened { parent.onMove(point) }
            case .ended:
                holdTask?.cancel()
                parent.onPress(false)
                defer { began = nil; opened = false }
                if opened {
                    parent.onRelease(point)
                } else if let began, ProcessInfo.processInfo.systemUptime - began.time < 0.5, view.bounds.insetBy(dx: -12, dy: -12).contains(local) {
                    parent.onTap()
                }
            default:
                holdTask?.cancel()
                parent.onPress(false)
                if opened { parent.onRelease(nil) }
                began = nil
                opened = false
            }
        }

        private func open() {
            opened = true
            parent.onOpen()
        }
    }
}


// The angles of the selection bar's fan: a few options spread evenly toward one side, picked by the slice a finger is
// in. Its own type, since the island's fan now lays out inks and tools with a gap between them.
struct SelectionFanGeometry: Equatable {
    static let radius: CGFloat = 86
    static let spacing = Double.pi / 5.5
    // Letting go this close to the button picks nothing.
    static let deadZone: CGFloat = 38

    let center: CGPoint
    let angles: [Double]
    var highlighted: Int?

    init(center: CGPoint, toward area: CGRect, count: Int) {
        self.center = center
        let dx = area.midX - center.x, dy = area.midY - center.y
        let facing = (dx == 0 && dy == 0) ? 0 : atan2(dy, dx)
        let first = facing - Self.spacing * Double(count - 1) / 2
        angles = (0..<count).map { first + Self.spacing * Double($0) }
    }

    func position(of index: Int) -> CGPoint {
        CGPoint(x: center.x + Self.radius * cos(angles[index]), y: center.y + Self.radius * sin(angles[index]))
    }

    func index(at point: CGPoint) -> Int? {
        let dx = point.x - center.x, dy = point.y - center.y
        guard hypot(dx, dy) >= Self.deadZone else { return nil }
        let angle = atan2(dy, dx)
        func gap(_ a: Double) -> Double {
            let d = abs(a - angle).truncatingRemainder(dividingBy: 2 * .pi)
            return min(d, 2 * .pi - d)
        }
        guard let nearest = angles.indices.min(by: { gap(angles[$0]) < gap(angles[$1]) }), gap(angles[nearest]) <= Self.spacing * 0.75 else { return nil }
        return nearest
    }
}
