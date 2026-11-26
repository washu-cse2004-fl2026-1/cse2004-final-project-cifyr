import PencilKit
import Testing
@testable import Etch

// From the iPad (2026-11-20): "Show work for things (STEM/math/science) that aren't easy. Accumulate understanding of
// who the user is, to know what needs explanation. A calc I student should be told if using power rule, a calc II
// doesn't care. Also look at what the user keeps/deletes."
struct LearnerProfileTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSkillIsOneSkillHoweverItsWritten() {
        #expect(LearnerProfile.name("  Chain   Rule ") == "chain rule")
        #expect(LearnerProfile.name("") == nil)
        #expect(LearnerProfile.name(String(repeating: "a", count: 41)) == nil)
        var profile = LearnerProfile()
        profile.saw(["Chain Rule", "chain rule"], at: day)
        #expect(profile.skills["chain rule"]?.seen == 1, "named twice in one problem counts once")
    }

    @Test func whatTheWriterKeepsAndErasesSaysWhatTheyKnow() {
        var profile = LearnerProfile()
        profile.saw(["power rule"], at: day)
        #expect(profile.standing("power rule") == .met)
        profile.explained(["power rule"], at: day)
        #expect(profile.standing("power rule") == .learning, "shown, and nothing said either way")
        profile.kept(["power rule"], at: day)
        #expect(profile.standing("power rule") == .learning)
        profile.erased(["power rule"], at: day)
        #expect(profile.standing("power rule") == .knows, "erased as often as kept")
        #expect(profile.standing("chain rule") == nil)
    }

    @Test func everyDevicesPartAddsUp() {
        var a = LearnerProfile(), b = LearnerProfile()
        a.saw(["u-substitution"], at: day)
        b.saw(["u-substitution"], at: day.addingTimeInterval(60))
        b.erased(["u-substitution"], at: day.addingTimeInterval(60))
        let merged = LearnerProfile.merged([a, b])
        #expect(merged.skills["u-substitution"]?.seen == 2)
        #expect(merged.skills["u-substitution"]?.lastSeen == day.addingTimeInterval(60))
        #expect(merged.standing("u-substitution") == .knows)
    }

    @Test func theNoteTellsTheReaderWhatToNameAndWhatToSkip() {
        #expect(LearnerProfile().note.contains("first-year college student"))
        var profile = LearnerProfile()
        profile.erased(["power rule"], at: day)
        profile.kept(["integration by parts"], at: day)
        profile.saw(["factoring"], at: day)
        let note = profile.note
        #expect(note.contains("Knows well, so don't name it: power rule."))
        #expect(note.contains("Still learning, so name it at each step: integration by parts."))
        #expect(note.contains("Has met in problems: factoring."))
    }

    @Test func theLeastRecentSkillsGoPastTheCap() {
        var profile = LearnerProfile()
        for index in 0..<(LearnerProfile.skillLimit + 5) {
            profile.saw(["skill \(index)"], at: day.addingTimeInterval(Double(index)))
        }
        #expect(profile.skills.count == LearnerProfile.skillLimit)
        #expect(profile.skills["skill 0"] == nil)
        #expect(profile.skills["skill \(LearnerProfile.skillLimit + 4)"] != nil)
    }
}

