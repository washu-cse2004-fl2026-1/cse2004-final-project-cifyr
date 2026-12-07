import OSLog
import PencilKit
import UIKit

// Finds the handwriting a math request is about, for the reader that looks at it as a picture. Unlike InkMath's
// single line, it follows 2D writing: an integral sign taller than the line, limits above and below it, exponents, and
// matrices whose rows stand above and below the "=".
enum MathRegion {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-region")

    struct Region: Equatable, Sendable {
        enum Request: Equatable, Sendable {
            // The problem stands left of the "=".
            case equals
            // A lone variable before the "=" ("x ="): solve the equation written above for it.
            case solveFor
            // Circled and asked for from the selection: whatever it is, with no "=" after it.
            case circled
            // A question written in words and circled.
            case question
            // A word written before a circled "define": what it means.
            case define

            // Answered in words, as a reply under the writing rather than after an "=".
            var asksInWords: Bool { self == .question || self == .define }
        }

        let request: Request
        // Everything the reader should see, including the "=" itself.
        let strokes: [InkGestureStrokeRecord]
        // The problem's writing, without the "=" and without anything above a "x =".
        let problem: [InkGestureStrokeRecord]
        var bounds: CGRect { strokes.reduce(CGRect.null) { $0.union($1.bounds) } }
        // Marks stand above or below an integral sign, so this is a definite integral whatever a reader says.
        var hasIntegralLimits: Bool { MathRegion.hasIntegralLimits(problem) }
    }

    // The line height the "=" implies; digits stand about this tall around it.
    static func lineHeight(for equals: CGRect) -> CGFloat { max(28, equals.width * 1.4) }

    static func region(leftOf equals: CGRect, equalsStrokes: [InkGestureStrokeRecord], in content: [InkGestureStrokeRecord]) -> Region? {
        // "x =" written under tightly spaced lines would otherwise grow into the line above and stop looking like a
        // request, so the "=" row alone is checked first.
        let row = rowBefore(equals, in: content)
        let asks = isLoneVariable(row, line: lineHeight(for: equals)) && startsItsRow(row, equals: equals, in: content)
        let problem = asks ? row : cluster(leftOf: equals, in: content)
        guard !problem.isEmpty else { return nil }
        if isLoneVariable(problem, line: lineHeight(for: equals)), startsItsRow(problem, equals: equals, in: content) {
            let above = equationAbove(problem: problem, equals: equals, in: content)
            guard !above.isEmpty else {
                logger.debug("A lone letter before the = with nothing written above it to solve")
                return nil
            }
            logger.info("Solve-for request: \(problem.count) strokes before the =, \(above.count) strokes of equation above")
            return Region(request: .solveFor, strokes: above + problem + equalsStrokes, problem: problem)
        }
        logger.info("Math problem before the =: \(problem.count) strokes over \(Int(problem.reduce(CGRect.null) { $0.union($1.bounds) }.height)) pt")
        return Region(request: .equals, strokes: problem + equalsStrokes, problem: problem)
    }

