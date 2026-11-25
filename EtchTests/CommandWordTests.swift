import PencilKit
import Testing
import UIKit
@testable import Etch

// Asked for on 2026-11-23: more words to write and circle ("help", "rename", "new notebook", "steps", "define"). Each is
// offered like the others (dashed outline, "Tap to ...", nothing until the tap), keeps the circled word draggable, and
// takes the word off the page as one undo step. None is taken from a near miss: they're all ordinary words in notes.

private actor HintLog {
    private(set) var hints: [MathHint] = []
    func add(_ hint: MathHint) { hints.append(hint) }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
}

// Circles `text` written at (120, 200), as the recognizer reads it, and checks what every circled command shares: the
// offer, the label, the draggable word.
@MainActor
private func circleCommand(_ harness: GestureHarness, _ text: String, expect action: InkGestureSemanticAction,
                           label: String) async -> InkGestureActiveProposal? {
    let proposal = await harness.writeAndCircle(text)
    #expect(proposal?.proposal.kind == .semantic(action))
    #expect(proposal?.label == label)
    #expect(proposal?.proposal.glow == .action)
    #expect(harness.session.pendingSelection?.strokeIDs.isEmpty == false, "the circled word can still be dragged")
    return proposal
}

private func reading(_ lines: [String]) -> MathReading {
    MathReading(readable: true, kind: .question, latex: "photosynthesis", variable: nil, expression: nil, equation: nil,
                lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                answer: MathReading.Answer(displayLines: lines, values: [], expression: nil, matrix: nil))
}

// As LearnerSessionTests reads "x3": a derivative the device can check, with worked steps.
private func derivative(work: [MathReading.Step]) -> MathReading {
    MathReading(readable: true, kind: .derivative, latex: "x^3", variable: "x", expression: "x^3", equation: nil, lower: nil,
                upper: nil, matrixOperation: nil, matrices: nil,
                answer: MathReading.Answer(displayLines: ["3x^2"], values: [], expression: "3*x^2", matrix: nil, work: work),
                skills: ["power rule"])
}

@MainActor
struct HelpWordTests {
    @Test(arguments: ["help", "Help", "help.", "commands", "what can i do", "What can I do?", "?", " ? "])
    func helpAsksForTheList(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .help)
    }

    @Test(arguments: ["hello", "helps", "helm", "kelp", "command", "what can i say", "half-life of C-14?", "??"])
    func nearMissesArentHelp(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .help)
    }

    @Test func helpIsNeverASecondGuess() {
        #expect(InkGestureSemanticParser.choose(from: ["hello", "help"]) == "hello")
    }

    @Test func circledHelpOpensTheListOnTap() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "help", delay: .milliseconds(10)))
        var shown = 0
        harness.session.environment.showCommands = { shown += 1 }
        _ = await circleCommand(harness, "help", expect: .help, label: "Tap for the list of commands")
        #expect(shown == 0, "nothing until the tap")
        await harness.tapProposal()
        #expect(shown == 1)
        #expect(harness.drawing.strokes.isEmpty, "the word and its loop are used up")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == InkGestureSynthesizer.handwriting("help", origin: .zero).count, "one undo brings the word back")
    }

    // The list is the parser's own table, so a word added there shows up in it.
    @Test func theListHoldsEveryCommandWord() {
        let listed = Set(InkCommandGuide.commands.flatMap(\.words))
        for group in InkGestureSemanticParser.keywordGroups {
            for word in group.words { #expect(listed.contains(word), "\(word) is missing from the list") }
        }
        for entry in InkCommandGuide.commands {
            let meanings = Set(entry.words.compactMap(InkGestureSemanticParser.parse).map { String(describing: $0) })
            #expect(meanings.count == 1, "\(entry.title) lists words that do different things: \(entry.words)")
            #expect(entry.words.allSatisfy { InkGestureSemanticParser.parse($0) != nil })
        }
        #expect(InkCommandGuide.commands.count == InkGestureSemanticParser.keywordGroups.count, "every group has a title")
        #expect(InkCommandGuide.commands.first?.words.contains("help") == true, "the list starts with how to open it")
        #expect(listed.isSuperset(of: ["clear", "delete", "pages", "rename", "new notebook", "steps", "define", "?"]))
    }

    @Test func theExamplesThatTakeMoreDoWhatTheySay() {
        let patterns = InkCommandGuide.patterns
        #expect(patterns.count == 5)
        let colors = patterns[0].words.filter { $0 != "…" }
        #expect(colors.allSatisfy { if case .color = InkGestureSemanticParser.parse($0) { true } else { false } })
        #expect(patterns[1].words.allSatisfy { if case .width = InkGestureSemanticParser.parse($0) { true } else { false } })
        #expect(patterns[2].words.allSatisfy { if case .convert = InkGestureSemanticParser.parse($0) { true } else { false } })
        #expect(patterns[3].words.allSatisfy { if case .rename(let name?) = InkGestureSemanticParser.parse($0) { !name.isEmpty } else { false } })
        #expect(patterns[4].words.allSatisfy { InkGestureSemanticParser.parse($0) == nil && InkGestureSession.isQuestion($0) },
                "questions go through the selection's Tap to answer")
        #expect(InkCommandGuide.gestures.count >= 8)
        #expect(InkCommandGuide.gestures.contains { $0.how.contains("Explain") })
        #expect(InkCommandGuide.gestures.contains { $0.title.contains("dog-ear") })
    }
}

