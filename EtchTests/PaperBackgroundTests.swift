import CoreGraphics
import Foundation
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
}
