import PencilKit
import UIKit

// The practice page background: each gesture drawn in a soft guide color with room beside it to copy it.
// It is an image, not ink, so the examples can't be circled, erased, or mistaken for the user's writing.
@MainActor
enum PracticeSheet {
    struct Row {
        let title: String
        let detail: String
        let example: (CGRect) -> [PKStroke]
    }

    struct Sheet {
        let title: String
        let subtitle: String
        let rows: [Row]
    }

    // Bump when the sheets change so existing practice notebooks get the new pages.
    static let version = 4

    static let pageSize = PageSize.portrait.cgSize
    static let rowHeight: CGFloat = 188
    static let firstRowY: CGFloat = 292
    static let practiceColumnX: CGFloat = 620
    private static let guideInk = PKInk(.pen, color: UIColor(red: 0.27, green: 0.43, blue: 0.72, alpha: 0.82))
    private static let style = InkGestureSynthesizer.Style(xHeight: 30, slant: 0.1, jitter: 0.02, seed: 5)

    static let rows: [Row] = [
        Row(title: "Change color", detail: "Write any color, like red, navy, or forest green. Circle it, then tap inside.") { circledWord("red", in: $0) },
        Row(title: "Pen size", detail: "Write any size in pt, such as 12 pt or 0.5 pt. Circle it and tap.") { circledWord("12 pt", in: $0) },
        Row(title: "Paper", detail: "Write grid, ruled, dotted, or blank. Circle it and tap.") { circledWord("grid", in: $0) },
        Row(title: "Tools", detail: "Write pen (or just p), marker, or eraser. Circle it and tap.") { circledWord("marker", in: $0) },
        Row(title: "Move or copy ink", detail: "Circle any ink and tap. Drag the selection with a finger, or choose Copy.") { circledWord("notes", in: $0) },
        Row(title: "Menu", detail: "Draw a long straight line in open space, then tap it.") { rect in
            [InkGestureSynthesizer.line(from: CGPoint(x: rect.minX + 10, y: rect.midY), to: CGPoint(x: rect.maxX - 30, y: rect.midY + 3))]
        },
        Row(title: "Eraser", detail: "Tap the Pencil tip three times on one spot. In eraser mode, two taps go back to the pen.") { rect in
            let center = CGPoint(x: rect.minX + 70, y: rect.midY)
            return [
                InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 4, gapFraction: 0, wobble: 0, width: 8),
                InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 20, gapFraction: 0.01, wobble: 0, width: 2),
                InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 36, gapFraction: 0.01, wobble: 0, width: 1.5)
            ]
        },
        Row(title: "Undo and redo", detail: "Draw an arrow pointing left to undo or right to redo, then tap it.") { rect in
            [
                InkGestureSynthesizer.arrow(from: CGPoint(x: rect.minX + 200, y: rect.midY), to: CGPoint(x: rect.minX + 20, y: rect.midY)),
                InkGestureSynthesizer.arrow(from: CGPoint(x: rect.minX + 260, y: rect.midY), to: CGPoint(x: rect.minX + 440, y: rect.midY))
            ]
        },
        Row(title: "Paste", detail: "After Copy, write paste where you want the ink. Circle it and tap.") { circledWord("paste", in: $0) }
    ]

    static let shapeRows: [Row] = [
        Row(title: "Clean square", detail: "Draw a rough box and keep the Pencil still for a moment before lifting.") { rect in
            cleaned(roughPolygon([(0, 0), (1, 0.04), (0.97, 1), (-0.03, 0.97), (0.02, 0.06)], in: rect), in: rect)
        },
        Row(title: "Clean circle", detail: "Draw a rough circle or oval, then rest the tip before lifting.") { rect in
            let size = rect.height - 16
            let points = (0...48).map { index -> CGPoint in
                let angle = CGFloat(index) / 48 * 2 * .pi * 1.03
                let radius = size / 2 * (1 + sin(angle * 4) * 0.06)
                return CGPoint(x: rect.minX + 20 + size / 2 + cos(angle) * radius, y: rect.midY + sin(angle) * radius)
            }
            return cleaned(points, in: rect)
        },
        Row(title: "Straight line", detail: "Draw a shaky line and rest the tip at the end.") { rect in
            let points = (0...40).map { index -> CGPoint in
                let t = CGFloat(index) / 40
                return CGPoint(x: rect.minX + 20 + 150 * t, y: rect.midY + 10 - 20 * t + sin(t * 11) * 5)
            }
            return cleaned(points, in: rect)
        },
        Row(title: "Triangle", detail: "Three rough sides, then hold still before lifting.") { rect in
            cleaned(roughPolygon([(0.5, 0), (1, 0.97), (0.02, 1), (0.46, 0.05)], in: rect), in: rect)
        },
        Row(title: "Scratch out", detail: "Scribble back and forth over ink, then hold still. The ink under it is erased, and so is the scribble.") { rect in
            let origin = CGPoint(x: rect.minX + 30, y: rect.midY + style.xHeight * 0.5)
            let word = InkGestureSynthesizer.handwriting("oops", origin: origin, style: style)
            let area = InkGestureSynthesizer.bounds(of: word).insetBy(dx: -6, dy: -6)
            let zigzag = (0...11).map { index in
                CGPoint(x: area.minX + area.width * CGFloat(index) / 11, y: index % 2 == 0 ? area.minY : area.maxY)
            }
            return word + [InkGestureSynthesizer.polyline(zigzag)]
        },
        Row(title: "Tool dial", detail: "Circle with a line through it: flat is pen, \\ eraser, | highlighter, / undo. Tap it.") { rect in
            let size: CGFloat = 76
            return [0.0, 45.0, 90.0, 135.0].enumerated().flatMap { index, degrees -> [PKStroke] in
                let center = CGPoint(x: rect.minX + 50 + CGFloat(index) * 112, y: rect.midY)
                let radians = CGFloat(degrees) * .pi / 180
                let half = size * 0.62
                return [
                    InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: size / 2, gapFraction: 0.02, seed: UInt64(index + 2)),
                    InkGestureSynthesizer.line(
                        from: CGPoint(x: center.x - cos(radians) * half, y: center.y - sin(radians) * half),
                        to: CGPoint(x: center.x + cos(radians) * half, y: center.y + sin(radians) * half)
                    )
                ]
            }
        },
        Row(title: "Leave it as ink", detail: "Lift right away instead of holding, and the stroke stays exactly as you drew it.") { rect in
            [InkGestureSynthesizer.polyline(roughPolygon([(0, 0.1), (0.3, 0), (0.55, 0.9), (0.85, 0.2), (1, 0.6)], in: rect))]
        }
    ]

    static let moreRows: [Row] = [
        Row(title: "Last color", detail: "|| moves to the next color. Add a third bar, |||, to go back to the color you used before.") { rect in
            (0..<3).map { index in
                let x = rect.minX + 40 + CGFloat(index) * 26
                return InkGestureSynthesizer.line(from: CGPoint(x: x, y: rect.midY - 34), to: CGPoint(x: x + 2, y: rect.midY + 34))
            }
        },
        Row(title: "Solve math", detail: "Write a sum and finish with =. Tap the dashed = and Etch writes the answer.") { rect in
            InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: rect.minX + 30, y: rect.midY + style.xHeight * 0.7), style: style)
        },
        Row(title: "Resize a shape", detail: "Tap a drawn shape with one finger to select it, then drag a corner dot with the Pencil or a finger.") { rect in
            let small = CGRect(x: rect.minX + 20, y: rect.midY - 25, width: 50, height: 50)
            let large = CGRect(x: rect.minX + 190, y: rect.minY + 4, width: 170, height: rect.height - 8)
            return [small, large].map { box in
                InkGestureSynthesizer.polyline([
                    CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                    CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY)
                ])
            } + [InkGestureSynthesizer.arrow(from: CGPoint(x: rect.minX + 90, y: rect.midY), to: CGPoint(x: rect.minX + 170, y: rect.midY))]
        },
        Row(title: "Undo with fingers", detail: "Tap the page with two fingers to undo, three to redo. The arrows at the top left do the same.") { rect in
            [0, 1].map { index in
                InkGestureSynthesizer.loop(around: CGRect(origin: CGPoint(x: rect.minX + 60 + CGFloat(index) * 54, y: rect.midY), size: .zero), padding: 16, gapFraction: 0, wobble: 0, width: 3)
            }
        },
        Row(title: "Switch notebooks", detail: "Swipe in from the left edge with a finger, or tap the sidebar button, to jump to any notebook.") { rect in
            [InkGestureSynthesizer.arrow(from: CGPoint(x: rect.minX + 10, y: rect.midY), to: CGPoint(x: rect.minX + 200, y: rect.midY))]
        }
    ]

    static let sheets: [Sheet] = [
        Sheet(
            title: "Practice",
            subtitle: "Blue examples show what to draw. Copy each one in the space beside it with Apple Pencil, then tap it with one finger. Nothing happens until you tap; keep writing and it stays ink.",
            rows: rows
        ),
        Sheet(
            title: "Shapes and erasing",
            subtitle: "Finish a stroke by keeping the Pencil still for a moment. You see the clean shape, or the scribbled ink fades, before you lift. Keep drawing instead and it comes back.",
            rows: shapeRows
        ),
        Sheet(
            title: "Math, resizing, and moving around",
            subtitle: "Etch reads sums you finish with =, lets you grab shapes with a finger, and keeps every notebook a swipe away.",
            rows: moreRows
        )
    ]

    static func exampleRect(row index: Int) -> CGRect {
        CGRect(x: 96, y: firstRowY + CGFloat(index) * rowHeight + 58, width: 470, height: rowHeight - 74)
    }

    static func practiceRect(row index: Int) -> CGRect {
        CGRect(x: practiceColumnX, y: firstRowY + CGFloat(index) * rowHeight + 46, width: pageSize.width - practiceColumnX - 96, height: rowHeight - 58)
    }

    static func renderPNG(sheet: Int = 0, scale: CGFloat = 2) -> Data? {
        let sheet = sheets[sheet]
        let strokes = sheet.rows.enumerated().flatMap { index, row in
            row.example(exampleRect(row: index)).map { stroke in
                PKStroke(ink: guideInk, path: stroke.path, transform: stroke.transform, mask: stroke.mask)
            }
        }
        var inkImage: UIImage?
        // PencilKit inverts ink colors in Dark Mode; the page is always light.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            inkImage = PKDrawing(strokes: strokes).image(from: CGRect(origin: .zero, size: pageSize), scale: scale)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: pageSize, format: format).image { context in
            UIColor(red: 0.992, green: 0.978, blue: 0.941, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: pageSize))
            drawHeader(sheet)
            for (index, row) in sheet.rows.enumerated() {
                drawRow(row, index: index, in: context.cgContext)
            }
            inkImage?.draw(in: CGRect(origin: .zero, size: pageSize))
        }
        return image.pngData()
    }

    private static func roughPolygon(_ unitCorners: [(CGFloat, CGFloat)], in rect: CGRect) -> [CGPoint] {
        let side = rect.height - 16
        return unitCorners.map { CGPoint(x: rect.minX + 20 + $0.0 * side, y: rect.minY + 8 + $0.1 * side) }
    }

    // The rough stroke, an arrow, and the clean shape Etch draws in its place.
    private static func cleaned(_ rough: [CGPoint], in rect: CGRect) -> [PKStroke] {
        let roughStroke = InkGestureSynthesizer.polyline(rough)
        // Recognize from the sampled stroke, as the session does; bare corner lists read as circles.
        let sampled = InkGestureSession.finePoints(of: roughStroke)
        let width = (rough.map(\.x).max() ?? rect.minX) - (rough.map(\.x).min() ?? rect.minX)
        let shift = width + 130
        guard let moved = InkShapeRecognizer.shape(for: sampled.map { CGPoint(x: $0.x + shift, y: $0.y) }) else { return [roughStroke] }
        let arrowY = rect.midY
        let arrowStart = rect.minX + 20 + width + 30
        return [
            roughStroke,
            InkGestureSynthesizer.arrow(from: CGPoint(x: arrowStart, y: arrowY), to: CGPoint(x: arrowStart + 70, y: arrowY)),
            InkGestureSession.stroke(for: moved, like: roughStroke)
        ]
    }

    private static func circledWord(_ word: String, in rect: CGRect) -> [PKStroke] {
        let origin = CGPoint(x: rect.minX + 30, y: rect.midY + style.xHeight * 0.5)
        let strokes = InkGestureSynthesizer.handwriting(word, origin: origin, style: style)
        return strokes + [InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes), padding: 18, seed: UInt64(word.count))]
    }

    private static let ink = UIColor(red: 0.13, green: 0.14, blue: 0.15, alpha: 1)
    private static let muted = UIColor(red: 0.40, green: 0.42, blue: 0.43, alpha: 1)
    private static let hairline = UIColor(red: 0.38, green: 0.43, blue: 0.44, alpha: 0.28)

    private static func drawHeader(_ sheet: Sheet) {
        let title = NSAttributedString(string: sheet.title, attributes: [
            .font: UIFont.systemFont(ofSize: 72, weight: .semibold),
            .foregroundColor: ink
        ])
        title.draw(at: CGPoint(x: 96, y: 96))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        let subtitle = NSAttributedString(
            string: sheet.subtitle,
            attributes: [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: muted, .paragraphStyle: paragraph]
        )
        subtitle.draw(with: CGRect(x: 96, y: 192, width: pageSize.width - 192, height: 90), options: .usesLineFragmentOrigin, context: nil)
    }

    private static func drawRow(_ row: Row, index: Int, in context: CGContext) {
        let top = firstRowY + CGFloat(index) * rowHeight
        let heading = NSMutableAttributedString(string: "\(index + 1)   \(row.title)", attributes: [
            .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
            .foregroundColor: ink
        ])
        heading.append(NSAttributedString(string: "   \(row.detail)", attributes: [
            .font: UIFont.systemFont(ofSize: 26),
            .foregroundColor: muted
        ]))
        heading.draw(with: CGRect(x: 96, y: top + 4, width: pageSize.width - 192, height: 40), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)

        let practice = practiceRect(row: index)
        context.saveGState()
        context.setStrokeColor(hairline.cgColor)
        context.setLineWidth(2)
        context.setLineDash(phase: 0, lengths: [10, 9])
        context.addPath(UIBezierPath(roundedRect: practice, cornerRadius: 22).cgPath)
        context.strokePath()
        context.restoreGState()
        NSAttributedString(string: "Try it here", attributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .medium),
            .foregroundColor: hairline
        ]).draw(at: CGPoint(x: practice.minX + 18, y: practice.minY + 12))
    }
}