@MainActor
struct RenameWordTests {
    @Test(arguments: ["rename", "Rename", "rename.", "rename notebook", "rename this notebook", "title", "Title"])
    func renameAsksForTheName(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .rename(nil))
    }

    @Test(arguments: [("rename Biology notes", "Biology notes"), ("Rename to Week 3", "Week 3"), ("rename   Chem  101.", "Chem 101"),
                      ("rename as MTX", "MTX")])
    func renameWithANameKeepsItAsWritten(_ text: String, _ name: String) {
        #expect(InkGestureSemanticParser.parse(text) == .rename(name))
        #expect(InkGestureSemanticParser.isLiteral(text))
    }

    @Test(arguments: ["renamed", "titles", "tile", "resume", "subtitle", "rename to", "renames Biology"])
    func nearMissesDontRename(_ text: String) {
        let action = InkGestureSemanticParser.parse(text)
        if case .rename(let name) = action { Issue.record("\(text) read as rename to \(name ?? "<ask>")") }
    }

    @Test func renameIsNeverASecondGuess() {
        #expect(InkGestureSemanticParser.choose(from: ["titles", "title"]) == "titles")
    }

    @Test func circledRenameAsksForTheNameOnTap() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "rename", delay: .milliseconds(10)))
        var asked: [String?] = []
        harness.session.environment.renameNotebook = { asked.append($0) }
        _ = await circleCommand(harness, "rename", expect: .rename(nil), label: "Tap to rename this notebook")
        #expect(asked.isEmpty)
        await harness.tapProposal()
        #expect(asked == [nil])
        #expect(harness.drawing.strokes.isEmpty)
        harness.history.undo()
        #expect(!harness.drawing.strokes.isEmpty, "one undo brings the word back")
    }

    @Test func circledRenameWithANameRenamesToIt() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "rename Biology", delay: .milliseconds(10)))
        var asked: [String?] = []
        harness.session.environment.renameNotebook = { asked.append($0) }
        _ = await circleCommand(harness, "rename biology", expect: .rename("Biology"), label: "Tap to rename to Biology")
        await harness.tapProposal()
        #expect(asked == ["Biology"])
    }

    // A beta note (2026-11-24): undo after a rename put the word back but left the new name. One undo does both now.
    @Test func undoingAWrittenRenamePutsTheOldNameBack() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "rename Biology", delay: .milliseconds(10)))
        var renamed: [String?] = []
        harness.session.environment.notebookName = { "Notes" }
        harness.session.environment.renameNotebook = { renamed.append($0) }
        _ = await circleCommand(harness, "rename biology", expect: .rename("Biology"), label: "Tap to rename to Biology")
        await harness.tapProposal()
        #expect(renamed == ["Biology"])
        harness.history.undo()
        #expect(renamed == ["Biology", "Notes"])
        #expect(!harness.drawing.strokes.isEmpty, "the circled word is back too")
        harness.history.redo()
        #expect(renamed == ["Biology", "Notes", "Biology"])
        #expect(harness.drawing.strokes.isEmpty)
    }

    // A beta note (2026-11-24): an answer with no "=" to copy was written at the pen's setting, which PencilKit draws
    // the writer's own ink far thinner than, so it looked bold. It takes the width of what they last wrote now.
    @Test func anAnswerWithNoEqualsIsWrittenAtTheWritersWidth() async throws {
        let answer = reading(["how plants make sugar from light"])
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "define photosynthesis", delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, _ in answer } }
        harness.tools.penWidth = 9
        let written = InkGestureSynthesizer.handwriting("define photosynthesis", origin: CGPoint(x: 120, y: 200), width: 3.3)
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: written), width: 3.3)])
        await harness.waitForRecognition()
        harness.session.askSelection()
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        let before = Set(harness.drawing.strokes.map(\.id))
        await harness.tapProposal()
        await waitUntil { harness.drawing.strokes.contains { !before.contains($0.id) } }
        let added = harness.drawing.strokes.filter { !before.contains($0.id) }
        #expect(!added.isEmpty)
        let widths = added.flatMap { Array($0.path).map(\.size.width) }
        #expect(widths.allSatisfy { abs($0 - 3.3) < 0.01 }, "written at 3.3 like the writing, not the pen's 9: \(Set(widths))")
    }

    // What a circled "new notebook" or "rename" ends in, in the store.
    @Test func theStoreRenamesAndMakesNotebooksBesideTheOpenOne() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let quick = try #require(store.selectedNotebookID)
        let folderID = try #require(await store.createFolder(name: "School"))
        let biology = try #require(await store.createNotebook(name: "Bio", folderID: folderID))

        let made = try #require(await store.createNotebook(besides: biology))
        let notebook = try #require(store.library.notebooks.first { $0.id == made })
        #expect(notebook.folderID == folderID, "in the section of the notebook it was written in")
        #expect(notebook.name.hasPrefix("Notebook "), "named as the new-notebook sheet suggests")
        let fromQuick = try #require(await store.createNotebook(besides: quick))
        #expect(store.library.notebooks.first { $0.id == fromQuick }?.folderID == nil, "Quick Notes has no section")
        #expect(store.library.notebooks.first { $0.id == fromQuick }?.name != notebook.name, "each gets its own name")

        await store.renameNotebook(id: biology, name: "Biology")
        let reloaded = try await repository.loadLibrary()
        #expect(reloaded.notebooks.first { $0.id == biology }?.name == "Biology")
        #expect(reloaded.notebooks.contains { $0.id == made })
    }
}

