import PencilKit
import Testing
@testable import Etch

struct CenterlineTests {
    @Test func wideInkBecomesAThinEvenLineThroughItsMiddle() {
        let strokes = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 100, y: 300), ink: PKInk(.marker, color: .systemYellow), width: 30)
        let centerline = InkGestureTextRecognizer.centerline(of: strokes)
        #expect(centerline.strokes.count == strokes.count)
        for (original, thin) in zip(strokes, centerline.strokes) {
            #expect(thin.ink.inkType == .monoline)
            #expect(Array(thin.path).allSatisfy { $0.size.width == InkGestureTextRecognizer.centerlineWidth })
            let originalPoints = original.path.map(\.location)
            let originalBounds = originalPoints.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            let thinBounds = thin.path.map(\.location).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            #expect(abs(thinBounds.midX - originalBounds.midX) < 2 && abs(thinBounds.midY - originalBounds.midY) < 2)
            #expect(thin.renderBounds.width < original.renderBounds.width, "the 30 pt width is gone")
        }
    }
}

struct CommandChoiceTests {
    @Test func topReadingWinsWhenItIsACommand() {
        #expect(InkGestureSemanticParser.choose(from: ["red", "blue"]) == "red")
    }

    @Test func searchMatchIsUsedWhenTheTopReadingIsNotACommand() {
        #expect(InkGestureSemanticParser.choose(from: ["tea", "teal"]) == "teal")
        #expect(InkGestureSemanticParser.choose(from: ["Mary", "navy", "navy blue"]) == "navy blue", "same color, longest name")
    }

    @Test func matchesThatDisagreeAreNotGuessed() {
        #expect(InkGestureSemanticParser.choose(from: ["bak", "black", "blank"]) == "bak")
        #expect(InkGestureSemanticParser.choose(from: ["hello"]) == "hello")
        #expect(InkGestureSemanticParser.choose(from: [""]) == nil)
        // A zigzag circled on the iPad offered "Tap for highlighter".
        #expect(InkGestureSemanticParser.choose(from: ["", "highlighter"]) == nil, "no text read means no command")
        #expect(InkGestureSemanticParser.parse(InkGestureSemanticParser.choose(from: ["mw", "highlighter"]) ?? "") == nil)
        #expect(InkGestureSemanticParser.parse("m") == nil)
        #expect(InkGestureSemanticParser.parse("h") == nil)
    }

    @Test func vocabularyHasColorsWithSpacesButNoSingleLetters() {
        let vocabulary = InkGestureSemanticParser.searchVocabulary
        #expect(vocabulary.contains("forest green"))
        #expect(vocabulary.contains("eraser"))
        #expect(!vocabulary.contains("p"))
    }
}

// Runs PencilKit's real handwriting reader on synthesized writing.
@MainActor
struct HandwritingSearchTests {
    // These scrawls are misread on top ("tea", "back", "clue") but PencilKit's search still finds the word.
    @Test(arguments: [("teal", UInt64(3)), ("black", UInt64(3)), ("blue", UInt64(29))])
    func scrawledCommandsAreFoundBySearch(word: String, seed: UInt64) async throws {
        let style = InkGestureSynthesizer.Style(xHeight: 26, slant: 0.25, jitter: 0.14, letterSpacing: 0.18, pointsPerSecond: 500, seed: seed)
        let strokes = InkGestureSynthesizer.handwriting(word, origin: CGPoint(x: 100, y: 300), style: style)
        let readings = await InkGestureTextRecognizer().readings(
            drawing: PKDrawing(strokes: strokes),
            strokeIDs: Set(strokes.map(\.id)),
            vocabulary: InkGestureSemanticParser.searchVocabulary
        ) { InkGestureSemanticParser.parse($0) != nil }
        let chosen = try #require(InkGestureSemanticParser.choose(from: readings))
        #expect(InkGestureSemanticParser.parse(chosen) == InkGestureSemanticParser.parse(word), "readings \(readings)")
    }

