import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct ShapeFillTests {
    private let square = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])

    private func outlineStroke(_ shape: InkShape) -> PKStroke {
        let template = InkGestureSynthesizer.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 50, y: 0))
        return InkGestureSession.stroke(for: shape, like: template)
    }

    @Test func aFillTintsInsideTheOutlineAndNothingOutside() throws {
        let outline = outlineStroke(square)
        let fill = ShapeFill.stroke(inside: try #require(ShapeFill.outline(of: outline)), ink: .blue)
        let image = try #require(PKDrawing(strokes: [fill]).image(from: CGRect(x: 0, y: 0, width: 400, height: 400), scale: 1).cgImage)
        let middle = pixel(of: image, x: 200, y: 200), nearCorner = pixel(of: image, x: 115, y: 115)
        #expect(middle[3] > 40 && middle[2] > middle[0], "a blue tint inside: \(middle)")
        #expect(abs(Int(middle[3]) - Int(nearCorner[3])) <= 4, "even all the way across: \(middle) \(nearCorner)")
        #expect(pixel(of: image, x: 320, y: 200)[3] == 0, "clipped to the outline")
        #expect(pixel(of: image, x: 60, y: 60)[3] == 0)
    }

    @Test func aFillIsRecognizedAndPairsWithItsOutline() throws {
        let outline = outlineStroke(square)
        let fill = ShapeFill.stroke(inside: try #require(ShapeFill.outline(of: outline)), ink: .red)
        let writing = InkGestureSynthesizer.line(from: CGPoint(x: 400, y: 400), to: CGPoint(x: 480, y: 400))
        #expect(ShapeFill.isFill(fill) && !ShapeFill.isFill(outline) && !ShapeFill.isFill(writing))
        #expect(ShapeFill.outline(of: writing) == nil, "an open line has nothing to fill")
        #expect(ShapeFill.ink(of: fill) == .red)
        let strokes = [writing, fill, outline]
        #expect(ShapeFill.partners(of: [outline.id], in: strokes) == [outline.id, fill.id])
        #expect(ShapeFill.partners(of: [fill.id], in: strokes) == [outline.id, fill.id])
        #expect(ShapeFill.partners(of: [writing.id], in: strokes) == [writing.id])
    }

    @Test func aFillStaysPairedAfterBothAreTurnedTogether() throws {
        var outline = outlineStroke(square)
        var fill = ShapeFill.stroke(inside: try #require(ShapeFill.outline(of: outline)), ink: .blue)
        let turn = CGAffineTransform(translationX: 200, y: 200).rotated(by: 0.6).translatedBy(x: -200, y: -200)
        outline.transform = outline.transform.concatenating(turn)
        fill.transform = fill.transform.concatenating(turn)
        #expect(ShapeFill.fill(of: outline, among: [outline, fill])?.id == fill.id)
    }

    @Test func aFillSurvivesSaving() throws {
        let outline = outlineStroke(square)
        let fill = ShapeFill.stroke(inside: try #require(ShapeFill.outline(of: outline)), ink: .blue)
        let loaded = try PKDrawing(data: PKDrawing(strokes: [fill, outline]).dataRepresentation())
        let restored = try #require(loaded.strokes.first)
        #expect(ShapeFill.isFill(restored))
        #expect(ShapeFill.fill(of: loaded.strokes[1], among: loaded.strokes) != nil)
    }
}

@MainActor
struct ShapeFillSessionTests {
    private let square = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])

    private func harnessWithSquare(writingInside: Bool = false) async -> (GestureHarness, PKStroke, PKStroke?) {
        let harness = GestureHarness()
        let outline = InkGestureSession.stroke(for: square, like: InkGestureSynthesizer.line(from: .zero, to: CGPoint(x: 50, y: 0)))
        let writing = writingInside ? InkGestureSynthesizer.line(from: CGPoint(x: 150, y: 200), to: CGPoint(x: 250, y: 200)) : nil
        harness.drawing = PKDrawing(strokes: [writing, outline].compactMap { $0 })
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 120, y: 280))
        return (harness, outline, writing)
    }

    @Test func aTappedShapeFillsAndUndoes() async throws {
        let (harness, outline, _) = await harnessWithSquare()
        #expect(harness.session.selection?.strokeIDs == [outline.id])
        let target = try #require(harness.session.fillableSelection)
        #expect(target.outline == outline.id && target.ink == nil)

        harness.session.fillSelection(with: .blue)
        let fill = try #require(harness.drawing.strokes.first(where: ShapeFill.isFill))
        #expect(ShapeFill.ink(of: fill) == .blue)
        #expect(harness.drawing.strokes.firstIndex { $0.id == fill.id }! < harness.drawing.strokes.firstIndex { $0.id == outline.id }!, "the tint sits under the outline")
        #expect(harness.session.selection?.strokeIDs == [outline.id, fill.id], "the fill is selected with its shape")
        #expect(harness.session.fillableSelection?.ink == .blue)

        harness.history.undo()
        #expect(!harness.drawing.strokes.contains(where: ShapeFill.isFill))
        harness.history.redo()
        #expect(harness.drawing.strokes.contains(where: ShapeFill.isFill))
    }

    @Test func anotherInkRecolorsAndTheSameInkClears() async throws {
        let (harness, _, _) = await harnessWithSquare()
        harness.session.fillSelection(with: .blue)
        harness.session.fillSelection(with: .red)
        let fills = harness.drawing.strokes.filter(ShapeFill.isFill)
        #expect(fills.count == 1 && ShapeFill.ink(of: fills[0]) == .red, "one fill, now red")
        harness.session.fillSelection(with: .red)
        #expect(!harness.drawing.strokes.contains(where: ShapeFill.isFill), "tapping its own ink clears it")
        #expect(harness.session.fillableSelection?.ink == nil)
    }

    @Test func theFillGoesUnderWritingInsideTheShape() async throws {
        let (harness, _, writing) = await harnessWithSquare(writingInside: true)
        let writingID = try #require(writing?.id)
        harness.session.endSelection()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 120, y: 280))
        harness.session.fillSelection(with: .black)
        let order = harness.drawing.strokes.map(\.id)
        let fill = try #require(harness.drawing.strokes.first(where: ShapeFill.isFill))
        #expect(order.firstIndex(of: fill.id)! < order.firstIndex(of: writingID)!, "writing stays on top of the tint")
    }

    @Test func aFilledShapeMovesWithItsFill() async throws {
        let (harness, outline, _) = await harnessWithSquare()
        harness.session.fillSelection(with: .blue)
        harness.session.endSelection()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 200, y: 200))
        #expect(harness.session.selection?.strokeIDs.count == 2, "tapping inside picks the shape and its fill")
        harness.session.moveSelection(by: CGPoint(x: 80, y: 40), finished: true)
        let moved = try #require(harness.drawing.strokes.first { !ShapeFill.isFill($0) })
        let fill = try #require(ShapeFill.fill(of: moved, among: harness.drawing.strokes))
        #expect(abs(ShapeFill.area(of: fill).minX - 180) < 1 && abs(ShapeFill.area(of: fill).minY - 140) < 1)
    }

    @Test func onlyOneClosedShapeCanBeFilled() async {
        let harness = GestureHarness()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 100))
        harness.drawing = PKDrawing(strokes: [line])
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 250, y: 100))
        #expect(harness.session.selection != nil)
        #expect(harness.session.fillableSelection == nil, "a line has no inside")
    }
}

private func pixel(of image: CGImage, x: Int, y: Int) -> [UInt8] {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return pixel
}
