import CoreGraphics
import Foundation
import PDFKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct PaperBackgroundTests {
    private func laidOut(_ paper: PaperStyle) -> PaperBackgroundView {
        let view = PaperBackgroundView(frame: CGRect(x: 0, y: 0, width: 1536, height: 2048))
        view.paper = paper
        view.layoutIfNeeded()
        return view
    }

    // The grain layer sits first, under the pattern.
    private func patternLayers(_ view: PaperBackgroundView) -> [CALayer] {
        view.layer.sublayers?.dropFirst().first?.sublayers ?? []
    }

    // No bitmap to redraw: each pattern is replicated layers, which scroll and zoom for free.
    @Test func patternsAreReplicatedLayersNotDrawnBitmaps() throws {
        #expect(patternLayers(laidOut(.blank)).isEmpty)
        let ruled = try #require(patternLayers(laidOut(.ruled)).first as? CAReplicatorLayer)
        #expect(ruled.instanceCount == 36, "a rule every 54 pt below the two-line top margin")
        #expect(patternLayers(laidOut(.grid)).count == 2)
        let dots = try #require(patternLayers(laidOut(.dotted)).first as? CAReplicatorLayer)
        #expect((dots.sublayers?.first as? CAReplicatorLayer)?.instanceCount == 28)
        #expect(laidOut(.ruled).layer.shadowPath != nil, "page shadows have a fixed shape")
    }

    @Test func changingThePaperRebuildsThePattern() {
        let view = laidOut(.ruled)
        view.paper = .grid
        view.layoutIfNeeded()
        #expect(patternLayers(view).count == 2)
    }

    @Test func picturesRenderAtTheRequestedPixelSize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = folder.appendingPathComponent("page.png")
        try UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }.write(to: png)
        let image = try #require(PaperPictureCache.render(kind: .image, url: png, pageIndex: nil, pixels: CGSize(width: 300, height: 400)))
        #expect(image.width == 300 && image.height == 400)

        let pdf = folder.appendingPathComponent("doc.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: pdf) { context in
            context.beginPage()
            context.beginPage()
        }
        let second = try #require(PaperPictureCache.render(kind: .pdf, url: pdf, pageIndex: 1, pixels: CGSize(width: 768, height: 994)))
        #expect(second.width == 768 && second.height == 994)
        #expect(PaperPictureCache.render(kind: .pdf, url: pdf, pageIndex: 5, pixels: CGSize(width: 10, height: 10)) == nil)
    }

    private func pdf(named name: String, size: CGSize, draw: (CGRect) -> Void, adjust: (PDFPage) -> Void = { _ in }) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let drawn = try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            draw(CGRect(origin: .zero, size: size))
        }
        let document = try #require(PDFDocument(data: drawn))
        adjust(try #require(document.page(at: 0)))
        let url = folder.appendingPathComponent("\(name).pdf")
        #expect(document.write(to: url))
        return url
    }

    // RGBA of the pixel at x, y counted from the top left.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        var data = [UInt8](repeating: 0, count: 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        }
        return (data[0], data[1], data[2])
    }

    private func isRed(_ p: (r: UInt8, g: UInt8, b: UInt8)) -> Bool { p.r > 200 && p.g < 60 && p.b < 60 }

    // A large render fills the page; Core Graphics' own fitting transform never scales a page up.
    @Test func pdfPagesFillALargeRender() throws {
        let url = try pdf(named: "red", size: CGSize(width: 300, height: 400)) { bounds in
            UIColor.red.setFill()
            UIRectFill(bounds)
        }
        let image = try #require(PaperPictureCache.render(kind: .pdf, url: url, pageIndex: 0, pixels: CGSize(width: 1_200, height: 1_600)))
        #expect(isRed(pixel(image, 1_190, 1_590)), "the bottom right corner is the page, not paper")
        #expect(isRed(pixel(image, 5, 5)))
        #expect(PaperPictureCache.pdfDocument(at: url) === PaperPictureCache.pdfDocument(at: url), "the open document is reused")
    }

    // Only the crop box shows, and imports size pages to it.
    @Test func pdfPagesDrawTheirCropBox() throws {
        let url = try pdf(named: "cropped", size: CGSize(width: 600, height: 800), draw: { _ in
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 300, height: 800))
            UIColor.blue.setFill()
            UIRectFill(CGRect(x: 300, y: 0, width: 300, height: 800))
        }, adjust: { page in
            page.setBounds(CGRect(x: 0, y: 0, width: 300, height: 800), for: .cropBox)
        })
        let image = try #require(PaperPictureCache.render(kind: .pdf, url: url, pageIndex: 0, pixels: CGSize(width: 300, height: 800)))
        #expect(isRed(pixel(image, 150, 400)))
        #expect(isRed(pixel(image, 295, 400)), "the blue half outside the crop box stays out")
    }

    // A page turned a quarter clockwise shows its top left corner at the top right.
    @Test func rotatedPdfPagesDrawTurned() throws {
        let url = try pdf(named: "turned", size: CGSize(width: 400, height: 600), draw: { _ in
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }, adjust: { page in
            page.rotation = 90
        })
        let image = try #require(PaperPictureCache.render(kind: .pdf, url: url, pageIndex: 0, pixels: CGSize(width: 600, height: 400)))
        #expect(isRed(pixel(image, 560, 40)), "top right")
        #expect(!isRed(pixel(image, 40, 40)))
        #expect(!isRed(pixel(image, 40, 360)))
        #expect(!isRed(pixel(image, 560, 360)))
    }
}
