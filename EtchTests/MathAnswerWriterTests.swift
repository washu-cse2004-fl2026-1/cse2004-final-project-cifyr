import PencilKit
import Testing
import UIKit
@testable import Etch

struct MathAnswerWriterTests {
    private let origin = CGPoint(x: 100, y: 300)
    private let xHeight: CGFloat = 22

    private func write(_ lines: [String]) -> [PKStroke] {
        MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3)
    }

    private func bounds(_ strokes: some Sequence<PKStroke>) -> CGRect {
        strokes.reduce(CGRect.null) { rect, stroke in
            Array(stroke.path).reduce(rect) { $0.union(CGRect(origin: $1.location, size: .zero)) }
        }
    }

    private func strokeCount(_ text: String) -> Int {
        text.reduce(0) { $0 + (InkGestureSynthesizer.glyphStrokes($1)?.count ?? 0) }
    }

    @Test(arguments: Array("()[]{}|,'!<>;√π∫ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
    func everyMathGlyphDraws(character: Character) throws {
        let strokes = try #require(InkGestureSynthesizer.glyphStrokes(character), "\(character)")
        let metrics = try #require(InkGestureSynthesizer.metrics(of: character))
        #expect(!strokes.isEmpty && strokes.allSatisfy { $0.count >= 2 }, "\(character)")
        #expect(metrics.advance > 0 && metrics.top > metrics.bottom, "\(character)")
        #expect(!write([String(character)]).isEmpty, "\(character)")
    }

    @Test func capitalsAreTheirOwnLetterforms() throws {
        let capital = try #require(InkGestureSynthesizer.metrics(of: "C"))
        let lower = try #require(InkGestureSynthesizer.metrics(of: "c"))
        #expect(capital.top > lower.top + 0.3)
    }

    @Test func exponentIsRaisedAndSmaller() {
        let raised = write(["x^2"])
        let inline = write(["x2"])
        #expect(raised.count == 3 && inline.count == 3)
        let base = bounds(raised.prefix(2))
        let exponent = bounds(raised.suffix(1))
        let plain = bounds(inline.suffix(1))
        #expect(exponent.height < plain.height * 0.75, "exponent \(exponent.height) vs \(plain.height)")
        #expect(exponent.maxY < origin.y - xHeight * 0.5, "the exponent's foot sits well above the baseline")
        #expect(exponent.minY < base.minY - xHeight * 0.3, "and its head above the x")
        #expect(exponent.minX > base.maxX - xHeight * 0.3, "after the x, not over it")
    }

    @Test func parenthesisedExponentDropsItsParens() {
        let strokes = write(["e^(2x)"])
        #expect(strokes.count == strokeCount("e2x"))
        let exponent = bounds(strokes.dropFirst())
        #expect(exponent.maxY < origin.y - xHeight * 0.4)
    }

    @Test func squareRootBarCoversItsArgument() {
        let strokes = write(["sqrt(2)/2"])
        #expect(strokes.count == 1 + strokeCount("2/2"))
        let sign = bounds(strokes.prefix(1))
        let argument = bounds(strokes[1...1])
        #expect(sign.maxX > argument.maxX, "the bar runs past the 2")
        #expect(sign.minY < argument.minY, "and above it")
        #expect(sign.minX < argument.minX)
    }

    @Test func piIsWrittenAsTheSymbolOnlyWhenStandalone() {
        #expect(write(["pi/4"]).count == strokeCount("π/4"))
        #expect(write(["2pi"]).count == strokeCount("2π"))
        #expect(write(["spin"]).count == strokeCount("spin"))
    }

    @Test func matrixColumnsLineUpAcrossRows() {
        let strokes = write(["[1 22]", "[100 3]"])
        // Shared tall brackets: left, "1", "22", "100", "3", right.
        #expect(strokes.count == 2 + strokeCount("1221003"))
        let left = bounds(strokes.prefix(1)), right = bounds(strokes.suffix(1))
        let topFirst = bounds(strokes[1...1]), topSecond = bounds(strokes[2...3])
        let bottomFirst = bounds(strokes[4...6]), bottomSecond = bounds(strokes[7...7])
        #expect(abs(topFirst.midX - bottomFirst.midX) < xHeight * 0.3, "column 1 centred: \(topFirst.midX) \(bottomFirst.midX)")
        #expect(abs(topSecond.midX - bottomSecond.midX) < xHeight * 0.3, "column 2 centred: \(topSecond.midX) \(bottomSecond.midX)")
        #expect(topSecond.minX > bottomFirst.maxX, "column 2 clears the widest cell in column 1")
        #expect(bottomFirst.minY > topFirst.maxY, "rows stack")
        #expect(left.minY < topFirst.minY && left.maxY > bottomFirst.maxY, "one bracket spans both rows")
        #expect(right.minX > max(topSecond.maxX, bottomSecond.maxX))
    }

    // The solver marks an unsure answer with " ?" on its last line, which for a matrix is a row: it was written as a
    // one-row matrix with "[100 3] ?" below it as text.
    @Test func anUnsureMatrixKeepsItsRowsTogether() {
        let strokes = write(["[1 22]", "[100 3] ?"])
        let mark = strokeCount("?")
        #expect(strokes.count == 2 + strokeCount("1221003") + mark)
        guard strokes.count == 2 + strokeCount("1221003") + mark else { return }
        let left = bounds(strokes.prefix(1)), right = bounds(strokes.dropLast(mark).suffix(1))
        let lastRow = bounds(strokes[4...7]), question = bounds(strokes.suffix(mark))
        #expect(left.maxY > lastRow.maxY, "one bracket spans both rows")
        #expect(question.minX > right.maxX, "the mark follows the closing bracket")
        #expect(abs(question.maxY - lastRow.maxY) < xHeight * 0.5, "on the last row")
    }

    @Test func linesStackDownward() {
        let one = write(["x = 2"]).count
        let strokes = write(["x = 2", "x = 3", "x = 4"])
        let first = bounds(strokes.prefix(one)), second = bounds(strokes[one..<(2 * one)]), third = bounds(strokes.suffix(one))
        #expect(first.maxY < second.minY && second.maxY < third.minY)
        #expect(abs(first.minX - second.minX) < xHeight * 0.2, "left-aligned")
        #expect(abs(first.maxY - origin.y) < xHeight * 0.2, "first baseline at the origin")
        let size = MathAnswerWriter.size(lines: ["x = 2", "x = 3", "x = 4"], xHeight: xHeight)
        #expect(size.height >= third.maxY - first.minY && size.width >= first.width)
    }

    @Test(arguments: ["x = 3 ☃ € @", "^", "x^", "sqrt(", "sqrt(2", "x^(2", "[]", "[ ]", "", "((", ")", "√", "e^pi"])
    func oddInputDoesNotCrash(text: String) {
        _ = write([text, text])
        _ = MathAnswerWriter.size(lines: [text], xHeight: xHeight)
    }

    @Test func outputIsDeterministic() {
        let lines = ["x^3/3 + C", "[19 22]", "[43 50]", "sqrt(2)/2"]
        let a = write(lines).map { Array($0.path).map(\.location) }
        let b = write(lines).map { Array($0.path).map(\.location) }
        #expect(a == b)
    }
}

@MainActor
struct MathAnswerSampleTests {
    // Set TEST_RUNNER_ETCH_SAMPLE_DIR to a folder to save PNGs for a visual check.
    @Test func samplesRender() throws {
        let samples: [(String, [String])] = [
            ("x-equals", ["x = -3"]),
            ("chain-rule", ["2x cos(x^2)"]),
            ("integral", ["x^3/3 + C"]),
            ("root", ["sqrt(2)/2"]),
            ("matrix", ["[19 22]", "[43 50]"]),
            ("pi", ["pi/4"]),
            ("mixed", ["x = 2, x = 3", "ln|x| + C", "0.7854", "e^(-x^2/2)", "[1 -2 3]", "[10 0 -1/2]"]),
        ]
        for (name, lines) in samples {
            let image = render(lines)
            #expect(image.size.width > 0)
            try save(image, name: name)
        }
        try save(glyphSheet(), name: "glyphs")
    }

    private func render(_ lines: [String], xHeight: CGFloat = 22) -> UIImage {
        let origin = CGPoint(x: 30, y: 30 + xHeight * 2)
        let strokes = MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3)
        let frame = MathAnswerWriter.frame(lines: lines, origin: origin, xHeight: xHeight)
        return image(strokes, size: CGSize(width: frame.maxX + 30, height: frame.maxY + 30))
    }

    // The new glyphs under a line of the original hand, to compare weight and proportion.
    private func glyphSheet() -> UIImage {
        let reference = InkGestureSynthesizer.handwriting("the quick fox 0123456789 = + -", origin: CGPoint(x: 30, y: 60))
        let math = MathAnswerWriter.strokes(
            lines: ["( ) [ ] { } | , ' ! < > ; √ π ∫", "ABCDEFGHIJKLM", "NOPQRSTUVWXYZ", "x^2 + y^2 = r^2"],
            origin: CGPoint(x: 30, y: 130),
            xHeight: 22,
            ink: PKInk(.pen, color: .black),
            width: 3
        )
        return image(reference + math, size: CGSize(width: 820, height: 360))
    }

    private func image(_ strokes: [PKStroke], size: CGSize) -> UIImage {
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = PKDrawing(strokes: strokes).image(from: CGRect(origin: .zero, size: size), scale: 2)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ink.draw(at: .zero)
        }
    }

    private func save(_ image: UIImage, name: String) throws {
        #if DEBUG
        guard let folder = ProcessInfo.processInfo.environment["ETCH_SAMPLE_DIR"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("math-\(name).png")
        try #require(image.pngData()).write(to: url)
        #endif
    }
}

struct HandwritingRegressionTests {
    // Pinned before math glyphs were added: the existing letterforms, jitter and timing must not move.
    @Test func existingCharactersDrawExactlyAsBefore() {
        let text = "the quick brown fox jumps over the lazy dog 0123456789 .;:=+-*/ Hello"
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var digest = Digest()
        for style in InkGestureSynthesizer.Style.all {
            for stroke in InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300), style: style, start: start) {
                digest.add(String(format: "%.3f|", stroke.path.creationDate.timeIntervalSinceReferenceDate))
                for point in stroke.path {
                    digest.add(String(format: "%.3f,%.3f,%.4f;", point.location.x, point.location.y, point.timeOffset))
                }
            }
        }
        #expect(digest.hex == "2089da0d7cd4f8fe", "digest \(digest.hex)")
    }
}

// FNV-1a, since Hasher is reseeded every process.
struct Digest {
    private var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ text: String) {
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x100_0000_01b3
        }
    }

    var hex: String { String(value, radix: 16) }
}
