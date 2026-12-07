import Foundation
import OSLog

// Appends one JSON object per gesture event when diagnostics are on, so failed Pencil attempts can be replayed later.
final class InkGestureTrace: @unchecked Sendable {
    static let enabledKey = "gestureDiagnostics"
    // One serial queue for every trace, so events land in the order they were logged and the editor's share and the
    // settings page's share (separate instances on the same file) can both wait for what's queued with `drain()`.
    private static let queue = DispatchQueue(label: "com.cadenwarren.etch.gesture-trace", qos: .utility)
    // Used only on `queue`.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture-trace")
    private let defaults: UserDefaults
    let fileURL: URL
    // One handle per file, shared by every trace on it and touched only on `queue`, so a rotation by one is seen by
    // all; every write seeks to the end first.
    nonisolated(unsafe) private static var handles: [URL: FileHandle] = [:]
    // Past this the file becomes gesture-trace.1.jsonl (replacing the one before) and a new one starts: the trace
    // reached 37 MB on the writer's iPad, all of it in device backups.
    static let maxBytes: UInt64 = 8 * 1024 * 1024

    init(defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.defaults = defaults
        self.fileURL = fileURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("gesture-trace.jsonl")
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    // Fields and strokes are built only when diagnostics are on; callers format them on every stroke otherwise. The
    // time is taken here, the JSON and the file write happen off the caller's thread, and so do `later`'s fields:
    // numbers and lists worth formatting off the main thread.
    func log(
        _ event: String,
        pageID: UUID? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        strokes: @autoclosure () -> [InkGestureStrokeRecord] = [],
        later: (@Sendable () -> [String: String])? = nil
    ) {
        let recording = EventLog.shared.isEnabled
        guard isEnabled || recording else { return }
        let fields = fields()
        let strokes = strokes()
        if recording {
            // The beta's event log gets every gesture decision too, whether or not diagnostics are on. Strokes are
            // named and placed only: their points are in the ink.stroke event that brought them.
            EventLog.shared.record("gesture.\(event)") { _ in
                var payload: [String: Any] = fields.merging(later?() ?? [:]) { $1 }
                if let pageID { payload["page"] = pageID.uuidString }
                if !strokes.isEmpty {
                    payload["strokes"] = strokes.map { stroke in
                        ["id": stroke.id.uuidString, "began": stroke.beganAt, "ended": stroke.endedAt, "bounds": EventLog.rect(stroke.bounds)] as [String: Any]
                    }
                }
                return payload
            }
        }
        guard isEnabled else { return }
        let time = Date()
        Self.queue.async { [self] in
            append(event, pageID: pageID, fields: fields.merging(later?() ?? [:]) { $1 }, strokes: strokes, time: time)
        }
    }

    // Blocks until every event logged so far is on disk; for sharing the file and for tests that read it.
    static func drain() {
        queue.sync {}
    }

    private func append(_ event: String, pageID: UUID?, fields: [String: String], strokes: [InkGestureStrokeRecord], time: Date) {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        var object: [String: Any] = fields
        object["event"] = event
        object["time"] = Self.formatter.string(from: time)
        if let pageID { object["page"] = pageID.uuidString }
        if !strokes.isEmpty {
            object["strokes"] = strokes.map { stroke in
                [
                    "id": stroke.id.uuidString,
                    "began": stroke.beganAt,
                    "ended": stroke.endedAt,
                    "points": stroke.points.map { [Double($0.x), Double($0.y)] }
                ] as [String: Any]
            }
        }
        do {
            var line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            line.append(0x0A)
            try writeHandle().write(contentsOf: line)
        } catch {
            // A failed write may leave the handle unusable; the next event opens a fresh one.
            try? Self.handles.removeValue(forKey: fileURL)?.close()
            logger.error("Could not append \(event, privacy: .public) to gesture trace at \(self.fileURL.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    var previousFileURL: URL { fileURL.deletingPathExtension().appendingPathExtension("1.jsonl") }

    // The kept handle, positioned at the end; reopened if the file was removed since it was opened, and rotated when
    // it has grown past `maxBytes`.
    private func writeHandle() throws -> FileHandle {
        if let handle = Self.handles[fileURL], FileManager.default.fileExists(atPath: fileURL.path) {
            let size = try handle.seekToEnd()
            guard size >= Self.maxBytes else { return handle }
            try? handle.close()
            Self.handles[fileURL] = nil
            try? FileManager.default.removeItem(at: previousFileURL)
            try FileManager.default.moveItem(at: fileURL, to: previousFileURL)
            logger.notice("Gesture trace reached \(size) bytes; kept it as \(self.previousFileURL.lastPathComponent, privacy: .public) and started a new one")
        }
        try? Self.handles.removeValue(forKey: fileURL)?.close()
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try Data().write(to: fileURL, options: .atomic)
        }
        let opened = try FileHandle(forWritingTo: fileURL)
        let size = try opened.seekToEnd()
        Self.handles[fileURL] = opened
        // A file that grew past the limit before rotation existed is rotated on its next write.
        return size >= Self.maxBytes ? try writeHandle() : opened
    }
}
