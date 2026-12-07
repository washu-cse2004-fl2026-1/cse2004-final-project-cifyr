import PencilKit
import Testing
import UIKit
@testable import Etch

struct PageImageModelTests {
    @Test func pagesSavedBeforeImagesStillLoad() throws {
        let page = NotePage.make(order: 0)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as! [String: Any]
        json.removeValue(forKey: "images")
        let decoded = try JSONDecoder().decode(NotePage.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.images.isEmpty)
        #expect(decoded.id == page.id)
    }

    @Test func imagesRoundTrip() throws {
        var page = NotePage.make(order: 0)
        page.images = [PageImage(id: UUID(), filename: "a.png", frame: CGRect(x: 10, y: 20, width: 30, height: 40))]
        let decoded = try JSONDecoder().decode(NotePage.self, from: JSONEncoder().encode(page))
        #expect(decoded.images == page.images)
    }

    @Test func capturesGoBesideTheAreaAndStayOnThePage() {
        let page = CGSize(width: 1536, height: 2048)
        let size = CGSize(width: 200, height: 100)
        #expect(InkGestureSession.placement(for: size, beside: CGRect(x: 100, y: 100, width: 200, height: 100), on: page).minX == 324, "right of it first")
        #expect(InkGestureSession.placement(for: size, beside: CGRect(x: 1300, y: 100, width: 200, height: 100), on: page).maxX == 1276, "left when the right is full")
        let wide = CGSize(width: 1400, height: 100)
        #expect(InkGestureSession.placement(for: wide, beside: CGRect(x: 60, y: 100, width: 1400, height: 100), on: page).minY == 224, "below when neither side fits")
        let huge = CGSize(width: 1536, height: 2048)
        let nudged = InkGestureSession.placement(for: huge, beside: CGRect(origin: .zero, size: page), on: page)
        #expect(CGRect(origin: .zero, size: page).contains(nudged))
    }
}

@MainActor
struct PageImageSessionTests {
    private func harnessWithImage() -> (GestureHarness, PageImage, () -> [PageImage]) {
        let harness = GestureHarness()
        var images: [PageImage] = []
        harness.session.environment.images = { _ in images }
        harness.session.environment.setImages = { updated, _, _ in images = updated }
        let image = PageImage(id: UUID(), filename: "capture.png", frame: CGRect(x: 400, y: 400, width: 200, height: 120))
        harness.session.placeImage(image, pageID: harness.pageID)
        return (harness, image, { images })
    }

    @Test func placedImageIsSelectedAndUndoable() {
        let (harness, image, images) = harnessWithImage()
        #expect(images() == [image])
        #expect(harness.session.selection?.imageIDs == [image.id])
        harness.session.endSelection()
        harness.history.undo()
        #expect(images().isEmpty)
        harness.history.redo()
        #expect(images() == [image])
    }

