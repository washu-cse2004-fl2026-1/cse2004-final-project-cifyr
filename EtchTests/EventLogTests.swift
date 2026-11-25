import Foundation
import PencilKit
import Testing
@testable import Etch

// The beta's event log (asked for 2026-11-24): everything recorded with an envelope that places it, closed into
// compressed chunks for upload, with strokes kept point by point so a session can be replayed.
struct EventLogTests {
    private func log() -> (EventLog, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eventlog-\(UUID().uuidString)", isDirectory: true)
        return (EventLog(directory: folder, device: "test-device", enabled: true), folder)
    }

    private func lines(_ data: Data) throws -> [[String: Any]] {
        try String(decoding: data, as: UTF8.self).split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func eventsCarryAnEnvelopeAndLandInOrder() throws {
        let (log, _) = log()
        let notebook = UUID(), page = UUID()
        log.setPlace(notebook: notebook, page: page)
        log.record("tool.change", ["tool": "eraser"])
        log.record("history.undo", ["name": "Write"])
        log.drain()
        let file = try #require(try FileManager.default.contentsOfDirectory(at: log.pendingDirectory, includingPropertiesForKeys: nil).first)
        let events = try lines(Data(contentsOf: file))
        #expect(events.map { $0["kind"] as? String } == ["tool.change", "history.undo"])
        #expect(events.map { $0["seq"] as? Int } == [1, 2])
        #expect(events[0]["session"] as? String == log.session)
        #expect(events[0]["notebook"] as? String == notebook.uuidString)
        #expect(events[0]["page"] as? String == page.uuidString)
        #expect(events[0]["t"] is String && events[0]["up"] is Double)
    }

    @Test func aFieldNamedLikeTheEnvelopeIsKeptBesideIt() throws {
        let (log, _) = log()
        log.record("gesture.confirm", ["kind": "selection", "seq": "x"])
        log.drain()
        let file = try #require(try FileManager.default.contentsOfDirectory(at: log.pendingDirectory, includingPropertiesForKeys: nil).first)
        let event = try #require(try lines(Data(contentsOf: file)).first)
        #expect(event["kind"] as? String == "gesture.confirm")
        #expect(event["_kind"] as? String == "selection")
        #expect(event["seq"] as? Int == 1 && event["_seq"] as? String == "x")
    }

    @Test func aFlushPacksTheChunkForUploadUnderItsDay() throws {
        let (log, _) = log()
        for index in 0..<50 { log.record("touch.finger.tap", ["at": [Double(index), 2.0]]) }
        log.flush(upload: false)
        log.drain()
        let files = log.outboxFiles()
        #expect(files.count == 1)
        let file = try #require(files.first)
        #expect(file.day.count == 10, "yyyy-mm-dd")
        #expect(file.url.lastPathComponent.hasSuffix(".jsonl.z"))
        let unpacked = try (Data(contentsOf: file.url) as NSData).decompressed(using: .zlib) as Data
        #expect(try lines(unpacked).count == 50)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: log.pendingDirectory.path))?.isEmpty ?? true, "nothing left pending")
    }

    @Test func aStrokeIsKeptPointByPoint() {
        let stroke = InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 200, y: 40))
        let payload = EventLog.stroke(stroke)
        let points = payload["points"] as? [[Double]] ?? []
        #expect(points.count == stroke.path.count)
        #expect(points.first?.count == 9, "x, y, time, force, azimuth, altitude, width, height, opacity")
        #expect(abs((points.first?[0] ?? 0) - 10) < 0.5)
        #expect(payload["id"] as? String == stroke.id.uuidString)
        #expect(JSONSerialization.isValidJSONObject(payload))
    }

    @MainActor @Test func theLaunchRecordNamesTheBuildAndTheHand() {
        let info = EventLog.deviceInfo()
        #expect(!(info["built"] as? String ?? "").isEmpty, "the project has no version, so the build time tells installs apart")
        #expect(!(info["writingHand"] as? String ?? "").isEmpty)
        #expect(JSONSerialization.isValidJSONObject(info))
    }

    @Test func aDisabledLogRecordsNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eventlog-off-\(UUID().uuidString)", isDirectory: true)
        let log = EventLog(directory: folder, device: "x", enabled: false)
        log.record("tool.change")
        log.drain()
        #expect(!FileManager.default.fileExists(atPath: log.pendingDirectory.path))
    }
}

// Asked for 2026-11-24: during the beta, writing underlined with one line is a note to the developer.
struct UnderlineNoteTests {
    @Test func aLineUnderABlockOfWritingIsANote() throws {
        let words = InkGestureSynthesizer.handwriting("math broke", origin: CGPoint(x: 100, y: 200))
        let more = InkGestureSynthesizer.handwriting("on the iPad", origin: CGPoint(x: 100, y: 250))
        let block = PKDrawing(strokes: words + more).bounds
        let line = InkGestureSynthesizer.line(from: CGPoint(x: block.minX - 4, y: block.maxY + 14), to: CGPoint(x: block.maxX + 6, y: block.maxY + 16))
        let note = try #require(InkGestureSession.underlineNote(line: line, in: PKDrawing(strokes: words + more + [line])))
        #expect(Set(note.block.map(\.id)) == Set((words + more).map(\.id)), "both lines of the note")
    }

    @Test func aLineUnderOneWordOfALongLineIsntANote() {
        let words = InkGestureSynthesizer.handwriting("a long line of ordinary notes", origin: CGPoint(x: 100, y: 200))
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 245), to: CGPoint(x: 190, y: 246))
        #expect(InkGestureSession.underlineNote(line: line, in: PKDrawing(strokes: words + [line])) == nil)
    }

    @Test func aLineOnItsOwnOrSlantedIsntANote() {
        let alone = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 600), to: CGPoint(x: 400, y: 602))
        #expect(InkGestureSession.underlineNote(line: alone, in: PKDrawing(strokes: [alone])) == nil)
        let words = InkGestureSynthesizer.handwriting("issue here", origin: CGPoint(x: 100, y: 200))
        let slanted = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 240), to: CGPoint(x: 260, y: 330))
        #expect(InkGestureSession.underlineNote(line: slanted, in: PKDrawing(strokes: words + [slanted])) == nil)
    }
}
