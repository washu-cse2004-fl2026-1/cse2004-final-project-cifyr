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

// "I want to be able to quickly wiggle for like .5 s to erase if fast enough".
@MainActor
struct QuickWiggleEraseTests {
    // `passes` up-and-down passes `amplitude` tall moving right across `width`, drawn in `duration` seconds.
    static func wiggle(at origin: CGPoint, passes: Int, amplitude: CGFloat, width: CGFloat, duration: TimeInterval, start: Date = Date()) -> PKStroke {
        let points = (0...passes).map { index in
            CGPoint(x: origin.x + width * CGFloat(index) / CGFloat(passes), y: origin.y + (index % 2 == 0 ? 0 : amplitude))
        }
        let length = points.pathLength
        return InkGestureSynthesizer.polyline(points, start: start, pointsPerSecond: length / CGFloat(duration))
    }

    private func wordToErase(_ harness: GestureHarness) -> (word: [PKStroke], keep: [PKStroke]) {
        let word = InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600))
        let keep = InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 100, y: 800))
        harness.pencil(word + keep)
        harness.session.flushDeferred()
        return (word, keep)
    }

    @Test(arguments: [6, 7, 8])
    func quickWiggleOverAWordErasesIt(passes: Int) async throws {
        let harness = GestureHarness()
        let (word, keep) = wordToErase(harness)
        let bounds = InkGestureSynthesizer.bounds(of: word)
        harness.pencil([Self.wiggle(at: CGPoint(x: bounds.minX - 4, y: bounds.minY - 6), passes: passes, amplitude: bounds.height + 12, width: bounds.width + 8, duration: 0.5)])
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(keep.map(\.id)), "the word and the wiggle are gone, without a hold")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == word.count + keep.count)
    }

    // The same wiggle drawn slowly is shading; it erases only with the hold.
    @Test func slowWiggleStaysAsShading() async throws {
        let harness = GestureHarness()
        let (word, keep) = wordToErase(harness)
        let bounds = InkGestureSynthesizer.bounds(of: word)
        harness.pencil([Self.wiggle(at: CGPoint(x: bounds.minX - 4, y: bounds.minY - 6), passes: 6, amplitude: bounds.height + 12, width: bounds.width + 8, duration: 1.6)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == word.count + keep.count + 1)
    }

    // Writing quickly right under other writing, with every zigzag letter there is, erases nothing.
    @Test(arguments: ["www", "mmm", "NNN", "minimum", "wow mum"])
    func quickWritingUnderWritingErasesNothing(_ text: String) async throws {
        for pace in [CGFloat(520), 900] {
            let harness = GestureHarness()
            let above = InkGestureSynthesizer.handwriting("the note", origin: CGPoint(x: 100, y: 600))
            harness.pencil(above)
            harness.session.flushDeferred()
            let style = InkGestureSynthesizer.Style(xHeight: 26, slant: 0.2, letterSpacing: 0.2, pointsPerSecond: pace, seed: 5)
            let below = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 104, y: 636), style: style)
            harness.pencil(below)
            harness.session.flushDeferred()
            #expect(harness.drawing.strokes.count == above.count + below.count, "\(text) at \(pace) pt/s")
        }
    }

    // Cursive humps written fast across the end of a word ("mum" running into the last letter).
    @Test func fastCursiveAcrossAWordEndErasesNothing() async throws {
        let harness = GestureHarness()
        let earlier = InkGestureSynthesizer.handwriting("so", origin: CGPoint(x: 100, y: 400), style: InkGestureSynthesizer.Style(xHeight: 26))
        harness.pencil(earlier)
        harness.session.flushDeferred()
        let humps = WritingSurvivesTests.cursive(arches: 8, xHeight: 26, at: CGPoint(x: 120, y: 400), hold: 0)
        let fast = PKStroke(ink: humps.ink, path: PKStrokePath(controlPoints: humps.path.map {
            PKStrokePoint(location: $0.location, timeOffset: $0.timeOffset * 0.4, size: $0.size, opacity: $0.opacity, force: $0.force, azimuth: $0.azimuth, altitude: $0.altitude)
        }, creationDate: Date()))
        harness.pencil([fast])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == earlier.count + 1)
    }
}

// Asked for on 2026-11-23: "clear to clear all your text from the page".
@MainActor
struct ClearWordTests {
    @Test(arguments: ["clear", "Clear", "clear.", "clear page", "clear all", "erase all"])
    func clearAsksToClearThePage(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .clearPage)
    }

    @Test(arguments: ["clean", "clever", "cleared up", "erase", "delete"])
    func otherWordsDontClearIt(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .clearPage)
    }

    @Test func clearIsNeverASecondGuess() {
        #expect(InkGestureSemanticParser.choose(from: ["clean", "clear"]) == "clean")
    }

    @Test func circledClearGlowsDestructiveAndOneUndoBringsTheWritingBack() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "clear", delay: .milliseconds(10)))
        let note = InkGestureSynthesizer.handwriting("keep this", origin: CGPoint(x: 120, y: 600))
        harness.pencil(note)
        harness.session.flushDeferred()
        let proposal = await harness.writeAndCircle("clear")
        #expect(proposal?.proposal.kind == .semantic(.clearPage))
        #expect(proposal?.proposal.glow == .destructive)
        #expect(proposal?.label == "Tap to clear this page")
        await harness.tapProposal()
        #expect(harness.drawing.strokes.isEmpty, "every stroke is gone")
        harness.history.undo()
        #expect(harness.drawing.strokes.count >= note.count, "the writing is back")
        #expect(Set(note.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))))
    }
}

