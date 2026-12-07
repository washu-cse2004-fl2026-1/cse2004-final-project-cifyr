import CoreGraphics
import Foundation
import Testing
@testable import Etch

struct InkGestureEngineTests {
    @Test func acceptsIrregularAlmostClosedLoopAndSelectsContainedSamples() {
        let loop = stroke([
            (20, 30), (30, 8), (80, 2), (125, 18), (138, 55),
            (120, 94), (70, 108), (25, 91), (8, 58), (16, 39)
        ])
        let inside = stroke([(45, 45), (70, 52), (100, 49)])
        let mostlyOutside = stroke([(105, 52), (145, 53), (175, 55)])

        let match = InkGestureEnclosureRecognizer.evaluate(enclosure: [loop], content: [inside, mostlyOutside]).match

        #expect(match?.selectedStrokeIDs == Set([inside.id]))
        #expect(match?.closureGap ?? 100 < 24)
    }

    @Test func acceptsFreeformConcaveEnclosure() {
        let loop = stroke([
            (10, 35), (35, 8), (70, 18), (105, 4), (132, 42),
            (112, 78), (72, 68), (38, 92), (4, 65), (12, 42)
        ])
        let inside = stroke([(43, 42), (61, 50), (83, 43)])

        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [loop], content: [inside]).match?.selectedStrokeIDs == Set([inside.id]))
    }

    @Test func rejectsOpenArcAndThinScribble() {
        let openArc = stroke([(0, 50), (15, 15), (50, 0), (90, 12), (110, 45), (100, 80)])
        let thinScribble = stroke([
            (0, 0), (20, 3), (40, 0), (60, 3), (80, 0), (100, 3), (120, 0), (140, 3)
        ])
        let content = stroke([(40, 40), (55, 45)])

        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [openArc], content: [content]).match == nil)
        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [thinScribble], content: [content]).match == nil)
    }

    @Test func doesNotSelectStrokeWhoseBoundsOverlapButSamplesStayOutside() {
        let loop = rectangleLoop(x: 20, y: 20, width: 100, height: 80, gap: 8)
        let crossingOutside = stroke([(0, 10), (140, 10), (140, 55), (130, 55)])

        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [loop], content: [crossingOutside]).match == nil)
    }

    @Test(arguments: [
        (" red ", InkGestureSemanticAction.color(.red)),
        ("BLUE", InkGestureSemanticAction.color(.blue)),
        ("eraser", InkGestureSemanticAction.tool(.eraser)),
        ("highlighter", InkGestureSemanticAction.tool(.marker)),
        ("12 point", InkGestureSemanticAction.width(12)),
        ("3.5 pt", InkGestureSemanticAction.width(3.5)),
        ("graph", InkGestureSemanticAction.paper(.grid)),
        ("dots", InkGestureSemanticAction.paper(.dotted)),
        ("line", InkGestureSemanticAction.paper(.ruled))
    ])
    func parsesStrictSemanticTokens(_ input: String, _ expected: InkGestureSemanticAction) {
        #expect(InkGestureSemanticParser.parse(input) == expected)
    }

    // PencilKit returns punctuation, commas for decimals, and letter/digit swaps; the allowlist must tolerate them.
    @Test(arguments: [
        ("red.", InkGestureSemanticAction.color(.red)),
        ("Red!", InkGestureSemanticAction.color(.red)),
        ("\"black\"", InkGestureSemanticAction.color(.black)),
        ("3.5pt", InkGestureSemanticAction.width(3.5)),
        ("3,5pt", InkGestureSemanticAction.width(3.5)),
        ("12pt", InkGestureSemanticAction.width(12)),
        ("12 points", InkGestureSemanticAction.width(12)),
        ("12-point", InkGestureSemanticAction.width(12)),
        ("l2 point", InkGestureSemanticAction.width(12)),
        ("1o pt", InkGestureSemanticAction.width(10)),
        ("Dotted.", InkGestureSemanticAction.paper(.dotted)),
        ("grids", InkGestureSemanticAction.paper(.grid)),
        ("marker\n", InkGestureSemanticAction.tool(.marker)),
        ("erazer", InkGestureSemanticAction.tool(.eraser)),
        ("dottod", InkGestureSemanticAction.paper(.dotted)),
        ("paste", InkGestureSemanticAction.paste),
        ("Undo", InkGestureSemanticAction.undo),
        ("new page", InkGestureSemanticAction.newPage)
    ])
    func toleratesRecognitionNoise(_ input: String, _ expected: InkGestureSemanticAction) {
        #expect(InkGestureSemanticParser.parse(input) == expected)
    }

    @Test func fuzzyMatchingRefusesAmbiguousWords() {
        #expect(InkGestureSemanticParser.parse("black") == .color(.black))
        #expect(InkGestureSemanticParser.parse("blank") == .paper(.blank))
        // One edit from both "black" and "blank": too ambiguous to act on.
        #expect(InkGestureSemanticParser.parse("blanck") == nil)
    }

    @Test func rejectionExplainsWhy() {
        #expect(InkGestureSemanticParser.evaluate("hello") == .rejected(normalized: "hello", reason: "not a command word"))
        #expect(InkGestureSemanticParser.evaluate("  ") == .rejected(normalized: "", reason: "no text recognized"))
    }

    @Test func enclosureEvaluationReportsOpenLoops() {
        let arc = stroke([(20, 30), (25, 18), (30, 8), (55, 4), (80, 2), (105, 8), (125, 18), (135, 35), (138, 55), (130, 75), (120, 94), (95, 104), (70, 108)])
        let inside = stroke([(45, 45), (70, 52), (100, 49)])
        let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [arc], content: [inside])
        #expect(evaluation.match == nil)
        #expect(evaluation.rejection?.hasPrefix("loop open") == true)
    }

    // Most strokes are writing: the ink near one is gathered only for a stroke that passes the loop's shape checks.
    @Test func inkNearAStrokeIsGatheredOnlyForALoop() {
        let inside = stroke([(45, 45), (70, 52), (100, 49)])
        var gathered = 0
        func content() -> [InkGestureStrokeRecord] {
            gathered += 1
            return [inside]
        }
        let arc = stroke([(20, 30), (25, 18), (30, 8), (55, 4), (80, 2), (105, 8), (125, 18), (135, 35), (138, 55), (130, 75), (120, 94), (95, 104), (70, 108)])
        let word = stroke([(0, 0), (20, 3), (40, 0), (60, 3), (80, 0), (100, 3), (120, 0), (140, 3)])
        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [arc], content: content()).rejection?.hasPrefix("loop open") == true)
        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [word], content: content()).match == nil)
        #expect(gathered == 0, "rejected on shape alone")
        let loop = rectangleLoop(x: 20, y: 20, width: 120, height: 100, gap: 4)
        #expect(InkGestureEnclosureRecognizer.evaluate(enclosure: [loop], content: content()).match?.selectedStrokeIDs == [inside.id])
        #expect(gathered == 1)
    }

    @Test func twoArcsFormAnEnclosure() {
        let top = stroke([(10, 60), (20, 20), (70, 5), (120, 20), (135, 60)], beganAt: 0)
        let bottom = stroke([(12, 64), (25, 100), (70, 115), (118, 100), (133, 66)], beganAt: 0.5)
        let inside = stroke([(45, 55), (70, 62), (100, 58)])
        let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [top, bottom], content: [inside])
        #expect(evaluation.match?.selectedStrokeIDs == [inside.id], "\(evaluation.rejection ?? "")")
    }

    @Test func favoriteColorCycleHasTheProductOrder() {
        #expect(InkNamedColor.palette == [.black, .red, .blue])
        #expect(InkGestureSemanticParser.parse("40 pt") == .width(40))
    }

    @Test(arguments: [
        ("forest green", "forestgreen"), ("Forest Green", "forestgreen"), ("forestgreen", "forestgreen"),
        ("navy", "navy"), ("teal", "teal"), ("orange", "orange"), ("purple", "purple"), ("hot pink", "hotpink"),
        ("light grey", "lightgray"), ("dark blue", "darkblue"), ("burgundy", "burgundy"), ("forrest green", "forestgreen"),
        ("red", "red"), ("Red.", "red")
    ])
    func readsNamedColors(_ input: String, key: String) {
        guard case .color(let color) = InkGestureSemanticParser.parse(input) else {
            Issue.record("\(input) was not read as a color")
            return
        }
        #expect(color.key == key)
    }

    @Test(arguments: [("p", InkGestureTool.pen), ("P", .pen), ("e", .eraser), ("pencil", .pen)])
    func readsSingleLetterTools(_ input: String, tool: InkGestureTool) {
        #expect(InkGestureSemanticParser.parse(input) == .tool(tool))
    }

    @Test(arguments: [
        ("50pt", 50.0), ("100 pt", 100.0), ("0.5pt", 0.5), (".5 pt", 0.5), ("41 pt", 41.0), ("15pt", 15.0),
        ("1spt", 15.0), ("zopt", 20.0), ("9 pts", 9.0), ("18 points", 18.0), ("12pf", 12.0), ("200pt", 200.0)
    ])
    func readsAnyPointSize(_ input: String, width: Double) {
        #expect(InkGestureSemanticParser.parse(input) == .width(CGFloat(width)))
    }

    @Test(arguments: [
        "red pen", "redder", "12", "0 pt", "300 pt", "12 point font",
        "graph paper please", "hello", "", "12.5.1 pt", "blac", "l pt pt", "pt", "so", "is"
    ])
    func rejectsSemanticCollisions(_ input: String) {
        #expect(InkGestureSemanticParser.parse(input) == nil)
    }

    @Test func recognizesTwoQuickNearbyTipTaps() {
        let taps = [
            InkGestureTapRecord(location: CGPoint(x: 100, y: 120), timestamp: 4),
            InkGestureTapRecord(location: CGPoint(x: 106, y: 124), timestamp: 4.2)
        ]
        #expect(InkGestureClassifier.isQuickDoubleTap(taps))
    }

    @Test func rejectsATipBounce() {
        let taps = [
            InkGestureTapRecord(location: CGPoint(x: 100, y: 120), timestamp: 4),
            InkGestureTapRecord(location: CGPoint(x: 100, y: 124), timestamp: 4.02)
        ]
        #expect(!InkGestureClassifier.isQuickDoubleTap(taps))
    }

    @Test func rejectsSlowDistantOrExtraTipTaps() {
        let slow = [
            InkGestureTapRecord(location: .zero, timestamp: 1),
            InkGestureTapRecord(location: .zero, timestamp: 1.5)
        ]
        let distant = [
            InkGestureTapRecord(location: .zero, timestamp: 1),
            InkGestureTapRecord(location: CGPoint(x: 60, y: 0), timestamp: 1.2)
        ]
        #expect(!InkGestureClassifier.isQuickDoubleTap(slow))
        #expect(!InkGestureClassifier.isQuickDoubleTap(distant))
        #expect(!InkGestureClassifier.isQuickDoubleTap(slow + distant.prefix(1)))
    }

    @Test func recognizesPairedVerticalColorMark() {
        let first = stroke([(20, 10), (21, 45), (20, 82)], beganAt: 1, endedAt: 1.16)
        let second = stroke([(42, 12), (43, 48), (42, 80)], beganAt: 1.3, endedAt: 1.47)
        #expect(InkGestureClassifier.isColorCycleMark([first, second]))

        let rightFirst = stroke([(42, 12), (43, 48), (42, 80)], beganAt: 2, endedAt: 2.16)
        let leftSecond = stroke([(20, 10), (21, 45), (20, 82)], beganAt: 2.3, endedAt: 2.47)
        #expect(InkGestureClassifier.isColorCycleMark([rightFirst, leftSecond]))
    }

    @Test func rejectsElevenTextAndWidelySpacedVerticalLines() {
        let shortFirst = stroke([(20, 10), (20, 29)], beganAt: 1, endedAt: 1.1)
        let shortSecond = stroke([(29, 10), (29, 29)], beganAt: 1.2, endedAt: 1.3)
        let longFirst = stroke([(20, 10), (20, 80)], beganAt: 2, endedAt: 2.2)
        let distant = stroke([(105, 10), (105, 80)], beganAt: 2.3, endedAt: 2.5)

        #expect(!InkGestureClassifier.isColorCycleMark([shortFirst, shortSecond]))
        #expect(!InkGestureClassifier.isColorCycleMark([longFirst, distant]))
    }

    @Test func proposalCarriesStableConfirmationData() {
        let trigger = UUID()
        let proposal = InkGestureProposal(
            kind: .semantic(.color(.red)),
            bounds: CGRect(x: 20, y: 30, width: 80, height: 50),
            triggerStrokeIDs: [trigger]
        )

        #expect(proposal.triggerStrokeIDs == Set([trigger]))
        #expect(proposal.glow == .action)
        #expect(proposal.acceptsFingerTap(at: CGPoint(x: 18, y: 52)))
        #expect(!proposal.acceptsFingerTap(at: CGPoint(x: 0, y: 0)))
    }

    private func stroke(
        _ coordinates: [(CGFloat, CGFloat)],
        beganAt: TimeInterval = 0,
        endedAt: TimeInterval = 0.2
    ) -> InkGestureStrokeRecord {
        InkGestureStrokeRecord(
            points: coordinates.map { CGPoint(x: $0.0, y: $0.1) },
            beganAt: beganAt,
            endedAt: endedAt
        )
    }

    private func rectangleLoop(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        gap: CGFloat
    ) -> InkGestureStrokeRecord {
        stroke([
            (x + gap, y), (x + width / 2, y), (x + width, y),
            (x + width, y + height / 2), (x + width, y + height),
            (x + width / 2, y + height), (x, y + height),
            (x, y + height / 2), (x, y + gap)
        ])
    }
}