struct LearnerStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("learner-tests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func whatsLearnedIsThereAfterARelaunch() {
        let folder = directory()
        let first = LearnerStore(directory: folder)
        first.saw(["chain rule"])
        first.erased(["chain rule"])
        first.flush()
        let again = LearnerStore(directory: folder)
        #expect(again.device == first.device, "the same device after a relaunch")
        #expect(again.profile.standing("chain rule") == .knows)
    }

    // A change writes only this device's own file; another device's part writes only theirs, and both come back.
    @Test func aChangeWritesOnlyTheFileItChanged() throws {
        let folder = directory()
        let store = LearnerStore(directory: folder)
        store.saw(["limits"])
        store.flush()
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("self.json").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("others.json").path), "nothing from other devices yet")
        let other = LearnerStore(directory: nil)
        other.kept(["vectors"])
        store.absorb(try #require(other.ownData()), from: "learner/OTHER.json")
        store.flush()
        let again = LearnerStore(directory: folder)
        #expect(again.profile.skills["limits"] != nil && again.profile.skills["vectors"] != nil)
    }

    @Test func otherDevicesFilesAreTakenAndThisOnesIsnt() throws {
        let store = LearnerStore(directory: nil)
        let other = LearnerStore(directory: nil)
        other.kept(["stoichiometry"])
        let data = try #require(other.ownData(), "as the other iPad sends it")
        #expect(store.otherDevice(at: "learner/ABC.json") == "ABC")
        #expect(store.otherDevice(at: store.ownPath) == nil)
        #expect(store.otherDevice(at: "notebooks/x/notebook.json") == nil)
        store.absorb(data, from: store.ownPath)
        #expect(store.profile.skills.isEmpty, "never this device's own file back")
        store.absorb(data, from: "learner/ABC.json")
        #expect(store.profile.standing("stoichiometry") == .learning)
        store.absorb(Data("not json".utf8), from: "learner/DEF.json")
        #expect(store.profile.skills.count == 1, "an unreadable file is ignored")
    }

    // Found in review: a learner file that didn't decode loaded as empty and the next change wrote over it.
    @Test func anUnreadableFileIsSetAsideNotWrittenOver() throws {
        let folder = directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ damaged".utf8).write(to: folder.appendingPathComponent("self.json"))
        let store = LearnerStore(directory: folder)
        store.saw(["factoring"])
        store.flush()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let aside = try #require(names.first { $0.hasPrefix("self.unreadable-") }, "\(names)")
        #expect(try Data(contentsOf: folder.appendingPathComponent(aside)) == Data("{ damaged".utf8))
        #expect(LearnerStore(directory: folder).profile.skills["factoring"]?.seen == 1, "the fresh profile saves as usual")
    }

    @Test func theSameProfileIsTheSameBytes() {
        let store = LearnerStore(directory: nil)
        store.saw(["factoring"])
        #expect(store.ownData() == store.ownData(), "an unchanged profile isn't pushed again")
    }
}

struct LearnerSyncTests {
    private func device(_ name: String, _ remote: MemoryRemote, learner: LearnerStore) -> SyncEngine {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("learner-sync-\(UUID().uuidString)/state.json")
        return SyncEngine(local: MemoryLocal(LibrarySnapshot()), remote: remote, stateStore: SyncStateStore(url: state), deviceName: name, learner: learner)
    }

    @Test func whatOneIPadLearnsTheOtherKnows() async throws {
        let remote = MemoryRemote()
        let first = LearnerStore(directory: nil), second = LearnerStore(directory: nil)
        let a = device("A", remote, learner: first), b = device("B", remote, learner: second)
        first.erased(["power rule"])
        try await a.run(safePoint: true)
        #expect(await remote.data(first.ownPath) != nil)
        try await b.run(safePoint: true)
        #expect(second.profile.standing("power rule") == .knows)
        second.kept(["integration by parts"])
        try await b.run(safePoint: true)
        try await a.run(safePoint: true)
        #expect(first.profile.standing("integration by parts") == .learning)
        #expect(first.profile.standing("power rule") == .knows, "its own part stays its own")
    }

    @Test func nothingMovesWhenNothingWasLearned() async throws {
        let remote = MemoryRemote()
        let store = LearnerStore(directory: nil)
        let a = device("A", remote, learner: store)
        store.saw(["factoring"])
        try await a.run(safePoint: true)
        try await a.run(safePoint: true)
        #expect(await remote.writes.filter { $0.hasPrefix("learner/") }.count == 1)
        await remote.put(Data("{}".utf8), at: "learner/OTHER.json")
        try await a.run(safePoint: true)
        try await a.run(safePoint: true)
        #expect(await remote.reads.filter { $0 == "learner/OTHER.json" }.count == 1, "another device's file is read once per change")
    }
}

struct MathWorkLayoutTests {
    private let steps = [
        MathReading.Step(math: "d/dx x^3 = 3x^(3-1)", why: "power rule"),
        MathReading.Step(math: "= 3x^2", why: ""),
    ]
    private let problem = CGRect(x: 100, y: 300, width: 120, height: 30)
    private let answer = CGRect(x: 240, y: 300, width: 60, height: 30)