// "Way to delete pages? (delete) can undo it".
@MainActor
struct DeleteWordTests {
    @Test(arguments: ["delete", "Delete", "delete.", "delete page", "remove page"])
    func deleteAloneAsksToDeleteThePage(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .deletePage)
    }

    @Test(arguments: ["deleted page", "delta", "deck", "red", "lines"])
    func otherWordsDontDeletePages(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .deletePage)
    }

    @Test func circledDeleteGlowsDestructiveAndDeletesOnTap() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "delete", delay: .milliseconds(10)))
        var deleted: [UUID] = []
        harness.session.environment.deletePage = { deleted.append($0) }
        let note = InkGestureSynthesizer.handwriting("keep this", origin: CGPoint(x: 120, y: 600))
        harness.pencil(note)
        harness.session.flushDeferred()
        let proposal = await harness.writeAndCircle("delete")
        #expect(proposal?.proposal.kind == .semantic(.deletePage))
        #expect(proposal?.proposal.glow == .destructive)
        #expect(proposal?.label == "Tap to delete this page")
        await harness.tapProposal()
        #expect(deleted == [harness.pageID])
        #expect(harness.drawing.strokes.map(\.id) == note.map(\.id), "only the command ink leaves the page")
        // The editor's own step brings the page back; the session's step under it brings back the circled word.
        harness.history.undo()
        #expect(harness.drawing.strokes.count == note.count + InkGestureSynthesizer.handwriting("delete", origin: .zero).count)
    }
}

// "Rotating shapes w/ background breaks it": a filled shape turned with two fingers.
@MainActor
struct FilledShapeRotationTests {
    @Test(arguments: [CGFloat.pi / 4, CGFloat.pi / 2, 0.3])
    func twistingAFilledShapeTurnsTheFillWithIt(angle: CGFloat) async throws {
        let harness = GestureHarness()
        let square = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])
        let outline = InkGestureSession.stroke(for: square, like: InkGestureSynthesizer.line(from: .zero, to: CGPoint(x: 50, y: 0)))
        harness.drawing = PKDrawing(strokes: [outline])
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 120, y: 280))
        harness.session.fillSelection(with: .blue)
        #expect(harness.session.selection?.strokeIDs.count == 2)

        let anchor = CGPoint(x: 200, y: 200)
        harness.session.transformSelection(scale: 1.2, rotation: angle, anchor: anchor, translation: CGPoint(x: 30, y: 0), finished: false)
        harness.session.transformSelection(scale: 1.2, rotation: angle, anchor: anchor, translation: CGPoint(x: 30, y: 0), finished: true)

        let turned = try #require(harness.drawing.strokes.first { !ShapeFill.isFill($0) })
        let fill = try #require(harness.drawing.strokes.first(where: ShapeFill.isFill), "the fill is still a fill")
        let corners = try #require(ShapeFill.outline(of: turned))
        let area = ShapeFill.area(of: fill)
        let shape = corners.bounds
        #expect(abs(area.minX - shape.minX) <= 3 && abs(area.maxX - shape.maxX) <= 3 && abs(area.minY - shape.minY) <= 3 && abs(area.maxY - shape.maxY) <= 3,
                "the fill covers the turned shape: fill \(area) shape \(shape)")
        #expect(ShapeFill.fill(of: turned, among: harness.drawing.strokes)?.id == fill.id, "still paired")
        #expect(harness.session.selection?.strokeIDs == [turned.id, fill.id])
        let selected = try #require(harness.session.selection?.bounds)
        #expect(abs(selected.width - shape.width) <= 8 && abs(selected.height - shape.height) <= 8, "the selection hugs the turned shape: \(selected) vs \(shape)")

        // Rendered: the middle of the turned shape is tinted, a spot the old square covered but the turned one doesn't is not.
        let image = try #require(harness.drawing.image(from: CGRect(x: 0, y: 0, width: 600, height: 600), scale: 1).cgImage)
        let middle = CGPoint(x: shape.midX, y: shape.midY)
        #expect(alpha(of: image, at: middle) > 30, "tinted inside")

        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id).contains(outline.id))
    }
}

// "Draw ∩ too, not only ⊓": a held round arch snaps to a clean arc the way a held square one snaps to corners.
@MainActor
struct HeldArchTests {
    // A dome `width` wide rising `rise` above its ends at `base`, drawn left to right with a little tremor.
    static func dome(at base: CGPoint, width: CGFloat, rise: CGFloat, tremor: CGFloat = 1.5) -> [CGPoint] {
        (0...40).map { index in
            let t = CGFloat(index) / 40
            let wobble = sin(t * 23) * tremor
            return CGPoint(x: base.x + width * t, y: base.y - rise * sin(t * .pi) + wobble)
        }
    }

