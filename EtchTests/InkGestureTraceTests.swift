import Foundation
import Testing
@testable import Etch

// The trace writes off the main actor; these read the file back after `drain()` to check nothing about a line changed.
struct InkGestureTraceTests {
    private func makeTrace(enabled: Bool = true, file: URL? = nil) -> (InkGestureTrace, URL) {
        let suite = "EtchTraceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(enabled, forKey: InkGestureTrace.enabledKey)
        let url = file ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(suite, isDirectory: true)
            .appendingPathComponent("gesture-trace.jsonl")
        return (InkGestureTrace(defaults: defaults, fileURL: url), url)
    }

    private func lines(_ url: URL) throws -> [[String: Any]] {
        InkGestureTrace.drain()
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasSuffix("\n"))
        return try text.split(separator: "\n").map { line in
            try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
    }

    @Test func aFullTraceIsKeptAsTheOlderFileAndANewOneStarts() throws {
        let (trace, url) = makeTrace()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x0A, count: Int(InkGestureTrace.maxBytes)).write(to: url)
        try Data("older".utf8).write(to: trace.previousFileURL)
        trace.log("double-tap", fields: ["from": "pen"])
        let logged = try lines(url)
        #expect(logged.count == 1 && logged[0]["event"] as? String == "double-tap", "the new file holds only what came after")
        let older = try FileManager.default.attributesOfItem(atPath: trace.previousFileURL.path)[.size] as? UInt64
        #expect(older == InkGestureTrace.maxBytes, "the full file replaced the one before it")
        // A second trace on the same file writes to the new one, not the rotated one.
        let (other, _) = makeTrace(file: url)
        other.log("menu-open")
        #expect(try lines(url).count == 2)
    }

    @Test func aLineHoldsTheEventItsFieldsAndItsStrokes() throws {
        let (trace, url) = makeTrace()
        let page = UUID()
        let stroke = InkGestureStrokeRecord(points: [CGPoint(x: 1.5, y: 2), CGPoint(x: 3, y: 4.25)], beganAt: 10, endedAt: 10.5)
        let before = Date()
        trace.log("stroke", pageID: page, fields: ["kind": "loop", "gap": "12"], strokes: [stroke])
        trace.log("double-tap", fields: ["from": "pen"])

        let logged = try lines(url)
        try #require(logged.count == 2)
        let first = logged[0]
        #expect(Set(first.keys) == ["event", "time", "page", "kind", "gap", "strokes"])
        #expect(first["event"] as? String == "stroke")
        #expect(first["page"] as? String == page.uuidString)
        #expect(first["kind"] as? String == "loop")
        #expect(first["gap"] as? String == "12")
        let stamp = try #require(first["time"] as? String)
        let time = try #require(ISO8601DateFormatter().date(from: stamp))
        #expect(time.timeIntervalSince(before) > -1 && time.timeIntervalSince(before) < 5, "the time is when it was logged")
        let strokes = try #require(first["strokes"] as? [[String: Any]])
        #expect(strokes.count == 1)
        #expect(strokes[0]["id"] as? String == stroke.id.uuidString)
        #expect(strokes[0]["began"] as? Double == 10)
        #expect(strokes[0]["ended"] as? Double == 10.5)
        #expect(strokes[0]["points"] as? [[Double]] == [[1.5, 2], [3, 4.25]])
        #expect(Set(logged[1].keys) == ["event", "time", "from"], "no page or strokes when none were given")

        // Keys stay sorted, as the file was always written, so traces diff cleanly.
        let raw = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")[1]
        #expect(raw.hasPrefix("{\"event\":\"double-tap\",\"from\":\"pen\",\"time\":"))
    }

    @Test func eventsFromTwoEditorsOnOneFileKeepTheirOrder() throws {
        let (first, url) = makeTrace()
        let (second, _) = makeTrace(file: url)
        for index in 0..<200 {
            (index.isMultiple(of: 3) ? second : first).log("e\(index)", fields: ["n": "\(index)"])
        }
        let logged = try lines(url)
        #expect(logged.compactMap { $0["event"] as? String } == (0..<200).map { "e\($0)" }, "nothing overwritten or reordered")
    }

    @Test func aRemovedTraceStartsAgain() throws {
        let (trace, url) = makeTrace()
        trace.log("before")
        InkGestureTrace.drain()
        try FileManager.default.removeItem(at: url)
        trace.log("after")
        #expect(try lines(url).compactMap { $0["event"] as? String } == ["after"])
    }

    @Test func nothingIsWrittenWithDiagnosticsOff() {
        let (trace, url) = makeTrace(enabled: false)
        var built = false
        trace.log("stroke", fields: { built = true; return [:] }())
        InkGestureTrace.drain()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!built, "fields aren't formatted when nothing records them")
    }
}
