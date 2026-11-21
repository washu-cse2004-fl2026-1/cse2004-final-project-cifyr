import PencilKit
import Testing
@testable import Etch

// Rough strokes as a hand draws them: corners joined by straight runs with a little tremor, sampled every 3 points.
private func rough(_ corners: [CGPoint], tremor: CGFloat = 2.5) -> [CGPoint] {
    var points: [CGPoint] = []
    for (a, b) in zip(corners, corners.dropFirst()) {
        let steps = max(1, Int(a.distance(to: b) / 3))
        for step in 0..<steps {
            let t = CGFloat(step) / CGFloat(steps)
            let jitter = sin(CGFloat(points.count) * 0.9) * tremor
            points.append(CGPoint(x: a.x + (b.x - a.x) * t + jitter, y: a.y + (b.y - a.y) * t - jitter * 0.6))
        }
    }
    return points + [corners[corners.count - 1]]
}

private func turned(_ points: [CGPoint], by degrees: CGFloat, about pivot: CGPoint) -> [CGPoint] {
    let angle = degrees * .pi / 180
    return points.map { point in
        let dx = point.x - pivot.x, dy = point.y - pivot.y
        return CGPoint(x: pivot.x + dx * cos(angle) - dy * sin(angle), y: pivot.y + dx * sin(angle) + dy * cos(angle))
    }
}

// Same kind of shape with its handles within a twentieth of a point: PencilKit keeps points at float precision.
private func same(_ read: InkShape?, _ shape: InkShape) -> Bool {
    guard let read, read.name == shape.name, read.handles.count == shape.handles.count else { return false }
    return zip(read.handles, shape.handles).allSatisfy { $0.distance(to: $1) < 0.05 }
}

private func degrees(from a: CGPoint, to b: CGPoint) -> CGFloat {
    atan2(b.y - a.y, b.x - a.x) * 180 / .pi
}

private func interiorDegrees(_ corners: [CGPoint], at index: Int) -> CGFloat {
    let count = corners.count
    let p = corners[index], a = corners[(index + count - 1) % count], b = corners[(index + 1) % count]
    let u = CGPoint(x: a.x - p.x, y: a.y - p.y), v = CGPoint(x: b.x - p.x, y: b.y - p.y)
    return acos((u.x * v.x + u.y * v.y) / (hypot(u.x, u.y) * hypot(v.x, v.y))) * 180 / .pi
}

