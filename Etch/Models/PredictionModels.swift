import Foundation

enum EtchScope: String, Codable, Sendable {
    case library
    case editor
}

enum EtchIntent: String, CaseIterable, Codable, Identifiable, Sendable {
    case resumeLatest
    case newNotebook
    case quickNote
    case importPDF
    case returnToLibrary
    case addPage
    case nextPage
    case previousPage
    case showPages
    case toggleFocus
    case fitPage
    case pen
    case highlighter
    case eraser
    case lasso
    case toggleFingerDrawing
    case exportPDF
    case exportPNG

    var id: String { rawValue }

    var title: String {
        switch self {
        case .resumeLatest: "Resume latest notebook"
        case .newNotebook: "New notebook"
        case .quickNote: "Open quick note"
        case .importPDF: "Import PDF"
        case .returnToLibrary: "Return to library"
        case .addPage: "Add page"
        case .nextPage: "Next page"
        case .previousPage: "Previous page"
        case .showPages: "Browse pages"
        case .toggleFocus: "Toggle focus mode"
        case .fitPage: "Fit page"
        case .pen: "Use pen"
        case .highlighter: "Use highlighter"
        case .eraser: "Use eraser"
        case .lasso: "Use lasso"
        case .toggleFingerDrawing: "Toggle finger drawing"
        case .exportPDF: "Export notebook as PDF"
        case .exportPNG: "Export page as PNG"
        }
    }

    var subtitle: String {
        switch self {
        case .resumeLatest: "Continue where you stopped"
        case .newNotebook: "Start with a clean page"
        case .quickNote: "Capture a thought immediately"
        case .importPDF: "Bring in a document to mark up"
        case .returnToLibrary: "See every notebook"
        case .addPage: "Keep writing on a fresh page"
        case .nextPage: "Move forward in this notebook"
        case .previousPage: "Move back one page"
        case .showPages: "Open the page overview"
        case .toggleFocus: "Show or hide every control"
        case .fitPage: "Center the full sheet"
        case .pen: "Write with the last pen settings"
        case .highlighter: "Mark the page without covering it"
        case .eraser: "Remove complete strokes"
        case .lasso: "Select and move ink"
        case .toggleFingerDrawing: "Choose whether touch creates ink"
        case .exportPDF: "Share every page together"
        case .exportPNG: "Share the current page as an image"
        }
    }

    var symbol: String {
        switch self {
        case .resumeLatest: "arrow.up.forward.app"
        case .newNotebook: "plus.square"
        case .quickNote: "bolt"
        case .importPDF: "doc.badge.arrow.up"
        case .returnToLibrary: "square.grid.2x2"
        case .addPage: "doc.badge.plus"
        case .nextPage: "chevron.right"
        case .previousPage: "chevron.left"
        case .showPages: "rectangle.stack"
        case .toggleFocus: "viewfinder"
        case .fitPage: "arrow.up.left.and.arrow.down.right"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .toggleFingerDrawing: "hand.draw"
        case .exportPDF: "doc.badge.arrow.up"
        case .exportPNG: "photo.badge.arrow.down"
        }
    }

    var keyboardHint: String? {
        switch self {
        case .newNotebook, .addPage: "⌘N"
        case .quickNote: "⇧⌘N"
        case .importPDF: "⌘O"
        case .returnToLibrary: "⌘L"
        case .nextPage: "⌘]"
        case .previousPage: "⌘["
        case .showPages: "⇧⌘P"
        case .toggleFocus: "⌘."
        case .fitPage: "⌘0"
        case .pen: "⌘1"
        case .highlighter: "⌘2"
        case .eraser: "⌘3"
        case .lasso: "⌘4"
        case .exportPDF: "⇧⌘E"
        default: nil
        }
    }

    static let libraryActions: [EtchIntent] = [.resumeLatest, .newNotebook, .quickNote, .importPDF]
    static let editorActions: [EtchIntent] = [
        .addPage, .nextPage, .previousPage, .showPages, .toggleFocus, .fitPage,
        .pen, .highlighter, .eraser, .lasso, .toggleFingerDrawing,
        .exportPDF, .exportPNG, .returnToLibrary
    ]
}

