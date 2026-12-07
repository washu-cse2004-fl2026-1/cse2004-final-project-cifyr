import SwiftUI
import Testing
@testable import Etch

struct GraphiteSketchTests {
    private let rect = CGRect(x: 20, y: 30, width: 300, height: 80)

    private func allPoints(_ passes: [SketchPass]) -> [CGPoint] { passes.flatMap(\.points) }

    /// Distance from `p` to the nearest segment of the polyline.
    private func distance(_ p: CGPoint, to polyline: [CGPoint], closed: Bool) -> CGFloat {
        let count = closed ? polyline.count : polyline.count - 1
        return (0..<count).map { i in
            GraphiteSketch.distance(from: p, toSegment: polyline[i], polyline[(i + 1) % polyline.count])
        }.min() ?? .infinity
    }

    // MARK: Determinism

    @Test func splitMix64MatchesReferenceVector() {
        var rng = SketchRNG(seed: 0)
        #expect(rng.next() == 0xE220_A839_7B1D_CDAF, "SplitMix64 seeded with 0 starts with this value")
    }

    @Test func sameSeedGivesIdenticalPoints() {
        let geometries: [SketchGeometry] = [
            .line(from: .leading, to: .trailing), .roundedRect(cornerRadius: 14), .capsule, .ellipse,
            .loop(turns: 1.08, startAngle: -2.6, squareness: 0.55),
            .polyline([UnitPoint(x: 0, y: 0), UnitPoint(x: 1, y: 0.5), UnitPoint(x: 0, y: 1)], closed: true),
        ]
        for geometry in geometries {
            let a = GraphiteSketch.passes(for: geometry, in: rect, seed: "island", width: 1.5, wobble: 1)
            let b = GraphiteSketch.passes(for: geometry, in: rect, seed: "island", width: 1.5, wobble: 1)
            #expect(!a.isEmpty)
            #expect(a == b, "\(geometry) must redraw identically for the same seed")
        }
        for name in GraphiteIconName.allCases {
            #expect(GraphiteIcons.passes(for: name) == GraphiteIcons.passes(for: name), "icon \(name) is stable")
        }
    }

