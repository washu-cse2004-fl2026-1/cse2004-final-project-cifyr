import SwiftUI
import PencilKit
import Testing
@testable import Etch

@MainActor
struct MotionTests {
    private func capturingDissolves(_ harness: GestureHarness) -> () -> [[PKStroke]] {
        var dissolved: [[PKStroke]] = []
        harness.session.environment.dissolveInk = { strokes, _ in dissolved.append(strokes) }
        return { dissolved }
    }

    @Test func confirmedWordAndLoopDissolveTogether() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        let proposal = await harness.writeAndCircle("red")
        let word = proposal?.selectedStrokeIDs ?? []
        let loop = proposal?.proposal.triggerStrokeIDs ?? []
        await harness.tapProposal()
        let strokes = dissolved().flatMap { $0 }
        // The loop is recolored for its exit, which makes new strokes; the written word leaves as itself.
        #expect(word.isSubset(of: Set(strokes.map(\.id))))
        #expect(strokes.count == word.count + loop.count)
        #expect(strokes.contains { $0.ink.color != .black }, "the loop leaves in the dashed line's color")
    }

    @Test func deletedSelectionDissolves() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let selected = harness.session.selection?.strokeIDs ?? []
        #expect(!selected.isEmpty)
        harness.session.deleteSelection()
        #expect(Set(dissolved().last?.map(\.id) ?? []) == selected)
    }

    @Test func dismissedProposalsDoNotDissolve() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        await harness.writeAndCircle("red")
        harness.session.dismissProposal(reason: "test")
        #expect(dissolved().isEmpty, "ink kept as ink stays put")
    }

    @Test func resamplingKeepsEndsAndSpacing() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 30)]
        let points = line.resampled(count: 5)
        #expect(points.count == 5)
        #expect(points.first == CGPoint(x: 0, y: 0))
        #expect(abs(points.last!.x - 10) < 0.001 && abs(points.last!.y - 30) < 0.001)
        #expect(abs(points[2].x - 10) < 0.001 && abs(points[2].y - 10) < 0.001, "halfway along the 40 pt path")
        #expect([CGPoint(x: 3, y: 4)].resampled(count: 3) == Array(repeating: CGPoint(x: 3, y: 4), count: 3))
    }
}

// Seen on the iPad: the selection bar's duplicate fan, drawn past the bar's frame, was cut off by the sketch-in's mask.
@MainActor
struct GraphiteRevealMaskTests {
    // A 40 pt square with a red overlay 100 pt above its centre (past the wipe's 40 pt overhang, as the fan's options
    // are), inside a 300 pt canvas; the alpha at the overlay's middle.
    private func overlayAlpha(settled: Bool) throws -> UInt8 {
        let view = ZStack {
            Color.clear
            Color.blue.frame(width: 40, height: 40)
                .overlay { Color.red.frame(width: 20, height: 20).offset(y: -100) }
                .modifier(GraphiteReveal(progress: 1, edge: .top, seed: "test", settled: settled))
        }
        .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // The overlay's centre is at (150, 50) from the top.
        context.draw(image, in: CGRect(x: -150, y: 50 - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        return pixel[3]
    }

    @Test func aSettledRevealLetsOverlaysReachPastTheView() throws {
        #expect(try overlayAlpha(settled: false) == 0, "while masked, the overlay is clipped (the bug)")
        #expect(try overlayAlpha(settled: true) > 200, "once drawn in, the overlay shows")
    }
}