@MainActor
struct NewNotebookWordTests {
    @Test(arguments: ["new notebook", "New Notebook", "new note", "new notebook."])
    func newNotebookMakesOne(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .newNotebook)
    }

    @Test(arguments: ["new notes", "new notebooks", "notebook", "new page", "now note", "new"])
    func nearMissesMakeNoNotebook(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .newNotebook)
    }

    @Test func circledNewNotebookMakesOneOnTap() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "new notebook", delay: .milliseconds(10)))
        var made = 0
        harness.session.environment.newNotebook = { made += 1 }
        _ = await circleCommand(harness, "new notebook", expect: .newNotebook, label: "Tap for a new notebook")
        #expect(made == 0)
        await harness.tapProposal()
        #expect(made == 1)
        #expect(harness.drawing.strokes.isEmpty)
        harness.history.undo()
        #expect(!harness.drawing.strokes.isEmpty, "one undo brings the word back")
    }
}

@MainActor
struct StepsWordTests {
    private static let steps = [MathReading.Step(math: "3x^(3-1)", why: "power rule"), MathReading.Step(math: "= 3x^2", why: "")]

    @Test(arguments: ["steps", "Steps", "explain", "Explain", "show steps", "show work"])
    func stepsExplains(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .explainSteps)
    }

    @Test(arguments: ["stems", "step", "stops", "explains", "explained", "show", "show me", "explain osmosis"])
    func nearMissesDontExplain(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .explainSteps)
    }

    @Test func explainWithMoreAfterItIsStillAQuestion() {
        #expect(InkGestureSemanticParser.parse("Explain osmosis") == nil)
        #expect(InkGestureSession.isQuestion("Explain osmosis"))
    }

    @Test func stepsIsNeverASecondGuess() {
        #expect(InkGestureSemanticParser.choose(from: ["stems", "steps"]) == "stems")
    }

    private func harness(_ hints: HintLog) -> GestureHarness {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "steps", delay: .milliseconds(10)))
        let answer = derivative(work: Self.steps)
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return answer } }
        harness.session.environment.explainingMathReader = { { _, hint in await hints.add(hint); return answer } }
        return harness
    }

    // Writes `steps` at `origin`, circles it and taps; returns the word's strokes.
    private func circleSteps(_ harness: GestureHarness, at origin: CGPoint) async -> [PKStroke] {
        let word = InkGestureSynthesizer.handwriting("steps", origin: origin)
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.explainSteps))
        #expect(harness.session.proposal?.label == "Tap to show the steps")
        #expect(harness.session.pendingSelection?.strokeIDs == Set(word.map(\.id)), "the word can still be dragged")
        await harness.tapProposal()
        return word
    }

    @Test func stepsUnderAProblemExplainsIt() async throws {
        let hints = HintLog()
        let harness = harness(hints)
        let problem = InkGestureSynthesizer.handwriting("x3", origin: CGPoint(x: 120, y: 200))
        harness.pencil(problem)
        harness.session.flushDeferred()
        let word = await circleSteps(harness, at: CGPoint(x: 130, y: 290))
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        #expect(await hints.hints == [.circled], "the problem is solved the way a circled one is")
        #expect(harness.session.proposal?.mathWork != nil, "with its steps")
        let ids = Set(harness.drawing.strokes.map(\.id))
        #expect(Set(problem.map(\.id)).isSubset(of: ids), "the problem stays")
        #expect(ids.isDisjoint(with: word.map(\.id)), "the word is used up")
    }

    @Test func stepsBesideAProblemExplainsIt() async throws {
        let hints = HintLog()
        let harness = harness(hints)
        let problem = InkGestureSynthesizer.handwriting("x3", origin: CGPoint(x: 120, y: 200))
        harness.pencil(problem)
        harness.session.flushDeferred()
        _ = await circleSteps(harness, at: CGPoint(x: InkGestureSynthesizer.bounds(of: problem).maxX + 40, y: 200))
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        #expect(await hints.hints == [.circled])
        #expect(harness.session.proposal?.mathWork != nil)
    }

    @Test func stepsWithNothingAboveOrBesideSaysSoAndUndoBringsTheWordBack() async throws {
        let hints = HintLog()
        let harness = harness(hints)
        var statuses: [String] = []
        harness.session.environment.showStatus = { statuses.append($0) }
        // Far above: more than three lines up, it's other writing.
        harness.pencil(InkGestureSynthesizer.handwriting("x3", origin: CGPoint(x: 120, y: 100)))
        harness.session.flushDeferred()
        let word = await circleSteps(harness, at: CGPoint(x: 130, y: 600))
        #expect(statuses.contains("Write steps under or beside a problem"))
        #expect(harness.session.proposal == nil)
        #expect(harness.session.selection == nil)
        #expect(await hints.hints.isEmpty)
        harness.history.undo()
        #expect(Set(word.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))), "one undo brings the word back")
    }

    @Test func theProblemFoundIsTheNearestOneAboveOnly() {
        let older = InkGestureSynthesizer.handwriting("2x", origin: CGPoint(x: 120, y: 60))
        let problem = InkGestureSynthesizer.handwriting("x3", origin: CGPoint(x: 120, y: 200))
        let aside = InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 700, y: 120))
        let word = InkGestureSynthesizer.bounds(of: InkGestureSynthesizer.handwriting("steps", origin: CGPoint(x: 130, y: 290)))
        let records = (older + problem + aside).map(InkGestureSession.record(for:))
        let found = InkGestureSession.problem(near: word, in: records)
        #expect(Set(found.map(\.id)) == Set(problem.map(\.id)))
    }
}

