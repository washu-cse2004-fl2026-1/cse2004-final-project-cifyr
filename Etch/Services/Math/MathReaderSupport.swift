import Foundation

// What every reader's errors share: the line the writer sees under the "=", and how a failed request reads, so the
// solver has one catch and the readers one way of sending.
protocol MathReadError: Error, LocalizedError {
    var writerStatus: String { get }
    static func network(_ error: URLError) -> Self
    static func invalidImage(_ reason: String) -> Self
    static func notHTTP(raw: String) -> Self
}

enum MathPicture {
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    // A picture that isn't a PNG would only come back from the reader as a 400.
    static func validate<Failure: MathReadError>(_ image: Data, as _: Failure.Type) throws(Failure) {
        guard image.count > signature.count else {
            throw Failure.invalidImage("\(image.count) bytes is too small to be a PNG")
        }
        guard Array(image.prefix(signature.count)) == signature else {
            throw Failure.invalidImage("the data doesn't start with a PNG signature")
        }
    }
}

enum MathHTTP {
    // When a failed request is tried once more, after `pause`.
    struct Retry: Sendable {
        var codes: Set<URLError.Code>
        var statuses: Set<Int>
        var pause: Duration
        var note: @Sendable (String) -> Void
    }

    // One request. A cancelled read (the "=" dismissed) ends as CancellationError, not a network failure; any other
    // transport error, or a reply that isn't HTTP, comes back as the reader's own error.
    static func send<Failure: MathReadError>(_ request: URLRequest, session: URLSession, as failure: Failure.Type,
                                             retrying retry: Retry? = nil) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if let retry, retry.codes.contains(error.code) {
                retry.note("the connection dropped (URLError \(error.code.rawValue))")
                try await Task.sleep(for: retry.pause)
                return try await send(request, session: session, as: failure)
            }
            throw Failure.network(error)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.notHTTP(raw: String(decoding: data, as: UTF8.self)) }
        if let retry, retry.statuses.contains(http.statusCode) {
            retry.note("the route answered HTTP \(http.statusCode)")
            try await Task.sleep(for: retry.pause)
            return try await send(request, session: session, as: failure)
        }
        return (data, http)
    }
}

extension ClaudeMathError: MathReadError {
    static func network(_ error: URLError) -> ClaudeMathError { .network(code: error.code.rawValue, message: error.localizedDescription) }
    static func notHTTP(raw: String) -> ClaudeMathError { .decoding(reason: "the response wasn't HTTP", raw: raw) }

    var writerStatus: String {
        switch self {
        case .missingKey, .badKey: "Math: API key rejected"
        case .billing: "Math: check Anthropic billing"
        case .network(let code, _) where code == URLError.timedOut.rawValue: "Claude didn't answer in time; try again"
        case .network: "Math needs a connection"
        case .rateLimited, .overloaded, .server: "Claude is busy; try again"
        default: "Couldn't read that math"
        }
    }
}

extension GeminiMathError: MathReadError {
    static func network(_ error: URLError) -> GeminiMathError { .network(code: error.code.rawValue, message: error.localizedDescription) }
    static func notHTTP(raw: String) -> GeminiMathError { .decoding(reason: "the response wasn't HTTP", raw: raw) }

    var writerStatus: String {
        switch self {
        case .missingKey, .badKey: "Math: Gemini key rejected"
        case .rateLimited(let message) where message.localizedCaseInsensitiveContains("per day") || message.contains("PerDay"):
            "Gemini's free limit is used up for today"
        // The free tier allows 15 reads a minute per model; most 429s clear within that minute.
        case .rateLimited: "Gemini's free limit is reached; try again in a minute"
        case .http(let status, _, _) where status >= 500: "Gemini is busy; try again in a moment"
        case .network(let code, _) where code == URLError.timedOut.rawValue: "Gemini didn't answer in time; try again"
        case .network: "Math needs a connection"
        default: "Couldn't read that math"
        }
    }
}

extension OllamaMathError: MathReadError {
    // Nothing answering at the address is the Mac or its tunnel, not the network.
    static func network(_ error: URLError) -> OllamaMathError {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: .offline(error.localizedDescription)
        default: .network(code: error.code.rawValue, message: error.localizedDescription)
        }
    }
    static func notHTTP(raw: String) -> OllamaMathError { .decoding(reason: "the response wasn't HTTP", raw: raw) }

    var writerStatus: String {
        switch self {
        case .offline, .network: MathEngine.unreachableHint()
        case .unauthorized: "Ollama token rejected"
        case .modelMissing(let model, _): "Ollama needs \(model)"
        default: "Couldn't read that math"
        }
    }
}
