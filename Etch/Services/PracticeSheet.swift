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

    static let pageSize = PageSize.portrait.cgSize
    static let rowHeight: CGFloat = 188
    static let firstRowY: CGFloat = 292
    static let practiceColumnX: CGFloat = 620
    private static let guideInk = PKInk(.pen, color: UIColor(red: 0.27, green: 0.43, blue: 0.72, alpha: 0.82))
    private static let style = InkGestureSynthesizer.Style(xHeight: 30, slant: 0.1, jitter: 0.02, seed: 5)

    static let rows: [Row] = [
        Row(title: "Change color", detail: "Write red, blue, or black. Circle it, then tap the glow with a finger.") { circledWord("red", in: $0) },
        Row(title: "Pen size", detail: "Write a size from 1 to 40 pt, such as 12 pt. Circle it and tap.") { circledWord("12 pt", in: $0) },
        Row(title: "Paper", detail: "Write grid, ruled, dotted, or blank. Circle it and tap.") { circledWord("grid", in: $0) },
        Row(title: "Tools", detail: "Write pen, marker, or eraser. Circle it and tap.") { circledWord("marker", in: $0) },
        Row(title: "Move or copy ink", detail: "Circle any ink and tap. Drag the selection with a finger, or choose Copy.") { circledWord("notes", in: $0) },
        Row(title: "Menu", detail: "Draw a long straight line in open space, then tap it.") { rect in
            [InkGestureSynthesizer.line(from: CGPoint(x: rect.minX + 10, y: rect.midY), to: CGPoint(x: rect.maxX - 30, y: rect.midY + 3))]
        },
        Row(title: "Eraser", detail: "Tap the Pencil tip twice on one spot. Do it again to go back to the pen.") { rect in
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

    static func exampleRect(row index: Int) -> CGRect {
        CGRect(x: 96, y: firstRowY + CGFloat(index) * rowHeight + 58, width: 470, height: rowHeight - 74)
    }

    static func practiceRect(row index: Int) -> CGRect {
        CGRect(x: practiceColumnX, y: firstRowY + CGFloat(index) * rowHeight + 46, width: pageSize.width - practiceColumnX - 96, height: rowHeight - 58)
    }

    static func renderPNG(scale: CGFloat = 2) -> Data? {
        let strokes = rows.enumerated().flatMap { index, row in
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
            drawHeader()
            for (index, row) in rows.enumerated() {
                drawRow(row, index: index, in: context.cgContext)
            }
            inkImage?.draw(in: CGRect(origin: .zero, size: pageSize))
        }
        return image.pngData()
    }

    private static func circledWord(_ word: String, in rect: CGRect) -> [PKStroke] {
        let origin = CGPoint(x: rect.minX + 30, y: rect.midY + style.xHeight * 0.5)
        let strokes = InkGestureSynthesizer.handwriting(word, origin: origin, style: style)
        return strokes + [InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes), padding: 18, seed: UInt64(word.count))]
    }

    private static let ink = UIColor(red: 0.13, green: 0.14, blue: 0.15, alpha: 1)
    private static let muted = UIColor(red: 0.40, green: 0.42, blue: 0.43, alpha: 1)
    private static let hairline = UIColor(red: 0.38, green: 0.43, blue: 0.44, alpha: 0.28)

    private static func drawHeader() {
        let title = NSAttributedString(string: "Practice", attributes: [
            .font: UIFont.systemFont(ofSize: 72, weight: .semibold),
            .foregroundColor: ink
        ])
        title.draw(at: CGPoint(x: 96, y: 96))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        let subtitle = NSAttributedString(
            string: "Blue examples show what to draw. Copy each one in the space beside it with Apple Pencil, then tap the glow with one finger. Nothing happens until you tap.",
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