@MainActor
struct InkShapeRecognitionTests {
    @Test func aTiltedRectangleKeepsItsTilt() throws {
        let box = [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 200), CGPoint(x: 400, y: 320), CGPoint(x: 200, y: 320), CGPoint(x: 202, y: 204)]
        let points = rough(turned(box, by: 25, about: CGPoint(x: 300, y: 260)))
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        #expect(corners.count == 4)
        #expect(InkShape.isRectangle(corners), "square corners: \(corners)")
        let tilts = corners.indices.map { degrees(from: corners[$0], to: corners[($0 + 1) % 4]) }
        let folded = tilts.map { ($0 + 360).truncatingRemainder(dividingBy: 90) }
        #expect(folded.allSatisfy { abs($0 - 25) < 3 }, "turned 25 degrees: \(tilts)")
    }

    @Test func aRectangleTiltedAFewDegreesSettlesLevel() throws {
        let box = [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 200), CGPoint(x: 400, y: 320), CGPoint(x: 200, y: 320), CGPoint(x: 202, y: 204)]
        let points = rough(turned(box, by: 6, about: CGPoint(x: 300, y: 260)))
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        #expect(Set(corners.map { Int($0.x.rounded()) }).count == 2 && Set(corners.map { Int($0.y.rounded()) }).count == 2, "\(corners)")
    }

    @Test func aTiltedSquareStaysSquare() throws {
        let box = [CGPoint(x: 200, y: 200), CGPoint(x: 330, y: 200), CGPoint(x: 330, y: 324), CGPoint(x: 200, y: 324), CGPoint(x: 202, y: 204)]
        let points = rough(turned(box, by: 30, about: CGPoint(x: 265, y: 262)))
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        let sides = corners.indices.map { corners[$0].distance(to: corners[($0 + 1) % 4]) }
        #expect(InkShape.isRectangle(corners))
        #expect(sides.max()! - sides.min()! < 0.01, "near equal sides were meant equal: \(sides)")
    }

    @Test func aTiltedOvalKeepsItsTilt() throws {
        let points = (0...90).map { index -> CGPoint in
            let t = CGFloat(index) / 90 * 2 * .pi * 1.02
            let x = cos(t) * 110 * (1 + sin(t * 3) * 0.02), y = sin(t) * 55
            let angle: CGFloat = 35 * .pi / 180
            return CGPoint(x: 300 + x * cos(angle) - y * sin(angle), y: 300 + x * sin(angle) + y * cos(angle))
        }
        guard case .ellipse(let center, let rx, let ry, let rotation) = try #require(InkShapeRecognizer.shape(for: points)) else {
            Issue.record("not an ellipse"); return
        }
        let tilt = (rotation * 180 / .pi + 360).truncatingRemainder(dividingBy: 180)
        #expect(abs(tilt - 35) < 4, "tilt \(tilt)")
        #expect(abs(rx - 110) < 8 && abs(ry - 55) < 8, "radii \(rx) \(ry)")
        #expect(center.distance(to: CGPoint(x: 300, y: 300)) < 6)
    }

    @Test func aRoughRightTriangleGetsASquareCorner() throws {
        let points = rough([CGPoint(x: 100, y: 100), CGPoint(x: 104, y: 262), CGPoint(x: 252, y: 254), CGPoint(x: 102, y: 104)])
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        #expect(corners.count == 3)
        let angles = corners.indices.map { interiorDegrees(corners, at: $0) }
        #expect(angles.contains { abs($0 - 90) < 0.05 }, "one square corner: \(angles)")
        // Its legs settle level and upright too.
        let level = corners.indices.contains { abs(corners[$0].y - corners[($0 + 1) % 3].y) < 0.05 }
        #expect(level, "\(corners)")
    }

    @Test func nearlyEqualSidesMakeAnEquilateralTriangle() throws {
        let points = rough([CGPoint(x: 200, y: 100), CGPoint(x: 290, y: 258), CGPoint(x: 106, y: 252), CGPoint(x: 198, y: 104)])
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        let sides = corners.indices.map { corners[$0].distance(to: corners[($0 + 1) % 3]) }
        #expect(sides.max()! - sides.min()! < 0.01, "\(sides)")
    }

    @Test func twoNearlyEqualSidesMakeAnIsoscelesTriangle() throws {
        let points = rough([CGPoint(x: 210, y: 60), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 296), CGPoint(x: 208, y: 64)])
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        let sides = corners.indices.map { corners[$0].distance(to: corners[($0 + 1) % 3]) }.sorted()
        #expect(abs(sides[1] - sides[2]) < 0.01, "two equal legs: \(sides)")
        #expect(sides[0] < sides[1] * 0.9, "the base stays shorter")
    }

    @Test func aScaleneTriangleKeepsItsCorners() throws {
        let points = rough([CGPoint(x: 100, y: 100), CGPoint(x: 380, y: 160), CGPoint(x: 180, y: 300), CGPoint(x: 102, y: 104)])
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        let sides = corners.indices.map { corners[$0].distance(to: corners[($0 + 1) % 3]) }.sorted()
        #expect(sides[2] - sides[0] > 40, "\(sides)")
    }

    @Test func aParallelogramGetsParallelSides() throws {
        let points = rough([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 104), CGPoint(x: 362, y: 230), CGPoint(x: 160, y: 226), CGPoint(x: 102, y: 104)])
        guard case .polygon(let c) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        #expect(c.count == 4)
        #expect(abs((c[1].x - c[0].x) - (c[2].x - c[3].x)) < 0.01 && abs((c[1].y - c[0].y) - (c[2].y - c[3].y)) < 0.01, "\(c)")
        #expect(!InkShape.isRectangle(c))
    }

    @Test func aDrawnArrowBecomesACleanArrow() throws {
        let stroke = InkGestureSynthesizer.arrow(from: CGPoint(x: 100, y: 300), to: CGPoint(x: 400, y: 306))
        let shape = try #require(InkShapeRecognizer.shape(for: InkGestureSession.finePoints(of: stroke)))
        guard case .arrow(let tail, let tip, let head) = shape else { Issue.record("got \(shape)"); return }
        #expect(tail.distance(to: CGPoint(x: 100, y: 300)) < 4)
        #expect(abs(tip.y - tail.y) < 0.01, "a nearly level shaft settles level")
        #expect(head > 30 && head < 140, "head \(head)")
        #expect(shape.name == "arrow")
    }

    @Test func aShaftWithOneBarbIsAnArrow() throws {
        let points = rough([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 220), CGPoint(x: 252, y: 222)], tremor: 1)
        guard case .arrow(let tail, let tip, _) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not an arrow"); return }
        #expect(tail.distance(to: CGPoint(x: 100, y: 100)) < 3)
        #expect(tip.distance(to: CGPoint(x: 300, y: 220)) < 6)
    }

    @Test func anOpenAngleStaysAnAngle() throws {
        let points = rough([CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 120), CGPoint(x: 300, y: 300)], tremor: 1)
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .polyline(let corners) = shape else { Issue.record("got \(shape)"); return }
        #expect(corners.count == 3)
    }

    @Test func aPolylineTurnNearASquareBecomesSquare() throws {
        // Legs at 20 and 107 degrees: an 87 degree turn, off the 45 degree magnet.
        let a = CGPoint(x: 100, y: 100)
        let b = CGPoint(x: a.x + cos(20 * .pi / 180) * 200, y: a.y + sin(20 * .pi / 180) * 200)
        let c = CGPoint(x: b.x + cos(107 * .pi / 180) * 160, y: b.y + sin(107 * .pi / 180) * 160)
        guard case .polyline(let corners) = try #require(InkShapeRecognizer.shape(for: rough([a, b, c], tremor: 1))) else {
            Issue.record("not a polyline"); return
        }
        #expect(abs(interiorDegrees(corners, at: 1) - 90) < 0.05, "\(corners)")
    }

    @Test func fourLegsMakeAPolyline() throws {
        let points = rough([CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 250), CGPoint(x: 330, y: 110), CGPoint(x: 450, y: 260), CGPoint(x: 560, y: 120)], tremor: 1)
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .polyline(let corners) = shape else { Issue.record("got \(shape)"); return }
        #expect(corners.count == 5)
        #expect(shape.name == "polyline")
    }
}

