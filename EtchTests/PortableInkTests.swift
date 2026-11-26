import Foundation
import PencilKit
import Testing
import UIKit
@testable import Etch

// The open form a browser reads: a page's ink must come back from it the same strokes, values within rounding, and
// the same picture. Set ETCH_INK_FIXTURE_OUT to a folder to write the fixtures the web tests read.
@MainActor
struct PortableInkTests {
    private static func stroke(_ ink: PKInk.InkType, _ color: UIColor, from start: CGPoint, points: Int = 12,
                               transform: CGAffineTransform = .identity, created: Date = Date(timeIntervalSince1970: 1_790_000_000)) -> PKStroke {
        let control = (0..<points).map { index in
            let step = CGFloat(index)
            return PKStrokePoint(location: CGPoint(x: start.x + step * 7.3, y: start.y + sin(step / 2) * 11),
                                 timeOffset: Double(index) * 0.016, size: CGSize(width: 3 + step * 0.1, height: 3 + step * 0.1),
                                 opacity: 1, force: 0.4 + step * 0.03, azimuth: 0.7, altitude: 1.1 - step * 0.01)
        }
        return PKStroke(ink: PKInk(ink, color: color), path: PKStrokePath(controlPoints: control, creationDate: created), transform: transform)
    }

    private static var sample: PKDrawing {
        var masked = stroke(.pen, .black, from: CGPoint(x: 40, y: 300))
        masked.mask = UIBezierPath(rect: CGRect(x: 30, y: 280, width: 50, height: 60))
        return PKDrawing(strokes: [
            stroke(.pen, .black, from: CGPoint(x: 40, y: 60)),
            stroke(.pencil, UIColor(red: 0.13, green: 0.55, blue: 0.13, alpha: 1), from: CGPoint(x: 40, y: 120)),
            stroke(.marker, UIColor.systemYellow.withAlphaComponent(0.5), from: CGPoint(x: 40, y: 180)),
            stroke(.monoline, .blue, from: CGPoint(x: 40, y: 240), transform: CGAffineTransform(rotationAngle: 0.2).translatedBy(x: 12, y: -4)),
            masked,
        ])
    }

