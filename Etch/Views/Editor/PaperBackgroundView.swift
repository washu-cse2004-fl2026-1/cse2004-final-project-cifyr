import CoreGraphics
import OSLog
import PDFKit
import UIKit

// Paper drawn by the GPU: rules, grids and dots are replicated layers with no bitmap behind them, so they cost
// nothing to scroll and stay sharp at any zoom. Picture and PDF backgrounds are decoded once, off the main thread.
final class PaperBackgroundView: UIView {
    nonisolated static let paperColor = UIColor(red: 0.973, green: 0.976, blue: 0.976, alpha: 1)
    // The old 16% gray line blended onto the paper, made opaque so crossing grid lines don't darken.
    static let lineColor = UIColor(red: 0.855, green: 0.871, blue: 0.882, alpha: 1)
    // Dots are small, so they need a darker grey than rules to show through the paper's grain.
    static let dotColor = UIColor(red: 0.788, green: 0.804, blue: 0.820, alpha: 1)
    static let spacing: CGFloat = 54

    var paper: PaperStyle = .blank { didSet { if paper != oldValue { setNeedsLayout() } } }
    var asset: PageBackgroundAsset? {
        didSet {
            guard asset != oldValue else { return }
            setNeedsLayout()
            reloadPicture()
        }
    }
    var assetURL: URL? { didSet { if assetURL != oldValue { reloadPicture() } } }
    // Picture pixels per page point; 0 lets a far-away page drop its picture to save memory.
    var pictureScale: CGFloat = 1 { didSet { if pictureScale != oldValue { reloadPicture() } } }
    // The canvas fades its pattern when zoomed far out; at zero none is built, since every line or dot is a layer.
    var patternOpacity: Float = 1 {
        didSet {
            guard patternOpacity != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            patternLayer.opacity = patternOpacity
            CATransaction.commit()
            if (patternOpacity > 0) != (oldValue > 0) {
                patternKey = nil
                setNeedsLayout()
            }
        }
    }

    // The drawing paper's tooth, a tiled texture under the rules so it costs one layer at any zoom.
    private let grainLayer = CALayer()
    private let patternLayer = CALayer()
    private let pictureLayer = CALayer()
    private var patternKey: (size: CGSize, paper: PaperStyle, hasPicture: Bool)?
    private var loadTask: Task<Void, Never>?
    private var loadedKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.paperColor
        isOpaque = true
        pictureLayer.contentsGravity = .resize
        pictureLayer.minificationFilter = .trilinear
        if let tile = GraphitePaper.grainTile {
            grainLayer.backgroundColor = UIColor(patternImage: UIImage(cgImage: tile, scale: 2, orientation: .up)).cgColor
            grainLayer.opacity = Float(GraphitePaper.defaultGrain)
        }
        layer.addSublayer(grainLayer)
        layer.addSublayer(patternLayer)
        layer.addSublayer(pictureLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grainLayer.frame = bounds
        patternLayer.frame = bounds
        pictureLayer.frame = bounds
        // A page shadow with a known shape is drawn once instead of traced from the layer every frame.
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        let isCurrent = patternKey.map { $0.size == bounds.size && $0.paper == paper && $0.hasPicture == (asset != nil) } ?? false
        if !isCurrent { rebuildPattern() }
        CATransaction.commit()
        // A picture set before the first layout had no size to render at.
        if asset != nil, loadedKey == nil, loadTask == nil { reloadPicture() }
    }

    private func rebuildPattern() {
        patternKey = (bounds.size, paper, asset != nil)
        patternLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard bounds.width > 0, bounds.height > 0, asset == nil, patternOpacity > 0 else { return }
        let spacing = Self.spacing
        switch paper {
        case .blank:
            break
        case .ruled:
            patternLayer.addSublayer(Self.lines(
                first: CGRect(x: 0, y: spacing * 2 - 0.7, width: bounds.width, height: 1.4),
                count: Int((bounds.height - spacing * 2) / spacing) + 1,
                step: CGPoint(x: 0, y: spacing)
            ))
        case .grid:
            patternLayer.addSublayer(Self.lines(
                first: CGRect(x: spacing - 0.7, y: 0, width: 1.4, height: bounds.height),
                count: Int(bounds.width / spacing),
                step: CGPoint(x: spacing, y: 0)
            ))
            patternLayer.addSublayer(Self.lines(
                first: CGRect(x: 0, y: spacing - 0.7, width: bounds.width, height: 1.4),
                count: Int(bounds.height / spacing),
                step: CGPoint(x: 0, y: spacing)
            ))
        case .dotted:
            let dot = CALayer()
            dot.frame = CGRect(x: spacing - 1.8, y: spacing - 1.8, width: 3.6, height: 3.6)
            dot.cornerRadius = 1.8
            dot.backgroundColor = Self.dotColor.cgColor
            let row = CAReplicatorLayer()
            row.frame = bounds
            row.instanceCount = Int(bounds.width / spacing)
            row.instanceTransform = CATransform3DMakeTranslation(spacing, 0, 0)
            row.addSublayer(dot)
            let rows = CAReplicatorLayer()
            rows.frame = bounds
            rows.instanceCount = Int(bounds.height / spacing)
            rows.instanceTransform = CATransform3DMakeTranslation(0, spacing, 0)
            rows.addSublayer(row)
            patternLayer.addSublayer(rows)
        }
    }

