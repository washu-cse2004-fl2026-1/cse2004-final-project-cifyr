import Foundation
import PencilKit
import Testing
@testable import Etch

// MARK: Waiting

// Polls `condition` every 10 ms until it holds or `timeout` passes; true when it held.
@discardableResult
func waitUntil(timeout: Duration = .seconds(4), isolation: isolated (any Actor)? = #isolation,
               _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !(await condition()) {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

// MARK: Gesture session

// An InkGestureSession on one page held in memory, written on with synthesized Pencil strokes.
@MainActor
final class GestureHarness {
    let tools: InkToolState
    let history = EditorHistoryController()
    let session: InkGestureSession
    let pageID = UUID()
    var drawing = PKDrawing()
    var paper = PaperStyle.blank
    var now: TimeInterval = 1_000

    // `traced` writes a gesture trace line per stroke, as the app does only with diagnostics on.
    init(recognizer: any InkGestureTextRecognizing = InkGestureTextRecognizer(), traced: Bool = false) {
        let suite = "EtchTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(traced, forKey: InkGestureTrace.enabledKey)
        tools = InkToolState(defaults: defaults)
        session = InkGestureSession(
            tools: tools,
            history: history,
            recognizer: recognizer,
            trace: InkGestureTrace(defaults: defaults, fileURL: TestScratch.file("\(suite).jsonl"))
        )
        session.environment = InkGestureSession.Environment(
            drawing: { [unowned self] _ in drawing },
            applyDrawing: { [unowned self] updated, _ in drawing = updated },
            paper: { [unowned self] _ in paper },
            setPaper: { [unowned self] updated, _ in paper = updated },
            now: { [unowned self] in now }
        )
        session.remoteMathPause = .zero
    }

    func pencil(_ strokes: [PKStroke]) {
        for stroke in strokes {
            let before = drawing
            let after = PKDrawing(strokes: before.strokes + [stroke])
            drawing = after
            session.strokeCommitted(pageID: pageID, before: before, after: after)
        }
    }

    @discardableResult
    func writeAndCircleAt(_ text: String) async -> [PKStroke] {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 120, y: 200))
        pencil(strokes)
        session.flushDeferred()
        pencil([InkGestureSynthesizer.loop(around: strokes.renderBounds)])
        await waitForRecognition()
        return strokes
    }

    func writeAndCircle(_ text: String, style: InkGestureSynthesizer.Style = .neat) async -> InkGestureActiveProposal? {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 120, y: 200), style: style)
        pencil(strokes)
        session.flushDeferred()
        pencil([InkGestureSynthesizer.loop(around: strokes.renderBounds)])
        await waitForRecognition()
        return session.proposal
    }

    func waitForRecognition() async {
        await waitUntil(timeout: .seconds(5)) { session.proposal?.isReading != true }
    }

    // Waits up to `offerTimeout` for an "=" to be offered, taps it, and waits for its answer or failure to show;
    // returns when nothing is offered in time. `explains` slides up onto Explain instead of tapping.
    func askForAnswer(within offerTimeout: Duration = .seconds(4), explains: Bool = false) async {
        await waitUntil(timeout: offerTimeout) { session.proposal?.mathStage == .offered }
        guard session.proposal?.mathStage == .offered else { return }
        await solveOfferedEquals(explains: explains)
        await waitUntil { session.proposal?.mathStage != .working }
    }

    // What the writer does to solve an offered "=": tap the "=" for its chips, then "Tap to solve" (or "steps").
    func solveOfferedEquals(explains: Bool = false) async {
        guard session.proposal?.mathStage == .offered else {
            Issue.record("no offered = to solve")
            return
        }
        await tapProposal()
        guard session.proposal?.showsMathAsk == true else {
            Issue.record("tapping the = didn't show Tap to solve")
            return
        }
        await session.confirmProposal(explains: explains)
    }

    // For a case that must offer nothing: once `read` says the reading is done, a short grace in which a late offer is
    // still taken up (and fails the test), instead of askForAnswer waiting out its whole timeout.
    func askForAnswerExpectingNone(after read: () async -> Bool, grace: Duration = .milliseconds(300)) async {
        await waitUntil(read)
        await askForAnswer(within: grace)
    }

    func tapProposal() async {
        guard let bounds = session.proposal?.proposal.bounds else {
            Issue.record("no proposal to tap")
            return
        }
        await session.fingerTap(pageID: pageID, point: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

// Stands in for a slow PencilKit read so the timing paths can be tested deterministically.
struct DelayedRecognizer: InkGestureTextRecognizing {
    let text: String
    let delay: Duration

    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        try? await Task.sleep(for: delay)
        return text
    }
}

// The hints a stubbed math reader was asked with, in order.
actor HintLog {
    private(set) var hints: [MathHint] = []
    func add(_ hint: MathHint) { hints.append(hint) }
}

// MARK: Randomness

// SplitMix64: the same seed gives the same run on every machine.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: Math verdicts

func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

// MARK: Files

// Files in the test bundle's Fixtures folder.
enum Fixture {
    private final class Marker {}

    struct Missing: Error, CustomStringConvertible {
        let name: String
        var description: String { "\(name) is not in the test bundle" }
    }

    static func url(_ name: String, _ fileExtension: String) throws -> URL {
        guard let url = Bundle(for: Marker.self).url(forResource: name, withExtension: fileExtension) else {
            throw Missing(name: "\(name).\(fileExtension)")
        }
        return url
    }

    static func drawing(_ name: String) throws -> PKDrawing {
        try PKDrawing(data: Data(contentsOf: url(name, "drawing")))
    }

    // In the order they were written.
    static func strokes(_ name: String) throws -> [PKStroke] {
        try drawing(name).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
    }

    static func json<Value: Decodable>(_ name: String, as type: Value.Type = Value.self) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url(name, "json")))
    }
}

