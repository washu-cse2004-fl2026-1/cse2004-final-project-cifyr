import PencilKit
import Testing
@testable import Etch

// MathWritingSamples through the notebook's whole path against the writer's tunnel (ETCH_OLLAMA_URL, + _MODEL, _TOKEN),
// graded against the answer computed from each ground-truth LaTeX label. ETCH_BENCH_ONLY=<text> keeps samples whose id,
// category or label contains it.
@MainActor
struct MathHandwritingLiveTests {
    @Test(.enabled(if: LiveEnv.hasOllama), .timeLimit(.minutes(60)))
    func realHandwritingThroughTheTunnel() async throws {
        let environment = LiveEnv.environment
        let fixture = try #require(MathWritingSamples.fixture)
        let reader = try LiveEnv.ollamaReader()
        let model = reader.server.model
        let folder = FileManager.default.temporaryDirectory.appending(path: "etch-bench")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = environment["ETCH_BENCH_ONLY"]
        var right = 0, wrong: [String] = [], missed = 0, ungraded: [String] = []
        var reasons: [String: Int] = [:]
        var byCategory: [String: (right: Int, wrong: Int, miss: Int)] = [:]
        var tried = 0
        func miss(_ category: String, _ reason: String) {
            missed += 1
            reasons[reason, default: 0] += 1
            byCategory[category, default: (0, 0, 0)].miss += 1
        }
        for sample in fixture.samples where only == nil || [sample.id, sample.category, sample.label].contains(where: { $0.contains(only!) }) {
            tried += 1
            let name = "\(sample.id) [\(sample.category)] \(sample.label)"
            let (_, all) = MathWritingSamples.page(for: sample)
            let records = all.map(InkGestureSession.record(for:))
            guard let region = EqualsFixture.region(of: records) else {
                miss(sample.category, "no region found")
                print("ETCH-BENCH MISS  \(name): no region found before the =")
                continue
            }
            let outside = records.count - region.strokes.count
            let ids = Set(region.strokes.map(\.id))
            guard let picture = MathRegion.picture(of: all.filter { ids.contains(InkGestureSession.record(for: $0).id) }) else {
                miss(sample.category, "no picture")
                print("ETCH-BENCH MISS  \(name): no picture")
                continue
            }
            try picture.write(to: folder.appending(path: "\(sample.id).png"))
            let hint: MathHint = region.request == .solveFor ? .solveFor(variable: nil) : .equals
            let started = ContinuousClock.now
            _ = hint
            do {
                // Exactly the notebook's path, second look included unless ETCH_SECOND_LOOK=0.
                let result = await MathSolver.solve(
                    strokes: all.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                    region: region,
                    reader: { try await reader.read(image: $0, hint: $1) },
                    secondLook: environment["ETCH_SECOND_LOOK"] != "0",
                    transcribe: MathGrading.transcriber(environment)
                )
                let context = "\(name) (\(outside) outside the crop, \(ContinuousClock.now - started))"
                guard case .answer(let offered, let reading) = result else {
                    if case .noAnswer(let status, let reading) = result {
                        let reason = status ?? "quiet"
                        miss(sample.category, reading.map { "\($0.kind.rawValue) \(reason)" } ?? reason)
                        print("ETCH-BENCH MISS  \(context) read \(reading.map { $0.plainProblem ?? $0.latex } ?? "-") -> \(reason)")
                    }
                    continue
                }
                let read = reading.plainProblem ?? reading.latex
                switch MathWritingSamples.grade(offered, against: MathWritingSamples.expected(for: sample)) {
                case .right:
                    right += 1
                    byCategory[sample.category, default: (0, 0, 0)].right += 1
                    print("ETCH-BENCH RIGHT \(context) read \(read) -> \(offered.joined(separator: "; "))")
                case .wrong(let why):
                    wrong.append(sample.id)
                    byCategory[sample.category, default: (0, 0, 0)].wrong += 1
                    print("ETCH-BENCH WRONG \(context) read \(read) [\(reading.kind.rawValue)] -> \(offered.joined(separator: "; ")): \(why)")
                case .ungradable(let why):
                    ungraded.append(sample.id)
                    print("ETCH-BENCH UNGRADED \(context) read \(read) -> \(offered.joined(separator: "; ")): \(why)")
                }
            }
        }
        for (category, counts) in byCategory.sorted(by: { $0.key < $1.key }) {
            print("ETCH-BENCH category \(category): \(counts.right) right, \(counts.wrong) WRONG, \(counts.miss) miss")
        }
        for (reason, count) in reasons.sorted(by: { $0.value > $1.value }) { print("ETCH-BENCH miss reason x\(count): \(reason)") }
        print("ETCH-BENCH \(model): \(right) RIGHT, \(wrong.count) WRONG \(wrong), \(missed) MISS, \(ungraded.count) UNGRADED \(ungraded), of \(tried)")
        #expect(wrong.isEmpty, "answers offered that don't match the label's answer: \(wrong)")
    }
}
