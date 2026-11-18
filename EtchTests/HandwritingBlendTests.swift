import CoreGraphics
import Foundation
import Testing
@testable import Etch

struct HandwritingBlendTests {
    private func line(_ from: CGPoint, _ to: CGPoint) -> [CGPoint] { [from, to] }

    // The writer's "N" samples from notes: three real N's among arches, V's and a λ that Vision filed under N.
    @Test func threeAlikeSamplesShapedLikeTheLetterBeatMoreStrays() throws {
        let stock = [[CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1.4), CGPoint(x: 0.9, y: 0), CGPoint(x: 0.9, y: 1.4)]]
        let real = (0..<3).map { index in
            [[CGPoint(x: 0, y: 0), CGPoint(x: 0.05, y: 1.4), CGPoint(x: 0.8 + CGFloat(index) * 0.02, y: 0.05), CGPoint(x: 0.85, y: 1.4)]]
        }
        let strays: [[[CGPoint]]] = [
            [[CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1.2), CGPoint(x: 0.4, y: 1.4), CGPoint(x: 0.8, y: 1.2), CGPoint(x: 0.8, y: 0)]],
            [[CGPoint(x: 0, y: 1.4), CGPoint(x: 0.4, y: 0), CGPoint(x: 0.8, y: 1.4)]],
            [[CGPoint(x: 0, y: 1.4), CGPoint(x: 0.3, y: 1.3), CGPoint(x: 0.8, y: 0)], [CGPoint(x: 0.4, y: 0.7), CGPoint(x: 0, y: 0)]],
            [[CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 1.4), CGPoint(x: 1, y: 0)]],
            [[CGPoint(x: 0.4, y: 0), CGPoint(x: 0.4, y: 1.4)]],
        ]
        #expect(HandwritingBlend.blended(samples: real + strays, stock: stock) != nil, "the three N's are the writer's")
        let threeArches = [strays[0], strays[0], strays[0]]
        let circle = (0...12).map { CGPoint(x: 0.4 + 0.4 * cos(CGFloat($0) * .pi / 6), y: 0.7 + 0.7 * sin(CGFloat($0) * .pi / 6)) }
        let unlike: [[[CGPoint]]] = [
            [[CGPoint(x: 0, y: 0.7), CGPoint(x: 1, y: 0.7)]],
            [[CGPoint(x: 0.4, y: 0), CGPoint(x: 0.4, y: 1.4)]],
            [circle],
            [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1.4)]],
            [[CGPoint(x: 0, y: 0.7), CGPoint(x: 1, y: 0.7)], [CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1.4)]],
        ]
        #expect(HandwritingBlend.blended(samples: threeArches + unlike, stock: stock) == nil,
                "three alike that aren't built like an N don't count when strays outnumber them")
    }

    @Test func theMeanIsBetweenTheSamples() throws {
        let low = [line(CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0))]
        let high = [line(CGPoint(x: 0, y: 0.2), CGPoint(x: 1, y: 0.2))]
        let mean = try #require(HandwritingBlend.mean([low, high]))
        #expect(mean.count == 1 && mean[0].count == HandwritingBlend.pointsPerStroke)
        #expect(mean[0].allSatisfy { abs($0.y - 0.1) < 1e-9 })
    }

    @Test func aStrokeWrittenBackwardsIsTurnedBeforeAveraging() throws {
        let forward = [line(CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0))]
        let backward = [line(CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 0))]
        let mean = try #require(HandwritingBlend.mean([forward, backward]))
        #expect(abs(mean[0].first!.x) < 1e-9 && abs(mean[0].last!.x - 1) < 1e-9, "not collapsed to the middle")
    }

    @Test func theBlendSitsPartwayToTheStockLetter() throws {
        let mine = [line(CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1))]
        let stock = [line(CGPoint(x: 0.4, y: 0), CGPoint(x: 0.6, y: 1))]
        let blended = try #require(HandwritingBlend.blend(mine, toward: stock, weight: 0.5))
        // Placed over mine first (same left edge), so only the lean differs: the top moves halfway.
        #expect(abs(blended[0].last!.x - 0.1) < 1e-9)
        #expect(HandwritingBlend.blend(mine, toward: stock + stock, weight: 0.5) == nil, "stroke counts must match")
    }

    @Test func aLetterBuiltDifferentlyFromTheStockIsNotMixedWithIt() throws {
        // An "n" begun at its foot against one begun at its top: the same stroke count, nothing alike point by point.
        let mine = [[CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0.6, y: 1), CGPoint(x: 0.6, y: 0)]]
        let stock = [[CGPoint(x: 0.6, y: 0), CGPoint(x: 0.6, y: 1), CGPoint(x: 0, y: 1.1), CGPoint(x: 0, y: 0.5)]]
        #expect(HandwritingBlend.blend(mine, toward: stock, weight: 0.4) == nil)
        let blended = try #require(HandwritingBlend.blended(samples: [mine, mine], stock: stock))
        #expect(blended == HandwritingBlend.resampled(mine), "the writer's own average instead")
    }

    @Test func aSampleBuiltDifferentlyIsLeftOutOfTheAverage() throws {
        let usual = [[CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0), CGPoint(x: 0.6, y: 1), CGPoint(x: 0.6, y: 0)]]
        let odd = [[CGPoint(x: 0.6, y: 0), CGPoint(x: 0, y: 0.2), CGPoint(x: 0.6, y: 0.8), CGPoint(x: 0, y: 1)]]
        let consensus = try #require(HandwritingBlend.consensus([usual, odd, usual]))
        #expect(consensus.count == 2, "the odd one is left out and the average is over the two that went in")
        #expect(consensus.shape == HandwritingBlend.resampled(usual))
        let strayFirst = try #require(HandwritingBlend.consensus([odd, usual, usual]))
        #expect(strayFirst.shape == HandwritingBlend.resampled(usual), "a stray listed first doesn't anchor the letter")
    }

    @Test func samplesThatMostlyDisagreeLeaveTheStockLetter() {
        let a = [[CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0), CGPoint(x: 0.6, y: 1), CGPoint(x: 0.6, y: 0)]]
        let b = [[CGPoint(x: 0.6, y: 0), CGPoint(x: 0, y: 0.2), CGPoint(x: 0.6, y: 0.8), CGPoint(x: 0, y: 1)]]
        let c = [[CGPoint(x: 0, y: 0), CGPoint(x: 0.6, y: 0.5), CGPoint(x: 0, y: 1), CGPoint(x: 0.3, y: 0.1)]]
        let d = [[CGPoint(x: 0.3, y: 1), CGPoint(x: 0.3, y: 0), CGPoint(x: 0.9, y: 0.4), CGPoint(x: -0.2, y: 0.6)]]
        let e = [[CGPoint(x: 0.6, y: 1), CGPoint(x: 0.1, y: 0.4), CGPoint(x: 0.5, y: 0), CGPoint(x: 0, y: 0)]]
        #expect(HandwritingBlend.blended(samples: [a, b, c, d, e], stock: nil) == nil, "five different shapes: nothing is known")
        #expect(HandwritingBlend.blended(samples: [a, a, b], stock: nil) != nil, "two of three agree")
    }

    @Test func theStockPullEasesAsSamplesComeIn() {
        #expect(HandwritingBlend.stockWeight(samples: 1) == HandwritingBlend.stockWithOneSample)
        #expect(HandwritingBlend.stockWeight(samples: 3) < HandwritingBlend.stockWeight(samples: 2))
        #expect(HandwritingBlend.stockWeight(samples: 40) == HandwritingBlend.stockFloor)
    }

    @Test func oneSampleThatDoesntLineUpWithTheStockIsNotCopied() {
        let mine = [line(CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1))]
        #expect(HandwritingBlend.blended(samples: [mine], stock: mine + mine) == nil)
        #expect(HandwritingBlend.blended(samples: [mine], stock: nil) == nil)
        #expect(HandwritingBlend.blended(samples: [mine, mine], stock: nil) != nil, "two samples are their average")
    }

    @Test func resamplingKeepsEndsAndSpacesEvenly() {
        let points = HandwritingBlend.resample([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 3)], count: 5)
        #expect(points.first == CGPoint(x: 0, y: 0) && points.last == CGPoint(x: 1, y: 3))
        #expect(abs(points[2].y - 1) < 1e-9, "halfway along 4 units of length")
    }
}
