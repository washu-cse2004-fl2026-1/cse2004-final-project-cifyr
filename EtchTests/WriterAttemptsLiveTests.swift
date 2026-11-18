import PencilKit
import Testing
@testable import Etch

// The writer's own "=" attempts from their iPad, cut from their pages as they stood when the "=" was offered, through
// the notebook's whole path against Ollama (skipped unless ETCH_OLLAMA_URL is set) and graded against the answer read
// off the picture by hand. Harder than the synthesized suite: real strokes, real zoom, the writer's ink and pen width.
@MainActor
struct WriterAttemptsLiveTests {
    struct Attempt: Codable {
        let name: String
        let page: String
        let x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
        // Seconds since 2001, a moment after the "=" was offered: strokes written later aren't part of the attempt.
        let time: TimeInterval
        // As MathLiveSuiteTests grades them; empty means the writing can't be read with certainty and nothing should
        // be offered. Absent means not labeled yet.
        var expected: [String]?
        var problem: String?
    }

    // Hand-run (ETCH_ATTEMPT_PAGES=<dir with the pages and attempts.json>, ETCH_ATTEMPT_OUT=<dir>): cuts each attempt
    // from its page into a .drawing and a PNG to label.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_ATTEMPT_PAGES"] != nil))
    func cutAttemptsFromPages() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: environment["ETCH_ATTEMPT_PAGES"]!)
        let out = URL(fileURLWithPath: environment["ETCH_ATTEMPT_OUT"]!)
        let attempts = try JSONDecoder().decode([Attempt].self, from: Data(contentsOf: folder.appending(path: "attempts.json")))
        for attempt in attempts {
            guard let page = try? PKDrawing(data: Data(contentsOf: folder.appending(path: "\(attempt.page).drawing"))) else {
                print("ATTEMPT \(attempt.name): page \(attempt.page) missing"); continue
            }
            let strokes = Self.cut(attempt, from: page)
            try PKDrawing(strokes: strokes).dataRepresentation().write(to: out.appending(path: "\(attempt.name).drawing"))
            if let png = MathRegion.picture(of: strokes) { try png.write(to: out.appending(path: "\(attempt.name).png")) }
            print("ATTEMPT \(attempt.name): \(strokes.count) strokes")
        }
    }

    static func cut(_ attempt: Attempt, from page: PKDrawing) -> [PKStroke] {
        let area = CGRect(x: attempt.x, y: attempt.y, width: attempt.w, height: attempt.h).insetBy(dx: -8, dy: -8)
        let asked = Date(timeIntervalSinceReferenceDate: attempt.time)
        return page.strokes
            .filter { area.contains(CGPoint(x: $0.renderBounds.midX, y: $0.renderBounds.midY)) && $0.path.creationDate <= asked }
            .sorted { $0.path.creationDate < $1.path.creationDate }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_OLLAMA_URL"] != nil), .timeLimit(.minutes(60)))
    func writerAttemptsThroughTheReader() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = try #require(MathEngine.normalizedURL(environment["ETCH_OLLAMA_URL"] ?? "") ?? URL(string: environment["ETCH_OLLAMA_URL"] ?? ""))
        let model = environment["ETCH_OLLAMA_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? OllamaMathReader.defaultModel
        let reader = OllamaMathReader(server: .init(baseURL: url, model: model, token: environment["ETCH_OLLAMA_TOKEN"]))
        let bundle = Bundle(for: AttemptFixtureMarker.self)
        let list = try #require(bundle.url(forResource: "ipad-attempts", withExtension: "json"))
        let attempts = try JSONDecoder().decode([Attempt].self, from: Data(contentsOf: list)).filter { $0.expected != nil }
        let only = environment["ETCH_LIVE_ONLY"]
        var right = 0, wrong: [String] = [], refused: [String] = [], unsure: [String] = []
        for attempt in attempts where only.map({ $0.split(separator: "|").contains { attempt.name.contains($0) } }) ?? true {
            let expected = attempt.expected ?? []
            let file = try #require(bundle.url(forResource: "ipad-\(attempt.name)", withExtension: "drawing"))
            let strokes = try PKDrawing(data: Data(contentsOf: file)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
            let records = strokes.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            guard let region = MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) },
                                                 equalsStrokes: equals, in: Array(records.dropLast(2))) else {
                refused.append(attempt.name)
                print("ETCH-ATTEMPT MISS  \(attempt.name) \(attempt.problem ?? ""): no region before the =")
                continue
            }
            let ids = Set(region.strokes.map { $0.id })
            let started = ContinuousClock.now
            let result = await MathSolver.solve(
                strokes: strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                region: region,
                reader: { try await reader.read(image: $0, hint: $1) },
                secondLook: environment["ETCH_SECOND_LOOK"] != "0",
                transcribe: MathLiveSuiteTests.transcriber(environment)
            )
            let took = ContinuousClock.now - started
            switch result {
            case .answer(let offered, let reading):
                let read = reading.plainProblem ?? reading.latex
                let marked = offered.last?.hasSuffix(" ?") == true
                let plain = marked ? Array(offered.dropLast()) + [String(offered.last!.dropLast(2))] : offered
                if !expected.isEmpty, MathLiveSuiteTests.grade(plain, against: expected) {
                    if marked { unsure.append(attempt.name) } else { right += 1 }
                    print("ETCH-ATTEMPT \(marked ? "RIGHT?" : "RIGHT ") \(attempt.name) \(attempt.problem ?? "") read \(read) -> \(offered.joined(separator: "; ")) in \(took)")
                } else if marked {
                    unsure.append(attempt.name)
                    print("ETCH-ATTEMPT WRONG? \(attempt.name) \(attempt.problem ?? "") read \(read) -> \(offered.joined(separator: "; ")) for \(expected) in \(took)")
                } else {
                    wrong.append(attempt.name)
                    print("ETCH-ATTEMPT WRONG  \(attempt.name) \(attempt.problem ?? "") read \(read) -> \(offered.joined(separator: "; ")) for \(expected) in \(took)")
                }
            case .noAnswer(let status, let reading):
                refused.append(attempt.name)
                print("ETCH-ATTEMPT MISS  \(attempt.name) \(attempt.problem ?? "") read \(reading.map { $0.plainProblem ?? $0.latex } ?? "-") -> \(status ?? "quiet") in \(took)")
            }
        }
        print("ETCH-ATTEMPT \(model): \(right) right, \(unsure.count) marked ? \(unsure), \(wrong.count) WRONG \(wrong), \(refused.count) refused \(refused)")
        #expect(wrong.isEmpty, "unmarked answers that don't match the writing: \(wrong)")
    }
}

private final class AttemptFixtureMarker {}
