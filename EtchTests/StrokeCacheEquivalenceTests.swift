import Foundation
import PencilKit
import Testing
import UIKit
@testable import Etch

// The stroke caches on the commit path must not change what a stroke does. These run the same random pages and
// gestures through a session with its caches and one without, and the bounds cache against PencilKit's own bounds.
@MainActor
@Suite(.serialized)
struct StrokeCacheEquivalenceTests {
    @Test(arguments: Array(UInt64(1)...4))
    func boundsCacheFindsWhatRenderBoundsFinds(seed: UInt64) {
        var random = StoreFuzzTests.SeededRandom(state: seed)
        var strokes = Self.page(strokes: 400, random: &random).strokes
        var cache = StrokeBoundsCache()
        for round in 0..<4 {
            if round == 2 {
                // The endless canvas's ink shift keeps IDs and changes transforms; the cache must not hand back old bounds.
                strokes = NotebookCanvasLayout.shiftedInk(PKDrawing(strokes: strokes), by: 512).strokes
            }
            if round == 3 {
                for index in strokes.indices where index % 7 == 0 {
                    strokes[index].transform = strokes[index].transform.concatenating(CGAffineTransform(translationX: 40, y: -25))
                }
            }
            let drawing = PKDrawing(strokes: strokes)
            for _ in 0..<40 {
                let area = CGRect(
                    x: CGFloat.random(in: -100...1_600, using: &random),
                    y: CGFloat.random(in: -100...1_400, using: &random),
                    width: CGFloat.random(in: 0...300, using: &random),
                    height: CGFloat.random(in: 0...200, using: &random)
                )
                let plain = drawing.strokes.filter { $0.renderBounds.intersects(area) }.map(\.id)
                #expect(cache.strokes(in: drawing, intersecting: area).map(\.id) == plain, "round \(round), area \(area)")
                #expect(cache.containsStroke(in: drawing, intersecting: area) == !plain.isEmpty, "round \(round), area \(area)")
            }
            for stroke in strokes.prefix(50) {
                #expect(cache.bounds(of: stroke) == stroke.renderBounds)
            }
        }
    }

