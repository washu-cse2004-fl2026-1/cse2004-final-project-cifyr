import Foundation
import OSLog
import PencilKit
import Synchronization
import UIKit

// The beta's record of everything that happens in the app, detailed enough to replay a session: every stroke with
// every point, every gesture decision, every tap, scroll, tool change, undo, navigation, sync round and error. On for
// everyone while Etch is in beta (asked for 2026-11-24). Events append to a chunk file on a background queue; a chunk
// that's big or a few minutes old is compressed and uploaded to the sync server under the signed-in account
// (cloud/worker/src/logs.ts), where the developer reads it back with tools/logs.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog(directory: defaultDirectory, enabled: !EventLog.isTestRun)

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EventLog", isDirectory: true)
    }

    // Unit and UI test runs record nothing: their strokes are synthetic and they must never upload.
    static var isTestRun: Bool {
        NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["ETCH_UI_TEST_ROOT"] != nil
            || ProcessInfo.processInfo.arguments.contains("-EtchUITest")
    }

    // A chunk closes past either; small enough that a crash loses little, big enough to compress well.
    static let chunkBytes = 1_000_000
    static let chunkSeconds: TimeInterval = 120
    // The outbox stops growing here while there's no account to upload to; the oldest chunks go first.
    static let outboxLimitBytes = 300_000_000

    let session = UUID().uuidString
    let device: String
    let isEnabled: Bool
    private let directory: URL
    private let queue = DispatchQueue(label: "com.cadenwarren.etch.event-log", qos: .utility)
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "event-log")
    // Touched only on `queue`.
    private var seq = 0
    private var chunk = 0
    private var handle: FileHandle?
    private var chunkURL: URL?
    private var chunkOpened = Date.distantPast
    private var chunkSize = 0
    private var uploading = false
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    // Where chunks go and with what session; set by the app once the account is known.
    var upload: (@Sendable () -> (baseURL: URL, token: String)?)?
    // The notebook and page on screen, stamped on every event so any event can be placed without the ones before it.
    private let place = Mutex<(notebook: String?, page: String?)>((nil, nil))

    func setPlace(notebook: UUID?, page: UUID?) {
        place.withLock { $0 = (notebook?.uuidString, page?.uuidString) }
    }

    init(directory: URL, device: String = LearnerStore.shared.device, enabled: Bool = true) {
        self.directory = directory
        self.device = device
        self.isEnabled = enabled
    }

    var pendingDirectory: URL { directory.appendingPathComponent("pending", isDirectory: true) }
    var outboxDirectory: URL { directory.appendingPathComponent("outbox", isDirectory: true) }

    // Any thread. The time is taken now; building JSON and writing happen on the log's queue.
    func record(_ kind: String, _ fields: [String: Any] = [:]) {
        guard isEnabled else { return }
        let wall = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let place = place.withLock { $0 }
        queue.async { [self] in
            seq += 1
            var event = fields
            // A field named like the envelope (a gesture's "kind" of proposal) is kept beside it, not lost.
            for key in ["kind", "t", "up", "seq", "session"] where event[key] != nil { event["_\(key)"] = event.removeValue(forKey: key) }
            event["kind"] = kind
            event["t"] = Self.iso.string(from: wall)
            event["up"] = (uptime * 1000).rounded() / 1000
            event["seq"] = seq
            event["session"] = session
            if event["notebook"] == nil, let notebook = place.notebook { event["notebook"] = notebook }
            if event["page"] == nil, let page = place.page { event["page"] = page }
            append(event)
        }
    }

    // Closes the open chunk so it can upload now (the app is leaving, or the developer asked).
    func flush(upload: Bool = true) {
        guard isEnabled else { return }
        queue.async { [self] in
            closeChunk()
            if upload { uploadOutbox() }
        }
    }

    // Blocks until everything recorded so far is written; for tests.
    func drain() { queue.sync {} }

    private func append(_ event: [String: Any]) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard JSONSerialization.isValidJSONObject(event) else {
            logger.error("Event \(String(describing: event["kind"]), privacy: .public) has a field JSON can't hold; dropped")
            return
        }
        do {
            var line = try JSONSerialization.data(withJSONObject: event, options: [])
            line.append(0x0A)
            if handle == nil || chunkSize + line.count > Self.chunkBytes || Date().timeIntervalSince(chunkOpened) > Self.chunkSeconds {
                closeChunk()
                try openChunk()
            }
            try handle?.write(contentsOf: line)
            chunkSize += line.count
        } catch {
            try? handle?.close()
            handle = nil
            logger.error("Couldn't append to the event log: \(String(reflecting: error), privacy: .public)")
        }
    }

    private func openChunk() throws {
        try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        chunk += 1
        let url = pendingDirectory.appendingPathComponent(String(format: "%@-%04d.jsonl", session, chunk))
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        chunkURL = url
        chunkOpened = Date()
        chunkSize = 0
    }

    // Compresses the open chunk into the outbox under the day it was written, then starts an upload.
    private func closeChunk() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let url = chunkURL else { return }
        try? handle?.close()
        handle = nil
        chunkURL = nil
        archive(url)
        uploadOutbox()
    }

    // A pending chunk (this launch's, or one a crash left behind) becomes <day>/<name>.jsonl.z in the outbox.
    private func archive(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                try FileManager.default.removeItem(at: url)
                return
            }
            let packed = try (data as NSData).compressed(using: .zlib) as Data
            let day = String(Self.iso.string(from: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()).prefix(10))
            let folder = outboxDirectory.appendingPathComponent(day, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try packed.write(to: folder.appendingPathComponent(url.lastPathComponent + ".z"), options: .atomic)
            try FileManager.default.removeItem(at: url)
            logger.debug("Archived \(url.lastPathComponent, privacy: .public): \(data.count) bytes, \(packed.count) packed")
        } catch {
            logger.error("Couldn't archive \(url.lastPathComponent, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    // Chunks from an earlier launch that never closed (the app was killed) go out too.
    func recoverPending() {
        guard isEnabled else { return }
        queue.async { [self] in
            let leftovers = (try? FileManager.default.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)) ?? []
            for url in leftovers where !url.lastPathComponent.hasPrefix(session) { archive(url) }
            trimOutbox()
            uploadOutbox()
        }
    }

    func outboxFiles() -> [(day: String, url: URL)] {
        let days = (try? FileManager.default.contentsOfDirectory(at: outboxDirectory, includingPropertiesForKeys: nil)) ?? []
        return days.flatMap { day in
            ((try? FileManager.default.contentsOfDirectory(at: day, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "z" }.map { (day.lastPathComponent, $0) }
        }.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    private func trimOutbox() {
        var files = outboxFiles().map { ($0.url, (try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var total = files.reduce(0) { $0 + $1.1 }
        while total > Self.outboxLimitBytes, let oldest = files.first {
            try? FileManager.default.removeItem(at: oldest.0)
            total -= oldest.1
            files.removeFirst()
            logger.notice("Event log outbox over \(Self.outboxLimitBytes) bytes; dropped \(oldest.0.lastPathComponent, privacy: .public)")
        }
    }

    // One upload at a time; a chunk is deleted here only once the server has it.
    private func uploadOutbox() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !uploading, let target = upload?() else { return }
        let files = outboxFiles()
        guard !files.isEmpty else { return }
        uploading = true
        let device = device
        Task.detached(priority: .utility) { [self] in
            var sent = 0
            for file in files {
                let url = target.baseURL.appending(path: "v1/logs/\(device)/\(file.day)/\(file.url.lastPathComponent)")
                var request = URLRequest(url: url, timeoutInterval: 60)
                request.httpMethod = "PUT"
                request.setValue("Bearer \(target.token)", forHTTPHeaderField: "authorization")
                request.setValue("application/octet-stream", forHTTPHeaderField: "content-type")
                do {
                    let body = try Data(contentsOf: file.url)
                    let (_, response) = try await URLSession.shared.upload(for: request, from: body)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        logger.error("Event log upload of \(file.url.lastPathComponent, privacy: .public) answered HTTP \(status); trying later")
                        break
                    }
                    try? FileManager.default.removeItem(at: file.url)
                    sent += 1
                } catch {
                    logger.notice("Event log upload stopped: \(error.localizedDescription, privacy: .public); trying later")
                    break
                }
            }
            if sent > 0 { logger.info("Uploaded \(sent) event log chunks") }
            queue.async { self.uploading = false }
        }
    }
}

// MARK: What events carry

extension EventLog {
    // Everything PencilKit keeps of a stroke: ink, transform, and each recorded point with its time, force, tilt and
    // size, so the stroke can be redrawn exactly as it was written.
    static func stroke(_ stroke: PKStroke) -> [String: Any] {
        let points = stroke.path.map { point -> [Double] in
            [r(point.location.x, 100), r(point.location.y, 100), r(point.timeOffset, 10_000), r(point.force, 1000),
             r(point.azimuth, 1000), r(point.altitude, 1000), r(point.size.width, 100), r(point.size.height, 100), r(point.opacity, 1000)]
        }
        let t = stroke.transform
        var color: [Double] = []
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) { color = [r(red, 1000), r(green, 1000), r(blue, 1000), r(alpha, 1000)] }
        var out: [String: Any] = [
            "id": stroke.id.uuidString,
            "ink": stroke.ink.inkType.rawValue,
            "color": color,
            "created": r(stroke.path.creationDate.timeIntervalSince1970, 1000),
            "bounds": rect(stroke.renderBounds),
            "points": points,
            "pointFields": "x,y,t,force,azimuth,altitude,w,h,opacity",
        ]
        if t != .identity { out["transform"] = [t.a, t.b, t.c, t.d, t.tx, t.ty].map { r($0, 1000) } }
        if stroke.mask != nil { out["masked"] = true }
        return out
    }

    static func rect(_ rect: CGRect) -> [Double] {
        rect.isNull ? [] : [r(rect.minX, 10), r(rect.minY, 10), r(rect.width, 10), r(rect.height, 10)]
    }

    static func point(_ point: CGPoint) -> [Double] { [r(point.x, 10), r(point.y, 10)] }

    private static func r(_ value: CGFloat, _ scale: Double) -> Double { (Double(value) * scale).rounded() / scale }
    private static func r(_ value: Double, _ scale: Double) -> Double { (value * scale).rounded() / scale }

    // The device and the app as they are at launch.
    @MainActor
    static func deviceInfo() -> [String: Any] {
        let screen = UIScreen.main
        let info = Bundle.main.infoDictionary ?? [:]
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return [
            "model": model,
            "idiom": UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone",
            "os": UIDevice.current.systemVersion,
            "app": info["CFBundleShortVersionString"] as? String ?? "",
            "build": info["CFBundleVersion"] as? String ?? "",
            // The project sets no version yet; when the binary was built tells installs apart.
            "built": (Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate })
                .map { iso.string(from: $0) } ?? "",
            "screen": [Double(screen.bounds.width), Double(screen.bounds.height), Double(screen.scale)],
            "locale": Locale.current.identifier,
            "timeZone": TimeZone.current.identifier,
            "writingHand": UserDefaults.standard.string(forKey: WritingHand.storageKey) ?? WritingHand.right.rawValue,
            "mathEngine": UserDefaults.standard.string(forKey: MathEngine.storageKey) ?? "",
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
        ]
    }
}