@MainActor
struct DefineWordTests {
    @Test(arguments: ["define", "Define", "define."])
    func defineAlone(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) == .define)
    }

    @Test(arguments: ["defined", "refine", "decline", "defines", "definite", "design"])
    func nearMissesDontDefine(_ text: String) {
        #expect(InkGestureSemanticParser.parse(text) != .define)
    }

    @Test func defineIsNeverASecondGuess() {
        #expect(InkGestureSemanticParser.choose(from: ["refine", "define"]) == "refine")
    }

    // Already there before 2026-11-23: "define photosynthesis" circled is a question, asked from the selection's Tap to
    // answer, and the reader's definition shows under it.
    @Test func circledDefineWithAWordIsAskedAsAQuestion() async throws {
        #expect(InkGestureSemanticParser.parse("define photosynthesis") == nil)
        #expect(InkGestureSession.isQuestion("define photosynthesis"))
        let hints = HintLog()
        let answer = reading(["how plants make sugar from light"])
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "define photosynthesis", delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return answer } }
        let written = InkGestureSynthesizer.handwriting("define photosynthesis", origin: CGPoint(x: 120, y: 200))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: written))])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.label == "Tap to select", "not a command")
        #expect(harness.session.selectionAsk == .answer)
        harness.session.askSelection()
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        guard case .writeAnswer(let lines, _, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("no definition offered")
            return
        }
        #expect(lines == ["how plants make sugar from light"])
        #expect(await hints.hints == [.question])
    }

    @Test func aBareDefineDefinesTheWordJustBeforeIt() async throws {
        let hints = HintLog()
        let answer = reading(["how plants make sugar from light"])
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "define", delay: .milliseconds(10)))
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return answer } }
        let about = InkGestureSynthesizer.handwriting("about", origin: CGPoint(x: 120, y: 200))
        let term = InkGestureSynthesizer.handwriting("photosynthesis", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: about).maxX + 22, y: 200))
        harness.pencil(about + term)
        harness.session.flushDeferred()
        let word = InkGestureSynthesizer.handwriting("define", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: term).maxX + 24, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.define))
        #expect(harness.session.proposal?.label == "Tap to define the word before it")
        #expect(harness.session.pendingSelection?.strokeIDs == Set(word.map(\.id)), "the word can still be dragged")
        #expect(await hints.hints.isEmpty, "nothing until the tap")
        await harness.tapProposal()
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        #expect(await hints.hints == [.define])
        let proposal = try #require(harness.session.proposal)
        guard case .writeAnswer(let lines, _, _) = proposal.proposal.kind else {
            Issue.record("no definition offered")
            return
        }
        #expect(lines == ["how plants make sugar from light"])
        let termBounds = InkGestureSynthesizer.bounds(of: term)
        #expect(proposal.proposal.bounds.minX >= termBounds.minX - 4, "only the word just before it, not \"about\"")
        let ghost = proposal.ghost.joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        #expect(ghost.minY > termBounds.maxY, "the definition goes under the word")
        #expect(Set(harness.drawing.strokes.map(\.id)).isDisjoint(with: word.map(\.id)), "the define word is used up")
    }

    @Test func theWordBeforeStopsAtTheGapBetweenWords() {
        let about = InkGestureSynthesizer.handwriting("about", origin: CGPoint(x: 120, y: 200))
        let term = InkGestureSynthesizer.handwriting("photosynthesis", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: about).maxX + 22, y: 200))
        let above = InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 400, y: 140))
        let define = InkGestureSynthesizer.handwriting("define", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: term).maxX + 24, y: 200))
        let records = (about + term + above).map(InkGestureSession.record(for:))
        let heights = define.map(InkGestureSession.record(for:)).map(\.bounds.height).filter { $0 >= 4 }.sorted()
        let found = InkGestureSession.word(before: InkGestureSynthesizer.bounds(of: define), xHeight: heights[heights.count / 2], in: records)
        #expect(Set(found.map(\.id)) == Set(term.map(\.id)))
    }

    @Test func defineWithNoWordBeforeItSaysSo() async throws {
        let hints = HintLog()
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "define", delay: .milliseconds(10)))
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return reading(["x"]) } }
        var statuses: [String] = []
        harness.session.environment.showStatus = { statuses.append($0) }
        _ = await circleCommand(harness, "define", expect: .define, label: "Tap to define the word before it")
        await harness.tapProposal()
        #expect(statuses.contains("Write define just after a word"))
        #expect(harness.session.proposal == nil)
        #expect(await hints.hints.isEmpty)
    }
}

