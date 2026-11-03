import Foundation
import OSLog

// Appends one JSON object per gesture event when diagnostics are on, so failed Pencil attempts can be replayed later.
final class InkGestureTrace: @unchecked Sendable {
    static let enabledKey = "gestureDiagnostics"
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture-trace")
    private let lock = NSLock()
    private let defaults: UserDefaults
    let fileURL: URL

    init(defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.defaults = defaults
        self.fileURL = fileURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("gesture-trace.jsonl")
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    // Fields and strokes are built only when diagnostics are on; callers format them on every stroke otherwise.
    func log(
        _ event: String,
        pageID: UUID? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        strokes: @autoclosure () -> [InkGestureStrokeRecord] = []
    ) {
        guard isEnabled else { return }
        var object: [String: Any] = fields()
        let strokes = strokes()
        object["event"] = event
        object["time"] = ISO8601DateFormatter().string(from: Date())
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
        lock.lock()
        defer { lock.unlock() }
        do {
            var line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            line.append(0x0A)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: fileURL, options: .atomic)
            }
        } catch {
            logger.error("Could not append \(event, privacy: .public) to gesture trace at \(self.fileURL.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }
}