@MainActor
struct LoopClosureTests {
    private func content(in rect: CGRect) -> InkGestureStrokeRecord {
        InkGestureSession.record(for: InkGestureSynthesizer.line(from: CGPoint(x: rect.midX - 20, y: rect.midY), to: CGPoint(x: rect.midX + 20, y: rect.midY + 4)))
    }

    @Test func bigLoopMayStayOpenByMoreThanASmallOne() {
        // A 400 pt loop left 10% open: a 124 pt gap, twice the old fixed 64 pt limit.
        let big = CGRect(x: 100, y: 100, width: 368, height: 368)
        let bigLoop = InkGestureSession.record(for: InkGestureSynthesizer.loop(around: big, padding: 16, gapFraction: 0.1, wobble: 0.02))
        let bigEvaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [bigLoop], content: [content(in: big)])
        #expect(bigEvaluation.match != nil, "\(bigEvaluation.rejection ?? "")")
        #expect(bigEvaluation.closureGap > 64)

        // A 60 pt loop left 30% open is a C, not a loop.
        let small = CGRect(x: 100, y: 100, width: 28, height: 28)
        let smallLoop = InkGestureSession.record(for: InkGestureSynthesizer.loop(around: small, padding: 16, gapFraction: 0.3, wobble: 0.02))
        let smallEvaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [smallLoop], content: [content(in: small)])
        #expect(smallEvaluation.match == nil)
        #expect(smallEvaluation.rejection?.hasPrefix("loop open") == true)
    }

    @Test func permittedGapGrowsWithSize() {
        let sizes: [CGFloat] = [40, 80, 160, 320, 640]
        let gaps = sizes.map { InkGestureEnclosureRecognizer.permittedClosureGap(for: CGRect(x: 0, y: 0, width: $0, height: $0)) }
        #expect(gaps == gaps.sorted() && Set(gaps).count == gaps.count, "\(gaps)")
        #expect(gaps.last! > 64)
    }

    @Test func loopThatOvershootsItsStartIsClosed() {
        // The end runs well past the start, so the ends are far apart even though the loop crossed itself.
        let rect = CGRect(x: 100, y: 100, width: 168, height: 168)
        let loop = InkGestureSession.record(for: InkGestureSynthesizer.loop(around: rect, padding: 16, gapFraction: 0, wobble: 0.02, overshoot: 0.18))
        let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [loop], content: [content(in: rect)])
        #expect(evaluation.match != nil, "\(evaluation.rejection ?? "")")
        #expect(evaluation.closureGap < 10)
    }
}

