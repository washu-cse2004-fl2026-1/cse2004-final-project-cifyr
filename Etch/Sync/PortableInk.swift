import OSLog
import PencilKit
import UIKit

private let portableInkLog = Logger(subsystem: "com.cadenwarren.etch", category: "portable-ink")

// A page's ink in an open JSON form a browser can draw and edit: PencilKit's own data is Apple-only. Every value a
// PKStroke carries is here, so the iPad rebuilds the same strokes from it. Each point channel is one number when it
// doesn't change along the stroke (opacity, a finger's azimuth), else one number per point, rounded past what shows.
struct PortableInk: Codable, Equatable, Sendable {
    static let format = "etch.ink"
    static let version = 1

    var format = PortableInk.format
    var version = PortableInk.version
    var strokes: [Stroke]

    struct Stroke: Codable, Equatable, Sendable {
        var id: UUID
        // "pen", "pencil", "marker", "monoline", "fountainPen", "watercolor", "crayon"; PencilKit's raw name otherwise.
        var ink: String
        // sRGB red, green, blue and alpha, 0 to 1, as the ink looks on light paper.
        var color: [Double]
        // Seconds since 1970.
        var created: Double
        // a, b, c, d, tx, ty; absent for the identity.
        var transform: [Double]?
        var seed: UInt32?
        // What a pixel eraser left visible, as path commands; absent when nothing was erased.
        var mask: [PathCommand]?
        var points: Points
    }

    struct Points: Codable, Equatable, Sendable {
        var count: Int
        var x: Channel
        var y: Channel
        // Seconds since the stroke began.
        var t: Channel
        var width: Channel
        var height: Channel
        var opacity: Channel
        var force: Channel
        // Radians.
        var azimuth: Channel
        var altitude: Channel
        var secondaryScale: Channel

        func values(_ channel: Channel, at index: Int) -> Double {
            switch channel {
            case .constant(let value): value
            case .values(let values): values[index]
            }
        }
    }

    enum Channel: Codable, Equatable, Sendable {
        case constant(Double)
        case values([Double])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Double.self) {
                self = .constant(value)
            } else {
                self = .values(try container.decode([Double].self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .constant(let value): try container.encode(value)
            case .values(let values): try container.encode(values)
            }
        }

        // Rounded to `places`, and one number when every value rounds the same.
        static func of(_ values: [Double], places: Double) -> Channel {
            let factor = pow(10, places)
            let rounded = values.map { ($0 * factor).rounded() / factor }
            if let first = rounded.first, rounded.allSatisfy({ $0 == first }) { return .constant(first) }
            return .values(rounded)
        }

        var count: Int? {
            if case .values(let values) = self { return values.count }
            return nil
        }
    }

    // ["M", x, y], ["L", x, y], ["Q", cx, cy, x, y], ["C", c1x, c1y, c2x, c2y, x, y], ["Z"].
    struct PathCommand: Codable, Equatable, Sendable {
        var op: String
        var values: [Double]

