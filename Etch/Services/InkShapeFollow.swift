import CoreGraphics

// After a shape snaps, the Pencil keeps moving it until it lifts: a line's far end and an angle's last corner follow the
// tip, and a closed shape grows and turns about its center so the spot that was under the tip stays under it.
struct InkShapeFollow {
    // Within 5 degrees of level, upright or a diagonal, a line settles on it; a closed shape settles unturned.
    static let magnet: CGFloat = .pi / 36

    let base: InkShape
    let anchor: CGPoint

    func shape(at tip: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        switch base {
        case .line(let start, _):
            let end = Self.magnetized(tip, from: start)
            return (.line(start, end.point), end.magnetized)
        case .arrow(let tail, _, let head):
            let end = Self.magnetized(tip, from: tail)
            return (.arrow(tail: tail, tip: end.point, head: head), end.magnetized)
        case .polyline(let points):
            guard points.count >= 2 else { return (base, false) }
            let end = Self.magnetized(tip, from: points[points.count - 2])
            return (.polyline(Array(points.dropLast()) + [end.point]), end.magnetized)
        case .arc(let start, _, let end):
            return swung(from: start, end: end, to: tip)
        case .curve(let knots):
            guard let start = knots.first, let end = knots.last else { return (base, false) }
            return swung(from: start, end: end, to: tip)
        case .polygon, .ellipse:
            let pivot = base.center
            let from = anchor.distance(to: pivot), to = tip.distance(to: pivot)
            // Too near the middle to read a size or a turn from.
            guard from >= 12, to >= 1 else { return (base, true) }
            var turn = atan2(tip.y - pivot.y, tip.x - pivot.x) - atan2(anchor.y - pivot.y, anchor.x - pivot.x)
            turn = atan2(sin(turn), cos(turn))
            let settled = abs(turn) <= Self.magnet
            if settled { turn = 0 }
            return (base.scaled(min(max(to / from, 0.05), 40), turnedBy: turn, about: pivot), settled)
        }
    }

    // An arch or curve keeps its shape, swung and stretched about its start so its end stays under the tip.
    private func swung(from start: CGPoint, end: CGPoint, to tip: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        let moved = Self.magnetized(tip, from: start)
        let from = end.distance(to: start), to = moved.point.distance(to: start)
        guard from >= 1, to >= 1 else { return (base, false) }
        let turn = atan2(moved.point.y - start.y, moved.point.x - start.x) - atan2(end.y - start.y, end.x - start.x)
        return (base.scaled(to / from, turnedBy: turn, about: start), moved.magnetized)
    }

    // `end` swung onto the nearest multiple of 45 degrees around `start` when it's within the magnet.
    static func magnetized(_ end: CGPoint, from start: CGPoint) -> (point: CGPoint, magnetized: Bool) {
        let length = start.distance(to: end)
        guard length >= 1 else { return (end, false) }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let nearest = (angle / (.pi / 4)).rounded() * (.pi / 4)
        guard abs(angle - nearest) <= magnet else { return (end, false) }
        return (CGPoint(x: start.x + cos(nearest) * length, y: start.y + sin(nearest) * length), true)
    }
}
