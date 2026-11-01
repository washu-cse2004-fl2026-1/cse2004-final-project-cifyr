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

        let match = InkGestureEnclosureRecognizer.match(
            enclosure: loop,
            content: [inside, mostlyOutside]
        )

        #expect(match?.selectedStrokeIDs == Set([inside.id]))
        #expect(match?.closureGap ?? 100 < 24)
    }

    @Test func acceptsFreeformConcaveEnclosure() {
        let loop = stroke([
            (10, 35), (35, 8), (70, 18), (105, 4), (132, 42),
            (112, 78), (72, 68), (38, 92), (4, 65), (12, 42)
        ])
        let inside = stroke([(43, 42), (61, 50), (83, 43)])

        #expect(InkGestureEnclosureRecognizer.match(
            enclosure: loop,
            content: [inside]
        )?.selectedStrokeIDs == Set([inside.id]))
    }

    @Test func rejectsOpenArcAndThinScribble() {
        let openArc = stroke([(0, 50), (15, 15), (50, 0), (90, 12), (110, 45), (100, 80)])
        let thinScribble = stroke([
            (0, 0), (20, 3), (40, 0), (60, 3), (80, 0), (100, 3), (120, 0), (140, 3)
        ])
        let content = stroke([(40, 40), (55, 45)])

        #expect(InkGestureEnclosureRecognizer.match(enclosure: openArc, content: [content]) == nil)
        #expect(InkGestureEnclosureRecognizer.match(enclosure: thinScribble, content: [content]) == nil)
    }

    @Test func doesNotSelectStrokeWhoseBoundsOverlapButSamplesStayOutside() {
        let loop = rectangleLoop(x: 20, y: 20, width: 100, height: 80, gap: 8)
        let crossingOutside = stroke([(0, 10), (140, 10), (140, 55), (130, 55)])

        #expect(InkGestureEnclosureRecognizer.match(
            enclosure: loop,
            content: [crossingOutside]
        ) == nil)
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

    @Test func twoArcsFormAnEnclosure() {
        let top = stroke([(10, 60), (20, 20), (70, 5), (120, 20), (135, 60)], beganAt: 0)
        let bottom = stroke([(12, 64), (25, 100), (70, 115), (118, 100), (133, 66)], beganAt: 0.5)
        let inside = stroke([(45, 55), (70, 62), (100, 58)])
        let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [top, bottom], content: [inside])
        #expect(evaluation.match?.selectedStrokeIDs == [inside.id], "\(evaluation.rejection ?? "")")
    }

    @Test func twoStrokeArrowNeedsAHeadAtAnEnd() {
        let shaft = stroke([(100, 200), (180, 201), (260, 202)])
        let leftHead = stroke([(128, 178), (101, 200), (128, 224)])
        let rightHead = stroke([(232, 178), (260, 201), (232, 224)])
        let middleCaret = stroke([(165, 178), (180, 200), (195, 178)])
        let letterO = stroke([(300, 190), (320, 180), (340, 195), (320, 215), (300, 190)])
        #expect(InkGestureClassifier.twoStrokeArrowDirection(shaft: shaft, head: leftHead) == .left)
        #expect(InkGestureClassifier.twoStrokeArrowDirection(shaft: shaft, head: rightHead) == .right)
        #expect(InkGestureClassifier.twoStrokeArrowDirection(shaft: shaft, head: middleCaret) == nil)
        #expect(InkGestureClassifier.twoStrokeArrowDirection(shaft: shaft, head: letterO) == nil)
        #expect(InkGestureClassifier.twoStrokeArrowDirection(shaft: leftHead, head: shaft) == nil)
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

    @Test(arguments: [("p", InkGestureTool.pen), ("P", .pen), ("e", .eraser), ("h", .marker), ("pencil", .pen)])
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

    @Test func recognizesLeftAndRightUndoArrows() {
        let right = stroke([
            (5, 50), (45, 50), (95, 50), (72, 28), (95, 50), (72, 74)
        ])
        let left = stroke([
            (100, 50), (60, 50), (10, 50), (34, 27), (10, 50), (34, 73)
        ])

        #expect(InkGestureClassifier.arrowDirection(right) == .right)
        #expect(InkGestureClassifier.arrowDirection(left) == .left)
    }

    @Test func rejectsHorizontalLineChevronAndLetterZAsArrows() {
        let line = stroke([(0, 30), (35, 30), (70, 30), (105, 30), (140, 30)])
        let chevron = stroke([(10, 10), (55, 45), (10, 80), (55, 45), (10, 10)])
        let z = stroke([(0, 0), (90, 0), (0, 60), (90, 60), (0, 60)])

        #expect(InkGestureClassifier.arrowDirection(line) == nil)
        #expect(InkGestureClassifier.arrowDirection(chevron) == nil)
        #expect(InkGestureClassifier.arrowDirection(z) == nil)
    }

    @Test func proposalCarriesStableConfirmationData() {
        let trigger = UUID()
        let proposal = InkGestureProposal(
            kind: .semantic(.color(.red)),
            bounds: CGRect(x: 20, y: 30, width: 80, height: 50),
            triggerStrokeIDs: [trigger],
            generation: 7,
            createdAt: 12.5
        )
        let state = InkGestureTransientState.proposed(proposal)

        #expect(state.generation == 7)
        #expect(proposal.triggerStrokeIDs == Set([trigger]))
        #expect(proposal.glow == .action)
        #expect(proposal.acceptsFingerTap(at: CGPoint(x: 18, y: 52)))
        #expect(!proposal.acceptsFingerTap(at: CGPoint(x: 0, y: 0)))
    }

    @Test func staleRecognitionGenerationIsRejected() {
        var generations = InkGestureRecognitionGeneration()
        let first = generations.next()
        let second = generations.next()

        #expect(!generations.isCurrent(first))
        #expect(generations.isCurrent(second))

        generations.invalidate()
        #expect(!generations.isCurrent(second))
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