        init(_ op: String, _ values: [Double] = []) {
            self.op = op
            self.values = values
        }

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            op = try container.decode(String.self)
            var values: [Double] = []
            while !container.isAtEnd { values.append(try container.decode(Double.self)) }
            self.values = values
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(op)
            for value in values { try container.encode(value) }
        }
    }

    enum Failure: Error, LocalizedError, Equatable {
        case unsupportedFormat(String, Int)
        case mismatchedChannel(stroke: UUID, channel: String, expected: Int, found: Int)
        case badColor(stroke: UUID, count: Int)
        case badTransform(stroke: UUID, count: Int)
        case badPath(stroke: UUID, op: String, count: Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let format, let version): "Not Etch ink this app reads: \(format) version \(version)"
            case .mismatchedChannel(let stroke, let channel, let expected, let found):
                "Stroke \(stroke) has \(found) values of \(channel) for \(expected) points"
            case .badColor(let stroke, let count): "Stroke \(stroke) has \(count) color components, not 4"
            case .badTransform(let stroke, let count): "Stroke \(stroke) has \(count) transform values, not 6"
            case .badPath(let stroke, let op, let count): "Stroke \(stroke)'s mask has \(op) with \(count) values"
            }
        }
    }

    private static var inkNames: [(PKInk.InkType, String)] {
        [(.pen, "pen"), (.pencil, "pencil"), (.marker, "marker"), (.monoline, "monoline"),
         (.fountainPen, "fountainPen"), (.watercolor, "watercolor"), (.crayon, "crayon")]
    }

    static func name(of type: PKInk.InkType) -> String {
        inkNames.first { $0.0 == type }?.1 ?? type.rawValue
    }

    // An ink this iPad doesn't know (written by a newer app) draws as pen rather than failing the page.
    static func inkType(named name: String) -> PKInk.InkType {
        if let known = inkNames.first(where: { $0.1 == name })?.0 { return known }
        if let raw = PKInk.InkType(rawValue: name) { return raw }
        portableInkLog.notice("Unknown ink \(name, privacy: .public); drawing it as pen")
        return .pen
    }
}

extension PortableInk {
    init(drawing: PKDrawing) {
        strokes = drawing.strokes.map(Self.stroke(from:))
    }

