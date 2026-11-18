import OSLog
import PDFKit
import PencilKit
import UIKit

enum ExportError: LocalizedError {
    case missingPage
    case couldNotCreatePDF
    case couldNotCreatePNG

    var errorDescription: String? {
        switch self {
        case .missingPage: "The selected page no longer exists."
        case .couldNotCreatePDF: "The PDF renderer did not create an output file."
        case .couldNotCreatePNG: "The PNG renderer did not create image data."
        }
    }
}

@MainActor
enum ExportService {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "export")

    // Off the main thread: it runs as the writer leaves a notebook, and a PDF page takes a while to draw.
    nonisolated static func firstPagePreview(
        page: NotePage,
        drawing: PKDrawing,
        assetURL: URL?,
        pixelWidth: CGFloat = 480
    ) throws -> Data {
        let sourceBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let scale = pixelWidth / max(sourceBounds.width, 1)
        let targetBounds = CGRect(
            origin: .zero,
            size: CGSize(width: pixelWidth, height: max(sourceBounds.height * scale, 1))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: targetBounds, format: format).image { rendererContext in
            rendererContext.cgContext.saveGState()
            rendererContext.cgContext.scaleBy(x: scale, y: scale)
            renderBackground(page: page, assetURL: assetURL, in: rendererContext.cgContext, bounds: sourceBounds)
            drawing.lightImage(from: sourceBounds, scale: scale).draw(in: sourceBounds)
            rendererContext.cgContext.restoreGState()
        }
        guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
        return data
    }

    // A small picture of the whole page, placed pictures included, for the page editor. Off the main thread, like the
    // first-page preview, since a notebook's worth of them is drawn when the editor opens.
    nonisolated static func pageThumbnail(
        page: NotePage,
        drawing: PKDrawing,
        assetURL: URL?,
        imageURLs: [String: URL],
        pixelWidth: CGFloat = 360
    ) -> UIImage {
        let sourceBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let scale = pixelWidth / max(sourceBounds.width, 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: pixelWidth, height: max(sourceBounds.height * scale, 1))
        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            rendererContext.cgContext.scaleBy(x: scale, y: scale)
            renderBackground(page: page, assetURL: assetURL, in: rendererContext.cgContext, bounds: sourceBounds)
            renderImages(page.images, urls: imageURLs)
            drawing.lightImage(from: sourceBounds, scale: scale).draw(in: sourceBounds)
        }
    }

    // Page numbers count from 1, like the page labels. A range reaching past either end is clamped to the
    // notebook's pages, so a stale range still exports something sensible; nil means every page.
    static func pages(of notebook: Notebook, numbers: ClosedRange<Int>?) -> [NotePage] {
        let ordered = notebook.pages.sorted { $0.order < $1.order }
        guard let numbers, !ordered.isEmpty else { return ordered }
        let lower = min(max(numbers.lowerBound, 1), ordered.count)
        let upper = min(max(numbers.upperBound, lower), ordered.count)
        return Array(ordered[(lower - 1)..<upper])
    }

    static func notebookPDF(notebook: Notebook, pageNumbers: ClosedRange<Int>? = nil, store: AppStore) async throws -> URL {
        let selected = pages(of: notebook, numbers: pageNumbers)
        guard let first = selected.first, let last = selected.last else {
            logger.error("PDF export of \(notebook.id.uuidString, privacy: .public) found no pages for \(String(describing: pageNumbers), privacy: .public)")
            throw ExportError.missingPage
        }
        let suffix = selected.count == notebook.pages.count ? ""
            : first.id == last.id ? " page \(first.order + 1)"
            : " pages \(first.order + 1)-\(last.order + 1)"
        let outputURL = try await store.repositoryExportURL(filename: "\(sanitized(notebook.name))\(suffix).pdf")
        logger.info("Exporting \(selected.count) of \(notebook.pages.count) pages of \(notebook.id.uuidString, privacy: .public) to \(outputURL.lastPathComponent, privacy: .public)")
        var payloads: [(NotePage, PKDrawing, URL?, [String: URL])] = []
        for page in selected {
            let drawing = await store.loadDrawing(notebookID: notebook.id, pageID: page.id)
            let assetURL: URL? = if let asset = page.backgroundAsset {
                await store.assetURL(notebookID: notebook.id, asset: asset)
            } else {
                nil
            }
            payloads.append((page, drawing, assetURL, await imageURLs(for: page, notebookID: notebook.id, store: store)))
        }
        let firstSize = first.size.cgSize, drawn = payloads
        let started = ProcessInfo.processInfo.systemUptime
        // Off the main thread: every page is drawn here, and a long notebook would freeze the app until it's done.
        try await Task.detached(priority: .userInitiated) {
            let documents = OpenPDFs()
            try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstSize)).writePDF(to: outputURL) { context in
                for (page, drawing, assetURL, urls) in drawn {
                    let bounds = CGRect(origin: .zero, size: page.size.cgSize)
                    context.beginPage(withBounds: bounds, pageInfo: [:])
                    renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: bounds, documents: documents)
                    renderImages(page.images, urls: urls)
                    drawing.lightImage(from: bounds, scale: 1).draw(in: bounds)
                }
            }
        }.value
        guard FileManager.default.fileExists(atPath: outputURL.path) else { throw ExportError.couldNotCreatePDF }
        logger.info("Drew \(drawn.count) pages to \(outputURL.lastPathComponent, privacy: .public) in \(ProcessInfo.processInfo.systemUptime - started) s")
        return outputURL
    }

    // Every page of an imported PDF points at the same file; one export opens it once instead of once per page.
    private final class OpenPDFs {
        private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "export")
        private var opened: [URL: PDFDocument?] = [:]

        func document(at url: URL) -> PDFDocument? {
            if let known = opened[url] { return known }
            let document = PDFDocument(url: url)
            if document == nil { logger.error("PDF background \(url.lastPathComponent, privacy: .public) could not be opened") }
            opened[url] = document
            return document
        }
    }

    static func pagePNG(notebook: Notebook, page: NotePage, drawing: PKDrawing, store: AppStore) async throws -> URL {
        let bounds = CGRect(origin: .zero, size: page.size.cgSize)
        let assetURL: URL? = if let asset = page.backgroundAsset {
            await store.assetURL(notebookID: notebook.id, asset: asset)
        } else {
            nil
        }
        let urls = await imageURLs(for: page, notebookID: notebook.id, store: store)
        // Drawing and encoding a full page held the main thread 0.2 s in the simulator; off it the app keeps responding.
        let data = try await Task.detached(priority: .userInitiated) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
                renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: bounds)
                renderImages(page.images, urls: urls)
                drawing.lightImage(from: bounds, scale: 1).draw(in: bounds)
            }
            guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
            return data
        }.value
        let outputURL = try await store.repositoryExportURL(filename: "\(sanitized(notebook.name))-page-\(page.order + 1).png")
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }

    // A picture of one area of a page, paper included, at the screen's pixel density.
    // A picture of one area of a page: placed images and ink, plus the background when it's a PDF or picture page.
    // Plain paper is left out so the capture sits on any page without its rules showing through. With `outline`,
    // only what's inside it is kept, so a loop drawn around something captures exactly that shape.
    static func areaImage(
        page: NotePage,
        drawing: PKDrawing,
        assetURL: URL?,
        imageURLs: [String: URL] = [:],
        rect: CGRect,
        outline: [CGPoint]? = nil,
        scale: CGFloat = 2
    ) -> UIImage {
        let pageBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let area = rect.intersection(pageBounds).integral
        // Like a screenshot: the paper, its rules or the slide behind the ink come along.
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = outline == nil
        return UIGraphicsImageRenderer(size: area.size, format: format).image { context in
            context.cgContext.translateBy(x: -area.minX, y: -area.minY)
            if let outline, outline.count >= 3 {
                let shape = UIBezierPath()
                shape.move(to: outline[0])
                outline.dropFirst().forEach { shape.addLine(to: $0) }
                shape.close()
                shape.addClip()
            } else {
                context.cgContext.clip(to: area)
            }
            renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: pageBounds)
            renderImages(page.images, urls: imageURLs)
            drawing.lightImage(from: area, scale: scale).draw(in: area)
        }
    }

    nonisolated private static func renderImages(_ images: [PageImage], urls: [String: URL]) {
        for image in images {
            guard let url = urls[image.filename], let picture = UIImage(contentsOfFile: url.path) else { continue }
            picture.draw(in: image.frame)
        }
    }

    private static func imageURLs(for page: NotePage, notebookID: UUID, store: AppStore) async -> [String: URL] {
        var urls: [String: URL] = [:]
        for image in page.images where urls[image.filename] == nil {
            urls[image.filename] = await store.imageURL(notebookID: notebookID, filename: image.filename)
        }
        return urls
    }

    nonisolated private static func renderBackground(
        page: NotePage,
        assetURL: URL?,
        in context: CGContext,
        bounds: CGRect,
        documents: OpenPDFs? = nil
    ) {
        PaperBackgroundView.paperColor.setFill()
        context.fill(bounds)

        guard let asset = page.backgroundAsset else {
            renderPaper(page.paper, context: context, bounds: bounds)
            return
        }

        guard let url = assetURL else { return }

        switch asset.kind {
        case .pdf:
            guard let document = documents.map({ $0.document(at: url) }) ?? PDFDocument(url: url),
                  let page = document.page(at: asset.pageIndex ?? 0) else { return }
            // The crop box, as the page on screen shows it, so a capture matches what was looped.
            let source = page.bounds(for: .cropBox)
            let scale = min(bounds.width / source.width, bounds.height / source.height)
            let size = CGSize(width: source.width * scale, height: source.height * scale)
            let origin = CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y + size.height)
            context.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
        case .image:
            UIImage(contentsOfFile: url.path)?.draw(in: bounds)
        }
    }

    nonisolated private static func renderPaper(_ paper: PaperStyle, context: CGContext, bounds: CGRect) {
        let spacing: CGFloat = 54
        let lineColor = UIColor(red: 0.38, green: 0.43, blue: 0.44, alpha: 0.16).cgColor
        context.setStrokeColor(lineColor)
        context.setFillColor(lineColor)
        context.setLineWidth(1.4)
        switch paper {
        case .blank:
            break
        case .ruled:
            stride(from: spacing * 2, through: bounds.height, by: spacing).forEach { y in
                context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            context.strokePath()
        case .grid:
            stride(from: spacing, through: bounds.width, by: spacing).forEach { x in
                context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: bounds.height))
            }
            stride(from: spacing, through: bounds.height, by: spacing).forEach { y in
                context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: bounds.width, y: y))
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

    private static func sanitized(_ name: String) -> String {
        let invalid = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted
        let clean = name.components(separatedBy: invalid).joined().trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Etch Export" : clean
    }
}
