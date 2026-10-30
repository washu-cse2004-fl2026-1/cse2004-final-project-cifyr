import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct PracticeSheetTests {
    // The examples are the lesson, so each one must work when copied stroke for stroke.
    @Test func everyCommandExampleWorksWhenDrawnAsInk() async throws {
        let expected: [Int: InkGestureProposalKind] = [
            0: .semantic(.color(.red)),
            1: .semantic(.width(12)),
            2: .semantic(.paper(.grid)),
            3: .semantic(.tool(.marker)),
            5: .semantic(.menu),
            8: .semantic(.paste)
        ]
        for (index, kind) in expected.sorted(by: { $0.key < $1.key }) {
            let harness = GestureHarness()
            let strokes = PracticeSheet.rows[index].example(PracticeSheet.exampleRect(row: index))
            for (offset, stroke) in strokes.enumerated() {
                harness.pencil([stroke])
                if offset == strokes.count - 2 { harness.session.flushDeferred() }
            }
            harness.session.flushDeferred()
            await harness.waitForRecognition()
            #expect(harness.session.proposal?.proposal.kind == kind, "row \(index) \(PracticeSheet.rows[index].title): read \(harness.session.proposal?.recognizedText ?? "nil")")
        }
    }

    @Test func mathExampleIsSolvedWhenCopied() async throws {
        let harness = GestureHarness()
        let index = try #require(PracticeSheet.moreRows.firstIndex { $0.title == "Solve math" })
        harness.pencil(PracticeSheet.moreRows[index].example(PracticeSheet.exampleRect(row: index)))
        for _ in 0..<160 where harness.session.proposal == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard case .writeAnswer(let answer, _, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("the 12+7= example offered no answer")
            return
        }
        #expect(answer == "19")
    }

    @Test func circledInkExampleBecomesASelection() async throws {
        let harness = GestureHarness()
        let strokes = PracticeSheet.rows[4].example(PracticeSheet.exampleRect(row: 4))
        harness.pencil(Array(strokes.dropLast()))
        harness.session.flushDeferred()
        harness.pencil([strokes.last!])
        await harness.waitForRecognition()
        await harness.tapProposal()
        #expect(harness.session.selection?.strokeIDs.count == strokes.count - 1)
    }

    @Test func arrowExamplesUndoAndRedo() async throws {
        let strokes = PracticeSheet.rows[7].example(PracticeSheet.exampleRect(row: 7))
        let left = GestureHarness()
        left.pencil([strokes[0]])
        #expect(left.session.proposal?.proposal.kind == .undo)
        let right = GestureHarness()
        right.pencil([strokes[1]])
        #expect(right.session.proposal?.proposal.kind == .redo)
    }

    @Test func practiceAreasSitBesideTheirExamplesOnThePage() {
        let page = CGRect(origin: .zero, size: PracticeSheet.pageSize)
        for index in PracticeSheet.rows.indices {
            let example = PracticeSheet.exampleRect(row: index)
            let practice = PracticeSheet.practiceRect(row: index)
            #expect(page.contains(practice))
            #expect(!example.intersects(practice))
            #expect(practice.width >= 700 && practice.height >= 120, "room to write a word and circle it")
        }
    }

    @Test func rendersAFullResolutionPage() throws {
        let data = try #require(PracticeSheet.renderPNG())
        let image = try #require(UIImage(data: data))
        #expect(image.size.width * image.scale == 3072)
        #expect(image.size.height * image.scale == 4096)
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("practice-sheet.png"))
        print("PRACTICE_SHEET \(FileManager.default.temporaryDirectory.appendingPathComponent("practice-sheet.png").path)")
    }

    @Test func shapeSheetExamplesTeachWhatTheRecognizerDoes() throws {
        let expected = ["rectangle", "circle", "line", "triangle"]
        for (index, name) in expected.enumerated() {
            let strokes = PracticeSheet.shapeRows[index].example(PracticeSheet.exampleRect(row: index))
            #expect(strokes.count == 3, "rough stroke, arrow, clean shape")
            let rough = InkGestureSession.finePoints(of: strokes[0])
            #expect(InkShapeRecognizer.shape(for: rough)?.name == name, "row \(index)")
            let shown = InkGestureSession.finePoints(of: strokes[2])
            #expect(InkShapeRecognizer.shape(for: shown)?.name == name, "row \(index) shows the clean \(name)")
        }
        let dial = PracticeSheet.shapeRows[5].example(PracticeSheet.exampleRect(row: 5))
        let controls = stride(from: 0, to: dial.count, by: 2).map {
            InkShapeRecognizer.circleControl(loop: InkGestureSession.record(for: dial[$0]).points, line: InkGestureSession.record(for: dial[$0 + 1]).points)
        }
        #expect(controls == [.pen, .eraser, .highlighter, .undo])
        let scratch = PracticeSheet.shapeRows[4].example(PracticeSheet.exampleRect(row: 4))
        let zigzag = InkGestureSession.finePoints(of: scratch.last!)
        #expect(InkShapeRecognizer.isScribble(zigzag))
        let word = scratch.dropLast().map(InkGestureSession.record(for:))
        #expect(InkShapeRecognizer.strokesScribbled(by: zigzag, content: word).count == word.count)
    }

    @Test func bothSheetsRender() throws {
        for sheet in PracticeSheet.sheets.indices {
            let data = try #require(PracticeSheet.renderPNG(sheet: sheet))
            try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("practice-sheet-\(sheet).png"))
        }
        print("PRACTICE_DIR \(FileManager.default.temporaryDirectory.path)")
    }
}