// MARK: Strokes

extension InkGestureSynthesizer {
    // `passes` up-and-down passes `amplitude` tall moving right across `width`, drawn in `duration` seconds.
    static func wiggle(at origin: CGPoint, passes: Int, amplitude: CGFloat, width: CGFloat, duration: TimeInterval,
                       start: Date = Date()) -> PKStroke {
        let points = (0...passes).map { index in
            CGPoint(x: origin.x + width * CGFloat(index) / CGFloat(passes), y: origin.y + (index % 2 == 0 ? 0 : amplitude))
        }
        return polyline(points, start: start, pointsPerSecond: points.pathLength / CGFloat(duration))
    }

    // A checkmark from the box's left middle, past its top-right corner.
    static func tick(in box: CGRect, start: Date = Date()) -> PKStroke {
        polyline([
            CGPoint(x: box.minX + 4, y: box.midY), CGPoint(x: box.minX + 10, y: box.maxY - 3), CGPoint(x: box.maxX + 4, y: box.minY - 8)
        ], start: start, pointsPerSecond: 300)
    }
}

// A problem as the writer's "=" cuts it out: the last two strokes are the "=", and MathRegion finds what's left of it.
@MainActor
enum EqualsFixture {
    static func region(of strokes: [PKStroke]) -> MathRegion.Region? {
        region(of: strokes.map(InkGestureSession.record(for:)))
    }

    static func region(of records: [InkGestureStrokeRecord]) -> MathRegion.Region? {
        let equals = Array(records.suffix(2))
        return MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) }, equalsStrokes: equals,
                                 in: Array(records.dropLast(2)))
    }

    // The region's strokes, as the picture sent to a reader is drawn from them.
    static func strokes(of region: MathRegion.Region, in strokes: [PKStroke]) -> [PKStroke] {
        let ids = Set(region.strokes.map(\.id))
        return strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) }
    }
}

// One temp folder per test run, under which tests make their own; runs older than half a day are cleared, so files from
// crashed or killed runs don't pile up in the simulator.
enum TestScratch {
    static let root: URL = {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("EtchTestScratch", isDirectory: true)
        let fileManager = FileManager.default
        let stale = Date.now.addingTimeInterval(-43_200)
        let runs = (try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for run in runs where ((try? run.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < stale {
            try? fileManager.removeItem(at: run)
        }
        let root = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            Issue.record("Could not make the test scratch folder \(root.path): \(error)")
        }
        return root
    }()

    // A new folder's URL, not yet made; most callers hand it to code that makes it.
    static func directory(_ prefix: String = "dir") -> URL {
        root.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    // A file's URL in the run's folder; `name` is used as given, so callers keep it unique.
    static func file(_ name: String) -> URL {
        root.appendingPathComponent(name, isDirectory: false)
    }

    // A new file's URL with a unique name ending in `.fileExtension`.
    static func uniqueFile(_ prefix: String = "file", fileExtension: String) -> URL {
        root.appendingPathComponent("\(prefix)-\(UUID().uuidString).\(fileExtension)", isDirectory: false)
    }
}
