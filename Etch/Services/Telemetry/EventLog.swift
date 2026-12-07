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
    // The outbox stops growing here while there's no account to upload to; the oldest chunks go first. Checked after
    // every chunk, so a device offline or signed out for weeks keeps the latest days instead of filling up.
    static let outboxLimitBytes = 30_000_000

    let session = UUID().uuidString
    let device: String
    let isEnabled: Bool
    private let directory: URL
    private let outboxLimit: Int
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
    private var ink = InkLedger()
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

    init(directory: URL, device: String = LearnerStore.shared.device, enabled: Bool = true, outboxLimit: Int = outboxLimitBytes) {
        self.directory = directory
        self.device = device
        self.isEnabled = enabled
        self.outboxLimit = outboxLimit
    }

    var pendingDirectory: URL { directory.appendingPathComponent("pending", isDirectory: true) }
    var outboxDirectory: URL { directory.appendingPathComponent("outbox", isDirectory: true) }

    // Any thread. The time is taken now; building JSON and writing happen on the log's queue.
    func record(_ kind: String, _ fields: [String: Any] = [:]) {
        guard isEnabled else { return }
        // A copy of plain JSON values that only the queue reads from here on.
        nonisolated(unsafe) let fields = fields
        enqueue(kind) { _ in fields }
    }

    // Any thread. `build` runs on the log's queue, so a heavy payload (a stroke's points, a picture) costs the caller
    // only the values it captures. Nil records nothing. Strokes are written through the ledger it's handed.
    func record(_ kind: String, build: @escaping @Sendable (inout InkLedger) -> [String: Any]?) {
        guard isEnabled else { return }
        enqueue(kind, build)
    }

    private func enqueue(_ kind: String, _ build: @escaping @Sendable (inout InkLedger) -> [String: Any]?) {
        let wall = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let place = place.withLock { $0 }
        queue.async { [self] in
            guard var event = build(&ink) else { return }
            seq += 1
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
        trimOutbox()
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

    // Oldest day first: names order one session's chunks, but session ids don't sort by time.
    private func trimOutbox() {
        dispatchPrecondition(condition: .onQueue(queue))
        var files = outboxFiles().sorted { ($0.day, $0.url.lastPathComponent) < ($1.day, $1.url.lastPathComponent) }
            .map { ($0.url, (try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var total = files.reduce(0) { $0 + $1.1 }
        while total > outboxLimit, let oldest = files.first {
            do {
                try FileManager.default.removeItem(at: oldest.0)
                logger.notice("Event log outbox over \(self.outboxLimit) bytes; dropped \(oldest.0.lastPathComponent, privacy: .public)")
            } catch {
                logger.error("Couldn't drop \(oldest.0.lastPathComponent, privacy: .public) from the full outbox: \(String(reflecting: error), privacy: .public)")
            }
            total -= oldest.1
            files.removeFirst()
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

// The strokes this session's log already holds, so ink that comes back (undo, redo, live ink from another device, a
// hidden loop put back, erasing reverted) is logged by id alone, and a moved, recolored or reweighted copy as
// {id, of, transform, ink and color if they changed, widthScale if the width did}: the points are those of the
// stroke `of` names, as first logged. A replay rebuilds every stroke from those. Lives on the log's queue.
struct InkLedger {
    // About two hours of steady writing; a stroke older than that is logged in full again if it comes back.
    static let capacity = 20_000

    // What identifies a stroke's path whatever its id, transform and ink. A copy shares its original's path; a
    // reweight changes only the widths.
    private struct Path: Hashable {
        let created: Double
        let count: Int
    }

    private struct Original {
        let id: UUID
        let locations: Double
        let rest: Double
        let widths: Double
        let weighted: Double
        let heights: Double
        let ink: String
        let color: [Double]
    }

    private var known: [UUID: Path?] = [:]
    private var originals: [Path: Original] = [:]
    private var order: [UUID] = []
    private var oldest = 0

    mutating func encode(_ strokes: [PKStroke]) -> [[String: Any]] { strokes.map { encode($0) } }

    mutating func encode(_ stroke: PKStroke) -> [String: Any] {
        if known[stroke.id] != nil { return ["id": stroke.id.uuidString] }
        let path = Path(created: stroke.path.creationDate.timeIntervalSince1970, count: stroke.path.count)
        var locations = 0.0, rest = 0.0, widths = 0.0, weighted = 0.0, heights = 0.0
        for (index, point) in stroke.path.enumerated() {
            let w = Double(index % 7 + 1)
            locations += Double(point.location.x) * w + Double(point.location.y) * (w + 0.5)
            // Not the azimuth: PencilKit re-quantizes it when a path is rebuilt (by about 1e-4, under what's logged).
            rest += point.timeOffset * w + Double(point.force + point.altitude * 3 + point.opacity * 5) * w
            widths += Double(point.size.width)
            weighted += Double(point.size.width) * w
            heights += Double(point.size.height)
        }
        let color = EventLog.color(of: stroke.ink)
        let ink = stroke.ink.inkType.rawValue
        if let original = originals[path], original.locations == locations, original.rest == rest,
           let scale = Self.widthScale(original, widths: widths, weighted: weighted, heights: heights) {
            var out: [String: Any] = ["id": stroke.id.uuidString, "of": original.id.uuidString, "transform": EventLog.transform(stroke.transform)]
            if ink != original.ink || color != original.color {
                out["ink"] = ink
                out["color"] = color
            }
            if scale != 1 { out["widthScale"] = scale }
            if stroke.mask != nil { out["masked"] = true }
            remember(stroke.id, path: nil)
            return out
        }
        if originals[path] == nil {
            originals[path] = Original(id: stroke.id, locations: locations, rest: rest, widths: widths, weighted: weighted, heights: heights,
                                       ink: ink, color: color)
        }
        remember(stroke.id, path: path)
        return EventLog.stroke(stroke)
    }

    // The one factor every width and height was scaled by, 1 for a plain copy; nil when the widths changed otherwise.
    private static func widthScale(_ original: Original, widths: Double, weighted: Double, heights: Double) -> Double? {
        if widths == original.widths, weighted == original.weighted, heights == original.heights { return 1 }
        guard original.widths > 0, original.weighted > 0, original.heights > 0 else { return nil }
        let scale = widths / original.widths
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(abs(b), 1) * 1e-4 }
        guard close(weighted, original.weighted * scale), close(heights, original.heights * scale) else { return nil }
        return (scale * 10_000).rounded() / 10_000
    }

    private mutating func remember(_ id: UUID, path: Path?) {
        known[id] = .some(path)
        order.append(id)
        guard known.count > Self.capacity else { return }
        let evicted = order[oldest]
        oldest += 1
        if let evictedPath = known.removeValue(forKey: evicted) ?? nil, originals[evictedPath]?.id == evicted {
            originals[evictedPath] = nil
        }
        if oldest > Self.capacity {
            order.removeFirst(oldest)
            oldest = 0
        }
    }
}

extension EventLog {
    // Everything PencilKit keeps of a stroke: ink, transform, and each recorded point with its time, force, tilt and
    // size, so the stroke can be redrawn exactly as it was written. A height or opacity the whole stroke shares is
    // given once instead of per point, and pointFields says which columns the points have.
    static func stroke(_ stroke: PKStroke) -> [String: Any] {
        let path = stroke.path
        let firstHeight = path.first.map { r($0.size.height, 100) }, firstOpacity = path.first.map { r($0.opacity, 1000) }
        let sameHeight = path.allSatisfy { r($0.size.height, 100) == firstHeight }
        let sameOpacity = path.allSatisfy { r($0.opacity, 1000) == firstOpacity }
        let points = path.map { point -> [Double] in
            var row = [r(point.location.x, 100), r(point.location.y, 100), r(point.timeOffset, 10_000), r(point.force, 1000),
                       r(point.azimuth, 1000), r(point.altitude, 1000), r(point.size.width, 100)]
            if !sameHeight { row.append(r(point.size.height, 100)) }
            if !sameOpacity { row.append(r(point.opacity, 1000)) }
            return row
        }
        let t = stroke.transform
        var out: [String: Any] = [
            "id": stroke.id.uuidString,
            "ink": stroke.ink.inkType.rawValue,
            "color": color(of: stroke.ink),
            "created": r(stroke.path.creationDate.timeIntervalSince1970, 1000),
            "bounds": rect(stroke.renderBounds),
            "points": points,
            "pointFields": "x,y,t,force,azimuth,altitude,w" + (sameHeight ? "" : ",h") + (sameOpacity ? "" : ",opacity"),
        ]
        if sameHeight, let firstHeight { out["h"] = firstHeight }
        if sameOpacity, let firstOpacity { out["opacity"] = firstOpacity }
        if t != .identity { out["transform"] = transform(t) }
        if stroke.mask != nil { out["masked"] = true }
        return out
    }

    static func color(of ink: PKInk) -> [Double] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return [] }
        return [r(red, 1000), r(green, 1000), r(blue, 1000), r(alpha, 1000)]
    }

    static func transform(_ t: CGAffineTransform) -> [Double] {
        [t.a, t.b, t.c, t.d, t.tx, t.ty].map { r($0, 1000) }
    }

    static func rect(_ rect: CGRect) -> [Double] {
        rect.isNull ? [] : [r(rect.minX, 10), r(rect.minY, 10), r(rect.width, 10), r(rect.height, 10)]
    }

    static func point(_ point: CGPoint) -> [Double] { [r(point.x, 10), r(point.y, 10)] }

    private static func r(_ value: CGFloat, _ scale: Double) -> Double { (Double(value) * scale).rounded() / scale }
    private static func r(_ value: Double, _ scale: Double) -> Double { (value * scale).rounded() / scale }

    // A page's ink changed: the strokes it gained (through the ledger) and the ones it lost, by id. Built on the
    // log's queue from the drawings, which are copies the caller no longer has to wait on.
    func recordInk(_ kind: String, page: UUID, before: PKDrawing, after: PKDrawing, extra: [String: any Sendable] = [:]) {
        guard isEnabled else { return }
        record(kind) { ledger in
            Self.inkEvent(NotebookStrokeCommit(pageID: page, before: before, after: after), ledger: &ledger, extra: extra)
        }
    }

    // The same, for a change the caller has already worked out (a stroke's commit, which the gestures read too).
    func recordInk(_ kind: String, _ change: NotebookStrokeCommit, extra: [String: any Sendable] = [:]) {
        guard isEnabled, change.changesStrokes else { return }
        record(kind) { ledger in Self.inkEvent(change, ledger: &ledger, extra: extra) }
    }

    private static func inkEvent(_ change: NotebookStrokeCommit, ledger: inout InkLedger, extra: [String: any Sendable]) -> [String: Any]? {
        guard change.changesStrokes else { return nil }
        var event: [String: Any] = extra
        event["page"] = change.pageID.uuidString
        event["added"] = ledger.encode(change.addedStrokes)
        event["removed"] = change.removedStrokeIDs.map(\.uuidString)
        event["count"] = change.after.strokes.count
        return event
    }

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
