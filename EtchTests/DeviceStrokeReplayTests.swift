import PencilKit
import Testing
@testable import Etch

// Replays a page of real Apple Pencil attempts captured on an iPad Air (5th gen) through the session, stroke by stroke.
@MainActor
struct DeviceStrokeReplayTests {
    private static let commandStrokes: [Int: InkGestureSemanticAction] = [
        24: .color(.red), 30: .width(12), 71: .color(.red), 74: .color(.red),
        84: .color(.red), 89: .color(.red), 95: .color(.blue), 108: .color(.red)
    ]
    // Deliberate tip double taps; #31-33 arrived 20-30 ms apart, which is the tip bouncing.
    private static let doubleTapEnds: Set<Int> = [6, 36, 39, 59, 62, 66, 100]
    // Switching now takes three taps; three of the attempts above had a third tap right after the pair.
    private static let tripleTapEnds: Set<Int> = [7, 37, 63]

    @Test func realCircledWordsBecomeCommandsAndOnlyTripleTapsToggle() async throws {
        let url = try #require(Bundle(for: FixtureBundleMarker.self).url(forResource: "ipad-air-attempts", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: url)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        #expect(strokes.count == 109)

        let harness = GestureHarness()
        // Written at the page-fit zoom of an iPad Air in portrait.
        harness.session.environment.zoomScale = { 0.5 }
        var commands: [Int: InkGestureSemanticAction] = [:]
        var toggles: Set<Int> = []
        for (index, stroke) in strokes.enumerated() {
            harness.now = InkGestureSession.record(for: stroke).endedAt
            harness.pencil([stroke])
            if harness.tools.tool != .pen {
                toggles.insert(index)
                harness.tools.tool = .pen
            }
            if harness.session.proposal?.isReading == true { await harness.waitForRecognition() }
            if case .semantic(let action) = harness.session.proposal?.proposal.kind { commands[index] = action }
        }

        for (index, action) in Self.commandStrokes.sorted(by: { $0.key < $1.key }) {
            #expect(commands[index] == action, "stroke #\(index)")
        }
        #expect(toggles == Self.tripleTapEnds, "toggled at \(toggles.sorted()); pairs were \(Self.doubleTapEnds.sorted())")
    }
}

private final class FixtureBundleMarker {}