@MainActor
struct InkShapeRecoveryTests {
    nonisolated private static let shapes: [InkShape] = [
        .line(CGPoint(x: 100, y: 100), CGPoint(x: 320, y: 180)),
        .arrow(tail: CGPoint(x: 100, y: 300), tip: CGPoint(x: 360, y: 300), head: 30),
        .polyline([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 220), CGPoint(x: 320, y: 90)]),
        .polygon([CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 140), CGPoint(x: 120, y: 260)]),
        .polygon(turned([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)], by: 20, about: CGPoint(x: 200, y: 150))),
        .ellipse(center: CGPoint(x: 300, y: 300), radiusX: 120, radiusY: 60, rotation: 0.6),
        .ellipse(center: CGPoint(x: 300, y: 300), radiusX: 70, radiusY: 70, rotation: 0)
    ]

    @Test(arguments: shapes.indices)
    func aCleanShapeReadsBackFromItsStroke(index: Int) throws {
        let shape = Self.shapes[index]
        let stroke = InkGestureSession.stroke(for: shape, ink: PKInk(.pen, color: .black), width: 3)
        let read = try #require(InkGestureSession.cleanShape(of: stroke), "\(shape.name) reads back")
        #expect(read.name == shape.name)
        #expect(zip(read.handles, shape.handles).allSatisfy { $0.distance(to: $1) < 0.05 }, "\(read) vs \(shape)")
    }

    @Test func aMovedShapeReadsBackWhereItWasMoved() throws {
        let stroke = InkGestureSession.stroke(for: Self.shapes[4], ink: PKInk(.pen, color: .black), width: 3)
        let moved = InkGestureSession.copy(stroke, translatedBy: CGPoint(x: 40, y: -25))
        let read = try #require(InkGestureSession.cleanShape(of: moved))
        #expect(zip(read.handles, Self.shapes[4].handles).allSatisfy { abs($0.x - $1.x - 40) < 0.05 && abs($0.y - $1.y + 25) < 0.05 })
    }

    @Test func aPinchedOvalStillReadsBack() throws {
        let stroke = InkGestureSession.stroke(for: Self.shapes[5], ink: PKInk(.pen, color: .black), width: 3)
        let pinched = InkGestureSession.reshaped(stroke, by: CGAffineTransform(scaleX: 1.6, y: 1.6).rotated(by: 0.3))
        guard case .ellipse(_, let rx, let ry, _) = try #require(InkGestureSession.cleanShape(of: pinched)) else { Issue.record("not an ellipse"); return }
        #expect(abs(rx - 192) < 0.1 && abs(ry - 96) < 0.1, "\(rx) \(ry)")
    }

    @Test func handwritingIsNoCleanShape() {
        for stroke in InkGestureSynthesizer.handwriting("shape", origin: CGPoint(x: 100, y: 200)) {
            #expect(InkGestureSession.cleanShape(of: stroke) == nil)
        }
        #expect(InkGestureSession.cleanShape(of: InkGestureSynthesizer.polyline([CGPoint(x: 10, y: 10), CGPoint(x: 200, y: 14), CGPoint(x: 190, y: 200)])) == nil)
        #expect(InkGestureSession.cleanShape(of: InkGestureSynthesizer.loop(around: CGRect(x: 100, y: 100, width: 200, height: 80))) == nil)
    }
}

