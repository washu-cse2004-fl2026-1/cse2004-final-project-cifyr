import PencilKit
import Testing
import UIKit
@testable import Etch

// The writer's handwritten list from the iPad, 2026-11-17: each reported gesture problem, reproduced with synthesized
// strokes at the sizes and speeds the Pencil writes them.

// "|| not always working": two bars should cycle to the next pen however a hand draws them.
@MainActor
struct ColorBarVariantTests {
    struct Bars: Sendable, CustomTestStringConvertible {
        var name: String
        var heights: (CGFloat, CGFloat) = (60, 60)
        // How far the second bar's top sits below the first's.
        var drop: CGFloat = 0
        // Degrees each bar leans right at the top, as slanted handwriting does.
        var slants: (CGFloat, CGFloat) = (0, 0)
        var spacing: CGFloat = 24
        var testDescription: String { name }
    }

    static func bar(x: CGFloat, top: CGFloat, height: CGFloat, slant: CGFloat = 0, start: Date) -> PKStroke {
        let lean = height * tan(slant * .pi / 180)
        return InkGestureSynthesizer.line(from: CGPoint(x: x + lean / 2, y: top), to: CGPoint(x: x - lean / 2, y: top + height), start: start)
    }

    static func pair(_ bars: Bars, x: CGFloat = 400, top: CGFloat = 600, gap: TimeInterval = 0.3, start: Date = Date()) -> [PKStroke] {
        let first = bar(x: x, top: top, height: bars.heights.0, slant: bars.slants.0, start: start)
        let firstDuration = first.path.last?.timeOffset ?? 0
        let second = bar(x: x + bars.spacing, top: top + bars.drop, height: bars.heights.1, slant: bars.slants.1,
                         start: start.addingTimeInterval(firstDuration + gap))
        return [first, second]
    }

    nonisolated static let shapes: [Bars] = [
        Bars(name: "upright"),
        Bars(name: "second shorter", heights: (60, 38)),
        Bars(name: "second shorter and lower", heights: (60, 40), drop: 18),
        Bars(name: "first shorter", heights: (36, 58), drop: -10),
        Bars(name: "short bars", heights: (30, 32)),
        Bars(name: "slant 10", slants: (10, 10)),
        Bars(name: "slant 15", slants: (15, 15)),
        Bars(name: "slant 20", slants: (20, 20)),
        Bars(name: "slants 12 and 19", slants: (12, 19)),
        Bars(name: "spacing 10", spacing: 10),
        Bars(name: "spacing 30 on 40 pt bars", heights: (40, 40), spacing: 30),
        Bars(name: "spacing 40 on 40 pt bars", heights: (40, 42), spacing: 40),
        Bars(name: "spacing 40 on 60 pt bars", spacing: 40)
    ]

    @Test(arguments: shapes)
    func barsOfferTheNextColor(_ bars: Bars) async throws {
        let harness = GestureHarness()
        harness.pencil(Self.pair(bars))
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
    }

    // On ruled paper the bars sit between the rules (54 pt apart), a little after the line's last word.
    @Test(arguments: [24.0, 36.0])
    func barsBesideWritingOnRuledPaperOfferTheNextColor(clearance: Double) async throws {
        let harness = GestureHarness()
        harness.paper = .ruled
        let word = InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 640))
        harness.pencil(word)
        harness.pencil(InkGestureSynthesizer.handwriting("above", origin: CGPoint(x: 120, y: 586)))
        harness.session.flushDeferred()
        let x = InkGestureSynthesizer.bounds(of: word).maxX + CGFloat(clearance)
        harness.pencil(Self.pair(Bars(name: "ruled", heights: (40, 40), spacing: 22), x: x, top: 604))
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
    }

    // The second bar can come up to 0.6 s after the first lifts; the flush waits while the Pencil is down drawing it.
    @Test(arguments: [0.1, 0.3, 0.45, 0.6])
    func secondBarAfterAPauseStillCounts(gap: Double) async throws {
        let harness = GestureHarness()
        var drawing = false
        harness.session.environment.isInkInFlight = { drawing }
        let strokes = Self.pair(Bars(name: "timed"), gap: gap)
        harness.pencil([strokes[0]])
        try await Task.sleep(for: .seconds(gap))
        drawing = true
        try await Task.sleep(for: .milliseconds(150))
        drawing = false
        harness.pencil([strokes[1]])
        for _ in 0..<80 where harness.session.proposal == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
    }

    // "||" still shows quickly once both bars are down: the longer wait is only for the second bar.
    @Test func twoBarsStillShowQuickly() async throws {
        let harness = GestureHarness()
        harness.pencil(Self.pair(Bars(name: "quick"), gap: 0.2))
        let asked = ContinuousClock.now
        for _ in 0..<60 where harness.session.proposal == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
        #expect(ContinuousClock.now - asked < .milliseconds(700))
    }

    @Test func thirdBarSoonAfterStepsBack() async throws {
        let harness = GestureHarness()
        let start = Date()
        let bars = Self.pair(Bars(name: "three"), start: start)
        harness.pencil(bars)
        try await Task.sleep(for: .milliseconds(200))
        harness.pencil([Self.bar(x: 448, top: 600, height: 60, start: start.addingTimeInterval(1))])
        for _ in 0..<80 where harness.session.proposal == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(harness.session.proposal?.proposal.kind == .previousColor)
    }

    // Words whose letters are bare stems, written slanted and quick, and capitals made of bars.
    @Test(arguments: ["will", "hill", "tall", "ill", "Hill", "HI", "11", "HH"])
    func stemsInWritingAreNotBars(_ text: String) async throws {
        for style in [InkGestureSynthesizer.Style.quick, InkGestureSynthesizer.Style(slant: 0.32, letterSpacing: 0.5, seed: 3), .small] {
            let harness = GestureHarness()
            let word = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 200, y: 400), style: style)
            for stroke in word {
                harness.pencil([stroke])
                #expect(harness.session.proposal == nil, "\(text) at xHeight \(style.xHeight) slant \(style.slant)")
            }
            harness.session.flushDeferred()
            #expect(harness.session.proposal == nil, "\(text) at xHeight \(style.xHeight) slant \(style.slant)")
            #expect(harness.drawing.strokes.count == word.count)
        }
    }

    // "/\" and "\/" lean apart; only bars that lean together are "||".
    @Test func barsLeaningApartAreNotColorBars() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([
            Self.bar(x: 400, top: 600, height: 60, slant: 18, start: start),
            Self.bar(x: 424, top: 600, height: 60, slant: -18, start: start.addingTimeInterval(0.4))
        ])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 2)
    }
}

