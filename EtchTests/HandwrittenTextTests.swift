import CoreGraphics
import Foundation
import Testing
@testable import Etch

struct HandwrittenTextTests {
    private func cursor(right: CGFloat = 600, bottom: CGFloat = 2000) -> HandwrittenText.Cursor {
        HandwrittenText.Cursor(left: 100, x: 100, baseline: 300, right: right, bottom: bottom, xHeight: 14)
    }

    @Test func aShortPhraseStaysOnItsLine() {
        let laid = HandwrittenText.lay("hello world", from: cursor(), hand: nil)
        #expect(laid.cursor.baseline == 300)
        #expect(laid.cursor.x > 100)
        #expect(laid.leftOver.isEmpty)
        let points = HandwrittenText.paths(laid).flatMap { $0 }
        #expect(points.allSatisfy { $0.x >= 90 && $0.x <= 600 })
    }

    @Test func aLongPhraseWrapsAtTheRightEdgeAndReturnsToTheLeft() {
        let text = Array(repeating: "the quick brown fox jumps", count: 6).joined(separator: " ")
        let laid = HandwrittenText.lay(text, from: cursor(right: 400), hand: nil)
        #expect(laid.cursor.baseline > 300 + 14 * 3, "several lines down")
        let points = HandwrittenText.paths(laid).flatMap { $0 }
        #expect(points.allSatisfy { $0.x <= 400 + 14 }, "nothing past the right edge (allowing for slant)")
        #expect(points.contains { $0.x < 120 && $0.y > 340 }, "wrapped lines start back at the left edge")
    }

    @Test func theNextPhraseContinuesWhereTheLastStopped() {
        let first = HandwrittenText.lay("hello", from: cursor(), hand: nil)
        let second = HandwrittenText.lay("again", from: first.cursor, hand: nil)
        let firstRight = HandwrittenText.paths(first).flatMap { $0 }.map(\.x).max() ?? 0
        let secondLeft = HandwrittenText.paths(second).flatMap { $0 }.map(\.x).min() ?? 0
        #expect(secondLeft > firstRight, "after the first phrase, with a space")
        #expect(second.cursor.baseline == first.cursor.baseline)
    }

    @Test func wordsPastTheFootOfThePageAreLeftOver() {
        let text = Array(repeating: "words that will not all fit", count: 10).joined(separator: " ")
        let laid = HandwrittenText.lay(text, from: cursor(right: 400, bottom: 360), hand: nil)
        #expect(!laid.leftOver.isEmpty)
        #expect(laid.cursor.baseline <= 360)
    }

    @Test func aWordLongerThanALineBreaksWhereTheLineEnds() {
        let laid = HandwrittenText.lay(String(repeating: "m", count: 60), from: cursor(right: 300), hand: nil)
        #expect(laid.cursor.baseline > 300)
        #expect(HandwrittenText.paths(laid).flatMap { $0 }.allSatisfy { $0.x <= 300 + 14 })
    }

    // The front of a long word used to be written at the foot of the page while leftOver still held all of it.
    @Test func aLongWordThatRunsOutOfPageIsLeftOverWhole() {
        let long = String(repeating: "m", count: 60)
        let laid = HandwrittenText.lay("hi " + long, from: cursor(right: 300, bottom: 300 + 14 * HandwrittenText.linePitch), hand: nil)
        #expect(laid.leftOver == long)
        #expect(laid.marks.count == 2, "only h and i are written")
        #expect(laid.cursor.baseline == 300, "the cursor stays after hi")
    }

    @Test func slashesAreWrittenNotReadAsFractions() {
        let laid = HandwrittenText.lay("1/2 cup", from: cursor(), hand: nil)
        #expect(laid.cursor.baseline == 300)
        #expect(laid.marks.count == 6, "1, /, 2, c, u, p each a mark")
    }
}
