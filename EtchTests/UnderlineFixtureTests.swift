import PencilKit
import Testing
@testable import Etch

// The 11 underlines from the 2026-11-30 logs: six real notes about the app, five headings and questions on the page.
struct UnderlineFixtureTests {
    static func stroke(_ points: [[Double]]) -> PKStroke {
        let path = PKStrokePath(controlPoints: points.enumerated().map { index, p in
            PKStrokePoint(location: CGPoint(x: p[0], y: p[1]), timeOffset: Double(index) * 0.01, size: CGSize(width: 3.2, height: 3.2),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }, creationDate: Date())
        return PKStroke(ink: PKInk(.pen, color: .black), path: path)
    }

    @Test func onlyTheRealNotesPassGeometryAndReading() {
        for fixture in UnderlineFixtures.all {
            let line = Self.stroke(fixture.line)
            let block = fixture.block.map(Self.stroke)
            let note = InkGestureSession.underlineNote(line: line, in: PKDrawing(strokes: block + [line]))
            let passes = note != nil && InkGestureSession.readsAsNote(fixture.text)
            #expect(passes == fixture.isNote, "\(fixture.text): geometry \(note != nil), reads as note \(InkGestureSession.readsAsNote(fixture.text))")
        }
    }

    @Test func aHeadingOfOneOrTwoWordsOrAQuestionIsNotANote() {
        #expect(!InkGestureSession.readsAsNote("Investing"))
        #expect(!InkGestureSession.readsAsNote("op asset"))
        #expect(!InkGestureSession.readsAsNote("How old is the sun?"))
        #expect(!InkGestureSession.readsAsNote("op asset op liab"), "labels beside each other")
        #expect(InkGestureSession.readsAsNote("pinch to zoom causing undo sometimes"))
    }
}
