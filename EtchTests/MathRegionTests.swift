import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct MathRegionTests {
    private let style = InkGestureSynthesizer.Style(xHeight: 26)

    private func records(_ strokes: [PKStroke]) -> [InkGestureStrokeRecord] { strokes.map(InkGestureSession.record(for:)) }

    // The written line and its trailing "=" (the last two strokes the synthesizer draws for "=").
    private func line(_ text: String, at origin: CGPoint) -> (all: [InkGestureStrokeRecord], equals: [InkGestureStrokeRecord]) {
        let all = records(InkGestureSynthesizer.handwriting(text, origin: origin, style: style))
        return (all, Array(all.suffix(2)))
    }

    private func bounds(_ strokes: [InkGestureStrokeRecord]) -> CGRect { strokes.reduce(CGRect.null) { $0.union($1.bounds) } }

    @Test func aLineOfWritingBeforeTheEqualsIsTheProblem() throws {
        let written = line("3x+2=", at: CGPoint(x: 100, y: 300))
        let notes = records(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 100, y: 120), style: style))
        let region = try #require(MathRegion.region(leftOf: bounds(written.equals), equalsStrokes: written.equals,
                                                    in: notes + written.all))
        #expect(region.request == .equals)
        #expect(Set(region.problem.map(\.id)) == Set(written.all.dropLast(2).map(\.id)))
        #expect(region.strokes.count == written.all.count, "the = is part of what the reader sees")
    }

    // Found in review: on ruled paper the descenders of the line above hang within half a line of the problem's tops,
    // and "pay by" was read in with "12+30=".
    @Test func theLineAboveOnRuledPaperStaysOut() throws {
        let written = line("12+30=", at: CGPoint(x: 100, y: 300))
        let top = bounds(written.all).minY
        var notes = records(InkGestureSynthesizer.handwriting("pay by", origin: CGPoint(x: 100, y: 240), style: style))
        let lift = bounds(notes).maxY - (top - 10)
        notes = records(InkGestureSynthesizer.handwriting("pay by", origin: CGPoint(x: 100, y: 240 - lift), style: style))
        #expect(abs(top - bounds(notes).maxY - 10) < 1, "the descenders end 10 pt over the digits")
        let region = try #require(MathRegion.region(leftOf: bounds(written.equals), equalsStrokes: written.equals, in: notes + written.all))
        #expect(Set(region.problem.map(\.id)) == Set(written.all.dropLast(2).map(\.id)))
    }

    // The same with the problem's own tall letters reaching up toward the line above.
    @Test func aTallLetterInTheProblemDoesntReachIntoTheLineAbove() throws {
        let written = line("dy+12=", at: CGPoint(x: 100, y: 300))
        let top = bounds(written.all).minY
        var notes = records(InkGestureSynthesizer.handwriting("gray", origin: CGPoint(x: 100, y: 240), style: style))
        let lift = bounds(notes).maxY - (top - 8)
        notes = records(InkGestureSynthesizer.handwriting("gray", origin: CGPoint(x: 100, y: 240 - lift), style: style))
        let region = try #require(MathRegion.region(leftOf: bounds(written.equals), equalsStrokes: written.equals, in: notes + written.all))
        #expect(Set(region.problem.map(\.id)).isDisjoint(with: notes.map(\.id)))
    }

    // Three matrix rows, the middle one on the "=" line, with no brackets drawn.
    @Test func threeMatrixRowsAreOneProblem() throws {
        let rows = ["1 2 3", "4 5 6", "7 8 9"].enumerated().flatMap { index, text in
            records(InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 250 + CGFloat(index) * 50), style: style))
        }
        let equalsLine = line("=", at: CGPoint(x: bounds(rows).maxX + 20, y: 300))
        let region = try #require(MathRegion.region(leftOf: bounds(equalsLine.equals), equalsStrokes: equalsLine.equals,
                                                    in: rows + equalsLine.all))
        #expect(Set(region.problem.map(\.id)) == Set(rows.map(\.id)))
    }

    // An integral sign stands well above and below the line; its limits sit at its top and bottom.
    @Test func anIntegralSignPullsInItsLimits() throws {
        let integrand = line("x+1=", at: CGPoint(x: 180, y: 300))
        let sign = InkGestureSession.record(for: InkGestureSynthesizer.polyline([
            CGPoint(x: 166, y: 252), CGPoint(x: 160, y: 250), CGPoint(x: 155, y: 270),
            CGPoint(x: 150, y: 320), CGPoint(x: 145, y: 336), CGPoint(x: 138, y: 334)
        ]))
        let upper = records(InkGestureSynthesizer.handwriting("2", origin: CGPoint(x: 168, y: 246), style: .init(xHeight: 14)))
        let lower = records(InkGestureSynthesizer.handwriting("0", origin: CGPoint(x: 128, y: 356), style: .init(xHeight: 14)))
        let content = integrand.all + [sign] + upper + lower
        let region = try #require(MathRegion.region(leftOf: bounds(integrand.equals), equalsStrokes: integrand.equals, in: content))
        let ids = Set(region.problem.map(\.id))
        #expect(ids.contains(sign.id))
        #expect(ids.isSuperset(of: upper.map(\.id)) && ids.isSuperset(of: lower.map(\.id)), "both limits are read")
    }

    // A 2x2 matrix product: two rows of numbers stand above and below the "=".
    @Test func matrixRowsAboveAndBelowTheEqualsAreOneProblem() throws {
        let top = records(InkGestureSynthesizer.handwriting("1 2  5 6", origin: CGPoint(x: 100, y: 285), style: style))
        let bottom = records(InkGestureSynthesizer.handwriting("3 4  7 8", origin: CGPoint(x: 100, y: 335), style: style))
        let equalsLine = line("=", at: CGPoint(x: bounds(top + bottom).maxX + 20, y: 312))
        let region = try #require(MathRegion.region(leftOf: bounds(equalsLine.equals), equalsStrokes: equalsLine.equals,
                                                    in: top + bottom + equalsLine.all))
        #expect(Set(region.problem.map(\.id)) == Set((top + bottom).map(\.id)))
    }

    @Test func aLoneVariableBeforeTheEqualsSolvesTheEquationAbove() throws {
        let equation = records(InkGestureSynthesizer.handwriting("2x+3=7", origin: CGPoint(x: 100, y: 300), style: style))
        let older = records(InkGestureSynthesizer.handwriting("old", origin: CGPoint(x: 100, y: 80), style: style))
        let request = line("x=", at: CGPoint(x: 100, y: 360))
        let region = try #require(MathRegion.region(leftOf: bounds(request.equals), equalsStrokes: request.equals,
                                                    in: older + equation + request.all))
        #expect(region.request == .solveFor)
        let ids = Set(region.strokes.map(\.id))
        #expect(ids.isSuperset(of: equation.map(\.id)), "the equation above is read")
        #expect(ids.isDisjoint(with: older.map(\.id)), "notes further up are left out")
    }

    // Written on the iPad: an integral sign with a tiny 0 against its foot and a 1 over it, "14" with a raised 2, then
    // a small "=". A reader once called it "∫ 14a da"; the limits on the page contradict an indefinite reading.
    @Test func realIntegralLimitsAreSeenOnTheDevice() throws {
        let url = try #require(Bundle(for: MathFixtureMarker.self).url(forResource: "ipad-integral-limits", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: url)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        let all = records(strokes)
        let equals = Array(all.suffix(2))
        let region = try #require(MathRegion.region(leftOf: bounds(equals), equalsStrokes: equals, in: Array(all.dropLast(2))))
        #expect(region.problem.count == 7, "sign, both limits, 1, two strokes of 4, and the raised 2: \(region.problem.map { $0.bounds.integral }) line \(MathRegion.lineHeight(for: bounds(equals)))")
        #expect(region.hasIntegralLimits)

        func reading(_ kind: MathReading.Kind) -> MathReading {
            MathReading(readable: true, kind: kind, latex: "", variable: "a", expression: "14a", equation: nil, lower: nil,
                        upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        }
        #expect(MathRegion.conflict(between: reading(.indefiniteIntegral), and: region) != nil)
        #expect(MathRegion.conflict(between: reading(.definiteIntegral), and: region) == nil)
    }

    @Test func anIntegralSignWithoutLimitsHasNone() throws {
        let integrand = line("x+1=", at: CGPoint(x: 180, y: 300))
        let sign = InkGestureSession.record(for: InkGestureSynthesizer.polyline([
            CGPoint(x: 166, y: 262), CGPoint(x: 160, y: 260), CGPoint(x: 155, y: 280),
            CGPoint(x: 150, y: 320), CGPoint(x: 145, y: 330), CGPoint(x: 138, y: 328)
        ]))
        let region = try #require(MathRegion.region(leftOf: bounds(integrand.equals), equalsStrokes: integrand.equals,
                                                    in: integrand.all + [sign]))
        #expect(region.problem.contains { $0.id == sign.id })
        #expect(!region.hasIntegralLimits)
    }

    @Test func xEqualsUnderASystemReadsEveryEquation() throws {
        let system = ["x+y+z=6", "x-y=0", "2x+z=5"].enumerated().flatMap { index, text in
            records(InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 200 + CGFloat(index) * 45), style: style))
        }
        let older = records(InkGestureSynthesizer.handwriting("old", origin: CGPoint(x: 100, y: 40), style: style))
        let request = line("x=", at: CGPoint(x: 100, y: 335))
        let region = try #require(MathRegion.region(leftOf: bounds(request.equals), equalsStrokes: request.equals,
                                                    in: older + system + request.all))
        #expect(region.request == .solveFor)
        let ids = Set(region.strokes.map(\.id))
        #expect(ids.isSuperset(of: system.map(\.id)), "all three equations")
        #expect(ids.isDisjoint(with: older.map(\.id)))
    }

    // The writer's own ∫₀⁴ x² dx, written zoomed in with red ink: the iPad sent it as pressure-shaped red strokes that
    // closed the raised 2 into a blob the model read as 0. The picture redraws every stroke as an even black line.
    @Test func thePictureRedrawsColoredPenInkAsEvenBlackLines() throws {
        let url = try #require(Bundle(for: MathFixtureMarker.self).url(forResource: "ipad-raised-two", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: url)).strokes
        #expect(strokes.contains { $0.ink.color.redness > 0.3 }, "the fixture is the writer's red ink")
        let png = try #require(MathRegion.picture(of: strokes))
        let pixels = try #require(RGBAPixels(png: png))
        #expect(pixels.colored == 0, "only gray levels: \(pixels.colored) colored pixels")
        #expect(pixels.dark > 100, "the ink is drawn: \(pixels.dark) dark pixels of \(pixels.total)")
        let thinned = MathRegion.pictureStrokes(strokes)
        let before = strokes.flatMap { $0.path.map(\.size.width) }.max() ?? 0
        let after = thinned.flatMap { $0.path.map(\.size.width) }.max() ?? 0
        #expect(after < before * 0.8, "thinner than the writer's pen at 1.75x zoom: \(before) -> \(after)")
        #expect(zip(strokes, thinned).allSatisfy { $0.path.count == $1.path.count && $0.transform == $1.transform })
    }

    // Large writing in a pen that's light for its size keeps its width: thinning it made a written 4 read as a 9.
    @Test func writingWithALightPenKeepsItsWidth() {
        let strokes = InkGestureSynthesizer.handwriting("40x67=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 30))
        let widths = strokes.flatMap { $0.path.map(\.size.width) }
        let kept = MathRegion.pictureStrokes(strokes).flatMap { $0.path.map(\.size.width) }
        #expect(widths == kept)
    }

    @Test func nothingBeforeTheEqualsIsNoProblem() {
        let lone = line("=", at: CGPoint(x: 400, y: 300))
        let farAway = records(InkGestureSynthesizer.handwriting("12", origin: CGPoint(x: 60, y: 300), style: style))
        #expect(MathRegion.region(leftOf: bounds(lone.equals), equalsStrokes: lone.equals, in: farAway + lone.all) == nil)
    }
}

private final class MathFixtureMarker {}

private extension UIColor {
    var redness: CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return red - max(green, blue)
    }
}

// Counts of a PNG's pixels: dark (any channel under 128) and colored (channels more than 24 apart).
struct RGBAPixels {
    let dark: Int
    let colored: Int
    let total: Int

    init?(png: Data) {
        guard let image = UIImage(data: png)?.cgImage else { return nil }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var dark = 0, colored = 0
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let channels = bytes[index..<index + 3]
            if channels.contains(where: { $0 < 128 }) { dark += 1 }
            if Int(channels.max()!) - Int(channels.min()!) > 24 { colored += 1 }
        }
        self.dark = dark
        self.colored = colored
        total = width * height
    }
}