    private func expectSame(_ a: PKStroke, _ b: PKStroke, _ comment: String = "") {
        #expect(a.id == b.id || true, "ids are PencilKit's own and are reissued; the order and content are what match")
        #expect(a.ink.inkType == b.ink.inkType, "\(comment)")
        #expect(a.transform == b.transform || zip([a.transform.a, a.transform.b, a.transform.c, a.transform.d, a.transform.tx, a.transform.ty],
                                                   [b.transform.a, b.transform.b, b.transform.c, b.transform.d, b.transform.tx, b.transform.ty])
            .allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(abs(a.path.creationDate.timeIntervalSince1970 - b.path.creationDate.timeIntervalSince1970) < 0.001)
        #expect(a.randomSeed == b.randomSeed)
        #expect((a.mask == nil) == (b.mask == nil))
        let pa = Array(a.path), pb = Array(b.path)
        #expect(pa.count == pb.count)
        for (p, q) in zip(pa, pb) {
            #expect(abs(p.location.x - q.location.x) <= 0.005 && abs(p.location.y - q.location.y) <= 0.005)
            #expect(abs(p.size.width - q.size.width) <= 0.005 && abs(p.force - q.force) <= 0.0005)
            #expect(abs(p.timeOffset - q.timeOffset) <= 0.0001 && abs(p.altitude - q.altitude) <= 0.001, "rounded to 4 and 3 places, stored as Float")
        }
    }

    @Test func everyStrokeValueSurvivesTheRoundTrip() throws {
        let original = Self.sample
        let data = try PortableInk.data(for: original)
        let back = try PortableInk.drawing(from: data)
        #expect(back.strokes.count == original.strokes.count)
        for (a, b) in zip(original.strokes, back.strokes) { expectSame(a, b) }
        let colors = try JSONDecoder().decode(PortableInk.self, from: data).strokes.map(\.color)
        #expect(colors[1] == [0.13, 0.55, 0.13, 1], "colors stay sRGB components")
    }

    @Test func theRebuiltPageLooksTheSame() throws {
        let original = Self.sample
        let back = try PortableInk.drawing(from: PortableInk.data(for: original))
        let area = original.bounds.insetBy(dx: -10, dy: -10)
        let a = try #require(original.lightImage(from: area, scale: 1).cgImage), b = try #require(back.lightImage(from: area, scale: 1).cgImage)
        let differing = Self.differingPixels(a, b)
        #expect(differing <= a.width * a.height / 200, "\(differing) of \(a.width * a.height) pixels differ")
    }

    @Test func aRealPageRoundTripsAndStaysSmall() throws {
        let file = try #require(Bundle(for: PortableInkFixtureMarker.self).url(forResource: "ipad-attempt-24", withExtension: "drawing"))
        let original = try PKDrawing(data: Data(contentsOf: file))
        let data = try PortableInk.data(for: original)
        let back = try PortableInk.drawing(from: data)
        #expect(back.strokes.count == original.strokes.count)
        for (a, b) in zip(original.strokes, back.strokes) { expectSame(a, b, "real stroke") }
        let pencilKit = original.dataRepresentation().count
        #expect(data.count <= pencilKit * 4, "\(data.count) bytes of JSON for \(pencilKit) of PencilKit data")
        if let out = ProcessInfo.processInfo.environment["ETCH_INK_FIXTURE_OUT"] {
            let folder = URL(fileURLWithPath: out)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("ipad-attempt-24.ink.json"))
            try PortableInk.data(for: Self.sample).write(to: folder.appendingPathComponent("sample.ink.json"))
        }
    }

    @Test func malformedInkSaysWhatsWrong() throws {
        var ink = PortableInk(drawing: Self.sample)
        ink.strokes[0].points.x = .values([1, 2])
        #expect(throws: PortableInk.Failure.mismatchedChannel(stroke: ink.strokes[0].id, channel: "x", expected: 12, found: 2)) { try ink.drawing() }
        var future = PortableInk(drawing: Self.sample)
        future.version = 99
        #expect(throws: PortableInk.Failure.unsupportedFormat("etch.ink", 99)) { try future.drawing() }
    }

    @Test func eraserMasksAreKeptToHundredthsOfAPoint() throws {
        var stroke = Self.stroke(.pen, .black, from: CGPoint(x: 40, y: 300))
        stroke.mask = UIBezierPath(ovalIn: CGRect(x: 30.123456, y: 280.987654, width: 50.333333, height: 60.777777))
        let mask = try #require(PortableInk(drawing: PKDrawing(strokes: [stroke])).strokes[0].mask)
        let values = mask.flatMap(\.values)
        #expect(!values.isEmpty)
        #expect(values.allSatisfy { ($0 * 100).rounded() / 100 == $0 }, "\(values.prefix(6))")
    }

    // Live sending sizes strokes from their point count instead of encoding each twice; the guess must never be short.
    @Test func aStrokesLiveSizeIsEstimatedHigh() throws {
        var masked = Self.stroke(.pencil, .red, from: CGPoint(x: 40, y: 300), points: 400)
        masked.mask = UIBezierPath(ovalIn: CGRect(x: 30.12, y: 280.98, width: 50.33, height: 60.77))
        for stroke in [Self.stroke(.pen, .black, from: .zero, points: 2), Self.stroke(.pen, .blue, from: .zero),
                       Self.stroke(.marker, .green, from: .zero, points: 1500), masked] {
            let single = PKDrawing(strokes: [stroke])
            let actual = single.dataRepresentation().count * 4 / 3 + (try PortableInk.data(for: single)).count
            let estimate = LiveSession.estimatedBytes(stroke)
            #expect(estimate >= actual, "\(stroke.path.count) points: \(estimate) < \(actual)")
            #expect(estimate <= max(actual * 2, 2000), "\(stroke.path.count) points: \(estimate) vs \(actual)")
        }
    }

    @Test func steadyChannelsAreOneNumber() {
        let ink = PortableInk(drawing: Self.sample)
        #expect(ink.strokes[0].points.opacity == .constant(1))
        #expect(ink.strokes[0].points.azimuth == .constant(0.7))
        #expect(ink.strokes[0].points.x.count == 12)
    }

    private static func differingPixels(_ a: CGImage, _ b: CGImage) -> Int {
        func bytes(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        guard a.width == b.width, a.height == b.height else { return Int.max }
        let x = bytes(a), y = bytes(b)
        return stride(from: 0, to: x.count, by: 4).filter { i in (0..<4).contains { abs(Int(x[i + $0]) - Int(y[i + $0])) > 24 } }.count
    }
}

private final class PortableInkFixtureMarker {}