    @Test(arguments: ["bread", "tealight", "penny", "gridlock", "undone"])
    func ordinaryWordsStayOrdinary(word: String) async {
        let strokes = InkGestureSynthesizer.handwriting(word, origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 26, slant: 0.25, jitter: 0.14))
        let readings = await InkGestureTextRecognizer().readings(
            drawing: PKDrawing(strokes: strokes),
            strokeIDs: Set(strokes.map(\.id)),
            vocabulary: InkGestureSemanticParser.searchVocabulary
        ) { InkGestureSemanticParser.parse($0) != nil }
        #expect(InkGestureSemanticParser.parse(InkGestureSemanticParser.choose(from: readings) ?? "") == nil, "readings \(readings)")
    }

    @Test(arguments: [
        ("forest green", PKInk(.marker, color: .systemYellow), CGFloat(30)),
        ("red", PKInk(.marker, color: .systemOrange), CGFloat(40)),
        ("12 pt", PKInk(.fountainPen, color: .systemBlue), CGFloat(12))
    ])
    func wideInkCommandsWork(word: String, ink: PKInk, width: CGFloat) async {
        let harness = GestureHarness(recognizer: InkGestureTextRecognizer(searchBudget: .seconds(10)))
        let strokes = InkGestureSynthesizer.handwriting(word, origin: CGPoint(x: 120, y: 200), style: .init(xHeight: 34), ink: ink, width: width)
        harness.pencil(strokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        await harness.waitForRecognition()
        guard case .semantic(let action) = harness.session.proposal?.proposal.kind else {
            Issue.record("\(word) offered \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        #expect(action == InkGestureSemanticParser.parse(word))
    }

    @Test func scrawledTealLoopedOnThePageOffersTeal() async {
        // What the search finds, not how fast: on a busy Mac the tap's 450 ms ran out before "teal" was tried.
        let harness = GestureHarness(recognizer: InkGestureTextRecognizer(searchBudget: .seconds(10)))
        let style = InkGestureSynthesizer.Style(xHeight: 26, slant: 0.25, jitter: 0.14, letterSpacing: 0.18, pointsPerSecond: 500, seed: 3)
        let proposal = await harness.writeAndCircle("teal", style: style)
        guard case .semantic(.color(let color)) = proposal?.proposal.kind else {
            Issue.record("offered \(String(describing: proposal?.proposal.kind)), read \(proposal?.recognizedText ?? "nil")")
            return
        }
        #expect(color.key == "teal")
    }
}

@MainActor
struct SearchLimitTests {
    // A circled paragraph is a selection, not a command; searching every command word through it took 21 s on an iPad.
    @Test func circledParagraphsSkipTheCommandSearch() async {
        let strokes = (0..<3).flatMap { line in
            InkGestureSynthesizer.handwriting("the quick brown fox", origin: CGPoint(x: 100, y: 300 + CGFloat(line) * 50))
        }
        #expect(strokes.count > InkGestureTextRecognizer.searchStrokeLimit)
        let started = ContinuousClock.now
        let readings = await InkGestureTextRecognizer().readings(
            drawing: PKDrawing(strokes: strokes),
            strokeIDs: Set(strokes.map(\.id)),
            vocabulary: InkGestureSemanticParser.searchVocabulary
        ) { InkGestureSemanticParser.parse($0) != nil }
        #expect(readings.count == 1, "only the plain reading: \(readings)")
        #expect(ContinuousClock.now - started < .seconds(3))
    }
}

struct NearestCandidateTests {
    @Test func closestSpellingsComeFirstAndFarWordsAreDropped() {
        let vocabulary = InkGestureSemanticParser.searchVocabulary
        #expect(InkGestureTextRecognizer.nearest(to: "tea", in: vocabulary, limit: 12).first == "teal")
        #expect(InkGestureTextRecognizer.nearest(to: "back", in: vocabulary, limit: 12).prefix(3).contains("black"))
        #expect(InkGestureTextRecognizer.nearest(to: "clue", in: vocabulary, limit: 12).prefix(3).contains("blue"))
        #expect(InkGestureTextRecognizer.nearest(to: "forest been", in: vocabulary, limit: 12).contains("forest green"))
        #expect(InkGestureTextRecognizer.nearest(to: "xyzzyq", in: vocabulary, limit: 12).isEmpty)
        #expect(InkGestureTextRecognizer.nearest(to: "a", in: vocabulary, limit: 50).count <= 50)
    }
}