    // Grows from the writing just left of the "=", taking in any stroke close to what's already taken, so a tall
    // integral sign or a bracket pulls in the rows it encloses. A wide empty gap or a far line above or below ends it.
    static func cluster(leftOf equals: CGRect, in content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let equalsLine = lineHeight(for: equals)
        let reach = equalsLine * 4
        var pool = content.filter { $0.bounds.maxX <= equals.minX + 6 && abs($0.bounds.midY - equals.midY) <= reach }
        // The seed: the nearest writing on the "=" line, or a tall mark passing through it.
        let onLine = pool.filter { $0.bounds.minY <= equals.maxY + equalsLine / 2 && $0.bounds.maxY >= equals.minY - equalsLine / 2 }
        // A small "=" beside large digits understates the writing; the marks on its line say how big the hand is.
        let heights = onLine.map(\.bounds.height).sorted()
        let line = max(equalsLine, heights.isEmpty ? 0 : heights[heights.count / 2])
        // Writers leave a digit and a half after a fraction or a dot; a wider gap than that starts other writing.
        let gapLimit = max(60, line * 1.8)
        guard let seed = onLine.max(by: { $0.bounds.maxX < $1.bounds.maxX }), equals.minX - seed.bounds.maxX <= gapLimit else {
            return []
        }
        let bodies = rowBodies(pool, line: line)
        var taken = [seed]
        pool.removeAll { $0.id == seed.id }
        var extent = seed.bounds
        var grew = true
        while grew {
            grew = false
            let bars = taken.map(\.bounds).filter { isFractionBar($0, line: line) }
            let signs = taken.map(\.bounds).filter { $0.height >= line * 1.6 }
            for stroke in pool where isNear(stroke.bounds, extent, gap: gapLimit, line: line)
                && (!isAbove(stroke.bounds, extent) || stacksOn(stroke, taken, bodies: bodies, gap: gapLimit, line: line))
                || isOverOrUnder(stroke.bounds, bars, line: line) || isLimit(stroke.bounds, of: signs, line: line)
                || opensRow(stroke.bounds, extent, line: line) {
                taken.append(stroke)
                extent = extent.union(stroke.bounds)
                grew = true
            }
            pool.removeAll { stroke in taken.contains { $0.id == stroke.id } }
        }
        return taken.sorted { $0.bounds.minX < $1.bounds.minX }
    }

    // Where each stroke's row stands: the median top and bottom of the strokes sharing its height band. A "p" or "y"
    // hanging from the line above then sits on that line's baseline, as it reads, not just over the problem.
    static func rowBodies(_ strokes: [InkGestureStrokeRecord], line: CGFloat) -> [UUID: CGRect] {
        var bodies: [UUID: CGRect] = [:]
        for stroke in strokes {
            let b = stroke.bounds
            let mates = strokes.filter { other in
                other.bounds.minY <= b.maxY && other.bounds.maxY >= b.minY
                    && max(other.bounds.minX - b.maxX, b.minX - other.bounds.maxX) <= line * 6
            }
            let tops = mates.map(\.bounds.minY).sorted(), bottoms = mates.map(\.bounds.maxY).sorted()
            let top = tops[tops.count / 2], bottom = bottoms[bottoms.count / 2]
            bodies[stroke.id] = CGRect(x: b.minX, y: min(top, bottom), width: b.width, height: max(1, abs(bottom - top)))
        }
        return bodies
    }

    // Wholly above what's taken: joining it adds a row on top. Only the line above hangs descenders into a problem; a
    // row below (a sum's lower limit, written as far under a loose sigma as its own height) joins by nearness alone.
    private static func isAbove(_ bounds: CGRect, _ extent: CGRect) -> Bool {
        bounds.maxY < extent.minY
    }

    // A row joins only when its body, not a descender or ascender, stands within half a line of a taken stroke's body
    // in the same columns. On ruled paper the line above's "p" and "y" hang that close and pulled it in; matrix rows
    // and stacked work stand that close all along.
    private static func stacksOn(_ stroke: InkGestureStrokeRecord, _ taken: [InkGestureStrokeRecord], bodies: [UUID: CGRect],
                                 gap: CGFloat, line: CGFloat) -> Bool {
        let body = bodies[stroke.id] ?? stroke.bounds
        return taken.contains { other in
            let theirs = bodies[other.id] ?? other.bounds
            let horizontalGap = max(0, max(theirs.minX - body.maxX, body.minX - theirs.maxX))
            let verticalGap = max(0, max(theirs.minY - body.maxY, body.minY - theirs.maxY))
            return horizontalGap <= gap * 0.5 && verticalGap <= line * 0.5
        }
    }