@MainActor
struct LoopSweepTests {
    @Test func loopsGoAroundAndArrowsDoNot() {
        let loop = InkGestureSynthesizer.loop(around: CGRect(x: 0, y: 0, width: 300, height: 40), gapFraction: 0.05)
        let arrow = InkGestureSynthesizer.arrow(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 380, y: 500))
        #expect(abs(InkGestureEnclosureRecognizer.sweep(InkGestureSession.record(for: loop).points)) > 320)
        #expect(abs(InkGestureEnclosureRecognizer.sweep(InkGestureSession.record(for: arrow).points)) < 320)
    }
}

// Loops the iPad turned down as "loop open" before one took (tools/logs `problems`, 2026-11-25 to 30), and strokes
// near them that must stay writing. Played with no ink around, so a loop that passes every shape rule ends at
// "no ink inside".
struct RejectedLoopFixtureTests {
    struct Trace: Decodable, CustomTestStringConvertible, Sendable {
        let name: String
        let expect: String
        let note: String
        let rejected: String
        let gestureScale: Double
        let duration: Double
        let points: [[Double]]
        var testDescription: String { "\(name) \(note)" }
    }

    struct File: Decodable { let loops: [Trace] }

    static let all: [Trace] = (try? Fixture.json("ipad-rejected-loops", as: File.self).loops) ?? []

    @Test func fixtureLoaded() {
        #expect(Self.all.count == 12)
    }

    @Test(arguments: all)
    func replay(_ trace: Trace) {
        let points = trace.points.map { CGPoint(x: $0[0], y: $0[1]) }
        let record = InkGestureStrokeRecord(points: points, beganAt: 0, endedAt: trace.duration)
        let rejection = InkGestureEnclosureRecognizer.evaluate(enclosure: [record], content: [], scale: trace.gestureScale).rejection
        if trace.expect == "loop" {
            #expect(rejection == "no ink inside", "was \(trace.rejected)")
        } else {
            #expect(rejection != nil && rejection != "no ink inside", "\(rejection ?? "a loop")")
        }
    }
}