    // Icons are cached; what a view gets must be exactly what drawing the icon gives, for every input that varies.
    @Test func cachedIconsMatchAFreshDrawing() {
        for name in GraphiteIconName.allCases {
            for wobble: CGFloat in [0, 0.6, 1] {
                for accent: GraphiteInk? in [nil, .pencilBlue, .pencilRed] {
                    for seed in ["", "island", "row-1", "row-2"] {
                        let fresh = GraphiteIcons.drawnPasses(for: name, wobble: wobble, accent: accent, seed: seed)
                        #expect(GraphiteIcons.passes(for: name, wobble: wobble, accent: accent, seed: seed) == fresh,
                                "\(name) wobble \(wobble) accent \(String(describing: accent)) seed \(seed)")
                        #expect(GraphiteIcons.passes(for: name, wobble: wobble, accent: accent, seed: seed) == fresh, "from the cache")
                    }
                }
            }
        }
        #expect(GraphiteIcons.passes(for: .pencil, seed: "a") != GraphiteIcons.passes(for: .pencil, seed: "b"), "seeds stay apart")
        #expect(GraphiteIcons.passes(for: .pencil, accent: .pencilBlue) != GraphiteIcons.passes(for: .pencil, accent: .pencilRed),
                "accents stay apart")
    }

    @Test func differentSeedsDiffer() {
        let geometries: [SketchGeometry] = [.line(from: .leading, to: .trailing), .roundedRect(cornerRadius: 14), .ellipse,
                                            .loop()]
        for geometry in geometries {
            let a = GraphiteSketch.passes(for: geometry, in: rect, seed: "row:1", width: 1.5, wobble: 1)
            let b = GraphiteSketch.passes(for: geometry, in: rect, seed: "row:2", width: 1.5, wobble: 1)
            #expect(a != b, "\(geometry) should wobble differently for different seeds")
        }
    }

    // MARK: Bounds

    @Test func lineWobbleStaysWithinBound() {
        for length: CGFloat in [6, 30, 120, 600] {
            for wobble: CGFloat in [0.3, 1, 2.5] {
                for seed in 0..<40 {
                    let a = CGPoint(x: 10, y: 50), b = CGPoint(x: 10 + length * 0.8, y: 50 + length * 0.6)
                    var rng = SketchRNG("line\(seed)")
                    let bound = GraphiteSketch.lineBound(length: length, wobble: wobble)
                    for p in GraphiteSketch.lineCurve(from: a, to: b, wobble: wobble, rng: &rng) {
                        let d = GraphiteSketch.distance(from: p, toSegment: a, b)
                        #expect(d <= bound, "line len \(length) wobble \(wobble) seed \(seed) strayed \(d) > \(bound)")
                    }
                }
            }
        }
    }

    @Test func zeroWobbleIsAStraightSinglePass() {
        let passes = GraphiteSketch.passes(for: .line(from: .leading, to: .trailing), in: rect, seed: "flat", width: 1,
                                           wobble: 0)
        #expect(passes.count == 1, "the second pass is skipped when there is no wobble")
        #expect(passes[0].points.allSatisfy { abs($0.y - rect.midY) < 0.0001 })
    }

    @Test func outlinesStayNearTheirIdealShape() {
        let cases: [(SketchGeometry, [CGPoint])] = [
            (.roundedRect(cornerRadius: 14), GraphiteSketch.roundedRectPerimeter(rect, cornerRadius: 14)),
            (.capsule, GraphiteSketch.roundedRectPerimeter(rect, cornerRadius: rect.height / 2)),
            (.ellipse, GraphiteSketch.ellipsePerimeter(rect)),
        ]
        for wobble: CGFloat in [0.5, 1, 2.5] {
            let bound = GraphiteSketch.outlineBound(wobble: wobble)
            for (geometry, ideal) in cases {
                let dense = GraphiteSketch.resample(ideal, spacing: 4, closed: true)
                for seed in 0..<20 {
                    let passes = GraphiteSketch.passes(for: geometry, in: rect, seed: "o\(seed)", width: 1.5, wobble: wobble)
                    for p in allPoints(passes) {
                        let d = distance(p, to: dense, closed: true)
                        #expect(d <= bound, "\(geometry) wobble \(wobble) seed \(seed) strayed \(d) > \(bound)")
                    }
                }
            }
        }
    }

    // MARK: Closure

    @Test func closedShapesClose() {
        let path = CGPath(roundedRect: CGRect(x: 10, y: 10, width: 120, height: 60), cornerWidth: 10, cornerHeight: 10,
                          transform: nil)
        // Outlines overlap past their start, so the end of the first pass crosses back over the start point
        // (two jittered copies of one ideal point: at most 2 x 0.9 x sqrt 2 apart, plus spline slack).
        // The loop's radius drifts 3.5% per turn by design (prototype loopD), so it may land a few points outside.
        let cases: [(SketchGeometry, CGFloat)] = [
            (.roundedRect(cornerRadius: 14), 4), (.capsule, 4), (.ellipse, 4), (.path(SendablePath(path)), 4),
            (.loop(), 0.05 * rect.width / 2 + 1),
        ]
        for (geometry, tolerance) in cases {
            for seed in 0..<20 {
                let pass = GraphiteSketch.passes(for: geometry, in: rect, seed: "c\(seed)", width: 1.5, wobble: 1)[0]
                guard let start = pass.points.first else {
                    Issue.record("\(geometry) produced no points")
                    continue
                }
                let tail = pass.points.suffix(max(4, pass.points.count / 5))
                let gap = tail.map { hypot($0.x - start.x, $0.y - start.y) }.min() ?? .infinity
                #expect(gap < tolerance, "\(geometry) seed \(seed) leaves a \(gap) pt gap at its start")
            }
        }
        // A closed polyline's last segment ends at the first point, give or take one line's wobble at each end.
        let triangle: [UnitPoint] = [UnitPoint(x: 0, y: 0), UnitPoint(x: 1, y: 0), UnitPoint(x: 1, y: 1)]
        for seed in 0..<20 {
            let passes = GraphiteSketch.passes(for: .polyline(triangle, closed: true), in: rect, seed: "t\(seed)",
                                               width: 1.5, wobble: 1)
            #expect(passes.count == 6, "three segments, two passes each")
            let corner = CGPoint(x: rect.minX, y: rect.minY)
            let longest = hypot(rect.width, rect.height)
            let end = passes[4].points.last ?? .zero
            #expect(hypot(end.x - corner.x, end.y - corner.y) <= GraphiteSketch.lineBound(length: longest, wobble: 1),
                    "seed \(seed): the closing segment ends at the first corner")
        }
    }

    @Test func outlineCoversItsWholePerimeter() {
        let ideal = GraphiteSketch.roundedRectPerimeter(rect, cornerRadius: 14)
        let pass = GraphiteSketch.passes(for: .roundedRect(cornerRadius: 14), in: rect, seed: "cover", width: 1.5,
                                         wobble: 1)[0]
        let bound = GraphiteSketch.outlineBound(wobble: 1)
        for p in ideal {
            #expect(distance(p, to: pass.points, closed: false) <= bound, "no gap in the outline near \(p)")
        }
    }

    // MARK: Icons, textures, font

    @Test func everyIconDrawsInsideItsBox() {
        for name in GraphiteIconName.allCases {
            let points = allPoints(GraphiteIcons.passes(for: name, accent: .pencilBlue))
            #expect(!points.isEmpty, "icon \(name) draws something")
            let margin: CGFloat = 4
            #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite
                    && $0.x >= -margin && $0.y >= -margin && $0.x <= name.viewBox + margin && $0.y <= name.viewBox + margin },
                    "icon \(name) stays within its \(name.viewBox) box")
        }
    }

    @Test func syncIconIsTwoArrowsRoundACircle() {
        let passes = GraphiteIcons.passes(for: .sync)
        let points = passes.flatMap(\.points)
        let center = CGPoint(x: 13, y: 13)
        #expect(points.contains { $0.y < center.y - 6 }, "one arrow runs over the top")
        #expect(points.contains { $0.y > center.y + 6 }, "and one back underneath")
        #expect(points.contains { $0.x < center.x - 6 } && points.contains { $0.x > center.x + 6 })
        #expect(!points.contains { hypot($0.x - center.x, $0.y - center.y) < 4 }, "nothing in the middle, unlike recenter's dot")
        #expect(passes != GraphiteIcons.passes(for: .recenter))
    }

    @Test func texturesBuild() throws {
        let grain = try #require(GraphitePaper.grainTile)
        #expect(grain.width == GraphitePaper.tileSize)
        for ink in GraphiteInk.allCases {
            let tile = try #require(GraphiteTexture.tile(for: ink), "ink texture for \(ink)")
            #expect(tile.width == GraphiteTexture.size)
        }
        // One pass stays lighter than the token; it is the overlap of both passes that reaches graphite.
        let graphite = GraphiteTexture.recipe(for: .graphite)
        let onePass = 248 - graphite.alpha * 0.87 * (248 - CGFloat(graphite.r))
        #expect(onePass > 0x3A && onePass < 0x80, "single pass composites to \(onePass)")
    }

    @Test func labelFontRegisters() {
        let font = UIFont(name: GraphiteFont.postScriptName, size: 17)
        #expect(font != nil, "ArchitectsDaughter-Regular must be bundled and listed in UIAppFonts")
        #expect(GraphiteFont.verifyRegistration())
        #expect(GraphiteFont.isAvailable)
    }
}
