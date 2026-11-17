import CoreGraphics
import PencilKit
import Testing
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

    @Test func nothingBeforeTheEqualsIsNoProblem() {
        let lone = line("=", at: CGPoint(x: 400, y: 300))
        let farAway = records(InkGestureSynthesizer.handwriting("12", origin: CGPoint(x: 60, y: 300), style: style))
        #expect(MathRegion.region(leftOf: bounds(lone.equals), equalsStrokes: lone.equals, in: farAway + lone.all) == nil)
    }
}

private final class MathFixtureMarker {}
