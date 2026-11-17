import Foundation
import OSLog
import PencilKit

private let solverLog = Logger(subsystem: "com.cadenwarren.etch", category: "math-solver")

// Reads the strokes of a problem with a remote reader and decides what, if anything, may be offered: the device works
// out what it can, MathVerifier checks the rest, and with a second look two readings of different renderings must reach
// the same answer. The notebook and the live tests both run this, so the tests measure what the writer sees. Runs off
// the main actor: checking a nested integral can take a while.
enum MathSolver {
    typealias Reader = @Sendable (Data, MathHint) async throws -> MathReading
    // A trace event and its fields, for the gesture trace.
    typealias Note = @Sendable (String, [String: String]) -> Void

    enum Result: Sendable {
        case answer(lines: [String], reading: MathReading)
        // nil status: nothing worth telling the writer (prose before an "=", a cancelled read).
        case noAnswer(status: String?, reading: MathReading?)
    }

    static func solve(
        strokes: [PKStroke],
        region: MathRegion.Region,
        reader: Reader,
        secondLook: Bool,
        note: Note = { _, _ in }
    ) async -> Result {
        guard let picture = await MathRegion.picture(of: strokes) else {
            solverLog.error("Couldn't draw \(strokes.count) strokes of math as a PNG")
            return .noAnswer(status: "Couldn't read that", reading: nil)
        }
        let hint: MathHint = region.request == .solveFor ? .solveFor(variable: nil) : .equals
        let first = await readAndCheck(picture, hint: hint, region: region, reader: reader, note: note)
        guard case .answer(let lines, _) = first, secondLook else { return first }
        // A small model can misread a symbol and the device then answers that other problem faithfully. A second look
        // at a slightly different rendering has to reach the same answer; a third settles a second look that failed.
        guard let second = await MathRegion.picture(of: strokes, margin: 44, longestSide: 1000) else { return first }
        for attempt in 2...3 {
            switch await readAndCheck(second, hint: hint, region: region, reader: reader, note: note) {
            case .answer(let other, _):
                if MathEquivalence.same(lines, other) {
                    solverLog.info("Look \(attempt) agrees: \(other.joined(separator: " | "), privacy: .public)")
                    return first
                }
                solverLog.notice("Two readings disagree: \(lines.joined(separator: " | "), privacy: .public) vs \(other.joined(separator: " | "), privacy: .public)")
                note("math-disagree", ["first": lines.joined(separator: " | "), "second": other.joined(separator: " | ")])
                return .noAnswer(status: "Not sure I read that right", reading: nil)
            case .noAnswer:
                solverLog.info("Look \(attempt) gave no answer\(attempt == 2 ? "; one more look" : "")")
            }
        }
        return .noAnswer(status: "Not sure I read that right", reading: nil)
    }

    static func readAndCheck(_ picture: Data, hint: MathHint, region: MathRegion.Region, reader: Reader, note: Note) async -> Result {
        solverLog.info("Sending a \(picture.count)-byte PNG to the reader as \(String(describing: hint), privacy: .public)")
        note("math-remote", ["bytes": "\(picture.count)", "hint": String(describing: hint)])
        let reading: MathReading
        do {
            reading = try await reader(picture, hint)
        } catch is CancellationError {
            solverLog.debug("Math read cancelled")
            return .noAnswer(status: nil, reading: nil)
        } catch let error as ClaudeMathError {
            solverLog.error("Claude couldn't read the math: \(error.localizedDescription, privacy: .public)")
            note("math-remote", ["error": String(describing: error)])
            return .noAnswer(status: status(for: error), reading: nil)
        } catch let error as OllamaMathError {
            solverLog.error("Ollama couldn't read the math: \(error.localizedDescription, privacy: .public)")
            note("math-remote", ["error": String(describing: error)])
            return .noAnswer(status: status(for: error), reading: nil)
        } catch {
            solverLog.error("Math read failed unexpectedly: \(String(reflecting: error), privacy: .public)")
            note("math-remote", ["error": String(reflecting: error)])
            return .noAnswer(status: "Couldn't read that math", reading: nil)
        }
        let verdict = MathRegion.conflict(between: reading, and: region).map { MathVerifier.Verdict.rejected(reason: $0) }
            ?? MathVerifier.verify(reading.recomputingOnDevice())
        switch verdict {
        case .verified(let display):
            let lines = MathRegion.answerLines(display, request: region.request)
            solverLog.info("Verified \(reading.latex, privacy: .public); offering \(lines.joined(separator: " | "), privacy: .public)")
            note("math-remote", ["latex": reading.latex, "answer": lines.joined(separator: " | ")])
            return .answer(lines: lines, reading: reading)
        case .rejected(let reason), .unverifiable(let reason):
            solverLog.notice("Not offering the reader's answer to \(reading.latex, privacy: .public): \(reason, privacy: .public)")
            note("math-remote", ["latex": reading.latex, "unchecked": reason])
            // An unreadable picture is usually an "=" in prose, not a problem.
            return .noAnswer(status: reading.readable ? "No answer I could check" : nil, reading: reading)
        }
    }

    static func status(for error: ClaudeMathError) -> String {
        switch error {
        case .missingKey, .badKey: "Math: API key rejected"
        case .billing: "Math: check Anthropic billing"
        case .network: "Math needs a connection"
        case .rateLimited, .overloaded, .server: "Claude is busy; try again"
        default: "Couldn't read that math"
        }
    }

    static func status(for error: OllamaMathError) -> String {
        switch error {
        case .offline, .network: "Can't reach Ollama on the Mac"
        case .unauthorized: "Ollama token rejected"
        case .modelMissing(let model, _): "Ollama needs \(model)"
        default: "Couldn't read that math"
        }
    }
}
