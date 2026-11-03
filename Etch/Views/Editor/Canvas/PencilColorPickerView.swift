import UIKit

// The inks shown when the Pencil tip is held still: a column over the tip, under it near the top of the screen.
final class PencilColorPickerView: UIView {
    // Nearest the tip first: black and blue above it, red and green below.
    static let inks: [InkNamedColor] = [.black, .blue, .red] + ["forest green"].compactMap(InkColorCatalog.color(named:))
    static let cell: CGFloat = 44
    // Center of each ink's slot from the tip, so the slide is short and straight up or down.
    static let offsets: [CGFloat] = [-58, -106, 58, 106]

    // How long the tip stays still on an ink before the picker takes the touch; a letter's stroke never stops there.
    static let dwell: TimeInterval = 0.15

    var origin: CGPoint = .zero
    // Armed: the tip rested on an ink, the stroke was dropped and lifting picks the highlighted ink.
    private(set) var stoppedInk = false
    private(set) var highlighted: Int? {
        didSet { updateHighlight() }
    }
    // Where the tip has stayed still on the highlighted ink; a stroke passing slowly through a swatch keeps moving it.
    private var rest = PencilRest(anchor: .zero, startedAt: 0)

    // Moves the highlight to the ink under the tip (`point`, in any fixed coordinates); true when it changed.
    @discardableResult
    func track(_ index: Int?, point: CGPoint, at time: TimeInterval) -> Bool {
        guard index != highlighted else {
            rest.moved(to: point, at: time)
            return false
        }
        highlighted = index
        rest = PencilRest(anchor: point, startedAt: time)
        return true
    }

    // Seconds until the tip will have rested on the highlighted ink for the dwell; zero or less once it has.
    func restRemaining(at time: TimeInterval) -> TimeInterval {
        highlighted == nil ? Self.dwell : rest.remaining(until: Self.dwell, at: time)
    }

    // Arms the picker once the tip has rested still on one ink for the dwell. Returns whether it is armed.
    @discardableResult
    func arm(at time: TimeInterval) -> Bool {
        if !stoppedInk, highlighted != nil, restRemaining(at: time) <= 0.005 { stoppedInk = true }
        return stoppedInk
    }

    // What lifting picks: nothing unless the tip rested on an ink first.
    var pickedIndex: Int? { stoppedInk ? highlighted : nil }
    private var swatches: [UIView] = []
    private var slotCenters: [CGPoint] = []

    init(colors: [InkNamedColor], current: UIColor) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for (index, color) in colors.enumerated() {
            let swatch = UIView(frame: CGRect(x: 0, y: 0, width: Self.cell - 12, height: Self.cell - 12))
            swatch.backgroundColor = color.uiColor
            swatch.layer.cornerRadius = (Self.cell - 12) / 2
            swatch.layer.borderColor = UIColor.white.cgColor
            swatch.layer.borderWidth = color.uiColor.isEqual(current) ? 3 : 2
            swatch.layer.shadowColor = UIColor.black.cgColor
            swatch.layer.shadowOpacity = 0.22
            swatch.layer.shadowRadius = 6
            swatch.layer.shadowOffset = CGSize(width: 0, height: 2)
            swatch.tag = index
            addSubview(swatch)
            swatches.append(swatch)
        }
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Slot centers from the tip: two above and two below, or all four on one side when the tip is too close to an edge.
    static func offsets(for tip: CGPoint, in area: CGRect) -> [CGFloat] {
        let oneSide: [CGFloat] = [58, 106, 154, 202]
        let far = (offsets.map(abs).max() ?? 0) + cell / 2
        if tip.y - far < area.minY + 8 { return oneSide }
        if tip.y + far > area.maxY - 8 { return oneSide.map { -$0 } }
        return offsets
    }

    static func frame(for tip: CGPoint, in area: CGRect) -> CGRect {
        let ys = offsets(for: tip, in: area)
        let top = min(ys.min() ?? 0, 0) - cell / 2, bottom = max(ys.max() ?? 0, 0) + cell / 2
        let x = min(max(tip.x - cell / 2, area.minX + 8), area.maxX - cell - 8)
        return CGRect(x: x, y: tip.y + top, width: cell, height: bottom - top)
    }

    func place(tip: CGPoint, in area: CGRect) {
        origin = tip
        frame = Self.frame(for: tip, in: area)
        slotCenters = Self.offsets(for: tip, in: area).map { CGPoint(x: bounds.midX, y: tip.y - frame.minY + $0) }
        for (swatch, center) in zip(swatches, slotCenters) { swatch.center = center }
    }

    // The ink a point in this view's coordinates is on; nothing near the tip itself, so lifting without sliding
    // picks nothing.
    func cellIndex(at point: CGPoint) -> Int? {
        // Narrow sideways: a slide to an ink goes straight up or down, while a letter started after a pause drifts sideways.
        guard point.x >= -14, point.x <= bounds.width + 14 else { return nil }
        return slotCenters.indices.first { abs(point.y - slotCenters[$0].y) <= Self.cell / 2 + 2 }
    }

    private func updateHighlight() {
        for (index, swatch) in swatches.enumerated() {
            swatch.transform = index == highlighted ? CGAffineTransform(scaleX: 1.35, y: 1.35) : .identity
        }
    }
}
