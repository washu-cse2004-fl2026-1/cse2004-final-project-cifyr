import PencilKit
import SwiftUI

enum IslandEdge: String {
    case left, right, top, bottom

    var isVertical: Bool { self == .left || self == .right }
}

// Who holds a page's ink while its file loads.
enum PageDrawingLoad {
    static let empty = PKDrawing()

    // The stored ink, with anything put on the page while it loaded kept on top. With nothing stored the page keeps
    // the drawing it already shows, so its canvas isn't reset.
    static func merge(loaded: PKDrawing, live: PKDrawing?) -> PKDrawing {
        guard !loaded.strokes.isEmpty else { return live ?? empty }
        guard let live, !live.strokes.isEmpty else { return loaded }
        let stored = Set(loaded.strokes.map(\.id))
        return PKDrawing(strokes: loaded.strokes + live.strokes.filter { !stored.contains($0.id) })
    }
}

// Page drawings that can change without SwiftUI re-rendering the view holding them.
final class PageDrawings {
    private var byPage: [UUID: PKDrawing] = [:]
    // Pages whose stored ink has been read. Until then a page holds only what was put on it since opening, and saving
    // it would overwrite its file.
    private(set) var loaded: Set<UUID> = []

    subscript(pageID: UUID) -> PKDrawing? {
        get { byPage[pageID] }
        set { byPage[pageID] = newValue }
    }

    func isLoaded(_ pageID: UUID) -> Bool { loaded.contains(pageID) }

    // A page made while the notebook is open has nothing stored.
    func markLoaded(_ pageID: UUID) {
        loaded.insert(pageID)
    }

    // Puts the stored ink under whatever the page got while it loaded. Nil when it had already loaded.
    func finishLoading(_ pageID: UUID, stored: PKDrawing) -> (drawing: PKDrawing, keptLive: Int)? {
        guard loaded.insert(pageID).inserted else { return nil }
        let live = byPage[pageID]
        let drawing = PageDrawingLoad.merge(loaded: stored, live: live)
        byPage[pageID] = drawing
        return (drawing, live?.strokes.count ?? 0)
    }
}

// A set that can change without SwiftUI re-rendering the view holding it.
final class PageIDSet {
    var ids: Set<UUID> = []
}

// Enabled while a stroke is still held back for a possible gesture, so a tap right after writing undoes it. Watches
// the held stroke itself, so holding one back doesn't re-render the editor.
struct IslandUndoButton: View {
    @ObservedObject var pendingInk: PendingInkState
    let canUndo: Bool
    let undo: () -> Void

    var body: some View {
        FingerOnlyButton(action: undo, isEnabled: canUndo || pendingInk.isPending, name: "Undo") {
            Image(systemName: "arrow.uturn.backward")
        }
        .accessibilityLabel("Undo")
        .accessibilityIdentifier("undo")
    }
}
