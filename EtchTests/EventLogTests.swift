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
        // The synthesized pen keeps one height and opacity throughout, so those are given once.
        #expect(payload["pointFields"] as? String == "x,y,t,force,azimuth,altitude,w")
        #expect(points.allSatisfy { $0.count == 7 })
        #expect(abs((payload["h"] as? Double ?? 0) - Double(stroke.path[0].size.height)) < 0.01)
        #expect(abs((payload["opacity"] as? Double ?? 0) - Double(stroke.path[0].opacity)) < 0.001)
        #expect(abs((points.first?[0] ?? 0) - 10) < 0.5)
        #expect(payload["id"] as? String == stroke.id.uuidString)
        #expect(JSONSerialization.isValidJSONObject(payload))
    }

    @Test func aHeightOrOpacityThatChangesIsKeptPerPoint() {
        let points = (0..<5).map { index in
            PKStrokePoint(location: CGPoint(x: CGFloat(index) * 10, y: 0), timeOffset: Double(index) * 0.01,
                          size: CGSize(width: 3, height: 3 + CGFloat(index)), opacity: 1 - CGFloat(index) * 0.1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let payload = EventLog.stroke(PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date())))
        #expect(payload["pointFields"] as? String == "x,y,t,force,azimuth,altitude,w,h,opacity")
        #expect((payload["points"] as? [[Double]])?.first?.count == 9)
        #expect(payload["h"] == nil && payload["opacity"] == nil)
    }

    // Asked for 2026-11-26: ink.applied was most of the log, re-sending strokes it already held. Ink that comes back is
    // named by id; a moved, recolored or reweighted copy names its original and what changed. A replay still rebuilds it.
    @MainActor @Test func inkTheLogHoldsIsNamedNotResentAndStillReplays() throws {
        let (log, _) = log()
        let page = UUID()
        let written = InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 100, y: 200))
        let pageAfterWriting = PKDrawing(strokes: written)
        log.recordInk("ink.stroke", page: page, before: PKDrawing(), after: pageAfterWriting)
        // Undo, then redo: the same strokes come back.
        log.recordInk("ink.applied", page: page, before: pageAfterWriting, after: PKDrawing())
        log.recordInk("ink.applied", page: page, before: PKDrawing(), after: pageAfterWriting)
        let moved = written.map { InkGestureSession.copy($0, transformedBy: CGAffineTransform(translationX: 40, y: -12).scaledBy(x: 1.5, y: 1.5)) }
        log.recordInk("ink.applied", page: page, before: pageAfterWriting, after: PKDrawing(strokes: moved))
        let recolored = moved.map {
            PKStroke(ink: PKInk(.pen, color: .red), path: $0.path, transform: $0.transform, mask: $0.mask, randomSeed: $0.randomSeed, id: UUID())
        }
        log.recordInk("ink.applied", page: page, before: PKDrawing(strokes: moved), after: PKDrawing(strokes: recolored))
        let reweighted = recolored.map { stroke in
            let points = stroke.path.map {
                PKStrokePoint(location: $0.location, timeOffset: $0.timeOffset, size: CGSize(width: $0.size.width * 2, height: $0.size.height * 2),
                              opacity: $0.opacity, force: $0.force, azimuth: $0.azimuth, altitude: $0.altitude)
            }
            return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
                            transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID())
        }
        log.recordInk("ink.applied", page: page, before: PKDrawing(strokes: recolored), after: PKDrawing(strokes: reweighted))
        log.drain()
        let file = try #require(try FileManager.default.contentsOfDirectory(at: log.pendingDirectory, includingPropertiesForKeys: nil).first)
        let events = try lines(Data(contentsOf: file))
        try #require(events.count == 6)
        let added = events.map { $0["added"] as? [[String: Any]] ?? [] }
        #expect(added[0].allSatisfy { $0["points"] != nil }, "written: every point")
        #expect(added[1].isEmpty && (events[1]["removed"] as? [String])?.count == written.count)
        #expect(added[2].allSatisfy { $0.keys.sorted() == ["id"] }, "the redo names the strokes")
        #expect(added[3].allSatisfy { $0["of"] != nil && $0["transform"] != nil && $0["points"] == nil && $0["color"] == nil }, "moved: a copy")
        #expect(added[4].allSatisfy { $0["of"] != nil && $0["color"] != nil && $0["points"] == nil }, "recolored: a copy in new ink")
        #expect(added[5].allSatisfy { $0["widthScale"] as? Double == 2 && $0["points"] == nil }, "reweighted: a copy twice as wide")

        // A replay keeps each stroke's points from where it was first logged in full.
        var logged: [String: (points: [[Double]], fields: [String])] = [:]
        var rebuilt: [String: (points: [CGPoint], widths: [CGFloat])] = [:]
        for stroke in added.joined() {
            let id = try #require(stroke["id"] as? String)
            if let points = stroke["points"] as? [[Double]] {
                logged[id] = (points, (stroke["pointFields"] as? String ?? "").split(separator: ",").map(String.init))
            }
            let source = try #require(logged[stroke["of"] as? String ?? id], "every stroke replays from one logged in full")
            let t = (stroke["transform"] as? [Double]).map { CGAffineTransform(a: $0[0], b: $0[1], c: $0[2], d: $0[3], tx: $0[4], ty: $0[5]) } ?? .identity
            let scale = stroke["widthScale"] as? Double ?? 1
            let w = try #require(source.fields.firstIndex(of: "w"))
            rebuilt[id] = (source.points.map { CGPoint(x: $0[0], y: $0[1]).applying(t) }, source.points.map { CGFloat($0[w] * scale) })
        }
        for stroke in written + moved + recolored + reweighted {
            let replayed = try #require(rebuilt[stroke.id.uuidString])
            let actual = stroke.points()
            #expect(replayed.points.count == actual.count)
            #expect(zip(replayed.points, actual).allSatisfy { $0.distance(to: $1) < 0.05 }, "where it sat on the page")
            #expect(zip(replayed.widths, stroke.path.map(\.size.width)).allSatisfy { abs($0 - $1) < 0.05 }, "how wide it was drawn")
        }
    }

    @Test func aStrokeOutOfTheLedgerIsLoggedInFullAgain() {
        var ledger = InkLedger()
        let first = InkGestureSynthesizer.line(from: .zero, to: CGPoint(x: 50, y: 0))
        #expect(ledger.encode(first)["points"] != nil)
        #expect(ledger.encode(first).keys.sorted() == ["id"])
        for index in 0..<InkLedger.capacity {
            _ = ledger.encode(InkGestureSynthesizer.line(from: CGPoint(x: 0, y: index), to: CGPoint(x: 10, y: index)))
        }
        #expect(ledger.encode(first)["points"] != nil, "pushed out by newer strokes, so a replay can't find it by id")
    }

    // Asked for 2026-11-26: a device offline or signed out piled chunks up to 300 MB, trimmed only at launch.
    @Test func theOutboxIsTrimmedAfterEveryChunk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eventlog-trim-\(UUID().uuidString)", isDirectory: true)
        let log = EventLog(directory: folder, device: "test-device", enabled: true, outboxLimit: 6_000)
        for _ in 0..<8 {
            // Random text barely compresses, so each chunk packs to a couple of kilobytes.
            for _ in 0..<10 { log.record("noise", ["r": (0..<12).map { _ in UUID().uuidString }.joined()]) }
            log.flush(upload: false)
        }
        log.drain()
        let files = log.outboxFiles()
        let sizes = try files.map { try #require(try $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        #expect(sizes.reduce(0, +) <= 6_000)
        #expect(files.count < 8, "the oldest went")
        #expect(files.last?.url.lastPathComponent == String(format: "%@-%04d.jsonl.z", log.session, 8), "the newest stays")
    }

    @Test func theOutboxHoldsAtMostThirtyMegabytes() {
        #expect(EventLog.outboxLimitBytes == 30_000_000)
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