struct IntentUsage: Codable, Equatable, Sendable {
    var count: Int
    var lastUsedAt: Date
}

struct PredictionContext: Equatable, Sendable {
    var scope: EtchScope
    var hasRecentNotebook = false
    var notebookCount = 0
    var pageIndex = 0
    var pageCount = 1
    var drawingHasContent = false
    var drawingNearPageEnd = false
    var isPDF = false
    var chromeVisible = true
    var currentTool: String?
}

struct EtchSuggestion: Identifiable, Equatable, Sendable {
    let intent: EtchIntent
    let score: Int
    let reason: String

    var id: EtchIntent { intent }
}

enum PredictionEngine {
    static func rankedSuggestions(
        for context: PredictionContext,
        history: [EtchIntent: IntentUsage],
        now: Date = .now
    ) -> [EtchSuggestion] {
        applicableIntents(for: context).compactMap { intent in
            guard let base = baseScore(for: intent, context: context) else { return nil }
            let usage = history[intent]
            let frequencyBonus = min((usage?.count ?? 0) * 2, 12)
            let recencyBonus: Int
            if let lastUsedAt = usage?.lastUsedAt {
                let age = now.timeIntervalSince(lastUsedAt)
                recencyBonus = age < 300 ? 10 : age < 86_400 ? 5 : 0
            } else {
                recencyBonus = 0
            }
            return EtchSuggestion(
                intent: intent,
                score: base.score + frequencyBonus + recencyBonus,
                reason: base.reason
            )
        }
        .sorted {
            if $0.score == $1.score { return $0.intent.rawValue < $1.intent.rawValue }
            return $0.score > $1.score
        }
    }

    static func applicableIntents(for context: PredictionContext) -> [EtchIntent] {
        switch context.scope {
        case .library:
            EtchIntent.libraryActions.filter { $0 != .resumeLatest || context.hasRecentNotebook }
        case .editor:
            EtchIntent.editorActions.filter { intent in
                switch intent {
                case .nextPage: context.pageIndex < context.pageCount - 1
                case .previousPage: context.pageIndex > 0
                default: true
                }
            }
        }
    }

    private static func baseScore(
        for intent: EtchIntent,
        context: PredictionContext
    ) -> (score: Int, reason: String)? {
        switch intent {
        case .resumeLatest:
            (92, "Continue where you left off")
        case .newNotebook:
            (context.notebookCount == 0 ? 95 : 62, "Start a new idea")
        case .quickNote:
            (context.notebookCount > 0 ? 72 : 58, "Capture something quickly")
        case .importPDF:
            (44, "Mark up a document")
        case .addPage:
            (context.drawingNearPageEnd && context.pageIndex == context.pageCount - 1 ? 96 : 55, "Continue on a fresh page")
        case .nextPage:
            (context.drawingHasContent ? 86 : 72, "Continue to the next page")
        case .previousPage:
            (60, "Return to the previous page")
        case .showPages:
            (context.pageCount > 3 ? 68 : 46, "See this notebook at a glance")
        case .toggleFocus:
            (context.chromeVisible && context.drawingHasContent ? 78 : 52, context.chromeVisible ? "Clear the canvas" : "Bring controls back")
        case .fitPage:
            (42, "Recenter the sheet")
        case .pen:
            context.currentTool == DrawingToolKind.pen.rawValue ? nil : (context.isPDF ? 48 : 66, "Return to writing")
        case .highlighter:
            context.currentTool == DrawingToolKind.highlighter.rawValue ? nil : (context.isPDF ? 84 : 48, "Mark what matters")
        case .eraser:
            context.currentTool == DrawingToolKind.eraser.rawValue ? nil : (38, "Remove a stroke")
        case .lasso:
            context.currentTool == DrawingToolKind.lasso.rawValue ? nil : (36, "Select existing ink")
        case .toggleFingerDrawing:
            (24, "Change touch behavior")
        case .exportPDF:
            (context.isPDF || context.pageCount > 1 ? 50 : 32, "Share the whole notebook")
        case .exportPNG:
            (28, "Share this page")
        case .returnToLibrary:
            (30, "Choose another notebook")
        }
    }
}
