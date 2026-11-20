import PencilKit
import Testing
import UIKit
@testable import Etch

// From the iPad (2026-11-19): "after moving, sometimes when I write, everything flashes as if being rerendered". A zoom
// that settles re-renders the page's ink (deferred to the lift when the Pencil is down), blank until PencilKit is done.
@MainActor
struct CanvasRedrawCoverTests {
    // Shown and drawn once, as a page on screen is; a view the render server hasn't drawn has no still to take.
    private func shownPage() async throws -> (window: UIWindow, container: PagedNotebookCanvasContainerView, surface: NotebookPageSurfaceView) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let container = PagedNotebookCanvasContainerView(frame: window.bounds)
        window.addSubview(container)
        window.isHidden = false
        let page = NotePage.make(order: 0)
        let ink = PKDrawing(strokes: (0..<12).map { row in
            InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 100 + CGFloat(row) * 40), to: CGPoint(x: 600, y: 120 + CGFloat(row) * 40))
        })
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: ink, assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        let surface = try #require(container.pageViews[page.id])
        surface.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (window, container, surface)
    }

    @Test func aRezoomIsCoveredUntilPencilKitHasRedrawn() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        #expect(surface.redrawCover == nil)

        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover, "the ink on screen is held under the canvas while it redraws")
        let index = try #require(surface.subviews.firstIndex(of: cover))
        #expect(surface.subviews.firstIndex(of: surface.canvasView) == index + 1, "under the canvas, so new ink draws over it")
        #expect(abs(cover.frame.minX - surface.canvasView.frame.minX) < 1 && abs(cover.frame.minY - surface.canvasView.frame.minY) < 1,
                "\(cover.frame) vs \(surface.canvasView.frame)")

        try await Task.sleep(for: .milliseconds(300))
        #expect(surface.redrawCover != nil, "still covering while PencilKit redraws")
        try await Task.sleep(for: .milliseconds(450))
        #expect(surface.redrawCover == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(cover.superview == nil, "faded out and gone")
    }

    @Test func aSecondRezoomWhileCoveredKeepsTheFirstStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let first = try #require(surface.redrawCover)
        surface.setRenderZoom(surface.renderZoom / 1.5)
        surface.layoutIfNeeded()
        #expect(surface.redrawCover === first, "a still of a half-drawn canvas would show the blank")
        #expect(surface.subviews.filter { $0 !== surface.canvasView && $0 !== surface.paperView && $0 !== surface.imagesView }.count == 1)
    }

    @Test func replacedInkIsntCoveredByTheOldInk() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        #expect(surface.redrawCover != nil)
        surface.setDrawing(PKDrawing())
        #expect(surface.redrawCover == nil, "an erased stroke must not show through from the still")
    }

    @Test func layoutThatChangesNothingTakesNoStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setNeedsLayout()
        surface.layoutIfNeeded()
        #expect(surface.redrawCover == nil)
    }
}
