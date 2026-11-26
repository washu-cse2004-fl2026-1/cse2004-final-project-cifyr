import PDFKit
import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct NotebookExportTests {
    private func makeStore() async -> AppStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        return store
    }

    private func notebook(pages: Int, in store: AppStore) async throws -> Notebook {
        let id = try #require(await store.createNotebook(name: "Lab Notes", paper: .ruled))
        for _ in 1..<pages { _ = await store.addPage(to: id) }
        return try #require(store.library.notebooks.first { $0.id == id })
    }

    private func pageCount(of url: URL) throws -> Int {
        try #require(PDFDocument(url: url), "\(url.lastPathComponent) is a readable PDF").pageCount
    }

    @Test func exportsEveryPageByDefault() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 5, in: store)

        let url = try await ExportService.notebookPDF(notebook: notebook, store: store)

        #expect(try pageCount(of: url) == 5)
        #expect(url.lastPathComponent == "Lab Notes.pdf")
    }

    // A blank page carries no ink bitmap, and a written one carries one only as large as its ink.
    @Test func onlyWrittenPagesCarryInkAndOnlyWhereItIs() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 2, in: store)
        let written = notebook.pages.sorted { $0.order < $1.order }[1]
        let strokes = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 120))
        await store.saveDrawingImmediately(notebookID: notebook.id, pageID: written.id, drawing: PKDrawing(strokes: strokes))
        let url = try await ExportService.notebookPDF(notebook: notebook, store: store)
        let document = try #require(CGPDFDocument(url as CFURL))

        func images(onPage number: Int) -> [CGSize] {
            guard let page = document.page(at: number)?.dictionary else { return [] }
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return [] }
            final class Found { var sizes: [CGSize] = [] }
            let found = Found()
            CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream, let info = CGPDFStreamGetDictionary(stream) {
                    var width: CGPDFInteger = 0, height: CGPDFInteger = 0
                    if CGPDFDictionaryGetInteger(info, "Width", &width), CGPDFDictionaryGetInteger(info, "Height", &height) {
                        found.sizes.append(CGSize(width: width, height: height))
                    }
                }
                return true
            }, nil)
            return found.sizes
        }
        #expect(images(onPage: 1).isEmpty, "the blank page has no ink bitmap")
        let ink = images(onPage: 2)
        #expect(!ink.isEmpty)
        #expect(ink.allSatisfy { $0.width < written.size.width * 0.6 && $0.height < written.size.height * 0.3 }, "\(ink)")
    }

    @Test func exportsOneChosenPage() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 5, in: store)

        let url = try await ExportService.notebookPDF(notebook: notebook, pageNumbers: 3...3, store: store)

        #expect(try pageCount(of: url) == 1)
        #expect(url.lastPathComponent == "Lab Notes page 3.pdf")
    }

    @Test func exportsARangeOfPagesInOrder() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 5, in: store)
        let ordered = notebook.pages.sorted { $0.order < $1.order }

        let url = try await ExportService.notebookPDF(notebook: notebook, pageNumbers: 2...4, store: store)

        #expect(try pageCount(of: url) == 3)
        #expect(url.lastPathComponent == "Lab Notes pages 2-4.pdf")
        #expect(ExportService.pages(of: notebook, numbers: 2...4).map(\.id) == Array(ordered[1...3]).map(\.id))
    }

    @Test func rangesPastEitherEndAreClamped() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 4, in: store)
        let ordered = notebook.pages.sorted { $0.order < $1.order }

        #expect(ExportService.pages(of: notebook, numbers: 0...2).map(\.id) == Array(ordered[0...1]).map(\.id))
        #expect(ExportService.pages(of: notebook, numbers: 3...99).map(\.id) == Array(ordered[2...3]).map(\.id))
        #expect(ExportService.pages(of: notebook, numbers: 9...12).map(\.id) == [ordered[3].id], "a range wholly past the end gives the last page")
        #expect(ExportService.pages(of: notebook, numbers: -5...0).map(\.id) == [ordered[0].id])
        #expect(ExportService.pages(of: notebook, numbers: nil).count == 4)

        let url = try await ExportService.notebookPDF(notebook: notebook, pageNumbers: 2...40, store: store)
        #expect(try pageCount(of: url) == 3)
    }

    @Test func optionsKeepTheRangeInOrderAndInsideTheNotebook() {
        var options = NotebookExportOptions(pageCount: 6, currentPage: 4)
        #expect(options.pageNumbers == 1...6)
        #expect(!options.allowsPNG)
        #expect(options.effectiveFormat == .pdf)

        options.scope = .current
        #expect(options.pageNumbers == 4...4)
        #expect(options.allowsPNG)
        options.format = .png
        #expect(options.effectiveFormat == .png)

        options.scope = .range
        options.setFrom(3)
        #expect(options.pageNumbers == 3...6)
        #expect(options.effectiveFormat == .pdf, "PNG falls back to PDF once more than one page is chosen")
        options.setTo(2)
        #expect(options.pageNumbers == 2...2, "To below From pulls From down with it")
        options.setFrom(5)
        #expect(options.pageNumbers == 5...5, "From above To pushes To up with it")
        options.setTo(40)
        #expect(options.pageNumbers == 5...6)
        options.setFrom(-3)
        #expect(options.pageNumbers == 1...6)
    }

    @Test func optionsClampAStaleCurrentPage() {
        let options = NotebookExportOptions(pageCount: 3, currentPage: 9)
        #expect(options.currentPage == 3)
        #expect(NotebookExportOptions(pageCount: 3, currentPage: nil).currentPage == nil)
        #expect(NotebookExportOptions(pageCount: 1, currentPage: nil).allowsPNG)
    }

    // An export opens an imported PDF once for all its pages; each page must still show its own slide.
    @Test func exportedPDFPagesKeepTheirOwnSlides() async throws {
        let store = await makeStore()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: source) { context in
            for number in 1...4 {
                context.beginPage()
                ("Slide \(number)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 48)])
            }
        }
        let id = try #require(await store.importPDF(from: source, name: "Slides"))
        let notebook = try #require(store.library.notebooks.first { $0.id == id })

        let url = try await ExportService.notebookPDF(notebook: notebook, pageNumbers: 2...4, store: store)

        let exported = try #require(PDFDocument(url: url))
        #expect(exported.pageCount == 3)
        for index in 0..<3 {
            #expect(exported.page(at: index)?.string?.contains("Slide \(index + 2)") == true, "exported page \(index + 1)")
        }
    }

    @Test func exportsOnePageAsPNG() async throws {
        let store = await makeStore()
        let notebook = try await notebook(pages: 3, in: store)
        let page = try #require(ExportService.pages(of: notebook, numbers: 2...2).first)

        let url = try await ExportService.pagePNG(notebook: notebook, page: page, drawing: PKDrawing(), store: store)

        let image = try #require(UIImage(contentsOfFile: url.path))
        #expect(image.size == page.size.cgSize)
        #expect(url.lastPathComponent == "Lab Notes-page-2.png")
    }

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

    // A page turned a quarter clockwise exports turned, as it shows: its top left corner at the top right.
    @Test func aRotatedPDFPageExportsAsItShows() async throws {
        let store = await makeStore()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("turned-\(UUID().uuidString).pdf")
        let drawn = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).pdfData { context in
            context.beginPage()
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let document = try #require(PDFDocument(data: drawn))
        document.page(at: 0)?.rotation = 90
        #expect(document.write(to: url))
        let id = try #require(await store.importPDF(from: url, name: "Turned"))
        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        let page = try #require(notebook.pages.first)
        #expect(page.size.width > page.size.height, "the turned page shows wide")

        let png = try await ExportService.pagePNG(notebook: notebook, page: page, drawing: PKDrawing(), store: store)
        let image = try #require(UIImage(contentsOfFile: png.path)?.cgImage)
        let w = image.width, h = image.height
        #expect(isRed(pixel(image, w - 20, 20)), "top right")
        #expect(!isRed(pixel(image, 20, 20)))
        #expect(!isRed(pixel(image, 20, h - 20)))
        #expect(!isRed(pixel(image, w - 20, h - 20)))

        let pdf = try await ExportService.notebookPDF(notebook: notebook, store: store)
        let exported = try #require(PDFDocument(url: pdf)?.page(at: 0))
        let thumbnail = try #require(exported.thumbnail(of: CGSize(width: 300, height: 200), for: .mediaBox).cgImage)
        #expect(isRed(pixel(thumbnail, thumbnail.width - 8, 8)), "the PDF export shows it too")
    }
}
