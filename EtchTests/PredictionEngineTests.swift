import Foundation
import Testing
@testable import Etch

struct PredictionEngineTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func libraryPrefersResumeWhenWorkExists() {
        let context = PredictionContext(scope: .library, hasRecentNotebook: true, notebookCount: 3)

        let suggestions = PredictionEngine.rankedSuggestions(for: context, history: [:], now: now)

        #expect(suggestions.map(\.intent) == [.resumeLatest, .quickNote, .newNotebook, .importPDF])
    }

    @Test func nearPageEndSuggestsAddingAPage() {
        let context = PredictionContext(
            scope: .editor,
            pageIndex: 2,
            pageCount: 3,
            drawingHasContent: true,
            drawingNearPageEnd: true,
            chromeVisible: true,
            currentTool: DrawingToolKind.pen.rawValue
        )

        let suggestions = PredictionEngine.rankedSuggestions(for: context, history: [:], now: now)

        #expect(suggestions.first?.intent == .addPage)
        #expect(suggestions.first?.score == 96)
        #expect(!suggestions.contains(where: { $0.intent == .pen }))
    }

    @Test func pdfContextPrefersHighlighter() {
        let context = PredictionContext(
            scope: .editor,
            pageIndex: 0,
            pageCount: 2,
            isPDF: true,
            currentTool: DrawingToolKind.pen.rawValue
        )

        #expect(PredictionEngine.rankedSuggestions(for: context, history: [:], now: now).first?.intent == .highlighter)
    }

    @Test func frequencyAndRecencyCanPromoteARepeatedAction() {
        let context = PredictionContext(scope: .library, hasRecentNotebook: true, notebookCount: 3)
        let history = [EtchIntent.quickNote: IntentUsage(count: 10, lastUsedAt: now.addingTimeInterval(-60))]

        #expect(PredictionEngine.rankedSuggestions(for: context, history: history, now: now).first?.intent == .quickNote)
    }

    @Test func pageNavigationOnlyIncludesValidDirections() {
        let first = PredictionContext(scope: .editor, pageIndex: 0, pageCount: 3)
        let last = PredictionContext(scope: .editor, pageIndex: 2, pageCount: 3)

        #expect(!PredictionEngine.applicableIntents(for: first).contains(.previousPage))
        #expect(PredictionEngine.applicableIntents(for: first).contains(.nextPage))
        #expect(PredictionEngine.applicableIntents(for: last).contains(.previousPage))
        #expect(!PredictionEngine.applicableIntents(for: last).contains(.nextPage))
    }
}