    // A semicircle, a low dome, and a tall "∩" with nearly upright legs.
    @Test(arguments: [(160.0, 80.0), (200.0, 60.0), (120.0, 110.0)])
    func heldRoundArchSnapsToAnArch(width: Double, rise: Double) async throws {
        let harness = GestureHarness()
        let rough = InkGestureSynthesizer.polyline(Self.dome(at: CGPoint(x: 300, y: 500), width: width, rise: rise), hold: 0.4)
        harness.pencil([rough])
        harness.session.flushDeferred()
        let placed = try #require(harness.drawing.strokes.first)
        #expect(harness.drawing.strokes.count == 1)
        guard case .arc(let start, let top, let end) = try #require(InkGestureSession.cleanShape(of: placed)) else {
            Issue.record("not an arch: \(String(describing: InkGestureSession.cleanShape(of: placed)))"); return
        }
        #expect(start.distance(to: CGPoint(x: 300, y: 500)) < 4 && end.distance(to: CGPoint(x: 300 + width, y: 500)) < 4)
        #expect(abs(top.y - (500 - rise)) < 5 && abs(top.x - (300 + width / 2)) < 3, "rises as drawn: \(top)")
        let points = InkGestureSession.finePoints(of: placed)
        let local = points.compactMap { InkShape.archCoordinates(of: $0, start: start, top: top, end: end) }
        #expect(local.count == points.count && local.allSatisfy { abs(($0.x * $0.x + $0.y * $0.y).squareRoot() - 1) < 0.03 }, "round, with no corners")
        #expect(harness.session.proposal == nil, "a held arch is ink, not half a loop")
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func heldSquareArchStillSnapsToCorners() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: 300, y: 500), CGPoint(x: 302, y: 400), CGPoint(x: 458, y: 403), CGPoint(x: 460, y: 500)
        ], hold: 0.4)])
        guard case .polyline(let corners) = try #require(harness.drawing.strokes.first.flatMap(InkGestureSession.cleanShape(of:))) else {
            Issue.record("not a polyline"); return
        }
        #expect(corners.count == 4)
    }

    // An "n" or "m" ending a word with a pause is a letter beside the writing, never a shape.
    @Test(arguments: [1, 2])
    func heldArchesEndingAWordStayLetters(humps: Int) async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ru", origin: CGPoint(x: 200, y: 400))
        harness.pencil(word)
        harness.session.flushDeferred()
        let x = InkGestureSynthesizer.bounds(of: word).maxX + 6
        let letter = WritingSurvivesTests.cursive(arches: humps, xHeight: 22, at: CGPoint(x: x, y: 400), hold: 0.4)
        harness.pencil([letter])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.map(\.id) == (word + [letter]).map(\.id))
    }

    @Test func unheldArchStaysAsDrawn() async throws {
        let harness = GestureHarness()
        let rough = InkGestureSynthesizer.polyline(Self.dome(at: CGPoint(x: 300, y: 500), width: 160, rise: 80))
        harness.pencil([rough])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.map(\.id) == [rough.id])
    }

    @Test func wavesAndSquareArchesAreNotRoundArches() {
        let wave = (0...40).map { CGPoint(x: 300 + CGFloat($0) * 5, y: 500 + sin(CGFloat($0) / 40 * 2 * .pi) * 40) }
        #expect(InkShapeRecognizer.roundArc(wave) == nil)
        let squareArch = [CGPoint(x: 300, y: 500), CGPoint(x: 300, y: 420), CGPoint(x: 460, y: 420), CGPoint(x: 460, y: 500)]
        #expect(InkShapeRecognizer.roundArc(InkGestureSession.finePoints(of: InkGestureSynthesizer.polyline(squareArch))) == nil)
    }

    @Test func anArchReshapesByItsHandles() throws {
        let arc = try #require(InkShape.arch(from: CGPoint(x: 100, y: 300), toward: CGPoint(x: 180, y: 260), to: CGPoint(x: 300, y: 300)))
        #expect(arc.handles.count == 3)
        // Dragged out to half a circle it settles on one.
        let (semicircle, settled) = arc.movingHandle(1, to: CGPoint(x: 203, y: 199))
        guard case .arc(_, let middle, _) = semicircle else { Issue.record("not an arc"); return }
        #expect(settled && abs(middle.y - 200) < 0.5 && abs(middle.x - 200) < 0.5)
        let (longer, _) = arc.movingHandle(2, to: CGPoint(x: 360, y: 300))
        guard case .arc(_, let raised, let end) = longer else { Issue.record("not an arc"); return }
        #expect(end == CGPoint(x: 360, y: 300) && abs(raised.y - 260) < 0.01 && abs(raised.x - 230) < 0.01, "keeps its height")
        // Drawn as a stroke, it reads back as the same arc.
        let stroke = InkGestureSession.stroke(for: arc, ink: PKInk(.pen, color: .black), width: 3)
        guard case .arc(let a, let b, let c) = try #require(InkGestureSession.cleanShape(of: stroke)), case .arc(let a0, let b0, let c0) = arc else {
            Issue.record("didn't read back as an arc"); return
        }
        #expect(a.distance(to: a0) < 0.5 && b.distance(to: b0) < 1 && c.distance(to: c0) < 0.5)
    }
}

// "I want to be able to draw smooth curves into shapes": held curves on the iPad, 2026-11-18, snapped to straight pieces
// joined at points. Page points as the gesture trace recorded them (every 8 points along the stroke).
@MainActor
struct HeldCurveTests {
    struct Traced: Sendable, CustomTestStringConvertible {
        let name: String
        let points: [CGPoint]
        var testDescription: String { name }

        init(_ name: String, _ raw: [(CGFloat, CGFloat)]) {
            self.name = name
            points = raw.map { CGPoint(x: $0.0, y: $0.1) }
        }
    }

    // A dome leaning on its left leg, drawn in 0.18 s at 2x zoom; it became a five-point polyline.
    nonisolated static let leaningDome = Traced("leaning dome", [
        (619.2, 830.1), (620.3, 822.2), (621.4, 814.2), (622.6, 806.3), (624.0, 798.5), (629.7, 792.9), (635.3, 787.2),
        (641.0, 781.6), (646.6, 775.9), (652.8, 774.4), (659.8, 778.9), (662.9, 785.8), (665.4, 793.4), (667.9, 801.0),
        (670.4, 808.6), (672.9, 816.2), (675.2, 823.2)
    ])
    // A dome with a narrower top, at 4.9x zoom; also a five-point polyline.
    nonisolated static let peakedDome = Traced("peaked dome", [
        (703.4, 803.7), (705.1, 795.9), (706.8, 788.1), (708.6, 780.3), (710.3, 772.5), (712.0, 764.7), (714.7, 757.4),
        (719.8, 751.2), (724.9, 745.0), (730.0, 738.8), (735.5, 739.1), (741.1, 744.8), (746.8, 750.5), (749.0, 758.0),
        (751.0, 765.8), (752.9, 773.6), (754.9, 781.3), (756.8, 789.1), (758.5, 795.7)
    ])
    // A rounder "∩" drawn between them, which snapped to an arch as it should.
    nonisolated static let roundArch = Traced("round arch", [
        (683.5, 746.8), (683.7, 738.8), (684.4, 730.8), (685.4, 722.9), (687.0, 715.0), (689.0, 707.3), (691.6, 699.7),
        (695.0, 692.5), (699.1, 685.6), (704.3, 679.6), (710.8, 675.0), (718.5, 673.1), (726.3, 674.8), (732.9, 679.2),
        (738.2, 685.2), (742.4, 692.0), (745.7, 699.3), (748.4, 706.8), (750.5, 714.5), (752.0, 722.4), (753.1, 730.3),
        (753.8, 738.3), (754.0, 746.3), (754.1, 746.8)
    ])

