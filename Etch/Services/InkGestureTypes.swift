import PencilKit
import SwiftUI

// Where a written "=" stands. Offered: written, nothing asked yet. Working: tapped, the answer is on its way. Ready: the
// answer shows faintly in place until a second tap writes it. Failed: a short reason, then it steps back.
enum MathStage: Equatable {
    case offered
    case working
    case ready
    case failed(String)
}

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
    // False for an "=" offered with its bars left on the page: a bar missing then was erased, not hidden.
    var hidesTriggers = true
    // Set only for an "=": which of its stages it's in, and the answer's page-coordinate paths while it's previewed.
    var mathStage: MathStage?
    var ghost: [[CGPoint]] = []
    // The hand the previewed answer was laid out in, and the strokes of the problem it answers.
    var mathHand: HandwritingHand?
    var mathProblemIDs: Set<UUID> = []
    // Worked steps shown with the answer and written with it.
    var mathWork: MathWorkLayout?
    // An offered "=" shows "Tap to solve" and "steps" only once the "=" itself is tapped; written, it only marks itself
    // (asked on the iPad, 2026-11-30: "get rid of = popping that up").
    var showsMathAsk = false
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
    // What the device's recognizer read the looped ink as; nil when it was picked another way.
    var recognizedText: String?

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

// Why the last loop or command wasn't recognized; only the diagnostics note and the tour's hint watch it, since a new
// message can come with every stroke.
@MainActor
final class GestureRejectionState: ObservableObject {
    @Published var message: String?
}

// The live transform of a selection being dragged, watched only by the overlay that draws its frame.
@MainActor
final class SelectionDragState: ObservableObject {
    @Published var transform: CGAffineTransform?
}

// A clean shape whose handles the Pencil can drag: for a moment after it snaps, or while it alone is selected.
struct InkShapeEditTarget: Equatable {
    let pageID: UUID
    let strokeID: UUID
    let shape: InkShape
    // False for the moment after a snap; true while the shape is selected.
    let isSelected: Bool
}

// A handle being dragged: the shape as it would land, drawn in the stroke's ink while the stroke itself is off the page.
struct InkShapeEditPreview: Equatable {
    let pageID: UUID
    let shape: InkShape
    let color: UIColor
    let width: CGFloat
    let handle: Int
}

// Watched only by the overlay, so dragging a handle redraws the handles and preview, not the editor.
@MainActor
final class ShapeEditState: ObservableObject {
    @Published var target: InkShapeEditTarget?
    @Published var preview: InkShapeEditPreview?
}