    @Test func tapSelectsAnImageAndDragMovesIt() async {
        let (harness, image, images) = harnessWithImage()
        harness.session.endSelection()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 460))
        #expect(harness.session.selection?.imageIDs == [image.id])
        harness.session.moveSelection(by: CGPoint(x: 40, y: 10), finished: false)
        harness.session.moveSelection(by: CGPoint(x: 80, y: 20), finished: true)
        #expect(images().first?.frame.origin == CGPoint(x: 480, y: 420))
        harness.history.undo()
        #expect(images().first?.frame.origin == CGPoint(x: 400, y: 400))
    }

    @Test func resizeAndDeleteWorkOnImages() {
        let (harness, image, images) = harnessWithImage()
        harness.session.transformSelection(scale: 2, rotation: 0.4, anchor: CGPoint(x: 400, y: 400), translation: .zero, finished: true)
        #expect(images().first?.frame == CGRect(x: 400, y: 400, width: 400, height: 240), "pictures scale and never turn")
        harness.session.deleteSelection()
        #expect(images().isEmpty)
        harness.history.undo()
        #expect(images().first?.id == image.id)
    }

    @Test func duplicateMakesASecondImage() {
        let (harness, _, images) = harnessWithImage()
        harness.session.duplicateSelection()
        #expect(images().count == 2)
        #expect(images()[1].frame.origin == CGPoint(x: 432, y: 432))
        #expect(harness.session.selection?.imageIDs == [images()[1].id])
    }

    @Test func loopAroundOnlyAnImageSelectsIt() async {
        let (harness, image, _) = harnessWithImage()
        harness.session.endSelection()
        harness.pencil([InkGestureSynthesizer.loop(around: image.frame, padding: 20)])
        guard case .selection = harness.session.proposal?.proposal.kind else {
            Issue.record("a loop around only a picture offers selection, got \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        await harness.tapProposal()
        #expect(harness.session.selection?.imageIDs == [image.id])
        #expect((harness.session.selection?.outline?.count ?? 0) > 8, "the loop is kept for capturing its shape")
    }

    @Test func loopedSelectionKeepsItsOutlineThroughAMove() async {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let outline = harness.session.selection?.outline ?? []
        #expect(outline.count > 8)
        harness.session.moveSelection(by: CGPoint(x: 50, y: 0), finished: true)
        let moved = harness.session.selection?.outline ?? []
        #expect(moved.count == outline.count)
        #expect(abs((moved.first?.x ?? 0) - (outline.first?.x ?? 0) - 50) < 0.01)
    }
}

@MainActor
struct CaptureRenderTests {
    @Test func outlinedCaptureIsTransparentOutsideTheLoop() throws {
        let page = NotePage.make(order: 0)
        let rect = CGRect(x: 100, y: 100, width: 200, height: 200)
        let circle = (0..<64).map { index -> CGPoint in
            let angle = CGFloat(index) / 64 * 2 * .pi
            return CGPoint(x: 200 + cos(angle) * 100, y: 200 + sin(angle) * 100)
        }
        let image = ExportService.areaImage(page: page, drawing: PKDrawing(), assetURL: nil, rect: rect, outline: circle, scale: 1)
        let cg = try #require(image.cgImage)
        #expect(cg.width == 200 && cg.height == 200)
        #expect(alpha(of: cg, x: 2, y: 2) == 0, "the corner is outside the loop")
    }

    // Asked for on the iPad: captures look like a screenshot, paper and all.
    @Test func capturesKeepThePaperAndPicturePagesKeepTheirPicture() throws {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 200)
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 200), to: CGPoint(x: 280, y: 200))
        let plain = try #require(ExportService.areaImage(page: NotePage.make(order: 0, paper: .ruled), drawing: PKDrawing(strokes: [line]), assetURL: nil, rect: rect, scale: 1).cgImage)
        #expect(alpha(of: plain, x: 20, y: 20) == 255, "the paper is behind the ink")
        #expect(alpha(of: plain, x: 100, y: 100) == 255, "the ink is there")

        let folder = TestScratch.directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = folder.appendingPathComponent("slide.png")
        try UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }.write(to: png)
        var slidePage = NotePage.make(order: 0)
        slidePage.backgroundAsset = PageBackgroundAsset(kind: .image, filename: "slide.png", pageIndex: nil)
        let slide = try #require(ExportService.areaImage(page: slidePage, drawing: PKDrawing(), assetURL: png, rect: rect, scale: 1).cgImage)
        #expect(alpha(of: slide, x: 20, y: 20) == 255, "the slide behind is part of the capture")
    }

    // A PDF cropped to its right half shows only that half on screen; a loop on the page captures what's shown.
    @Test func pdfCaptureDrawsTheCropBoxThePageShows() throws {
        let folder = TestScratch.directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("cropped.pdf")
        var media = CGRect(x: 0, y: 0, width: 200, height: 200)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &media, nil))
        var crop = CGRect(x: 100, y: 0, width: 100, height: 200)
        pdf.beginPDFPage([kCGPDFContextCropBox as String: Data(bytes: &crop, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        pdf.setFillColor(UIColor.red.cgColor)
        pdf.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
        pdf.setFillColor(UIColor.blue.cgColor)
        pdf.fill(CGRect(x: 100, y: 0, width: 100, height: 200))
        pdf.endPDFPage()
        pdf.closePDF()

        var page = NotePage.make(order: 0, size: PageSize(width: 400, height: 400))
        page.backgroundAsset = PageBackgroundAsset(kind: .pdf, filename: "cropped.pdf", pageIndex: 0)
        let outline = [CGPoint(x: 120, y: 150), CGPoint(x: 180, y: 150), CGPoint(x: 180, y: 250), CGPoint(x: 120, y: 250)]
        let image = try #require(ExportService.areaImage(page: page, drawing: PKDrawing(), assetURL: url, rect: CGRect(x: 110, y: 140, width: 80, height: 120), outline: outline, scale: 1).cgImage)
        let inside = pixel(of: image, x: 40, y: 60)
        #expect(inside[2] > 200 && inside[0] < 60, "the shown, blue half is captured, not the cropped-away red: \(inside)")
        #expect(pixel(of: image, x: 2, y: 2)[3] == 0, "outside the loop is clear")
    }

    // From the iPad (2026-11-30): a photo looped on a canvas notebook said "Nothing to capture there". The canvas
    // reaches past its opening sheet every way, and the loop was cut to the sheet.
    @Test func aCanvasCapturesOutsideItsOpeningSheet() {
        let sheet = CGSize(width: 820, height: 1180)
        let leftAndAbove = InkGestureSelection(pageID: UUID(), strokeIDs: [], bounds: CGRect(x: -900, y: -600, width: 300, height: 200),
                                               outline: [CGPoint(x: -900, y: -600), CGPoint(x: -600, y: -600), CGPoint(x: -600, y: -400)])
        #expect(ExportService.captureArea(of: leftAndAbove, pageSize: sheet, endless: true) == CGRect(x: -900, y: -600, width: 300, height: 200))
        #expect(ExportService.captureArea(of: leftAndAbove, pageSize: sheet, endless: false) == nil, "a page still keeps to its sheet")
        let pastTheSheet = InkGestureSelection(pageID: UUID(), strokeIDs: [], bounds: CGRect(x: 700, y: 1100, width: 400, height: 300))
        #expect(ExportService.captureArea(of: pastTheSheet, pageSize: sheet, endless: true) == CGRect(x: 688, y: 1088, width: 424, height: 324))
        #expect(InkGestureSession.placement(for: CGSize(width: 300, height: 200), beside: CGRect(x: -900, y: -600, width: 300, height: 200), on: nil)
                == CGRect(x: -576, y: -600, width: 300, height: 200), "the capture lands beside it, not pulled onto the sheet")
    }

    @Test func aCanvasCaptureDrawsThePicturePaperAndInkWhereverItIs() throws {
        let folder = TestScratch.directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = folder.appendingPathComponent("photo.png")
        try UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }.write(to: photo)
        var page = NotePage.make(order: 0, paper: .dotted)
        page.images = [PageImage(id: UUID(), filename: "photo.png", frame: CGRect(x: -1000, y: -800, width: 200, height: 100))]
        let line = InkGestureSynthesizer.line(from: CGPoint(x: -1000, y: -650), to: CGPoint(x: -800, y: -650))
        let rect = CGRect(x: -1050, y: -850, width: 300, height: 300)
        let image = try #require(ExportService.areaImage(page: page, drawing: PKDrawing(strokes: [line]), assetURL: nil,
                                                          imageURLs: ["photo.png": photo], rect: rect, scale: 1, endless: true).cgImage)
        #expect(image.width == 300 && image.height == 300)
        let inPhoto = pixel(of: image, x: 150, y: 100)
        #expect(inPhoto[2] > 150 && inPhoto[0] < 120, "the photo at (-900, -750) is captured: \(inPhoto)")
        let ink = pixel(of: image, x: 150, y: 200)
        #expect(ink[0] < 90, "the ink at (-900, -650) is captured: \(ink)")
        // -864 and -540 are multiples of the 54 pt spacing, where the canvas puts its dots.
        let dot = pixel(of: image, x: -864 + 1050, y: -594 + 850)
        let paper = pixel(of: image, x: -864 + 1050 + 20, y: -594 + 850)
        #expect(Int(dot[0]) < Int(paper[0]) - 5, "a dot of the paper, on the canvas's grid: \(dot) vs \(paper)")
    }

    private func alpha(of image: CGImage, x: Int, y: Int) -> UInt8 {
        pixel(of: image, x: x, y: y)[3]
    }

    private func pixel(of image: CGImage, x: Int, y: Int) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel
    }
}
