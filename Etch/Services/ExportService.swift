import OSLog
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

    // A small picture of the whole page, placed pictures included, for the page editor. Off the main thread, since a
    // notebook's worth of them is drawn when the editor opens.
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
            renderInk(drawing, in: sourceBounds, scale: scale)
        }
    }

    // Only where there's ink: a page-sized bitmap of a blank or half-written page was mostly empty pixels, and in a PDF
    // export one was stored for every page.
    nonisolated private static func renderInk(_ drawing: PKDrawing, in bounds: CGRect, scale: CGFloat) {
        guard !drawing.strokes.isEmpty else { return }
        let area = drawing.bounds.insetBy(dx: -2, dy: -2).integral.intersection(bounds)
        guard !area.isNull, area.width > 0, area.height > 0 else { return }
        drawing.lightImage(from: area, scale: scale).draw(in: area)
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
            try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstSize)).writePDF(to: outputURL) { context in
                for (page, drawing, assetURL, urls) in drawn {
                    let bounds = CGRect(origin: .zero, size: page.size.cgSize)
                    context.beginPage(withBounds: bounds, pageInfo: [:])
                    renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: bounds)
                    renderImages(page.images, urls: urls)
                    renderInk(drawing, in: bounds, scale: 1)
                }
            }
        }.value
        guard FileManager.default.fileExists(atPath: outputURL.path) else { throw ExportError.couldNotCreatePDF }
        logger.info("Drew \(drawn.count) pages to \(outputURL.lastPathComponent, privacy: .public) in \(ProcessInfo.processInfo.systemUptime - started) s")
        return outputURL
    }

    // The whole notebook as one .etch file (EtchNotebookFile): its pages, ink, pictures and PDFs, to import elsewhere.
    static func notebookFile(notebookID: UUID, store: AppStore) async throws -> URL {
        logger.info("Packing notebook \(notebookID.uuidString, privacy: .public) into an Etch notebook file")
        let (notebook, entries) = try await store.etchNotebookEntries(for: notebookID)
        let outputURL = try await store.repositoryExportURL(filename: "\(sanitized(notebook.name)).\(EtchNotebookFile.fileExtension)")
        let started = ProcessInfo.processInfo.systemUptime
        let bytes = try await Task.detached(priority: .userInitiated) {
            let data = try EtchNotebookFile.encode(entries)
            try data.write(to: outputURL, options: .atomic)
            return data.count
        }.value
        logger.info("Wrote \(bytes) bytes, \(entries.count) entries, to \(outputURL.lastPathComponent, privacy: .public) in \(ProcessInfo.processInfo.systemUptime - started) s")
        return outputURL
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
                renderInk(drawing, in: bounds, scale: 1)
            }
            guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
            return data
        }.value
        let outputURL = try await store.repositoryExportURL(filename: "\(sanitized(notebook.name))-page-\(page.order + 1).png")
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }

    // What a capture of `selection` takes: the loop's box, or the selection's with a margin. A page's is cut to the
    // sheet; an endless canvas's isn't, since its ink and pictures reach past the sheet every way. Nil when too small.
    nonisolated static func captureArea(of selection: InkGestureSelection, pageSize: CGSize, endless: Bool) -> CGRect? {
        let outlineBounds = selection.outline.map { points in
            points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
        let wanted = outlineBounds ?? selection.bounds.insetBy(dx: -12, dy: -12)
        let area = (endless ? wanted : wanted.intersection(CGRect(origin: .zero, size: pageSize))).integral
        guard !area.isNull, area.width >= 4, area.height >= 4 else { return nil }
        return area
    }

    // A picture of one area of a page like a screenshot: the paper, its rules or the slide behind, placed pictures and
    // ink. With `outline`, only what's inside it is kept, so a loop drawn around something captures exactly that shape.
    // An `endless` canvas reaches past its opening sheet every way, so the area isn't cut to the sheet.
    nonisolated static func areaImage(
        page: NotePage,
        drawing: PKDrawing,
        assetURL: URL?,
        imageURLs: [String: URL] = [:],
        rect: CGRect,
        outline: [CGPoint]? = nil,
        scale: CGFloat = 2,
        endless: Bool = false
    ) -> UIImage {
        let pageBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let area = (endless ? rect : rect.intersection(pageBounds)).integral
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
            if endless {
                renderCanvasBackground(page: page, assetURL: assetURL, in: context.cgContext, area: area, sheet: pageBounds)
            } else {
                renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: pageBounds)
            }
            renderImages(page.images, urls: imageURLs)
            renderInk(drawing, in: area, scale: scale)
        }
    }

    // The canvas's paper runs under the whole area, its pattern on every multiple of the spacing as on screen
    // (NotebookCanvasLayout.paperFrame); a picture belongs to the opening sheet alone.
    nonisolated private static func renderCanvasBackground(page: NotePage, assetURL: URL?, in context: CGContext, area: CGRect, sheet: CGRect) {
        PaperBackgroundView.paperColor.setFill()
        context.fill(area)
        guard page.backgroundAsset == nil else {
            renderBackground(page: page, assetURL: assetURL, in: context, bounds: sheet)
            return
        }
        renderPaper(page.paper, context: context, bounds: area, everyMultiple: true)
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
        bounds: CGRect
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
            // The page views' open document, so an export or thumbnail doesn't parse the PDF again; pages count from 1.
            guard let document = PaperPictureCache.pdfDocument(at: url),
                  let page = document.page(at: (asset.pageIndex ?? 0) + 1) else { return }
            // Drawn the way the page on screen is, so a capture matches what was looped: PDFKit's own bounds and
            // draw disagree about a rotated page and left it off the export entirely.
            context.saveGState()
            context.translateBy(x: bounds.minX, y: bounds.minY)
            PaperPictureCache.drawPDFPage(page, fitting: bounds.size, in: context)
            context.restoreGState()
        case .image:
            UIImage(contentsOfFile: url.path)?.draw(in: bounds)
        }
    }

    // A sheet's pattern starts a spacing in from its corner (ruled lines two); `everyMultiple` puts it on every
    // multiple of the spacing inside `bounds`, wherever they are, as the endless canvas does.
    nonisolated private static func renderPaper(_ paper: PaperStyle, context: CGContext, bounds: CGRect, everyMultiple: Bool = false) {
        let spacing: CGFloat = 54
        let lineColor = UIColor(red: 0.38, green: 0.43, blue: 0.44, alpha: 0.16).cgColor
        context.setStrokeColor(lineColor)
        context.setFillColor(lineColor)
        context.setLineWidth(1.4)
        func marks(from start: CGFloat, to end: CGFloat, sheetOffset: CGFloat) -> StrideThrough<CGFloat> {
            stride(from: everyMultiple ? (start / spacing).rounded(.up) * spacing : start + sheetOffset, through: end, by: spacing)
        }
        let xs = marks(from: bounds.minX, to: bounds.maxX, sheetOffset: spacing)
        let ys = marks(from: bounds.minY, to: bounds.maxY, sheetOffset: spacing)
        switch paper {
        case .blank:
            break
        case .ruled:
            marks(from: bounds.minY, to: bounds.maxY, sheetOffset: spacing * 2).forEach { y in
                context.move(to: CGPoint(x: bounds.minX, y: y)); context.addLine(to: CGPoint(x: bounds.maxX, y: y))
            }
            context.strokePath()
        case .grid:
            xs.forEach { x in
                context.move(to: CGPoint(x: x, y: bounds.minY)); context.addLine(to: CGPoint(x: x, y: bounds.maxY))
            }
            ys.forEach { y in
                context.move(to: CGPoint(x: bounds.minX, y: y)); context.addLine(to: CGPoint(x: bounds.maxX, y: y))
            }
            context.strokePath()
        case .dotted:
            for x in xs {
                for y in ys { context.fillEllipse(in: CGRect(x: x - 1.8, y: y - 1.8, width: 3.6, height: 3.6)) }
            }
        }
    }

    private static func sanitized(_ name: String) -> String {
        let invalid = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted
        let clean = name.components(separatedBy: invalid).joined().trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Etch Export" : clean
    }
}