    // The same curve to PencilKit's float precision.
    static func same(_ read: InkShape?, _ shape: InkShape) -> Bool {
        guard case .curve(let a) = read, case .curve(let b) = shape, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { $0.distance(to: $1) < 0.01 }
    }

    // The largest turn between neighbouring pieces of a path, in degrees.
    static func sharpestTurn(_ points: [CGPoint]) -> CGFloat {
        zip(points, zip(points.dropFirst(), points.dropFirst(2))).map { a, next in
            let (b, c) = next
            let change = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
            return abs(atan2(sin(change), cos(change))) * 180 / .pi
        }.max() ?? 0
    }

    // The trace's samples as the recognizer reads them at lift: PencilKit's path through them, every 3 points.
    static func atLift(_ points: [CGPoint]) -> [CGPoint] {
        InkGestureSession.finePoints(of: InkGestureSynthesizer.polyline(points))
    }

    @Test(arguments: [leaningDome, peakedDome])
    func aHeldCurveBecomesASmoothCurve(_ traced: Traced) throws {
        for (reading, points) in [("as traced", traced.points), ("at lift", Self.atLift(traced.points))] {
            let shape = try #require(InkShapeRecognizer.shape(for: points), "\(reading)")
            guard case .curve(let knots) = shape else { Issue.record("\(reading): not a curve: \(shape)"); continue }
            #expect(shape.name == "curve")
            #expect(knots.first == points.first && knots.last == points.last, "\(reading): starts and ends where drawn")
            let outline = shape.outline()
            #expect(zip(outline, outline.dropFirst()).allSatisfy { $0.distance(to: $1) <= 4 }, "\(reading): dense, not a few corners")
            // The polyline turned 30 to 60 degrees at each of its points.
            #expect(Self.sharpestTurn(outline) < 12, "\(reading): smooth, turning \(Self.sharpestTurn(outline)) at most")
            #expect(zip(outline, outline.dropFirst()).allSatisfy { $0.distance(to: $1) >= 0.01 }, "\(reading): no point repeats, so no corner")
            let strays = traced.points.map { point in zip(outline, outline.dropFirst()).map { point.distance(toSegment: $0, $1) }.min() ?? 0 }
            #expect(strays.max() ?? 0 < 3, "\(reading): follows the stroke as drawn, straying \(strays.max() ?? 0)")
        }
    }

    @Test func theTracedArchStaysAnArch() throws {
        for points in [Self.roundArch.points, Self.atLift(Self.roundArch.points)] {
            let shape = try #require(InkShapeRecognizer.shape(for: points))
            #expect(shape.name == "arch", "got \(shape)")
        }
    }