    @Test func stepsGoUnderTheProblemFromItsLeftEdge() throws {
        let work = try #require(MathWorkLayout.layout(steps: steps, skills: ["Power Rule"], problem: problem, answer: answer,
                                                      xHeight: 14, hand: nil, avoiding: []))
        #expect(work.lines.count == 2)
        #expect(work.frame.minY > problem.maxY, "below the problem")
        #expect(abs(work.lines[0].mathOrigin.x - problem.minX) < 14)
        #expect(work.lines[1].mathOrigin.y > work.lines[0].mathOrigin.y, "one step per line, down the page")
        let note = try #require(work.lines[0].whyOrigin)
        #expect(note.x > work.lines.map(\.mathOrigin.x).max()!, "the rule stands right of the math")
        #expect(work.lines[1].whyOrigin == nil, "no reason, no note")
        #expect(work.lines[0].skills == ["power rule"], "the note names the skill, so erasing it says the writer knows it")
        #expect(work.noteXHeight < work.xHeight)
    }

    @Test func stepsStandBesideTheAnswerWhenTheSpaceUnderneathHasInk() throws {
        let below = CGRect(x: 90, y: 345, width: 200, height: 40)
        let work = try #require(MathWorkLayout.layout(steps: steps, skills: [], problem: problem, answer: answer,
                                                      xHeight: 14, hand: nil, avoiding: [below]))
        #expect(work.frame.minX > answer.maxX)
        #expect(!work.frame.intersects(below))
    }

    // Steps Gemini sent on 2026-11-20, as they'd be written by hand.
    @Test(arguments: [
        ("= 3(x^2 + 1)^2 * diff(x^2 + 1)", "= 3(x^2 + 1)^2 * d/dx(x^2 + 1)"),
        ("= x*e^x - \\int e^x dx", "= x*e^x - ∫ e^x dx"),
        ("= x*e^x - int(e^x, x)", "= x*e^x - ∫ e^x dx"),
        ("= int(x^2, x, 0, 3)", "= ∫(0→3) x^2 dx"),
        ("= 3x = 15", "3x = 15"),
        ("u = 2x, du = 2 dx", "u = 2x, du = 2 dx"),
        ("= print(x)", "= print(x)"),
        ("= lim_{x to 0} frac{cos(x)}{1}", "= lim x→0 (cos(x))/(1)"),
        ("= lim_{x \\to 0} \\frac{1}{x}", "= lim x→0 (1)/(x)"),
        ("= [x^3]_0^2", "= [x^3] from 0 to 2"),
        ("= [x^3]_{0}^{2}", "= [x^3] from 0 to 2"),
        ("= ∫ cos(u)   du", "= ∫ cos(u) du"),
        ("x_1 + x_{2}", "x1 + x2"),
        // Found in review: nested braces, \sqrt and \infty were written as literal letters.
        ("= \\frac{e^{2x}}{2} + C", "= (e^{2x})/(2) + C"),
        ("= \\sqrt{x^2+1}", "= sqrt(x^2+1)"),
        ("= \\frac{\\sqrt{x}}{2}", "= (sqrt(x))/(2)"),
        ("= \\lim_{x\\to\\infty} \\frac{1}{x}", "= lim x→∞ (1)/(x)"),
        ("= \\dfrac{1}{\\frac{1}{x}}", "= (1)/((1)/(x))"),
    ])
    func stepsAreWrittenAsOnPaper(raw: String, written: String) {
        #expect(MathWorkLayout.handwritten(raw) == written)
    }

    @Test func stepsStayOnTheSheet() throws {
        let page = CGRect(x: 0, y: 0, width: 1536, height: 400)
        let work = try #require(MathWorkLayout.layout(steps: steps, skills: [], problem: problem, answer: answer, xHeight: 14,
                                                      hand: nil, avoiding: [], page: page))
        #expect(page.contains(work.frame), "past the foot they could neither be seen nor written")
        #expect(work.frame.minX > answer.maxX, "beside the answer, as the space under it is off the sheet")
        let endless = try #require(MathWorkLayout.layout(steps: steps, skills: [], problem: problem, answer: answer, xHeight: 14,
                                                         hand: nil, avoiding: [], page: nil))
        #expect(endless.frame.minY > problem.maxY, "a canvas has no foot")
    }

    @Test func emptyStepsAreNoWork() {
        #expect(MathWorkLayout.layout(steps: [MathReading.Step(math: " ", why: "x")], skills: [], problem: problem, answer: answer,
                                      xHeight: 14, hand: nil, avoiding: []) == nil)
    }

    @Test func writtenStepsMatchTheirPreview() {
        guard let work = MathWorkLayout.layout(steps: steps, skills: [], problem: problem, answer: answer, xHeight: 14, hand: nil, avoiding: []) else {
            Issue.record("no layout")
            return
        }
        let ink = PKInk(.pen, color: .black)
        let written = work.strokes(ink: ink, noteInk: PKInk(.pen, color: .gray), width: 3, hand: nil)
        #expect(written.map(\.line) == [0, 1])
        let strokes = written.flatMap(\.strokes)
        #expect(strokes.count == work.paths(hand: nil).count)
    }
}

