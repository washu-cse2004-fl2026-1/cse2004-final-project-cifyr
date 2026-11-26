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

// The ink this editor last handed the store, per page. A flush skips a page still holding it: the store already has
// that ink, and iCloud sync may have pulled another iPad's ink under the page since, which a rewrite would undo.
// Kept per editor, so a new editor that lands on the same ink (erasing what sync added) still saves it.
final class HandedInk {
    private var byPage: [UUID: PKDrawing] = [:]

    func isHanded(_ drawing: PKDrawing, for pageID: UUID) -> Bool { byPage[pageID] == drawing }

    func record(_ drawing: PKDrawing, for pageID: UUID) {
        byPage[pageID] = drawing
    }
}

// Enabled while a stroke is still held back for a possible gesture, so a tap right after writing undoes it. Watches
// the held stroke itself, so holding one back doesn't re-render the editor.
struct IslandUndoButton: View {
    @ObservedObject var pendingInk: PendingInkState
    let canUndo: Bool
    let undo: () -> Void

    var body: some View {
        FingerOnlyButton(action: undo, isEnabled: canUndo || pendingInk.isPending, name: "Undo") {
            GraphiteIcon(.undo, size: 30, seed: "island-undo")
        }
        .accessibilityLabel("Undo")
        .accessibilityIdentifier("undo")
    }
}

// The open notebook and its pages in order. The editor reads them several times per render (canvas pages, load key,
// overlay, chrome) and on the session's per-page lookups, and finding and sorting them each time cost a search and a
// sort per read. A library that hasn't changed compares equal at once, since its arrays still share storage.
@MainActor
final class OrderedPagesCache {
    private var library: LibrarySnapshot?
    private var notebookID: UUID?
    private var notebook: Notebook?
    private var pages: [NotePage] = []

    func lookup(_ notebookID: UUID, in library: LibrarySnapshot) -> (notebook: Notebook?, pages: [NotePage]) {
        guard notebookID != self.notebookID || library != self.library else { return (notebook, pages) }
        let found = library.notebooks.first { $0.id == notebookID }
        // Another notebook's edit leaves this one's pages as they were; only a change to them needs a new sort.
        if notebookID != self.notebookID || found?.pages != notebook?.pages {
            pages = found?.pages.sorted { $0.order < $1.order } ?? []
        }
        self.library = library
        self.notebookID = notebookID
        notebook = found
        return (found, pages)
    }
}

// Whether the editor has put the notebook back where it was left; until then its scroll position isn't the writer's.
@MainActor
final class ViewportGate {
    var restored = false
}

// The page on screen. It changes as pages scroll past, so only what shows it (the workspace's accessibility value)
// watches it; everything else reads it when it needs it.
@MainActor
final class ActivePageState: ObservableObject {
    @Published var id: UUID?
    private var rememberTask: Task<Void, Never>?

    // Remembered once scrolling settles on a page rather than for every page that passes by.
    func remember(after delay: Duration = .milliseconds(600), _ write: @escaping @MainActor () -> Void) {
        rememberTask?.cancel()
        rememberTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            write()
        }
    }

    // The page a reopened notebook was put back on: it's already remembered, and a remember still waiting from the
    // canvas's first layout (always page 1) would write over it.
    func restored(_ pageID: UUID) {
        rememberTask?.cancel()
        rememberTask = nil
        id = pageID
    }
}

// "Page 2 of 3", plus the stroke count UI tests read; only this re-renders when the page on screen changes.
struct WorkspaceAccessibilityValue: ViewModifier {
    @ObservedObject var activePage: ActivePageState
    let pageIDs: [UUID]
    let strokeCount: Int?

    func body(content: Content) -> some View {
        content.accessibilityValue(Self.value(activePageID: activePage.id, pageIDs: pageIDs, strokeCount: strokeCount))
    }

    static func value(activePageID: UUID?, pageIDs: [UUID], strokeCount: Int?) -> String {
        let pageID = activePageID ?? pageIDs.first
        let index = (pageIDs.firstIndex { $0 == pageID } ?? 0) + 1
        var value = "Page \(index) of \(max(pageIDs.count, 1))"
        if let strokeCount { value += ", \(strokeCount) strokes" }
        return value
    }
}

// Keeps an object for a view's lifetime, made once as a @StateObject is, without watching it: it publishes nothing, so
// the object's own changes re-render only the views that observe it directly.
@MainActor
final class Unwatched<Object: AnyObject>: ObservableObject {
    let object: Object

    init(_ object: Object) {
        self.object = object
    }
}

// A circled "text": what's typed here is written on the page in the writer's hand. Watches the session so the editor
// doesn't have to.
struct TypingAlert: ViewModifier {
    @ObservedObject var session: InkGestureSession
    @State private var text = ""

    func body(content: Content) -> some View {
        content.alert("Write in your hand", isPresented: Binding(
            get: { session.typing != nil },
            set: { shown in if !shown, session.typing != nil { session.finishTyping(nil) } }
        )) {
            TextField("Type what to write", text: $text)
                .accessibilityIdentifier("type-text-field")
            Button("Write") {
                session.finishTyping(text)
                text = ""
            }
            .accessibilityIdentifier("type-text-write")
            Button("Cancel", role: .cancel) {
                session.finishTyping(nil)
                text = ""
            }
        }
    }
}

// Hands each finished gesture to the tour, watching the session so the editor doesn't have to.
struct GestureMilestoneWatcher: View {
    @ObservedObject var session: InkGestureSession
    let onMilestone: (InkGestureMilestoneEvent) -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: session.milestone) { _, event in
                if let event { onMilestone(event) }
            }
    }
}

// Hands each new rejection to the tour without the editor observing it, so a rejected loop doesn't re-render the editor.
struct GestureRejectionWatcher: View {
    @ObservedObject var state: GestureRejectionState
    let onChange: (String?) -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: state.message) { _, message in onChange(message) }
    }
}