    // Corners keep snapping to corners: a "Λ", a square corner, a zigzag, a square arch, a small "Λ", a shallow "V".
    @Test func strokesWithCornersHaveCorners() {
        let shapes: [[CGPoint]] = [
            [CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 120), CGPoint(x: 300, y: 300)],
            [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 260)],
            [CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 250), CGPoint(x: 330, y: 110), CGPoint(x: 450, y: 260)],
            [CGPoint(x: 300, y: 500), CGPoint(x: 302, y: 400), CGPoint(x: 458, y: 403), CGPoint(x: 460, y: 500)],
            [CGPoint(x: 100, y: 160), CGPoint(x: 130, y: 100), CGPoint(x: 160, y: 160)],
            [CGPoint(x: 100, y: 300), CGPoint(x: 250, y: 340), CGPoint(x: 400, y: 290)]
        ]
        for corners in shapes {
            let points = InkGestureSession.finePoints(of: InkGestureSynthesizer.polyline(corners))
            #expect(InkShapeRecognizer.hasCorner(points, size: max(points.bounds.width, points.bounds.height)), "\(corners)")
            #expect(InkShapeRecognizer.shape(for: points)?.name != "curve", "\(corners)")
        }
    }

    // An "S" and a hook bend without corners, as the domes do.
    @Test func otherBendsAreCurvesToo() throws {
        let s = (0...40).map { (index: Int) -> CGPoint in
            let t = CGFloat(index) / 40
            return CGPoint(x: 300 + t * 200, y: 500 - sin(t * 2 * .pi) * 50)
        }
        let stem = (0..<30).map { CGPoint(x: 300, y: 300 + CGFloat($0) * 3) }
        let bend = (1...20).map { (index: Int) -> CGPoint in
            let angle = CGFloat(index) / 20 * .pi
            return CGPoint(x: 270 + cos(angle) * 30, y: 390 + sin(angle) * 30)
        }
        let hook = stem + bend
        for points in [s, hook] {
            let shape = try #require(InkShapeRecognizer.shape(for: InkGestureSession.finePoints(of: InkGestureSynthesizer.polyline(points))))
            #expect(shape.name == "curve", "got \(shape)")
        }
    }

    @Test func aHeldCurveLandsAsOneSmoothStrokeAndUndoes() async throws {
        let harness = GestureHarness()
        let rough = InkGestureSynthesizer.polyline(Self.leaningDome.points, hold: 0.4)
        harness.pencil([rough])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == 1)
        let placed = try #require(harness.drawing.strokes.first)
        guard case .curve(let knots) = try #require(InkGestureSession.cleanShape(of: placed)) else {
            Issue.record("not a curve: \(String(describing: InkGestureSession.cleanShape(of: placed)))"); return
        }
        #expect(knots.count >= 3)
        #expect(Self.sharpestTurn(placed.path.map(\.location)) < 12)
        #expect(harness.session.proposal == nil, "a held curve is ink, not a command")
        #expect(harness.session.editableShape?.shape.handles.count == 3, "its ends and middle take the Pencil")
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty)
    }

    // The canvas snaps live and lands the shape's outline as the stroke; the live layer draws that same outline.
    @Test func aCurveTheCanvasPlacedReadsBackWithItsHandles() throws {
        let shape = try #require(InkShapeRecognizer.shape(for: Self.peakedDome.points))
        let stroke = InkGestureSession.stroke(for: shape, ink: PKInk(.pen, color: .black), width: 3)
        #expect(stroke.path.map(\.location).count == shape.outline().count)
        #expect(Self.same(InkGestureSession.cleanShape(of: stroke), shape), "reads back as itself")
        let moved = try #require(InkGestureSession.cleanShape(of: InkGestureSession.copy(stroke, translatedBy: CGPoint(x: 40, y: -25))))
        #expect(zip(moved.handles, shape.handles).allSatisfy { abs($0.x - $1.x - 40) < 0.05 && abs($0.y - $1.y + 25) < 0.05 })
        let pinched = InkGestureSession.reshaped(stroke, by: CGAffineTransform(scaleX: 1.6, y: 1.6).rotated(by: 0.3))
        #expect(InkGestureSession.cleanShape(of: pinched)?.name == "curve", "a pinch keeps it a curve")

        let harness = GestureHarness()
        harness.pencil([stroke])
        harness.session.shapePlaced("curve", pageID: harness.pageID)
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.session.editableShape?.strokeID == stroke.id)
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty, "its writing step was recorded")
    }

    @Test func aCurveBendsByItsHandles() throws {
        let curve = InkShape.curve([CGPoint(x: 100, y: 300), CGPoint(x: 150, y: 220), CGPoint(x: 220, y: 200), CGPoint(x: 300, y: 300)])
        let handles = curve.handles
        #expect(handles == [CGPoint(x: 100, y: 300), CGPoint(x: 220, y: 200), CGPoint(x: 300, y: 300)])
        // The middle goes where it's taken; the ends stay.
        guard case .curve(let raised) = curve.movingHandle(1, to: CGPoint(x: 220, y: 150)).shape else { Issue.record("not a curve"); return }
        #expect(raised[2] == CGPoint(x: 220, y: 150) && raised[0] == handles[0] && raised[3] == handles[2])
        #expect(raised[1].y < 220 && raised[1].y > 170, "the knot between follows part way: \(raised[1])")
        // An end goes where it's taken; the other end stays.
        guard case .curve(let longer) = curve.movingHandle(2, to: CGPoint(x: 360, y: 300)).shape else { Issue.record("not a curve"); return }
        #expect(longer[3] == CGPoint(x: 360, y: 300) && longer[0] == handles[0])
        // Drawn as a stroke, each reads back as itself.
        for shape in [curve, InkShape.curve(raised), InkShape.curve(longer)] {
            #expect(Self.same(InkGestureSession.cleanShape(of: InkGestureSession.stroke(for: shape, ink: PKInk(.pen, color: .black), width: 3)), shape))
        }
    }

    @Test func movingOnSwingsTheCurveAboutItsStart() {
        let curve = InkShape.curve([CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 300)])
        let follow = InkShapeFollow(base: curve, anchor: CGPoint(x: 300, y: 300))
        guard case .curve(let knots) = follow.shape(at: CGPoint(x: 400, y: 300)).shape else { Issue.record("not a curve"); return }
        #expect(knots[0] == CGPoint(x: 100, y: 300))
        #expect(knots[2].distance(to: CGPoint(x: 400, y: 300)) < 0.01 && knots[1].distance(to: CGPoint(x: 250, y: 150)) < 0.01, "\(knots)")
    }
}

// "Make it so I can make checkboxes work: if I ✓ it, it'll cross out".
@MainActor
struct CheckboxTests {
    static let box = InkGestureSynthesizer.polyline([
        CGPoint(x: 100, y: 398), CGPoint(x: 126, y: 399), CGPoint(x: 125, y: 424), CGPoint(x: 101, y: 423), CGPoint(x: 100, y: 401)
    ])

    static func tick(in box: CGRect, start: Date = Date()) -> PKStroke {
        InkGestureSynthesizer.polyline([
            CGPoint(x: box.minX + 4, y: box.midY), CGPoint(x: box.minX + 10, y: box.maxY - 3), CGPoint(x: box.maxX + 4, y: box.minY - 8)
        ], start: start, pointsPerSecond: 300)
    }

    private func checklist(_ harness: GestureHarness, item: String = "buy milk", color: UIColor = .systemBlue) -> (box: PKStroke, words: [PKStroke]) {
        let words = InkGestureSynthesizer.handwriting(item, origin: CGPoint(x: 142, y: 420)).map {
            PKStroke(ink: PKInk(.pen, color: color), path: $0.path, transform: $0.transform)
        }
        harness.pencil([Self.box] + words)
        harness.session.flushDeferred()
        return (Self.box, words)
    }