struct LearnerPromptTests {
    @Test func theSchemaAsksForStepsAndSkills() throws {
        let schema = String(decoding: ClaudeMathSchema.reading.serialized(), as: UTF8.self)
        #expect(schema.contains("\"work\""))
        #expect(schema.contains("\"skills\""))
        #expect(schema.contains("\"question\""))
        let compact = String(decoding: ClaudeMathSchema.compactReading.serialized(), as: UTF8.self)
        #expect(compact.contains("\"required\":[\"readable\",\"kind\",\"latex\"]"), "Ollama isn't made to write them")
    }

    @Test func theLearnerNoteGoesWithTheRequestNotTheSystemPrompt() {
        let request = ClaudeMathPrompt.request(for: .equals, learner: "Knows well, so don't name it: power rule.")
        #expect(request.hasSuffix("Learner note: Knows well, so don't name it: power rule."))
        #expect(ClaudeMathPrompt.request(for: .equals, learner: nil) == ClaudeMathPrompt.request(for: .equals))
        #expect(!ClaudeMathPrompt.system.contains("Knows well"), "the system prompt stays the same for the cache")
        let body = String(decoding: GeminiMathReader.requestBody(image: Data([1]), hint: .equals, model: "m", learner: "Still learning: u-substitution").serialized(), as: UTF8.self)
        #expect(body.contains("Learner note: Still learning: u-substitution"))
        #expect(ClaudeMathPrompt.request(for: .question).contains("kind is question"))
    }

    @Test func aReplyWithStepsSkillsAndAQuestionDecodes() throws {
        let json = """
        {"readable": true, "kind": "derivative", "latex": "x^3", "variable": "x", "expression": "x^3",
         "answer": {"work": [{"math": "3x^(3-1)", "why": "power rule"}, {"math": "= 3x^2", "why": ""}],
                    "display_lines": ["3x^2"], "values": [], "expression": "3*x^2", "matrix": null},
         "skills": ["power rule"]}
        """
        let reading = try JSONDecoder().decode(MathReading.self, from: Data(json.utf8))
        #expect(reading.answer?.work?.count == 2)
        #expect(reading.answer?.work?.first?.why == "power rule")
        #expect(reading.skills == ["power rule"])
        #expect(reading.recomputingOnDevice().answer?.work?.count == 2, "steps survive the device rewriting the answer")
        let question = try JSONDecoder().decode(MathReading.self, from: Data("""
        {"readable": true, "kind": "question", "latex": "half-life of C-14?", "answer": {"display_lines": ["5,730 years"]}}
        """.utf8))
        #expect(question.kind == .question)
        #expect(question.skills == nil)
    }

    // Found live: Gemini sent steps and skills, and normalizingLatex rebuilt the reading without them.
    @Test func geminisStepsAndSkillsReachTheSolver() throws {
        let reading = #"{"readable": true, "kind": "derivative", "latex": "\\frac{d}{dx} (x^2 + 1)^3", "variable": "x", "variables": null, "expression": "(x^2 + 1)^3", "equation": null, "equations": null, "lower": null, "upper": null, "matrix_operation": null, "matrices": null, "answer": {"work": [{"math": "= 3(x^2 + 1)^2 * 2x", "why": "chain rule"}, {"math": "= 6x(x^2 + 1)^2", "why": ""}], "display_lines": ["6x(x^2 + 1)^2"], "values": [], "expression": "6*x*(x^2 + 1)^2", "matrix": null}, "skills": ["chain rule", "power rule"]}"#
        let envelope: [String: Any] = ["candidates": [["content": ["parts": [["text": reading]]], "finishReason": "STOP"]]]
        let decoded = try GeminiMathReader.decodeReading(from: JSONSerialization.data(withJSONObject: envelope))
        #expect(decoded.answer?.work?.map(\.why) == ["chain rule", ""])
        #expect(decoded.skills == ["chain rule", "power rule"])
        #expect(OllamaMathReader.splittingLetterProducts(decoded).answer?.work?.count == 2)
    }

