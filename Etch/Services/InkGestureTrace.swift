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
    // Opened once and kept; touched only on `queue`. Each editor's session has its own trace on the same file, so
    // every write seeks to the end first (safe because all writes share the one serial queue).
    private var handle: FileHandle?

    init(defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.defaults = defaults
        self.fileURL = fileURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("gesture-trace.jsonl")
    }

    deinit {
        // Writes still queued hold self, so by now nothing else uses the handle.
        try? handle?.close()
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    // Fields and strokes are built only when diagnostics are on; callers format them on every stroke otherwise. The
    // time is taken here, the JSON and the file write happen off the caller's thread.
    func log(
        _ event: String,
        pageID: UUID? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        strokes: @autoclosure () -> [InkGestureStrokeRecord] = []
    ) {
        guard isEnabled else { return }
        let fields = fields()
        let strokes = strokes()
        let time = Date()
        Self.queue.async { [self] in
            append(event, pageID: pageID, fields: fields, strokes: strokes, time: time)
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
            try? handle?.close()
            handle = nil
            logger.error("Could not append \(event, privacy: .public) to gesture trace at \(self.fileURL.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    // The kept handle, positioned at the end; reopened if the file was removed since it was opened.
    private func writeHandle() throws -> FileHandle {
        if let handle, FileManager.default.fileExists(atPath: fileURL.path) {
            try handle.seekToEnd()
            return handle
        }
        try? handle?.close()
        handle = nil
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try Data().write(to: fileURL, options: .atomic)
        }
        let opened = try FileHandle(forWritingTo: fileURL)
        try opened.seekToEnd()
        handle = opened
        return opened
    }
}