    // Writing, "=", ticks in boxes, scratch-outs, lines, bar pairs, dials and loops, written over a random page: a
    // session with its caches ends every gesture where one without them does.
    @Test(arguments: Array(UInt64(1)...4))
    func gesturesEndTheSameWithAndWithoutCaches(seed: UInt64) async {
        var random = StoreFuzzTests.SeededRandom(state: seed &* 7_919)
        let page = Self.page(strokes: 350, random: &random)
        let cached = GestureHarness(recognizer: DelayedRecognizer(text: "", delay: .zero))
        let plain = GestureHarness(recognizer: DelayedRecognizer(text: "", delay: .zero))
        plain.session.usesStrokeCaches = false
        var inputs = Set(page.strokes.map(\.id))
        for harness in [cached, plain] {
            harness.drawing = page
            // A reader that is never asked (no read ahead) lets an "=" be offered whatever ink is above it.
            harness.session.environment.mathReader = { { _, _ in throw CancellationError() } }
        }
        var outcomes: [String: Int] = [:]
        var clock = Date()
        for step in 0..<28 {
            // After every stroke already on the page, the session's own included (those are dated when made).
            let gesture = Self.gesture(step: step, start: max(clock, Date()), random: &random)
            clock = gesture.strokes.flatMap { $0 }.map(\.path.creationDate).max()!.addingTimeInterval(30)
            inputs.formUnion(gesture.strokes.flatMap { $0 }.map(\.id))
            for harness in [cached, plain] {
                for part in gesture.strokes {
                    harness.pencil(part)
                    harness.now += 0.3
                }
            }
            // Lets the "=" offer and any reading finish in both before they're compared.
            for _ in 0..<(gesture.name == "equals" ? 150 : 5) {
                if gesture.name == "equals", [cached, plain].allSatisfy({ $0.session.proposal?.mathStage != nil }) { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            for harness in [cached, plain] {
                harness.session.flushDeferred()
                harness.now += 5
            }
            try? await Task.sleep(for: .milliseconds(10))
            let expected = Self.snapshot(plain, inputs: inputs)
            #expect(Self.snapshot(cached, inputs: inputs) == expected, "seed \(seed), step \(step): \(gesture.name)")
            outcomes["\(gesture.name):\(plain.session.proposal?.label ?? plain.history.newestName ?? "-")", default: 0] += 1
        }
        print("ETCH-EQUIV seed \(seed) outcomes \(outcomes.sorted { $0.key < $1.key })")
    }

    // Strokes are dated in the order written, as PencilKit dates them: the page in the past, each gesture after all ink
    // before it. Left to the synthesizer, page ink would be dated seconds ahead and an "=" bar would not be the newest.
    private static let written = Date().addingTimeInterval(-1_000_000)

    // Each kind of gesture the changed paths judge, in turn, at random places on and off the page's writing.
    private static func gesture(step: Int, start: Date, random: inout StoreFuzzTests.SeededRandom) -> (name: String, strokes: [[PKStroke]]) {
        let later = start.addingTimeInterval(20)
        let inWriting = CGPoint(x: CGFloat.random(in: 80...1_100, using: &random), y: CGFloat.random(in: 120...700, using: &random))
        let open = CGPoint(x: CGFloat.random(in: 80...900, using: &random), y: CGFloat.random(in: 1_100...1_400, using: &random))
        let spot = Bool.random(using: &random) ? inWriting : open
        switch step % 9 {
        case 0:
            return ("word", [InkGestureSynthesizer.handwriting(["ion", "milk", "flux", "ab"].randomElement(using: &random)!, origin: spot, start: start)])
        case 1:
            // Most in rows of their own, where the = is offered; some among writing, where it mostly isn't.
            let row = CGPoint(x: min(spot.x, 600), y: 1_700 + CGFloat(step / 9) * 90)
            let origin = step % 27 == 19 ? spot : row
            return ("equals", [InkGestureSynthesizer.handwriting(["12+7=", "3+4=", "9-5="].randomElement(using: &random)!, origin: origin, start: start)])
        case 2:
            let box = CGRect(x: spot.x, y: spot.y, width: 26, height: 26)
            let boxStroke = InkGestureSynthesizer.polyline([
                CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY + 1), CGPoint(x: box.maxX - 1, y: box.maxY),
                CGPoint(x: box.minX + 1, y: box.maxY - 1), CGPoint(x: box.minX, y: box.minY + 3)
            ], start: start)
            let words = InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: box.maxX + 16, y: box.maxY - 4), start: start.addingTimeInterval(2))
            return ("tick", [[boxStroke] + words, [CheckboxTests.tick(in: boxStroke.renderBounds, start: later)]])
        case 3:
            let word = InkGestureSynthesizer.handwriting("milk", origin: spot, start: start)
            let bounds = InkGestureSynthesizer.bounds(of: word)
            let wiggle = QuickWiggleEraseTests.wiggle(at: CGPoint(x: bounds.minX - 4, y: bounds.minY - 4), passes: 9,
                                                      amplitude: bounds.height + 8, width: bounds.width + 8, duration: 0.5, start: later)
            return ("scratch", [word, [wiggle]])
        case 4:
            let length = CGFloat.random(in: 120...400, using: &random)
            return ("line", [[InkGestureSynthesizer.line(from: spot, to: CGPoint(x: spot.x + length, y: spot.y + 2), start: start)]])
        case 5:
            return ("bars", [ColorBarVariantTests.pair(ColorBarVariantTests.Bars(name: "upright"), x: spot.x, top: spot.y, start: start)])
        case 6:
            let circle = InkGestureSynthesizer.loop(around: CGRect(origin: spot, size: .zero), padding: 42, gapFraction: 0.02, start: start)
            let stem = InkGestureSynthesizer.line(from: CGPoint(x: spot.x - 46, y: spot.y), to: CGPoint(x: spot.x + 46, y: spot.y),
                                                  start: start.addingTimeInterval(0.6))
            return ("dial", [[circle, stem]])
        case 7:
            let area = CGRect(x: spot.x, y: spot.y, width: CGFloat.random(in: 60...240, using: &random), height: 50)
            return ("loop", [[InkGestureSynthesizer.loop(around: area, start: start)]])
        default:
            return ("taps", [[InkGestureSynthesizer.tap(at: spot, start: start),
                              InkGestureSynthesizer.tap(at: CGPoint(x: spot.x + 4, y: spot.y + 2), start: start.addingTimeInterval(0.2))]])
        }
    }

    // A page of writing in rows with gaps, some of it moved by transforms, like a page after moves and resizes.
    private static func page(strokes count: Int, random: inout StoreFuzzTests.SeededRandom) -> PKDrawing {
        let phrases = ["the quick brown fox", "membrane transport", "x = 4", "notes on signals", "fig 3"]
        var strokes: [PKStroke] = []
        while strokes.count < count {
            let origin = CGPoint(x: CGFloat.random(in: 40...1_100, using: &random), y: CGFloat.random(in: 100...760, using: &random))
            var written = InkGestureSynthesizer.handwriting(phrases.randomElement(using: &random)!, origin: origin,
                                                            start: Self.written.addingTimeInterval(Double(strokes.count) * 10))
            if Int.random(in: 0..<5, using: &random) == 0 {
                let shift = CGAffineTransform(translationX: CGFloat.random(in: -30...30, using: &random), y: CGFloat.random(in: -20...20, using: &random))
                written = written.map { InkGestureSession.copy($0, transformedBy: shift) }
            }
            strokes += written
        }
        return PKDrawing(strokes: Array(strokes.prefix(count)))
    }

    // What a gesture left: the written strokes still on the page by ID, the ones the session made by their bounds
    // (their IDs are new in each session), and what's offered or open.
    private static func snapshot(_ harness: GestureHarness, inputs: Set<UUID>) -> String {
        let strokes = harness.drawing.strokes
        let kept = strokes.filter { inputs.contains($0.id) }.map(\.id.uuidString)
        let made = strokes.filter { !inputs.contains($0.id) }.map { describe($0.renderBounds) }
        var lines = ["kept \(kept.count): \(kept.joined(separator: ",").hashValue)", "made \(made)"]
        let madeBounds = Dictionary(strokes.filter { !inputs.contains($0.id) }.map { ($0.id, describe($0.renderBounds)) }) { a, _ in a }
        // Sets print in no fixed order, and a stroke the session made goes by its bounds.
        func names(_ ids: Set<UUID>) -> [String] {
            ids.map { inputs.contains($0) ? $0.uuidString : "made \(madeBounds[$0] ?? "?")" }.sorted()
        }
        if let current = harness.session.proposal {
            var kind = String(describing: current.proposal.kind)
            if case .selection(let ids) = current.proposal.kind { kind = "selection \(names(ids))" }
            lines.append("proposal \(current.label) \(kind) \(describe(current.proposal.bounds)) "
                + "triggers \(names(current.proposal.triggerStrokeIDs)) selected \(names(current.selectedStrokeIDs)) "
                + "math \(String(describing: current.mathStage))")
        }
        lines.append("selection \(names(harness.session.selection?.strokeIDs ?? []))")
        lines.append("menu \(harness.session.menu != nil)")
        lines.append("undo \(harness.history.newestName ?? "-") canUndo \(harness.history.canUndo)")
        return lines.joined(separator: "\n")
    }

    private static func describe(_ rect: CGRect) -> String {
        String(format: "%.2f,%.2f,%.2f,%.2f", rect.minX, rect.minY, rect.width, rect.height)
    }
}