    @Test func circledWordsThatAskSomethingAreQuestions() {
        #expect(InkGestureSession.isQuestion("half-life of C-14?"))
        #expect(InkGestureSession.isQuestion("what does ATP stand for"))
        #expect(InkGestureSession.isQuestion("Explain osmosis"))
        #expect(!InkGestureSession.isQuestion("do laundry"))
        #expect(!InkGestureSession.isQuestion("biology"))
        #expect(!InkGestureSession.isQuestion("?"))
    }
}

// The whole path with a stand-in reader: the steps show with the answer, are written with it, and what the writer
// does with them is learned.
@MainActor
struct LearnerSessionTests {
    private nonisolated static func derivative(work: [MathReading.Step]?, skills: [String]) -> MathReading {
        MathReading(readable: true, kind: .derivative, latex: "x^3", variable: "x", expression: "x^3", equation: nil, lower: nil,
                    upper: nil, matrixOperation: nil, matrices: nil,
                    answer: MathReading.Answer(displayLines: ["3x^2"], values: [], expression: "3*x^2", matrix: nil, work: work),
                    skills: skills)
    }

    private nonisolated static let steps = [MathReading.Step(math: "3x^(3-1)", why: "power rule"), MathReading.Step(math: "= 3x^2", why: "")]

    private func harness(_ reading: MathReading, learner: LearnerStore, recognized: String = "x3") -> GestureHarness {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: recognized, delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, _ in reading } }
        harness.session.environment.learner = learner
        return harness
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // Writes "x3=" and asks for the answer, with Explain unless `explains` is false; returns the problem's strokes.
    private func answerAndWrite(_ harness: GestureHarness, explains: Bool = true) async -> [PKStroke] {
        let problem = InkGestureSynthesizer.handwriting("x3=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(problem)
        await harness.askForAnswer(explains: explains)
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        return problem
    }

    @Test func stepsShowWithTheAnswerAndAreWrittenWithIt() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        let problem = await answerAndWrite(harness)
        let proposal = try #require(harness.session.proposal)
        let work = try #require(proposal.mathWork, "Explain shows the steps with the answer")
        #expect(proposal.label.hasSuffix("tap to write with steps"))
        #expect(learner.profile.skills["power rule"]?.seen == 1, "the problem's skill is noted when it's read")
        let answerOnly = MathAnswerWriter.paths(lines: ["3x^2"], origin: .zero, xHeight: 10).count
        #expect(proposal.ghost.count > answerOnly, "the steps show faintly too")

        await harness.tapProposal()
        let written = harness.drawing.strokes.dropFirst(problem.count)
        let below = written.filter { $0.renderBounds.minY > problem.renderBounds.maxY }
        #expect(!below.isEmpty, "the steps are written under the problem")
        #expect(abs(PKDrawing(strokes: Array(below)).bounds.minY - work.frame.minY) < 12, "where they were shown")
        #expect(learner.profile.skills["power rule"]?.explained == 1)
        #expect(harness.session.learnerWatch.count == 1)
    }

    @Test func erasingTheStepsTeachesThatTheWriterKnowsTheRule() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        let problem = await answerAndWrite(harness)
        let work = try #require(harness.session.proposal?.mathWork)
        await harness.tapProposal()
        // Moving the steps gives their strokes new IDs; that isn't erasing them.
        let moved = harness.drawing.strokes.map { stroke in
            stroke.renderBounds.minY > work.frame.minY - 4
                ? PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform.translatedBy(x: 30, y: 0), mask: stroke.mask)
                : stroke
        }
        harness.drawing = PKDrawing(strokes: moved)
        harness.session.reviewLearnerWork()
        #expect(learner.profile.standing("power rule") == .learning, "moved, not erased")
        harness.drawing = PKDrawing(strokes: harness.drawing.strokes.filter { $0.renderBounds.minY <= problem.renderBounds.maxY + 8 })
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 600, y: 900))])
        #expect(learner.profile.standing("power rule") == .knows, "erased soon after: the writer didn't need it")
        #expect(harness.session.learnerWatch.isEmpty)
    }

    // Found in review: steps lifted off the page by a drag still under way were counted as erased.
    @Test func stepsBeingDraggedArentErased() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        let problem = await answerAndWrite(harness)
        await harness.tapProposal()
        let steps = harness.drawing.strokes.dropFirst(problem.count)
        harness.session.selection = InkGestureSelection(pageID: harness.pageID, strokeIDs: Set(steps.map(\.id)),
                                                        bounds: PKDrawing(strokes: Array(steps)).bounds)
        harness.session.moveSelection(by: CGPoint(x: 40, y: 0), finished: false)
        #expect(harness.drawing.strokes.count == problem.count, "the steps are off the page while they're dragged")
        harness.session.reviewLearnerWork()
        #expect(learner.profile.standing("power rule") == .learning, "dragged, not erased")
        #expect(harness.session.learnerWatch.count == 1)
    }

    @Test func undoingTheAnswerTeachesNothing() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        let problem = await answerAndWrite(harness)
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count > problem.count)
        harness.history.undo()
        #expect(harness.drawing.strokes.count == problem.count, "the answer and its steps are one undo step")
        harness.session.reviewLearnerWork()
        #expect(learner.profile.standing("power rule") == .learning, "taking back the answer isn't saying the rule is known")
        #expect(harness.session.learnerWatch.isEmpty)
    }

    @Test func aCircledQuestionWithNoReaderIsJustSelected() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "half-life of C-14?", delay: .milliseconds(5)))
        let proposal = await harness.writeAndCircle("halflife")
        if case .selection = proposal?.proposal.kind {} else { Issue.record("expected a selection, got \(String(describing: proposal?.proposal.kind))") }
        #expect(proposal?.label == "Tap to select")
    }

    @Test func stepsLeftOnThePageAreKept() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        _ = await answerAndWrite(harness)
        await harness.tapProposal()
        harness.now += 60
        harness.session.reviewLearnerWork()
        #expect(learner.profile.skills["power rule"]?.kept == 0, "too soon to say")
        harness.now += InkGestureSession.workKeptAfter
        harness.session.reviewLearnerWork()
        #expect(learner.profile.skills["power rule"]?.kept == 1)
        #expect(harness.session.learnerWatch.isEmpty)
    }

    // Asked on the iPad (2026-11-23): steps only when they're asked for. A tap solves; sliding up onto Explain explains.
    @Test func aPlainSolveGetsNoSteps() async throws {
        let learner = LearnerStore(directory: nil)
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        let problem = await answerAndWrite(harness, explains: false)
        #expect(harness.session.proposal?.mathStage == .ready)
        #expect(harness.session.proposal?.mathWork == nil, "even when the reader sent some")
        #expect(harness.session.proposal?.label.hasSuffix("tap to write") == true)
        await harness.tapProposal()
        let written = harness.drawing.strokes.dropFirst(problem.count)
        #expect(!written.contains { $0.renderBounds.minY > problem.renderBounds.maxY + 8 }, "nothing under the problem")
        #expect(harness.session.learnerWatch.isEmpty)
    }

    @Test func explainShowsStepsEvenForRulesTheWriterKnows() async throws {
        let learner = LearnerStore(directory: nil)
        learner.erased(["power rule"])
        let harness = harness(Self.derivative(work: Self.steps, skills: ["power rule"]), learner: learner)
        _ = await answerAndWrite(harness)
        #expect(harness.session.proposal?.mathWork != nil, "the writer asked to see them")
        #expect(harness.session.proposal?.label.hasSuffix("tap to write with steps") == true)
    }

    // Explain goes to the reader asked for steps; a plain Solve to the one asked for the answer alone.
    @Test func explainAsksTheReaderForSteps() async throws {
        let plain = HintLog(), explaining = HintLog()
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "x3", delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, hint in await plain.add(hint); return Self.derivative(work: nil, skills: ["power rule"]) } }
        harness.session.environment.explainingMathReader = {
            { _, hint in await explaining.add(hint); return Self.derivative(work: Self.steps, skills: ["power rule"]) }
        }
        harness.session.environment.learner = LearnerStore(directory: nil)
        _ = await answerAndWrite(harness)
        #expect(await plain.hints.isEmpty)
        #expect(await explaining.hints == [.equals])
        #expect(harness.session.proposal?.mathWork != nil)
    }

    // The writer's own Ollama reads ahead without steps; Explain then reads again for them.
    @Test func explainAfterAReadAheadReadsAgainForTheSteps() async throws {
        let plain = HintLog(), explaining = HintLog()
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "x3", delay: .milliseconds(5)))
        harness.session.remoteMathPause = .zero
        harness.session.environment.prefetchesMath = { true }
        harness.session.environment.mathReader = { { _, hint in await plain.add(hint); return Self.derivative(work: nil, skills: []) } }
        harness.session.environment.explainingMathReader = {
            { _, hint in await explaining.add(hint); return Self.derivative(work: Self.steps, skills: []) }
        }
        let problem = InkGestureSynthesizer.handwriting("x3=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(problem)
        await waitUntil { harness.session.hasMathOutcome }
        #expect(await plain.hints == [.equals], "read ahead of the tap")
        await harness.session.confirmProposal(explains: true)
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        #expect(await explaining.hints == [.equals])
        #expect(harness.session.proposal?.mathWork != nil)
    }

    @Test func theNotesAskForTheAnswerAloneOrTheSteps() {
        #expect(ClaudeMathPrompt.answerOnlyNote.contains("work is null"))
        #expect(ClaudeMathPrompt.explainNote.contains("give work"))
        let body = String(decoding: OllamaMathReader.requestBody(image: Data([1]), hint: .equals, model: "m", learner: ClaudeMathPrompt.answerOnlyNote).serialized(),
                          as: UTF8.self)
        #expect(body.contains("work is null"), "the local reader is told too")
    }

    @Test func aCircledQuestionIsAnsweredUnderIt() async throws {
        let learner = LearnerStore(directory: nil)
        let answer = MathReading(readable: true, kind: .question, latex: "half-life of C-14?", variable: nil, expression: nil,
                                 equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                 answer: MathReading.Answer(displayLines: ["5,730 years"], values: [], expression: nil, matrix: nil))
        let hints = HintLog()
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "half-life of C-14?", delay: .milliseconds(5)))
        harness.session.environment.mathReader = { { _, hint in await hints.add(hint); return answer } }
        harness.session.environment.learner = learner
        let question = InkGestureSynthesizer.handwriting("halflife", origin: CGPoint(x: 120, y: 200))
        harness.pencil(question)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: question.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.selectionAsk == .answer, "circled, it waits to be asked")
        #expect(await hints.hints.isEmpty)
        harness.session.askSelection()
        await waitUntil { harness.session.proposal?.mathStage == .ready }
        guard let proposal = harness.session.proposal, case .writeAnswer(let lines, _, _) = proposal.proposal.kind else {
            Issue.record("no answer offered for the circled question")
            return
        }
        #expect(lines == ["5,730 years"], "the reader's answer, unmarked")
        #expect(await hints.hints == [.question])
        let ghost = proposal.ghost.joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        #expect(ghost.minY > question.renderBounds.maxY, "the answer reads as a reply, under the question")
        #expect(!harness.drawing.strokes.contains { $0.renderBounds.width > question.renderBounds.width }, "the loop is used up")
    }

    @Test func aQuestionReadingIsShownAsTheReaderGaveIt() async {
        let reading = MathReading(readable: true, kind: .question, latex: "capital of France", variable: nil, expression: nil,
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: MathReading.Answer(displayLines: ["Paris"], values: [], expression: nil, matrix: nil))
        let strokes = InkGestureSynthesizer.handwriting("abc", origin: CGPoint(x: 100, y: 300))
        let records = strokes.map(InkGestureSession.record(for:))
        let region = MathRegion.Region(request: .question, strokes: records, problem: records)
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: true,
                                            transcribe: { _ in "capital of France" })
        guard case .answer(let lines, _) = result else {
            Issue.record("no answer")
            return
        }
        #expect(lines == ["Paris"], "no \"?\": the writer chose to see the reader's word answers as given")
    }
}

private actor HintLog {
    var hints: [MathHint] = []
    func add(_ hint: MathHint) { hints.append(hint) }
}
