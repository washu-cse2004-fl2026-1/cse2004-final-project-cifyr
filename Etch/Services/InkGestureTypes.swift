import PencilKit
import SwiftUI

struct InkGestureActiveProposal: Equatable {
    var proposal: InkGestureProposal
    let pageID: UUID
    let selectedStrokeIDs: Set<UUID>
    let beforeGesture: PKDrawing
    let drawingWithGesture: PKDrawing
    var label: String
    var isReading = false
    var recognizedText: String?
    // Page-coordinate paths of the trigger strokes, drawn by the overlay while the strokes are hidden from the page.
    var outline: [[CGPoint]] = []
    var outlineWidth: CGFloat = 3
}

struct InkMenuState: Equatable {
    // Page coordinates when pageID is set, otherwise editor view coordinates.
    let pageID: UUID?
    let anchor: CGRect
    // Opened from the tool rail: the menu sits beside the rail instead of below its anchor.
    var beside = false
}

struct InkGestureSelection: Equatable {
    let pageID: UUID
    var strokeIDs: Set<UUID>
    var imageIDs: Set<UUID> = []
    var bounds: CGRect
    // The loop that made the selection, in page points, so a capture keeps exactly that shape.
    var outline: [CGPoint]?

    // Part of the page selected for its background alone.
    var isArea: Bool { strokeIDs.isEmpty && imageIDs.isEmpty }
}

enum SelectionDragPhase: Equatable {
    case began, changed, ended
}

// Two fingers on a selection, in view points: how far they've spread and turned, where they first landed, and how far
// their midpoint has travelled.
struct SelectionPinch: Equatable {
    var scale: CGFloat
    var rotation: CGFloat
    var anchor: CGPoint
    var translation: CGPoint
}

// Whether a stroke is held back as a possible half gesture, watched only by the island's Undo.
@MainActor
final class PendingInkState: ObservableObject {
    @Published var isPending = false
}

// The live transform of a selection being dragged, watched only by the overlay that draws its frame.
@MainActor
final class SelectionDragState: ObservableObject {
    @Published var transform: CGAffineTransform?
}
