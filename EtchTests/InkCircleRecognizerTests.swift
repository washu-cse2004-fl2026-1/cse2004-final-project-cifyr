import CoreGraphics
import Testing
@testable import Etch

struct InkCircleRecognizerTests {
    @Test func recognizesClosedCircleAroundExistingInk() {
        let points = ellipsePoints(center: CGPoint(x: 160, y: 210), radiusX: 90, radiusY: 82)
        let content = [CGRect(x: 130, y: 185, width: 52, height: 24)]

        let match = InkCircleRecognizer.match(points: points, contentBounds: content)

        #expect(match?.strokeIndexes == [0])
        #expect(match?.bounds.width ?? 0 > 170)
    }

    @Test func ignoresOpenArc() {
        let points = ellipsePoints(
            center: CGPoint(x: 160, y: 210),
            radiusX: 90,
            radiusY: 82,
            endAngle: .pi * 1.55
        )

        #expect(InkCircleRecognizer.match(
            points: points,
            contentBounds: [CGRect(x: 130, y: 185, width: 52, height: 24)]
        ) == nil)
    }

    @Test func ignoresSmallHandwritingLoop() {
        let points = ellipsePoints(center: CGPoint(x: 30, y: 30), radiusX: 24, radiusY: 20)

        #expect(InkCircleRecognizer.match(
            points: points,
            contentBounds: [CGRect(x: 24, y: 24, width: 8, height: 8)]
        ) == nil)
    }

    @Test func ignoresCircleThatDoesNotEncloseInk() {
        let points = ellipsePoints(center: CGPoint(x: 160, y: 210), radiusX: 90, radiusY: 82)

        #expect(InkCircleRecognizer.match(
            points: points,
            contentBounds: [CGRect(x: 410, y: 410, width: 20, height: 20)]
        ) == nil)
    }

    @Test func requiresAReadableOnScreenCommandSize() {
        #expect(!InkCircleRecognizer.meetsVisibleSize(CGRect(x: 0, y: 0, width: 82, height: 110)))
        #expect(InkCircleRecognizer.meetsVisibleSize(CGRect(x: 0, y: 0, width: 104, height: 96)))
    }

    private func ellipsePoints(
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        endAngle: CGFloat = .pi * 2
    ) -> [CGPoint] {
        (0...40).map { index in
            let angle = endAngle * CGFloat(index) / 40
            return CGPoint(
                x: center.x + cos(angle) * radiusX,
                y: center.y + sin(angle) * radiusY
            )
        }
    }
}