    // The marks on the "=" row itself, from the "=" leftwards until a wide gap: centred within half a line of it.
    static func rowBefore(_ equals: CGRect, in content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let line = lineHeight(for: equals)
        let gapLimit = max(60, line * 1.8)
        // Overlapping the "=" band, not centred on it: a "d" or "f" reaches well above the line its bowl sits on.
        let row = content
            .filter { $0.bounds.maxX <= equals.minX + 6 && $0.bounds.minY <= equals.midY + line * 0.35 && $0.bounds.maxY >= equals.midY - line * 0.35 }
            .sorted { $0.bounds.maxX > $1.bounds.maxX }
        var picked: [InkGestureStrokeRecord] = []
        var left = equals.minX
        for mark in row {
            guard left - mark.bounds.maxX <= gapLimit else { break }
            picked.append(mark)
            left = min(left, mark.bounds.minX)
        }
        return picked
    }

    // A tall sign (∫, Σ) spanning the problem's rows and standing to its left: writers leave it a wide gap.
    private static func opensRow(_ bounds: CGRect, _ extent: CGRect, line: CGFloat) -> Bool {
        bounds.height >= line * 2.2 && bounds.maxX <= extent.minX && extent.minX - bounds.maxX <= line * 4
            && bounds.minY <= extent.midY && bounds.maxY >= extent.midY
    }

    // A small mark over the top or under the foot of a tall sign (∫, Σ), within reach sideways: its limit. A slanted
    // integral's top hooks right, and its upper limit is written past the hook.
    private static func isLimit(_ bounds: CGRect, of signs: [CGRect], line: CGFloat) -> Bool {
        bounds.height < line * 1.2 && signs.contains { sign in
            let rightReach = bounds.maxY <= sign.minY ? line : line * 0.6
            return bounds.maxX >= sign.minX - line * 0.6 && bounds.minX <= sign.maxX + rightReach
                && max(sign.minY - bounds.maxY, bounds.minY - sign.maxY) <= line * 1.2
        }
    }

    // A long flat mark: a fraction bar (or a minus, which is harmless here).
    private static func isFractionBar(_ bounds: CGRect, line: CGFloat) -> Bool {
        bounds.width >= line * 0.8 && bounds.height <= max(6, bounds.width * 0.15)
    }

    // Numerators and denominators stand well clear of their bar, further than rows of one expression do.
    private static func isOverOrUnder(_ bounds: CGRect, _ bars: [CGRect], line: CGFloat) -> Bool {
        bars.contains { bar in
            bounds.minX >= bar.minX - line * 0.3 && bounds.maxX <= bar.maxX + line * 0.3
                && max(bar.minY - bounds.maxY, bounds.minY - bar.maxY) <= line * 1.6
        }
    }

    // Close sideways and overlapping in height, or stacked just above or below within the same columns
    // (limits, matrix rows, a denominator).
    private static func isNear(_ bounds: CGRect, _ extent: CGRect, gap: CGFloat, line: CGFloat) -> Bool {
        let horizontalGap = max(0, max(extent.minX - bounds.maxX, bounds.minX - extent.maxX))
        let verticalGap = max(0, max(extent.minY - bounds.maxY, bounds.minY - extent.maxY))
        let overlapsColumns = horizontalGap == 0
        let overlapsRows = verticalGap == 0
        if overlapsRows { return horizontalGap <= gap }
        // Only marks nearly touching stack by themselves: the line written above can sit as close as most of a line.
        // Matrix rows join through their tall brackets, fraction parts through their bar, limits through their sign.
        if overlapsColumns { return verticalGap <= line * 0.5 }
        return horizontalGap <= gap * 0.5 && verticalGap <= line * 0.5
    }

    // "x =" opens its line: nothing else written on the "=" row just left of it. "dx =" at the end of an integral doesn't.
    private static func startsItsRow(_ marks: [InkGestureStrokeRecord], equals: CGRect, in content: [InkGestureStrokeRecord]) -> Bool {
        let line = lineHeight(for: equals)
        let left = marks.reduce(CGFloat.infinity) { min($0, $1.bounds.minX) }
        let ids = Set(marks.map(\.id))
        return !content.contains { stroke in
            !ids.contains(stroke.id) && stroke.bounds.maxX <= left && left - stroke.bounds.maxX <= line * 4
                && stroke.bounds.minY <= equals.maxY + line * 0.5 && stroke.bounds.maxY >= equals.minY - line * 0.5
        }
    }