// In simulated first use (2026-11-23) people looking up a word circled, held or tapped it; no one wrote "define".
@MainActor
struct CircledWordDefineTests {
    @Test(arguments: [("osmosis", true), ("photosynthesis", true), ("café", true), ("red", false), ("hi", false), ("two words", false),
                      ("x2", false), ("clear", false)])
    func oneCircledWordCanBeDefined(_ text: String, _ definable: Bool) {
        #expect(InkGestureSession.isDefinableWord(text) == definable)
    }

    @Test func aCircledWordOffersToDefineItAndWaitsForTheTap() async throws {
        let hints = HintLog()
        let answer = MathReading(readable: true, kind: .question, latex: "osmosis", variable: nil, expression: nil, equation: nil,
                                 lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                 answer: MathReading.Answer(displayLines: ["water moving across a membrane"], values: [], expression: nil, matrix: nil))
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "osmosis", delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return answer } }
        _ = await harness.writeAndCircleAt("osmosis")
        #expect(harness.session.selectionAsk == .define)
        #expect(harness.session.pendingSelection != nil, "still a selection a finger can drag")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await hints.hints.isEmpty, "nothing asked until the tap")
        harness.session.askSelection()
        for _ in 0..<100 where await hints.hints.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await hints.hints == [.define])
    }
}