struct InkShapeHandleTests {
    @Test func aLineEndSwingsAboutTheOtherEndAndSettlesLevel() {
        let line = InkShape.line(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100))
        let free = line.movingHandle(1, to: CGPoint(x: 260, y: 220))
        #expect(free.shape == .line(CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 220)))
        #expect(!free.magnetized)
        let level = line.movingHandle(0, to: CGPoint(x: 40, y: 104))
        guard case .line(let start, let end) = level.shape else { Issue.record("not a line"); return }
        #expect(level.magnetized && abs(start.y - 100) < 0.001 && end == CGPoint(x: 300, y: 100))
    }

    @Test func anArrowsTipMovesAndItsHeadFollows() {
        let arrow = InkShape.arrow(tail: CGPoint(x: 100, y: 100), tip: CGPoint(x: 300, y: 100), head: 24)
        guard case .arrow(let tail, let tip, let head) = arrow.movingHandle(1, to: CGPoint(x: 200, y: 300)).shape else { Issue.record("not an arrow"); return }
        #expect(tail == CGPoint(x: 100, y: 100) && tip == CGPoint(x: 200, y: 300) && head == 24)
    }

    @Test func aRectangleCornerResizesItWithTheOppositeCornerPinned() {
        let corners = turned([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)], by: 30, about: .zero)
        let rectangle = InkShape.polygon(corners)
        let target = turned([CGPoint(x: 380, y: 260)], by: 30, about: .zero)[0]
        guard case .polygon(let resized) = rectangle.movingHandle(2, to: target).shape else { Issue.record("not a polygon"); return }
        #expect(InkShape.isRectangle(resized), "still a rectangle: \(resized)")
        #expect(resized[0].distance(to: corners[0]) < 0.001, "the opposite corner stays")
        #expect(resized[2].distance(to: target) < 0.001)
        let sides = (0..<4).map { resized[$0].distance(to: resized[($0 + 1) % 4]) }
        #expect(abs(sides[0] - 280) < 0.01 && abs(sides[1] - 160) < 0.01, "\(sides)")
    }

    @Test func aRectangleDraggedNearSquareBecomesSquare() {
        let rectangle = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)])
        let moved = rectangle.movingHandle(2, to: CGPoint(x: 296, y: 290))
        guard case .polygon(let square) = moved.shape else { Issue.record("not a polygon"); return }
        #expect(moved.magnetized)
        #expect(abs(square[1].distance(to: square[0]) - square[2].distance(to: square[1])) < 0.001, "\(square)")
    }

    @Test func anOvalsAxisEndStretchesItAndSettlesRound() {
        let oval = InkShape.ellipse(center: CGPoint(x: 200, y: 200), radiusX: 100, radiusY: 50, rotation: 0)
        guard case .ellipse(let center, let rx, let ry, _) = oval.movingHandle(0, to: CGPoint(x: 340, y: 230)).shape else { Issue.record("not an ellipse"); return }
        #expect(abs(rx - 120) < 0.001 && ry == 50, "the far end stays at x 100: \(center) \(rx)")
        #expect(abs(center.x - 220) < 0.001 && center.y == 200)
        let round = oval.movingHandle(0, to: CGPoint(x: 202, y: 200))
        guard case .ellipse(_, let rx2, let ry2, _) = round.shape else { Issue.record("not an ellipse"); return }
        #expect(round.magnetized && rx2 == ry2 && round.shape.name == "circle")
    }

    @Test func aTriangleCornerGoesWhereItsTaken() {
        let triangle = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 140), CGPoint(x: 120, y: 260)])
        #expect(triangle.movingHandle(1, to: CGPoint(x: 300, y: 90)).shape == .polygon([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 90), CGPoint(x: 120, y: 260)]))
    }
}