    private static func lines(first: CGRect, count: Int, step: CGPoint) -> CALayer {
        let line = CALayer()
        line.frame = first
        line.backgroundColor = lineColor.cgColor
        let replicator = CAReplicatorLayer()
        replicator.instanceCount = max(0, count)
        replicator.instanceTransform = CATransform3DMakeTranslation(step.x, step.y, 0)
        replicator.addSublayer(line)
        return replicator
    }

    private func reloadPicture() {
        loadTask?.cancel()
        loadTask = nil
        guard let asset, let assetURL, pictureScale > 0 else {
            pictureLayer.contents = nil
            loadedKey = nil
            return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let pixels = CGSize(width: (bounds.width * pictureScale).rounded(), height: (bounds.height * pictureScale).rounded())
        let key = PaperPictureCache.key(url: assetURL, pageIndex: asset.pageIndex, pixels: pixels)
        guard key != loadedKey else { return }
        if let cached = PaperPictureCache.shared.image(for: key) {
            show(cached, key: key)
            return
        }
        let kind = asset.kind, pageIndex = asset.pageIndex
        loadTask = Task { [weak self] in
            // Scrolling past a page changes the detail it wants; a render no longer wanted stops instead of finishing.
            let render = Task.detached(priority: .userInitiated) {
                PaperPictureCache.render(kind: kind, url: assetURL, pageIndex: pageIndex, pixels: pixels)
            }
            let image = await withTaskCancellationHandler { await render.value } onCancel: { render.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.loadTask = nil
            guard let image else { return }
            PaperPictureCache.shared.store(image, for: key)
            self.show(image, key: key)
        }
    }

    private func show(_ image: CGImage, key: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.contents = image
        CATransaction.commit()
        loadedKey = key
    }
}

// Decoded page pictures, shared by every page view and capped so long PDFs can't exhaust memory.
final class PaperPictureCache: @unchecked Sendable {
    static let shared = PaperPictureCache()
    private let cache = NSCache<NSString, CGImage>()
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "paper")

    private init() {
        cache.totalCostLimit = 300 * 1024 * 1024
    }

    static func key(url: URL, pageIndex: Int?, pixels: CGSize) -> String {
        "\(url.path)#\(pageIndex ?? 0)@\(Int(pixels.width))x\(Int(pixels.height))"
    }

    func image(for key: String) -> CGImage? { cache.object(forKey: key as NSString) }

    func store(_ image: CGImage, for key: String) {
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }

    // Draws the picture filling `pixels`; a PDF page is fit and centered on paper, as it prints.
    static func render(kind: AssetKind, url: URL, pageIndex: Int?, pixels: CGSize) -> CGImage? {
        guard pixels.width >= 1, pixels.height >= 1, !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixels, format: format)
        switch kind {
        case .image:
            guard let source = UIImage(contentsOfFile: url.path) else {
                logger.error("Background picture at \(url.lastPathComponent, privacy: .public) could not be read")
                return nil
            }
            return renderer.image { _ in source.draw(in: CGRect(origin: .zero, size: pixels)) }.cgImage
        case .pdf:
            guard let page = PDFDocument(url: url)?.page(at: pageIndex ?? 0) else {
                logger.error("PDF page \(pageIndex ?? 0) of \(url.lastPathComponent, privacy: .public) could not be read")
                return nil
            }
            // Opening the document takes a while for a long PDF; the drawing that follows takes longer.
            guard !Task.isCancelled else { return nil }
            let thumbnail = page.thumbnail(of: pixels, for: .cropBox)
            return renderer.image { context in
                PaperBackgroundView.paperColor.setFill()
                context.fill(CGRect(origin: .zero, size: pixels))
                let size = thumbnail.size
                thumbnail.draw(in: CGRect(x: (pixels.width - size.width) / 2, y: (pixels.height - size.height) / 2, width: size.width, height: size.height))
            }.cgImage
        }
    }
}