    // One short mark, or two crossing strokes ("x"), no wider than a letter: a variable, not a problem.
    private static func isLoneVariable(_ strokes: [InkGestureStrokeRecord], line: CGFloat) -> Bool {
        guard (1...2).contains(InkMath.markCount(of: strokes)) else { return false }
        let bounds = strokes.reduce(CGRect.null) { $0.union($1.bounds) }
        return bounds.width <= line * 1.3 && bounds.height <= line * 1.5
    }

    // The block of writing directly above "x =", overlapping the request sideways or starting near it: an equation, or
    // a system of several stacked. A gap of more than a line and a half ends the block.
    static func equationAbove(problem: [InkGestureStrokeRecord], equals: CGRect, in content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let heights = problem.map(\.bounds.height).sorted()
        let line = max(lineHeight(for: equals), heights.isEmpty ? 0 : heights[heights.count / 2] * 1.4)
        let request = problem.reduce(CGRect.null) { $0.union($1.bounds) }.union(equals)
        let top = request.minY - line * 9
        let left = request.minX - line * 3, right = request.maxX + line * 14
        let ids = Set(problem.map(\.id))
        let above = content.filter { stroke in
            !ids.contains(stroke.id) && stroke.bounds.maxY <= request.minY + line * 0.2 && stroke.bounds.minY >= top &&
                stroke.bounds.maxX >= left && stroke.bounds.minX <= right
        }
        // Only the nearest block of writing: a gap of more than a line and a half separates it from older notes.
        let sorted = above.sorted { $0.bounds.maxY > $1.bounds.maxY }
        var picked: [InkGestureStrokeRecord] = []
        var blockTop = request.minY
        for stroke in sorted {
            guard blockTop - stroke.bounds.maxY <= line * 1.5 else { break }
            picked.append(stroke)
            blockTop = min(blockTop, stroke.bounds.minY)
        }
        return picked
    }

    // The tallest mark, if it stands well above the rest and is narrow like an integral sign, with small marks over its
    // top or under its foot and close to it sideways.
    static func hasIntegralLimits(_ problem: [InkGestureStrokeRecord]) -> Bool {
        guard problem.count >= 3, let sign = problem.max(by: { $0.bounds.height < $1.bounds.height })?.bounds else { return false }
        let heights = problem.map(\.bounds.height).sorted()
        let median = heights[heights.count / 2]
        guard sign.height >= median * 1.6, sign.height >= sign.width * 2.5 else { return false }
        let reach = sign.height * 0.6
        let margin = sign.height * 0.15
        return problem.contains { mark in
            let b = mark.bounds
            guard b != sign, b.maxX >= sign.minX - reach, b.minX <= sign.maxX + reach, b.height < sign.height * 0.5 else { return false }
            return b.maxY <= sign.minY + margin || b.minY >= sign.maxY - margin
        }
    }

    // A reading that contradicts what the device can see on the page; nil when nothing does.
    static func conflict(between reading: MathReading, and region: Region) -> String? {
        if reading.kind == .indefiniteIntegral, region.hasIntegralLimits {
            return "limits are written at the integral sign but it was read as an indefinite integral"
        }
        return nil
    }

    // Pen width as a share of a mark's size: writing is thinned to this when its pen is heavier, never thickened.
    static let pictureInkToMarkRatio: CGFloat = 0.14