@MainActor
struct ShapeEditSessionTests {
    private func heldLine(_ harness: GestureHarness, from start: CGPoint, to end: CGPoint) -> PKStroke? {
        harness.pencil([InkGestureSynthesizer.polyline([start, end], hold: 0.4)])
        return harness.drawing.strokes.last
    }

    @Test func aHeldLineSnapsAndItsEndDragsAsOneUndoStep() throws {
        let harness = GestureHarness()
        let clean = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 306)))
        guard case .line(let start, let end) = try #require(InkGestureSession.cleanShape(of: clean)) else { Issue.record("not a line"); return }
        #expect(abs(start.y - end.y) < 0.01, "nearly level settles level")
        #expect(harness.session.editableShape?.strokeID == clean.id, "the snapped line offers its handles")

        #expect(harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: CGPoint(x: end.x + 3, y: end.y - 2), radius: 12))
        #expect(harness.drawing.strokes.isEmpty, "the line leaves the page while its preview follows the Pencil")
        harness.session.moveShapeHandle(to: CGPoint(x: 420, y: 380))
        #expect(same(harness.session.shapeEdit.preview?.shape, .line(start, CGPoint(x: 420, y: 380))))
        harness.session.endShapeHandleDrag()

        #expect(harness.session.shapeEdit.preview == nil)
        let moved = try #require(harness.drawing.strokes.first)
        #expect(harness.drawing.strokes.count == 1)
        #expect(same(InkGestureSession.cleanShape(of: moved), .line(start, CGPoint(x: 420, y: 380))))
        #expect(moved.ink.color == clean.ink.color && InkGestureSession.typicalWidth(of: moved) == InkGestureSession.typicalWidth(of: clean),
                "the pen's ink and width stay")
        #expect(harness.session.editableShape?.strokeID == moved.id, "it can be dragged again")

        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == [clean.id], "one undo puts the line back as it snapped")
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty)
    }

    // Found in review: the shape left the page for the drag, and a save while dragging (the app sent to the
    // background) wrote the page without it.
    @Test func aShapeBeingReshapedIsStillSaved() throws {
        let harness = GestureHarness()
        let clean = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 306)))
        guard case .line(_, let end) = try #require(InkGestureSession.cleanShape(of: clean)) else { Issue.record("not a line"); return }
        #expect(harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: end, radius: 12))
        harness.session.moveShapeHandle(to: CGPoint(x: 420, y: 380))
        #expect(harness.drawing.strokes.isEmpty)
        #expect(harness.session.persistableDrawing(for: harness.pageID, shown: harness.drawing).strokes.map(\.id) == [clean.id])
        #expect(harness.session.persistableDrawing(for: UUID(), shown: harness.drawing).strokes.isEmpty, "only on its own page")
    }

    @Test func aHeldLevelLineInOpenSpaceStaysALine() throws {
        let harness = GestureHarness()
        let clean = try #require(heldLine(harness, from: CGPoint(x: 150, y: 500), to: CGPoint(x: 560, y: 503)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil, "a held line is a line, not the menu bar")
        #expect(harness.drawing.strokes.map(\.id) == [clean.id])
    }

    @Test func aTouchAwayFromTheHandlesWritesAsUsual() throws {
        let harness = GestureHarness()
        let clean = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 300)))
        #expect(!harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: CGPoint(x: 330, y: 300), radius: 12), "the middle of a line is no handle")
        #expect(!harness.session.beginShapeHandleDrag(pageID: UUID(), at: CGPoint(x: 460, y: 300), radius: 12), "another page has no handles")
        #expect(harness.drawing.strokes.map(\.id) == [clean.id])
    }

    @Test func writingOnEndsTheHandles() throws {
        let harness = GestureHarness()
        _ = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 300)))
        harness.pencil(InkGestureSynthesizer.handwriting("a", origin: CGPoint(x: 200, y: 600)))
        #expect(harness.session.editableShape == nil)
        #expect(!harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: CGPoint(x: 460, y: 300), radius: 12))
    }

    @Test func theHandlesGoAfterAMoment() async throws {
        let harness = GestureHarness()
        harness.session.shapeEditWindow = .milliseconds(60)
        _ = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 300)))
        #expect(harness.session.editableShape != nil)
        try await Task.sleep(for: .milliseconds(250))
        #expect(harness.session.editableShape == nil)
    }

    @Test func aHandleLetGoWhereItStartedChangesNothing() throws {
        let harness = GestureHarness()
        let clean = try #require(heldLine(harness, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 460, y: 300)))
        #expect(harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: CGPoint(x: 460, y: 300), radius: 12))
        harness.session.endShapeHandleDrag()
        #expect(harness.drawing.strokes.map(\.id) == [clean.id])
        #expect(harness.history.newestName == "Write", "no undo step for a drag that went nowhere")
    }

    @Test func aSelectedRectanglesCornerDragsAndTheSelectionFollows() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 398), CGPoint(x: 605, y: 404), CGPoint(x: 599, y: 552), CGPoint(x: 396, y: 546), CGPoint(x: 404, y: 406)
        ], hold: 0.4)])
        harness.session.flushDeferred()
        harness.session.dismissProposal(reason: "test")
        harness.pencil(InkGestureSynthesizer.handwriting("a", origin: CGPoint(x: 100, y: 900)))
        harness.session.flushDeferred()
        #expect(harness.session.editableShape == nil, "writing on took the snap's handles away")

        let rectangle = try #require(harness.drawing.strokes.first)
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 470))
        #expect(harness.session.selection?.strokeIDs == [rectangle.id])
        let target = try #require(harness.session.editableShape)
        #expect(target.isSelected && target.strokeID == rectangle.id, "a selected shape shows its handles")
        guard case .polygon(let corners) = target.shape else { Issue.record("not a polygon"); return }
        let far = corners.indices.max { corners[$0].x + corners[$0].y < corners[$1].x + corners[$1].y }!

        #expect(harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: corners[far], radius: 12))
        harness.session.moveShapeHandle(to: CGPoint(x: corners[far].x + 80, y: corners[far].y + 40))
        harness.session.endShapeHandleDrag()
        let resized = try #require(harness.drawing.strokes.first { $0.id != rectangle.id && InkGestureSession.cleanShape(of: $0) != nil })
        #expect(!harness.drawing.strokes.contains { $0.id == rectangle.id })
        #expect(harness.session.selection?.strokeIDs == [resized.id], "the selection follows the reshaped shape")
        guard case .polygon(let grown) = try #require(InkGestureSession.cleanShape(of: resized)) else { Issue.record("not a polygon"); return }
        #expect(InkShape.isRectangle(grown))
        #expect(abs(grown.bounds.width - (corners.bounds.width + 80)) < 0.5 && abs(grown.bounds.height - (corners.bounds.height + 40)) < 0.5)

        harness.history.undo()
        #expect(harness.drawing.strokes.contains { $0.id == rectangle.id })
    }

    @Test func aFilledShapeKeepsItsFillWhenReshaped() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 398), CGPoint(x: 605, y: 404), CGPoint(x: 599, y: 552), CGPoint(x: 396, y: 546), CGPoint(x: 404, y: 406)
        ], hold: 0.4)])
        harness.session.flushDeferred()
        harness.session.dismissProposal(reason: "test")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 470))
        harness.session.fillSelection(with: .blue)
        #expect(harness.drawing.strokes.count == 2)
        guard case .polygon(let corners) = try #require(harness.session.editableShape?.shape) else { Issue.record("no handles"); return }

        #expect(harness.session.beginShapeHandleDrag(pageID: harness.pageID, at: corners[0], radius: 12))
        #expect(harness.drawing.strokes.isEmpty, "the fill leaves with its outline")
        harness.session.moveShapeHandle(to: CGPoint(x: corners[0].x - 60, y: corners[0].y - 60))
        harness.session.endShapeHandleDrag()
        #expect(harness.drawing.strokes.count == 2)
        let outline = try #require(harness.drawing.strokes.first { !ShapeFill.isFill($0) })
        let fill = try #require(ShapeFill.fill(of: outline, among: harness.drawing.strokes), "the fill follows the new outline")
        #expect(ShapeFill.ink(of: fill) == .blue)
        #expect(harness.drawing.strokes.firstIndex { ShapeFill.isFill($0) }! < harness.drawing.strokes.firstIndex { $0.id == outline.id }!, "the fill stays under")
    }

    @Test func aShapeTheCanvasPlacedOffersHandlesAndStaysAShape() throws {
        let harness = GestureHarness()
        // The canvas snaps live and commits the clean stroke as ordinary ink, then reports it.
        let line = InkGestureSession.stroke(for: .line(CGPoint(x: 150, y: 500), CGPoint(x: 560, y: 500)), ink: PKInk(.pen, color: .black), width: 3)
        harness.pencil([line])
        harness.session.shapePlaced("line", pageID: harness.pageID)
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil, "the placed line isn't offered as the menu")
        #expect(harness.session.editableShape?.strokeID == line.id)
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty, "its writing step was recorded")
    }
    // Found in review: when the placed shape left the page (a loop around ink is taken off as a proposal), the page's
    // last stroke, an older shape, got the handles.
    @Test func aPlacedShapeOffThePageGivesNoOtherShapeHandles() {
        let harness = GestureHarness()
        let older = InkGestureSession.stroke(for: .line(CGPoint(x: 150, y: 500), CGPoint(x: 560, y: 500)), ink: PKInk(.pen, color: .black), width: 3)
        harness.pencil([older])
        harness.session.flushDeferred()
        harness.session.endShapeEdit(reason: "test")
        let placed = InkGestureSession.stroke(for: .line(CGPoint(x: 150, y: 600), CGPoint(x: 560, y: 600)), ink: PKInk(.pen, color: .black), width: 3)
        harness.pencil([placed])
        harness.drawing = PKDrawing(strokes: [older])
        harness.session.shapePlaced("line", pageID: harness.pageID)
        #expect(harness.session.editableShape == nil, "the older line isn't offered handles")
    }
}