// "Tap for menu a bit slow": the drawn line offers the menu as soon as the Pencil is clearly done with it.
@MainActor
struct MenuLineSpeedTests {
    @Test func menuLineIsOfferedQuickly() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        let drawn = ContinuousClock.now
        for _ in 0..<100 where harness.session.proposal == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
        #expect(ContinuousClock.now - drawn < .milliseconds(500), "offered after \(ContinuousClock.now - drawn)")
    }

    @Test func tapOnTheOfferedLineOpensTheMenuAtOnce() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        harness.session.flushDeferred()
        let tapped = ContinuousClock.now
        await harness.tapProposal()
        #expect(harness.session.menu != nil)
        #expect(ContinuousClock.now - tapped < .milliseconds(50))
    }

    // Offering the menu sooner mustn't lose the tool dial drawn line first: a circle drawn over the waiting line.
    @Test func circleDrawnOverAWaitingMenuLineIsADial() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 400, y: 700), to: CGPoint(x: 580, y: 701), start: start)])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 490, y: 700, width: 0, height: 0), padding: 50, gapFraction: 0.02, start: start.addingTimeInterval(0.8))])
        #expect(harness.session.proposal?.proposal.kind == .semantic(.tool(.pen)))
        #expect(harness.drawing.strokes.isEmpty, "both strokes show as the dial's dashes")
    }
}

// "Lines delete after release - shouldn't count as loop".
@MainActor
struct PlainLinesStayInkTests {
    private func word(_ harness: GestureHarness) -> CGRect {
        let strokes = InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 200, y: 400))
        harness.pencil(strokes)
        harness.session.flushDeferred()
        return InkGestureSynthesizer.bounds(of: strokes)
    }

    // A dome drawn over a word, then the line under it: a diagram, not a loop.
    @Test func lineClosingAnArchOverAWordStaysInk() async throws {
        let harness = GestureHarness()
        let box = word(harness).insetBy(dx: -20, dy: -20)
        let count = harness.drawing.strokes.count
        let start = Date()
        let dome = (0...24).map { index -> CGPoint in
            let angle = CGFloat.pi + CGFloat.pi * CGFloat(index) / 24
            return CGPoint(x: box.midX + cos(angle) * box.width / 2, y: box.maxY + sin(angle) * box.height)
        }
        harness.pencil([InkGestureSynthesizer.polyline(dome, start: start)])
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: box.maxX + 2, y: box.maxY + 2), to: CGPoint(x: box.minX - 2, y: box.maxY), start: start.addingTimeInterval(0.6))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == count + 2)
    }

    // A slanted straight line beside a word was taken for half a loop, so the stroke after it could close one.
    @Test func slantedLineThenACurveStaysInk() async throws {
        let harness = GestureHarness()
        let box = word(harness).insetBy(dx: -24, dy: -24)
        let count = harness.drawing.strokes.count
        let start = Date()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: box.minX, y: box.maxY), to: CGPoint(x: box.minX + 40, y: box.minY), start: start)])
        let curve = (0...24).map { index -> CGPoint in
            let angle = -CGFloat.pi / 2 + CGFloat.pi * CGFloat(index) / 24
            return CGPoint(x: box.minX + 40 + cos(angle) * (box.width - 40), y: box.midY + sin(angle) * box.height / 2)
        }
        harness.pencil([InkGestureSynthesizer.polyline(curve, start: start.addingTimeInterval(0.6))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == count + 2)
    }

    @Test func longLineStaysInkAfterThePencilLifts() async throws {
        let harness = GestureHarness()
        let box = word(harness)
        let count = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: box.minX - 30, y: box.maxY + 60), to: CGPoint(x: box.maxX + 140, y: box.minY - 40))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == count + 1)
    }
}