    // Black-on-white ink with a margin, light mode regardless of the app's, at up to 2x and at most `longestSide` px.
    @MainActor
    static func picture(of strokes: [PKStroke], margin: CGFloat = 24, longestSide: CGFloat = 1568,
                        inkRatio: CGFloat = pictureInkToMarkRatio) -> Data? {
        let drawing = PKDrawing(strokes: pictureStrokes(strokes, inkRatio: inkRatio))
        let area = drawing.bounds.insetBy(dx: -margin, dy: -margin)
        guard !strokes.isEmpty, area.width > 0, area.height > 0 else { return nil }
        let scale = min(2, longestSide / max(area.width, area.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        // 8-bit sRGB: on a wide-color iPad the default is 16-bit Display P3, twice the bytes for black ink on white.
        format.preferredRange = .standard
        // Drawn and encoded in one pass, onto white: no intermediate image to draw and encode again.
        var data: Data?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            data = UIGraphicsImageRenderer(size: area.size, format: format).pngData { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: area.size))
                drawing.image(from: area, scale: scale).draw(in: CGRect(origin: .zero, size: area.size))
            }
        }
        logger.debug("Drew \(strokes.count) strokes over \(Int(area.width))x\(Int(area.height)) pt at \(scale)x: \(data?.count ?? 0) PNG bytes")
        return data
    }

    // The strokes in black pen, as thin as `inkRatio` of the median mark when the writer's pen is heavier. The pen keeps
    // its page width when they zoom in, so small zoomed writing came out with a raised 2 closed into a blob the model
    // read as 0 or a; thinning every stroke, as for large writing on the MathWriting set, made a 4 read as a 9.
    static func pictureStrokes(_ strokes: [PKStroke], inkRatio: CGFloat = pictureInkToMarkRatio) -> [PKStroke] {
        let sizes = strokes.map { max($0.renderBounds.width, $0.renderBounds.height) }.sorted()
        let widths = strokes.flatMap { $0.path.map(\.size.width) }.sorted()
        guard !sizes.isEmpty, !widths.isEmpty else { return strokes }
        let pen = widths[widths.count / 2]
        let factor = pen > 0 ? min(1, max(1, sizes[sizes.count / 2] * inkRatio) / pen) : 1
        let ink = PKInk(.pen, color: .black)
        return strokes.map { stroke in
            let points = stroke.path.map { point in
                PKStrokePoint(location: point.location, timeOffset: point.timeOffset,
                              size: CGSize(width: point.size.width * factor, height: point.size.height * factor),
                              opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
                            transform: stroke.transform, mask: stroke.mask)
        }
    }

    // The writer's own letter size, from the marks on the "=" line; digits are 1.4 x-heights tall in the answer's hand.
    static func answerXHeight(problem: [InkGestureStrokeRecord], equals: CGRect) -> CGFloat {
        let line = lineHeight(for: equals)
        let heights = problem
            .filter { abs($0.bounds.midY - equals.midY) <= line && $0.bounds.height >= 4 }
            .map(\.bounds.height)
            .sorted()
        guard !heights.isEmpty else { return min(40, max(8, equals.width / 0.6)) }
        return answerXHeight(markHeight: heights[heights.count / 2])
    }

    // A typical mark's height as the answer's x-height, kept between 8 and 40 pt.
    static func answerXHeight(markHeight: CGFloat) -> CGFloat {
        min(40, max(8, markHeight / 1.2))
    }

    // After a written "x =", the answer continues the writer's line: "x = 2, x = -3" is written as "2, -3", and a
    // system's "y = 1", "x = 3" as "3, y = 1". `written` is the letter the writer put before the "=" (the first line's
    // name when unknown). Nil when the answer names other letters but not that one: it answers something else.
    static func answerLines(_ display: [String], request: Region.Request, written: String? = nil) -> [String]? {
        guard request == .solveFor else { return display }
        func split(_ line: String) -> (name: String, value: String)? {
            guard let equals = line.firstIndex(of: "=") else { return nil }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard (1...2).contains(name.count), name.allSatisfy(\.isLetter) else { return nil }
            return (name, line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
        }
        let named = display.compactMap(split)
        guard let target = (written ?? named.first?.name)?.lowercased() else { return display }
        if !named.isEmpty, !named.contains(where: { $0.name.lowercased() == target }) { return nil }
        let ordered = display.filter { split($0)?.name.lowercased() == target } + display.filter { split($0)?.name.lowercased() != target }
        let values = ordered.map { line -> String in
            guard let parts = split(line), parts.name.lowercased() == target else { return line }
            return parts.value
        }
        let joined = values.joined(separator: ", ")
        return joined.count <= 24 ? [joined] : values
    }
}