    @Test func tickInTheBoxStrikesTheLineThrough() async throws {
        let harness = GestureHarness()
        let (box, words) = checklist(harness)
        let before = harness.drawing.strokes.map(\.id)
        let tick = Self.tick(in: box.renderBounds)
        harness.pencil([tick])
        #expect(harness.drawing.strokes.count == before.count + 2, "the tick and a strike")
        let strike = try #require(harness.drawing.strokes.last)
        #expect(strike.id != tick.id)
        guard case .line(let from, let to) = try #require(InkGestureSession.cleanShape(of: strike)) else { Issue.record("not a line"); return }
        let text = InkGestureSynthesizer.bounds(of: words)
        #expect(abs(from.y - to.y) < 0.5, "straight and level")
        #expect(from.x <= text.minX + 6 && to.x >= text.maxX - 6, "through the whole line of writing: \(from.x)-\(to.x) vs \(text)")
        #expect(from.y > text.minY && from.y < text.maxY)
        #expect(strike.ink.color == words[0].ink.color, "in the writing's own ink")
        #expect(harness.session.proposal == nil)

        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == before, "one undo takes back the tick and the strike")
    }

    // Asked for on the iPad: unticking takes the strike back.
    @Test func aFingerTapOnATickedBoxUnticksIt() async throws {
        let harness = GestureHarness()
        let (box, words) = checklist(harness)
        let before = harness.drawing.strokes.map(\.id)
        harness.pencil([Self.tick(in: box.renderBounds)])
        #expect(harness.drawing.strokes.count == before.count + 2)
        let ticked = harness.drawing.strokes.map(\.id)
        let center = CGPoint(x: box.renderBounds.midX, y: box.renderBounds.midY)
        await harness.session.fingerTap(pageID: harness.pageID, point: center)
        #expect(harness.drawing.strokes.map(\.id) == before, "the tick and the strike leave; box and words stay")
        #expect(Set(words.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))))
        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == ticked, "one undo ticks it again")
    }

    @Test func aTapOnAnUntickedBoxDoesNothingToIt() async throws {
        let harness = GestureHarness()
        let (box, _) = checklist(harness)
        let before = harness.drawing.strokes.map(\.id)
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: box.renderBounds.midX, y: box.renderBounds.midY))
        #expect(harness.drawing.strokes.map(\.id) == before)
    }

    @Test func scratchingOutTheTickTakesItsStrikeToo() async throws {
        let harness = GestureHarness()
        let (box, _) = checklist(harness)
        let before = harness.drawing.strokes.map(\.id)
        let tick = Self.tick(in: box.renderBounds)
        harness.pencil([tick])
        let bounds = tick.renderBounds
        harness.pencil([QuickWiggleEraseTests.wiggle(at: CGPoint(x: bounds.minX - 4, y: bounds.minY - 6), passes: 7,
                                                     amplitude: bounds.height + 12, width: bounds.width + 8, duration: 0.5)])
        harness.session.flushDeferred()
        let left = Set(harness.drawing.strokes.map(\.id))
        #expect(!left.contains(tick.id), "the tick is erased")
        #expect(left.isSubset(of: Set(before)), "and the strike with it: \(left.subtracting(before).count) strokes remain beyond the list")
    }

    @Test func secondItemIsStruckAlone() async throws {
        let harness = GestureHarness()
        let (box, words) = checklist(harness)
        let lower = InkGestureSynthesizer.polyline(Self.box.path.map { CGPoint(x: $0.location.x, y: $0.location.y + 60) })
        let second = InkGestureSynthesizer.handwriting("call mom", origin: CGPoint(x: 142, y: 480))
        harness.pencil([lower] + second)
        harness.session.flushDeferred()
        harness.pencil([Self.tick(in: lower.renderBounds)])
        let strike = try #require(harness.drawing.strokes.last)
        let struck = strike.renderBounds
        #expect(struck.intersects(InkGestureSynthesizer.bounds(of: second)))
        #expect(!struck.intersects(InkGestureSynthesizer.bounds(of: words)), "the item above stays")
        _ = box
    }

    @Test func tickWithoutABoxIsWriting() async throws {
        let harness = GestureHarness()
        let words = InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: 142, y: 420))
        harness.pencil(words)
        harness.session.flushDeferred()
        let tick = Self.tick(in: CGRect(x: 100, y: 398, width: 26, height: 26))
        harness.pencil([tick])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == words.count + 1)
    }

    @Test func tickInAnEmptyBoxStaysATick() async throws {
        let harness = GestureHarness()
        harness.pencil([Self.box])
        harness.session.flushDeferred()
        harness.pencil([Self.tick(in: Self.box.renderBounds)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == 2)
    }

    @Test func aStruckLineIsntStruckAgain() async throws {
        let harness = GestureHarness()
        let (box, _) = checklist(harness)
        harness.pencil([Self.tick(in: box.renderBounds)])
        let count = harness.drawing.strokes.count
        harness.pencil([Self.tick(in: box.renderBounds, start: Date().addingTimeInterval(2))])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == count + 1, "only the second tick lands")
    }

    // Letters shaped like ticks ("v", "√") in ordinary writing never strike anything.
    @Test func writingWithTickShapesStrikesNothing() async throws {
        let harness = GestureHarness()
        let words = InkGestureSynthesizer.handwriting("move over 12 lives", origin: CGPoint(x: 100, y: 420))
        harness.pencil(words)
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == words.count)
    }

    // The box and tick as the iPad's gesture trace recorded them (page points, zoomed to 2.48x): a 43x33 box and a tick
    // whose upstroke swings 2.6 box-heights up and past the box's right side. Neither struck anything on the iPad.
    static let tracedBox: [CGPoint] = [
        (566.2, 530.6), (563.4, 534.6), (563.4, 542.6), (563.5, 550.7), (564.2, 558.7), (568.1, 561.8), (575.7, 559.5),
        (583.6, 558.8), (591.6, 558.8), (598.3, 555.7), (598.9, 547.7), (597.8, 539.8), (596.8, 531.9), (591.9, 528.4),
        (583.9, 528.5), (576.0, 528.9), (568.0, 529.8), (560.2, 531.4), (555.8, 533.0),
    ].map { CGPoint(x: $0.0, y: $0.1) }
    static let tracedTick: [CGPoint] = [
        (566.2, 520.9), (567.2, 528.7), (569.3, 536.5), (571.3, 544.2), (574.0, 551.7), (579.0, 549.5), (581.3, 541.8),
        (583.6, 534.2), (585.4, 526.4), (587.7, 518.7), (590.4, 511.1), (593.3, 503.7), (596.1, 496.3), (599.2, 488.8),
        (602.9, 481.8), (607.5, 475.1), (612.8, 469.1), (616.6, 465.3),
    ].map { CGPoint(x: $0.0, y: $0.1) }

    @Test func theWritersOwnTickZoomedInStrikesTheLine() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { 2.48 }
        let box = InkGestureSynthesizer.polyline(Self.tracedBox, pointsPerSecond: 140)
        let words = InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: 612, y: 556))
        harness.pencil([box] + words)
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.polyline(Self.tracedTick, start: Date().addingTimeInterval(2), pointsPerSecond: 400)])
        #expect(harness.drawing.strokes.count == before + 2, "the tick and a strike")
        let strike = try #require(harness.drawing.strokes.last)
        #expect(strike.renderBounds.intersects(InkGestureSynthesizer.bounds(of: words)))
    }

    // Seen on the iPad: zoomed further in, a tap on the tick's upstroke above the box selected the tick instead.
    @Test func aTapOnTheTickZoomedInUnticksIt() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { 2.48 }
        let box = InkGestureSynthesizer.polyline(Self.tracedBox, pointsPerSecond: 140)
        let words = InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: 612, y: 556))
        harness.pencil([box] + words)
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.map(\.id)
        harness.pencil([InkGestureSynthesizer.polyline(Self.tracedTick, start: Date().addingTimeInterval(2), pointsPerSecond: 400)])
        #expect(harness.drawing.strokes.count == before.count + 2)
        harness.session.environment.gestureScale = { 5.61 }
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 602.9, y: 481.8))
        #expect(harness.drawing.strokes.map(\.id) == before, "the tick and its strike leave")
        #expect(harness.session.selection == nil, "nothing is selected")
    }

    // Found in review: the loop's size floor was 30 page points at any zoom, so zoomed in to 4x a loop around a small
    // word (about 100 points across on screen) was "too small".
    @Test func aLoopAroundASmallWordZoomedInSelectsIt() async throws {
        for (scale, selects) in [(CGFloat(4), true), (1, false)] {
            let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ok", delay: .milliseconds(5)))
            harness.session.environment.gestureScale = { scale }
            let word = InkGestureSynthesizer.handwriting("ok", origin: CGPoint(x: 200, y: 300), style: .init(xHeight: 3))
            harness.pencil(word)
            harness.session.flushDeferred()
            // A tight loop, 26 by 16 page points: drawn at 4x it was 104 by 64 on screen.
            let center = CGPoint(x: InkGestureSynthesizer.bounds(of: word).midX, y: InkGestureSynthesizer.bounds(of: word).midY)
            let loop = (0...40).map { step -> CGPoint in
                let angle = CGFloat(step) / 40 * 2 * .pi * 1.05
                return CGPoint(x: center.x + 13 * cos(angle), y: center.y + 8 * sin(angle))
            }
            #expect(InkGestureSynthesizer.bounds(of: word).width < 22, "the word fits inside")
            harness.pencil([InkGestureSynthesizer.polyline(loop, start: Date().addingTimeInterval(2), pointsPerSecond: 200)])
            await harness.waitForRecognition()
            #expect((harness.session.proposal != nil) == selects, "at \(scale)x")
        }
    }

    @Test func aTickBesideTheBoxIsWriting() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { 2.48 }
        let box = InkGestureSynthesizer.polyline(Self.tracedBox, pointsPerSecond: 140)
        let words = InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: 612, y: 556))
        harness.pencil([box] + words)
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        // The same tick begun 60 points left of the box: it bottoms out outside it.
        harness.pencil([InkGestureSynthesizer.polyline(Self.tracedTick.map { CGPoint(x: $0.x - 60, y: $0.y) },
                                                       start: Date().addingTimeInterval(2), pointsPerSecond: 400)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == before + 1)
    }

    // Traced from the iPad's trace (2026-11-18): boxes drawn with their ends apart though the pen went all the way round,
    // and a tick whose downstroke hooks a little at the start. None of these ticks counted.
    static let boxOpenTop: [CGPoint] = [CGPoint(x: 15.7, y: 191.8), CGPoint(x: 16.1, y: 199.7), CGPoint(x: 16.9, y: 207.7), CGPoint(x: 17.0, y: 211.3), CGPoint(x: 16.0, y: 203.4), CGPoint(x: 14.7, y: 195.5), CGPoint(x: 17.8, y: 189.8), CGPoint(x: 25.7, y: 190.7), CGPoint(x: 33.5, y: 192.1), CGPoint(x: 35.0, y: 199.3), CGPoint(x: 35.2, y: 207.3), CGPoint(x: 31.7, y: 210.8), CGPoint(x: 23.9, y: 209.1), CGPoint(x: 18.2, y: 209.0)]
    static let boxOpenSecond: [CGPoint] = [CGPoint(x: 18.0, y: 253.5), CGPoint(x: 17.5, y: 252.4), CGPoint(x: 17.7, y: 260.4), CGPoint(x: 17.5, y: 266.2), CGPoint(x: 17.5, y: 258.2), CGPoint(x: 16.9, y: 250.2), CGPoint(x: 20.7, y: 244.9), CGPoint(x: 28.6, y: 243.8), CGPoint(x: 36.6, y: 243.8), CGPoint(x: 44.2, y: 245.6), CGPoint(x: 45.2, y: 253.3), CGPoint(x: 44.6, y: 261.3), CGPoint(x: 43.5, y: 268.6), CGPoint(x: 35.6, y: 267.7), CGPoint(x: 27.9, y: 265.7), CGPoint(x: 20.0, y: 264.9), CGPoint(x: 18.0, y: 266.3)]
    static let tickCurvy: [CGPoint] = [CGPoint(x: 26.0, y: 194.2), CGPoint(x: 24.3, y: 192.0), CGPoint(x: 22.9, y: 199.8), CGPoint(x: 22.7, y: 207.8), CGPoint(x: 28.0, y: 209.9), CGPoint(x: 32.9, y: 203.7), CGPoint(x: 37.8, y: 197.4), CGPoint(x: 42.6, y: 191.1), CGPoint(x: 47.5, y: 184.7), CGPoint(x: 52.5, y: 178.4), CGPoint(x: 57.8, y: 172.3), CGPoint(x: 63.1, y: 166.4), CGPoint(x: 68.6, y: 160.6), CGPoint(x: 74.3, y: 155.0), CGPoint(x: 80.2, y: 149.5), CGPoint(x: 86.3, y: 144.4), CGPoint(x: 87.0, y: 143.8)]
    static let tickZoomed: [CGPoint] = [CGPoint(x: 22.2, y: 241.2), CGPoint(x: 22.7, y: 244.0), CGPoint(x: 24.6, y: 251.8), CGPoint(x: 28.6, y: 256.0), CGPoint(x: 30.7, y: 248.2), CGPoint(x: 32.8, y: 240.5), CGPoint(x: 36.1, y: 233.2), CGPoint(x: 40.5, y: 226.5), CGPoint(x: 42.2, y: 224.5)]

    @Test func aBoxDrawnAllTheWayRoundCountsThoughItsEndsDontMeet() {
        let open = InkGestureStrokeRecord(points: Self.boxOpenSecond, beganAt: 0, endedAt: 1)
        #expect(InkShapeRecognizer.isCheckMark(Self.tickZoomed, scale: 6))
        #expect(InkShapeRecognizer.isCheckBox(open, holding: Self.tickZoomed, scale: 6))
        #expect(InkShapeRecognizer.isCheckBox(open, holding: Self.tickZoomed, scale: 2.97))
    }

    @Test func aTickWithAHookedDownstrokeCounts() {
        let open = InkGestureStrokeRecord(points: Self.boxOpenTop, beganAt: 0, endedAt: 1)
        #expect(InkShapeRecognizer.isCheckMark(Self.tickCurvy, scale: 2.97))
        #expect(InkShapeRecognizer.isCheckBox(open, holding: Self.tickCurvy, scale: 2.97))
    }

    // Traced 2026-11-18 07:32: two small closed boxes, 17 points across, ticked again and again with nothing checked.
    static let smallBox: [CGPoint] = [CGPoint(x: 529.0, y: 922.7), CGPoint(x: 535.8, y: 920.8), CGPoint(x: 540.0, y: 927.3), CGPoint(x: 542.3, y: 935.0), CGPoint(x: 539.8, y: 938.0), CGPoint(x: 532.3, y: 940.7), CGPoint(x: 528.9, y: 935.5), CGPoint(x: 525.8, y: 928.2), CGPoint(x: 525.7, y: 922.7)]
    static let smallBoxTick: [CGPoint] = [CGPoint(x: 525.7, y: 912.9), CGPoint(x: 526.8, y: 920.8), CGPoint(x: 529.0, y: 928.5), CGPoint(x: 533.6, y: 927.1), CGPoint(x: 535.9, y: 919.4), CGPoint(x: 537.5, y: 911.6), CGPoint(x: 539.8, y: 903.9), CGPoint(x: 543.1, y: 896.7), CGPoint(x: 546.1, y: 891.7)]
    static let flatBox: [CGPoint] = [CGPoint(x: 576.2, y: 977.3), CGPoint(x: 582.6, y: 974.4), CGPoint(x: 590.1, y: 976.3), CGPoint(x: 593.4, y: 983.2), CGPoint(x: 588.1, y: 986.9), CGPoint(x: 580.2, y: 988.4), CGPoint(x: 581.2, y: 983.1), CGPoint(x: 579.9, y: 977.8)]
    static let flatBoxTick: [CGPoint] = [CGPoint(x: 580.1, y: 970.3), CGPoint(x: 582.4, y: 978.0), CGPoint(x: 586.3, y: 982.0), CGPoint(x: 589.1, y: 974.5), CGPoint(x: 592.8, y: 967.4), CGPoint(x: 597.2, y: 960.7), CGPoint(x: 602.0, y: 954.3), CGPoint(x: 607.0, y: 948.1), CGPoint(x: 611.3, y: 943.1)]

    @Test func smallRoundedBoxesTakeATick() {
        for (box, tick) in [(Self.smallBox, Self.smallBoxTick), (Self.flatBox, Self.flatBoxTick)] {
            #expect(InkShapeRecognizer.isCheckMark(tick, scale: 4.58))
            #expect(InkShapeRecognizer.isCheckBox(InkGestureStrokeRecord(points: box, beganAt: 0, endedAt: 1), holding: tick, scale: 4.58))
        }
    }

    @Test func aHalfDrawnBoxStillIsnt() {
        // Three sides of a 24-point box: the pen didn't go round.
        let threeSides = InkGestureStrokeRecord(points: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 24), CGPoint(x: 24, y: 24), CGPoint(x: 24, y: 0)],
                                                beganAt: 0, endedAt: 1)
        #expect(!InkShapeRecognizer.isCheckBox(threeSides, holding: [CGPoint(x: 4, y: 8), CGPoint(x: 10, y: 20), CGPoint(x: 30, y: -10)], scale: 2))
    }

    @Test func checkMarkShape() {
        #expect(InkShapeRecognizer.isCheckMark([CGPoint(x: 0, y: 10), CGPoint(x: 6, y: 20), CGPoint(x: 24, y: -6)]))
        #expect(!InkShapeRecognizer.isCheckMark([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 0)]), "a v's legs are alike")
        #expect(!InkShapeRecognizer.isCheckMark([CGPoint(x: 24, y: -6), CGPoint(x: 6, y: 20), CGPoint(x: 0, y: 10)]), "drawn backwards")
    }
}

private func alpha(of image: CGImage, at point: CGPoint) -> UInt8 {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(image, in: CGRect(x: -point.x, y: point.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
    return pixel[3]
}