    static func data(for drawing: PKDrawing) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(PortableInk(drawing: drawing))
        portableInkLog.debug("Encoded \(drawing.strokes.count) strokes as \(data.count) bytes of portable ink")
        return data
    }

    static func drawing(from data: Data) throws -> PKDrawing {
        let ink: PortableInk
        do {
            ink = try JSONDecoder().decode(PortableInk.self, from: data)
        } catch {
            portableInkLog.error("Portable ink of \(data.count) bytes didn't decode: \(String(describing: error), privacy: .public)")
            throw error
        }
        return try ink.drawing()
    }

    func drawing() throws -> PKDrawing {
        guard format == Self.format, version <= Self.version else { throw Failure.unsupportedFormat(format, version) }
        return PKDrawing(strokes: try strokes.map(Self.pkStroke(from:)))
    }

    private static func stroke(from stroke: PKStroke) -> Stroke {
        let points = Array(stroke.path)
        func channel(_ value: (PKStrokePoint) -> CGFloat, places: Double) -> Channel {
            .of(points.map { Double(value($0)) }, places: places)
        }
        let t = stroke.transform
        return Stroke(
            id: stroke.id,
            ink: name(of: stroke.ink.inkType),
            color: rgba(stroke.ink.color),
            created: stroke.path.creationDate.timeIntervalSince1970,
            transform: t.isIdentity ? nil : [t.a, t.b, t.c, t.d, t.tx, t.ty].map(Double.init),
            seed: stroke.randomSeed,
            mask: stroke.mask.map { commands(of: $0.cgPath) },
            points: Points(
                count: points.count,
                x: channel({ $0.location.x }, places: 2),
                y: channel({ $0.location.y }, places: 2),
                t: .of(points.map { $0.timeOffset }, places: 4),
                width: channel({ $0.size.width }, places: 2),
                height: channel({ $0.size.height }, places: 2),
                opacity: channel({ $0.opacity }, places: 3),
                force: channel({ $0.force }, places: 3),
                azimuth: channel({ $0.azimuth }, places: 3),
                altitude: channel({ $0.altitude }, places: 3),
                secondaryScale: channel({ $0.secondaryScale }, places: 3)
            )
        )
    }

    private static func pkStroke(from stroke: Stroke) throws -> PKStroke {
        let points = stroke.points
        for (name, channel) in [("x", points.x), ("y", points.y), ("t", points.t), ("width", points.width), ("height", points.height),
                                ("opacity", points.opacity), ("force", points.force), ("azimuth", points.azimuth),
                                ("altitude", points.altitude), ("secondaryScale", points.secondaryScale)] {
            if let found = channel.count, found != points.count {
                throw Failure.mismatchedChannel(stroke: stroke.id, channel: name, expected: points.count, found: found)
            }
        }
        guard stroke.color.count == 4 else { throw Failure.badColor(stroke: stroke.id, count: stroke.color.count) }
        if let transform = stroke.transform, transform.count != 6 { throw Failure.badTransform(stroke: stroke.id, count: transform.count) }
        let control = (0..<points.count).map { index in
            PKStrokePoint(
                location: CGPoint(x: points.values(points.x, at: index), y: points.values(points.y, at: index)),
                timeOffset: points.values(points.t, at: index),
                size: CGSize(width: points.values(points.width, at: index), height: points.values(points.height, at: index)),
                opacity: points.values(points.opacity, at: index),
                force: points.values(points.force, at: index),
                azimuth: points.values(points.azimuth, at: index),
                altitude: points.values(points.altitude, at: index),
                secondaryScale: points.values(points.secondaryScale, at: index)
            )
        }
        let color = UIColor(red: stroke.color[0], green: stroke.color[1], blue: stroke.color[2], alpha: stroke.color[3])
        let path = PKStrokePath(controlPoints: control, creationDate: Date(timeIntervalSince1970: stroke.created))
        let transform = stroke.transform.map { CGAffineTransform(a: $0[0], b: $0[1], c: $0[2], d: $0[3], tx: $0[4], ty: $0[5]) } ?? .identity
        var result = PKStroke(ink: PKInk(inkType(named: stroke.ink), color: color), path: path, transform: transform,
                              mask: try stroke.mask.map { try bezierPath(from: $0, stroke: stroke.id) })
        if let seed = stroke.seed { result.randomSeed = seed }
        return result
    }

    // The ink as it shows on Etch's light paper: PencilKit resolves dynamic colors against the trait collection.
    private static func rgba(_ color: UIColor) -> [Double] {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if !resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
           let srgb = resolved.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
           let parts = srgb.components, parts.count >= 4 {
            (red, green, blue, alpha) = (parts[0], parts[1], parts[2], parts[3])
        }
        return [red, green, blue, alpha].map { (Double($0) * 10_000).rounded() / 10_000 }
    }

    private static func commands(of path: CGPath) -> [PathCommand] {
        var commands: [PathCommand] = []
        path.applyWithBlock { element in
            let p = element.pointee.points
            // Hundredths of a point, as the stroke's own x and y are: a full-precision mask was most of an erased page.
            func xy(_ count: Int) -> [Double] {
                (0..<count).flatMap { [(Double(p[$0].x) * 100).rounded() / 100, (Double(p[$0].y) * 100).rounded() / 100] }
            }
            switch element.pointee.type {
            case .moveToPoint: commands.append(PathCommand("M", xy(1)))
            case .addLineToPoint: commands.append(PathCommand("L", xy(1)))
            case .addQuadCurveToPoint: commands.append(PathCommand("Q", xy(2)))
            case .addCurveToPoint: commands.append(PathCommand("C", xy(3)))
            case .closeSubpath: commands.append(PathCommand("Z"))
            @unknown default: break
            }
        }
        return commands
    }

    private static func bezierPath(from commands: [PathCommand], stroke: UUID) throws -> UIBezierPath {
        let path = UIBezierPath()
        for command in commands {
            let v = command.values
            func point(_ index: Int) -> CGPoint { CGPoint(x: v[index * 2], y: v[index * 2 + 1]) }
            let expected = ["M": 2, "L": 2, "Q": 4, "C": 6, "Z": 0][command.op]
            guard let expected, v.count == expected else { throw Failure.badPath(stroke: stroke, op: command.op, count: v.count) }
            switch command.op {
            case "M": path.move(to: point(0))
            case "L": path.addLine(to: point(0))
            case "Q": path.addQuadCurve(to: point(1), controlPoint: point(0))
            case "C": path.addCurve(to: point(2), controlPoint1: point(0), controlPoint2: point(1))
            default: path.close()
            }
        }
        return path
    }
}
