import ImageIO
import PencilKit
import Testing
import UIKit
@testable import Etch

// "image" and "pages" written and circled: the photo lands where the word was as one undo step, and the page editor
// opens.
@MainActor
struct ImageCommandTests {
    @Test(arguments: ["image", "Image", "photo", "picture", "images"])
    func imageWordsParse(text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .image)
    }

    @Test(arguments: ["pages", "Pages", "page editor", "edit pages"])
    func pagesWordsParse(text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .pages)
    }

    @Test func singlePageCommandsStillMeanWhatTheyDid() {
        #expect(InkGestureSemanticParser.parse("new page") == .newPage)
        #expect(InkGestureSemanticParser.parse("delete page") == .deletePage)
        #expect(InkGestureSemanticParser.parse("page") == nil)
    }

    private func harnessWithImages() -> (GestureHarness, ImageBox) {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "image", delay: .milliseconds(10)))
        let box = ImageBox()
        harness.session.environment.images = { _ in box.images }
        harness.session.environment.setImages = { images, _, _ in box.images = images }
        harness.session.environment.pickImage = { pageID, area in box.asked.append((pageID, area)) }
        return (harness, box)
    }

    @Test func circledImageAsksForAPhotoAndPlacesItAsOneUndoStep() async throws {
        let (harness, box) = harnessWithImages()
        let proposal = await harness.writeAndCircle("image")
        #expect(proposal?.proposal.kind == .semantic(.image))
        #expect(proposal?.label == "Tap to place an image")
        let written = harness.drawing.strokes.count
        await harness.tapProposal()

        let asked = try #require(box.asked.first, "the photo picker is asked for")
        #expect(asked.0 == harness.pageID)
        #expect(asked.1.contains(CGPoint(x: 130, y: 195)), "the area is where the word was: \(asked.1)")
        #expect(harness.drawing.strokes.isEmpty, "the word and its loop leave the page")
        #expect(harness.history.newestName != "Place image", "nothing is recorded until the photo arrives")

        let frame = PickedImage.frame(for: CGSize(width: 1200, height: 800), at: asked.1, on: CGSize(width: 1536, height: 2048))
        harness.session.finishImagePick(PageImage(id: UUID(), filename: "photo.jpg", frame: frame))
        #expect(box.images.count == 1)
        #expect(box.images.first?.frame.origin == frame.origin)
        #expect(harness.session.selection?.imageIDs == Set(box.images.map(\.id)), "the photo is selected, ready to drag")
        #expect(harness.history.newestName == "Place image")

        harness.history.undo()
        #expect(box.images.isEmpty, "one undo takes the photo away")
        #expect(harness.drawing.strokes.count == written, "and brings the word back")
        #expect(harness.history.newestName != "Place image", "word and photo were a single step")
        harness.history.redo()
        #expect(box.images.count == 1)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func aPhotoOnACanvasStaysAtTheWordPastTheOpeningSheet() {
        let frame = PickedImage.frame(for: CGSize(width: 1200, height: 800), at: CGRect(x: 5282, y: 5884, width: 88, height: 61), on: nil)
        #expect(frame == CGRect(x: 5282, y: 5884, width: 640, height: 427), "not pulled back onto the opening sheet: \(frame)")
    }

    @Test func placedToastOnlyShowsWhenThePhotoIsInView() async throws {
        for (view, expected) in [(CGRect(x: 0, y: 0, width: 800, height: 1000), "Image placed"),
                                 (CGRect(x: 5000, y: 5000, width: 800, height: 1000), "Image placed out of view")] {
            let (harness, _) = harnessWithImages()
            var said: [String] = []
            harness.session.environment.showStatus = { said.append($0) }
            harness.session.environment.visibleRect = { _ in view }
            await harness.writeAndCircle("image")
            await harness.tapProposal()
            harness.session.finishImagePick(PageImage(id: UUID(), filename: "photo.jpg", frame: CGRect(x: 100, y: 150, width: 640, height: 427)))
            #expect(said.last == expected)
        }
    }

    @Test func closingThePickerUsesTheWordUpButUndoBringsItBack() async throws {
        let (harness, box) = harnessWithImages()
        await harness.writeAndCircle("image")
        await harness.tapProposal()
        #expect(harness.session.pendingImagePick != nil)

        harness.session.finishImagePick(nil)
        #expect(harness.session.pendingImagePick == nil)
        #expect(box.images.isEmpty)
        #expect(harness.drawing.strokes.isEmpty)
        harness.history.undo()
        #expect(!harness.drawing.strokes.isEmpty, "undo puts the word back")
    }

    @Test func circledPagesOpensThePageEditor() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "pages", delay: .milliseconds(10)))
        var opened = 0
        harness.session.environment.openPageEditor = { opened += 1 }
        let proposal = await harness.writeAndCircle("pages")
        #expect(proposal?.label == "Tap for the page editor")
        await harness.tapProposal()
        #expect(opened == 1)
        #expect(harness.drawing.strokes.isEmpty)
        harness.history.undo()
        #expect(!harness.drawing.strokes.isEmpty, "undo brings the word back")
    }

    @Test func photosAreStoredUprightAndNoLargerThanAPageNeeds() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 3000), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return format
        }()).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000))
        }
        let jpeg = try #require(big.jpegData(compressionQuality: 0.9))
        let prepared = try #require(PickedImage.prepare(jpeg))
        #expect(prepared.fileExtension == "jpg")
        #expect(prepared.pixelSize == CGSize(width: 2400, height: 1800))
        #expect(UIImage(data: prepared.data)?.size == CGSize(width: 2400, height: 1800))

        let clear = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50)).image { _ in }
        let png = try #require(clear.pngData())
        #expect(PickedImage.prepare(png)?.fileExtension == "png", "see-through pictures stay png")
        #expect(PickedImage.prepare(Data("not a picture".utf8)) == nil)
    }

    // A camera photo held upright is stored sideways with an orientation tag; it must come out standing.
    @Test func aTaggedPhotoIsTurnedUpright() throws {
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return format
        }()).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(wide.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let prepared = try #require(PickedImage.prepare(data as Data))
        #expect(prepared.pixelSize == CGSize(width: 300, height: 400), "turned a quarter as its tag says")
    }

    @Test func aPlacedPhotoStartsAtTheWordAndStaysOnThePage() {
        let page = CGSize(width: 1536, height: 2048)
        let wide = PickedImage.frame(for: CGSize(width: 1200, height: 800), at: CGRect(x: 200, y: 300, width: 120, height: 40), on: page)
        #expect(wide == CGRect(x: 200, y: 300, width: 640, height: 427))
        let corner = PickedImage.frame(for: CGSize(width: 800, height: 1200), at: CGRect(x: 1400, y: 1900, width: 60, height: 30), on: page)
        #expect(corner.maxX <= page.width && corner.maxY <= page.height, "pushed back onto the page: \(corner)")
        #expect(corner.height == 640)
        let small = PickedImage.frame(for: CGSize(width: 1000, height: 1000), at: .zero, on: CGSize(width: 400, height: 300))
        #expect(small.width == 270, "a small page takes a smaller picture")
    }
}

@MainActor
final class ImageBox {
    var images: [PageImage] = []
    var asked: [(UUID, CGRect)] = []
}
