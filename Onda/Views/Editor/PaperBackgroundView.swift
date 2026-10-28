import PDFKit
import UIKit

final class PaperBackgroundView: UIView {
    var paper: PaperStyle = .blank { didSet { setNeedsDisplay() } }
    var asset: PageBackgroundAsset? { didSet { reloadAsset() } }
    var assetURL: URL? { didSet { reloadAsset() } }

    private var pdfDocument: PDFDocument?
    private var image: UIImage?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        UIColor(red: 0.992, green: 0.978, blue: 0.941, alpha: 1).setFill()
        context.fill(bounds)

        if let asset {
            switch asset.kind {
            case .pdf:
                drawPDF(asset: asset, context: context)
            case .image:
                image?.draw(in: bounds)
            }
        } else {
            drawPaper(in: context)
        }
    }

    private func drawPaper(in context: CGContext) {
        let spacing: CGFloat = 54
        let lineColor = UIColor(red: 0.38, green: 0.43, blue: 0.44, alpha: 0.16)
        context.setStrokeColor(lineColor.cgColor)
        context.setFillColor(lineColor.cgColor)
        context.setLineWidth(1.4)

        switch paper {
        case .blank:
            break
        case .ruled:
            stride(from: spacing * 2, through: bounds.height, by: spacing).forEach { y in
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            context.strokePath()
        case .grid:
            stride(from: spacing, through: bounds.width, by: spacing).forEach { x in
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: bounds.height))
            }
            stride(from: spacing, through: bounds.height, by: spacing).forEach { y in
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            context.strokePath()
        case .dotted:
            stride(from: spacing, through: bounds.width, by: spacing).forEach { x in
                stride(from: spacing, through: bounds.height, by: spacing).forEach { y in
                    context.fillEllipse(in: CGRect(x: x - 1.8, y: y - 1.8, width: 3.6, height: 3.6))
                }
            }
        }
    }

    private func drawPDF(asset: PageBackgroundAsset, context: CGContext) {
        guard let page = pdfDocument?.page(at: asset.pageIndex ?? 0) else { return }
        let source = page.bounds(for: .mediaBox)
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        let drawnSize = CGSize(width: source.width * scale, height: source.height * scale)
        let origin = CGPoint(x: (bounds.width - drawnSize.width) / 2, y: (bounds.height - drawnSize.height) / 2)

        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y + drawnSize.height)
        context.scaleBy(x: scale, y: -scale)
        page.draw(with: .mediaBox, to: context)
        context.restoreGState()
    }

    private func reloadAsset() {
        pdfDocument = nil
        image = nil
        guard let asset, let assetURL else {
            setNeedsDisplay()
            return
        }
        switch asset.kind {
        case .pdf:
            pdfDocument = PDFDocument(url: assetURL)
        case .image:
            image = UIImage(contentsOfFile: assetURL.path)
        }
        setNeedsDisplay()
    }
}

