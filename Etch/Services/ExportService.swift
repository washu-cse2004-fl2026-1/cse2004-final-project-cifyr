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
    static func firstPagePreview(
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
            inkImage(drawing, from: sourceBounds, scale: scale).draw(in: sourceBounds)
            rendererContext.cgContext.restoreGState()
        }
        guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
        return data
    }

    // PencilKit adapts ink to dark mode when rendering; paper is always light, so render with light traits.
    private static func inkImage(_ drawing: PKDrawing, from rect: CGRect, scale: CGFloat) -> UIImage {
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        return image
    }

    static func notebookPDF(notebook: Notebook, store: AppStore) async throws -> URL {
        let safeName = sanitized(notebook.name)
        let outputURL = try await store.repositoryExportURL(filename: "\(safeName).pdf")
        var payloads: [(NotePage, PKDrawing, URL?)] = []
        for page in notebook.pages.sorted(by: { $0.order < $1.order }) {
            let drawing = await store.loadDrawing(notebookID: notebook.id, pageID: page.id)
            let assetURL: URL? = if let asset = page.backgroundAsset {
                await store.assetURL(notebookID: notebook.id, asset: asset)
            } else {
                nil
            }
            payloads.append((page, drawing, assetURL))
        }
        let firstBounds = notebook.pages.first.map { CGRect(origin: .zero, size: $0.size.cgSize) }
            ?? CGRect(x: 0, y: 0, width: 1536, height: 2048)
        let renderer = UIGraphicsPDFRenderer(bounds: firstBounds)

        try renderer.writePDF(to: outputURL) { context in
            for (page, drawing, assetURL) in payloads {
                let bounds = CGRect(origin: .zero, size: page.size.cgSize)
                context.beginPage(withBounds: bounds, pageInfo: [:])
                renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: bounds)
                inkImage(drawing, from: bounds, scale: 1).draw(in: bounds)
            }
        }
        guard FileManager.default.fileExists(atPath: outputURL.path) else { throw ExportError.couldNotCreatePDF }
        return outputURL
    }

    static func pagePNG(notebook: Notebook, page: NotePage, drawing: PKDrawing, store: AppStore) async throws -> URL {
        let bounds = CGRect(origin: .zero, size: page.size.cgSize)
        let assetURL: URL? = if let asset = page.backgroundAsset {
            await store.assetURL(notebookID: notebook.id, asset: asset)
        } else {
            nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: bounds)
            inkImage(drawing, from: bounds, scale: 1).draw(in: bounds)
        }
        guard let data = image.pngData() else { throw ExportError.couldNotCreatePNG }
        let outputURL = try await store.repositoryExportURL(filename: "\(sanitized(notebook.name))-page-\(page.order + 1).png")
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }

    // A picture of one area of a page, paper included, at the screen's pixel density.
    static func areaImage(page: NotePage, drawing: PKDrawing, assetURL: URL?, rect: CGRect, scale: CGFloat = 2) -> UIImage {
        let pageBounds = CGRect(origin: .zero, size: page.size.cgSize)
        let area = rect.intersection(pageBounds).integral
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: area.size, format: format).image { context in
            context.cgContext.translateBy(x: -area.minX, y: -area.minY)
            context.cgContext.clip(to: area)
            renderBackground(page: page, assetURL: assetURL, in: context.cgContext, bounds: pageBounds)
            inkImage(drawing, from: area, scale: scale).draw(in: area)
        }
    }

    private static func renderBackground(
        page: NotePage,
        assetURL: URL?,
        in context: CGContext,
        bounds: CGRect
    ) {
        UIColor(red: 0.992, green: 0.978, blue: 0.941, alpha: 1).setFill()
        context.fill(bounds)

        guard let asset = page.backgroundAsset else {
            renderPaper(page.paper, context: context, bounds: bounds)
            return
        }

        guard let url = assetURL else { return }

        switch asset.kind {
        case .pdf:
            guard let document = PDFDocument(url: url),
                  let page = document.page(at: asset.pageIndex ?? 0) else { return }
            let source = page.bounds(for: .mediaBox)
            let scale = min(bounds.width / source.width, bounds.height / source.height)
            let size = CGSize(width: source.width * scale, height: source.height * scale)
            let origin = CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y + size.height)
            context.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        case .image:
            UIImage(contentsOfFile: url.path)?.draw(in: bounds)
        }
    }

    private static func renderPaper(_ paper: PaperStyle, context: CGContext, bounds: CGRect) {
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
