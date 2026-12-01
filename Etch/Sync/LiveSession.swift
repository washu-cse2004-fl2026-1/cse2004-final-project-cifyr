import Foundation
import OSLog
import PencilKit
import UIKit

// What travels over a shared notebook's live socket (cloud/worker/src/sharing.ts relays it). Finished strokes go as
// PencilKit data, which keeps each stroke's id, so both iPads hold the same strokes and sync's stroke merge sees one.
struct LiveMessage: Codable, Equatable, Sendable {
    var t: String
    var page: String?
    // A stroke being drawn: a key for it while the pencil is down, its points so far as x, y pairs in page points,
    // its ink color as hex and its width.
    var s: String?
    var p: [Double]?
    var c: String?
    var w: Double?
    // Finished strokes, base64 PencilKit drawing data; and strokes erased, by id.
    var d: String?
    // The same strokes as portable ink, for the web app, which can't read PencilKit data. The web sends only this.
    var k: PortableInk?
    var ids: [String]?
    // From the room: who sent it, who's here, and why live stopped.
    var from: String?
    var you: LivePeer?
    var peers: [LivePeer]?
    var peer: LivePeer?
    var id: String?
    var reason: String?
    var role: String?
    // On a "saved" notice: the device that saved. Older workers send none.
    var by: String?
}

struct LivePeer: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let color: String
    let role: String
    var email: String?
    var page: String?

    var initial: String { name.first.map { String($0).uppercased() } ?? "?" }
    var uiColor: UIColor { UIColor(hex: color) ?? .systemBlue }
}

// Another person's stroke while their pencil is down, in page points.
struct LiveStroke: Equatable, Identifiable {
    let id: String
    let peerID: String
    let pageID: UUID
    var points: [CGPoint]
    var color: UIColor
    var width: CGFloat
    // When its last points came: a stroke whose "end" was dropped is let go after a few quiet seconds.
    var updatedAt = Date()
    // Lifted: it stays drawn until its finished stroke arrives, so it never blinks out between "end" and "add".
    var ended = false
}

// A stroke the other person just finished, drawn in its own ink until it's on the page here (the page may be busy under
// this device's own pencil), then faded off over the real ink.
struct RecentRemoteStroke: Identifiable, Equatable {
    let id: UUID
    let pageID: UUID
    let points: [CGPoint]
    let color: UIColor
    let width: CGFloat
    let arrived: Date
    // A stroke from the web only shows here until sync brings it as ink (its id there is PencilKit's own, not the
    // web's), so it stays longer than the tint before an iPad's stroke settles.
    var lasts: TimeInterval = LiveSession.tintSeconds
    // Not on the page yet: drawn solid, without a timer, until the page takes it (LiveSession.release).
    var held = false

    func opacity(at date: Date) -> Double {
        let age = date.timeIntervalSince(arrived)
        guard age < lasts else { return 0 }
        if held { return 1 }
        return min(1, (lasts - age) / LiveSession.fadeSeconds)
    }
}

@MainActor
final class LiveSession: ObservableObject {
    enum Status: Equatable {
        case connecting
        case live
        // The free plan's daily live share is used up, or the server said no; sync still carries the ink.
        case paused(String)
        case offline
        // The notebook isn't shared (any more), or not with this account.
        case closed(String)
    }

    @Published private(set) var status: Status = .connecting {
        didSet { if status != oldValue { EventLog.shared.record("live.status", ["status": String(describing: status), "peers": peers.count]) } }
    }
    @Published private(set) var peers: [LivePeer] = []
    @Published private(set) var me: LivePeer?
    @Published private(set) var drawingNow: [String: LiveStroke] = [:]
    @Published private(set) var recent: [RecentRemoteStroke] = []

    var onStrokes: (UUID, [PKStroke], LivePeer?) -> Void = { _, _, _ in }
    var onErase: (UUID, [UUID]) -> Void = { _, _ in }
    var onSaved: (_ by: String?) -> Void = { _ in }
    var onRole: (ShareRole) -> Void = { _ in }

    nonisolated static let tintSeconds: TimeInterval = 2
    nonisolated static let fadeSeconds: TimeInterval = 0.4
    // The longest a held stroke waits for the page to take it before it's let go anyway.
    nonisolated static let heldSeconds: TimeInterval = 30
    // About a web save (under a second) plus the sync round the worker's "saved" starts.
    nonisolated static let webStrokeSeconds: TimeInterval = 12
    // About 20 messages a second while writing, with the last points sent when the pen pauses: smooth to watch, and
    // inside the room's per-socket allowance.
    static let pointInterval: TimeInterval = 0.05
    // Under the room's 512 KB limit with room for the envelope.
    static let maxStrokeBytes = 360 * 1024

    private let url: URL
    private let token: @Sendable () -> String?
    private let urlSession: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiving: Task<Void, Never>?
    private var pinging: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var attempts = 0
    private var stopped = false
    private var pendingPoints: [String: LiveMessage] = [:]
    private var lastPointSend: [String: Date] = [:]
    private var trailingFlush: [String: Task<Void, Never>] = [:]
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "live")

    init(baseURL: URL, owner: String, notebookID: UUID, urlSession: URLSession = .shared, token: @escaping @Sendable () -> String?) {
        var components = URLComponents(url: baseURL.appending(path: "v1/live/\(owner)/\(notebookID.uuidString)"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        url = components.url!
        self.token = token
        self.urlSession = urlSession
    }

    var isLive: Bool { status == .live }

    func connect() {
        guard task == nil, !stopped else { return }
        guard let token = token() else {
            status = .closed("Sign in to write together live.")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        request.setValue(InstallID.id, forHTTPHeaderField: "x-etch-device")
        let task = urlSession.webSocketTask(with: request)
        task.maximumMessageSize = 1024 * 1024
        self.task = task
        status = .connecting
        logger.info("Connecting to live writing at \(self.url.path, privacy: .public)")
        task.resume()
        receiving = Task { [weak self] in await self?.receiveLoop(task) }
        pinging = Task { [weak self] in
            // Protocol pings are free on the server and keep the connection through idle networks.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled, self.task === task else { return }
                task.sendPing { error in
                    guard let error else { return }
                    Logger(subsystem: "com.cadenwarren.etch", category: "live").notice("Live ping failed: \(error.localizedDescription, privacy: .public)")
                    // A socket that can't answer a ping is gone, even if it hasn't said so: reconnect instead of
                    // showing "live" over a dead line.
                    Task { @MainActor [weak self] in
                        guard let self, self.task === task else { return }
                        self.closed(task, error: error)
                    }
                }
            }
        }
    }

    // Back in the app: a socket the system closed in the background is reopened now, not after the backoff or the next
    // ping 30 s on, so ink written elsewhere meanwhile shows at once.
    func reconnectNow() {
        guard !stopped, status != .live else { return }
        if case .closed = status { return }
        logger.info("Back in the app; reconnecting live writing now")
        reconnect?.cancel()
        attempts = 0
        teardown(code: .goingAway)
        connect()
    }

    func disconnect() {
        stopped = true
        reconnect?.cancel()
        teardown(code: .normalClosure)
        peers = []
        drawingNow = [:]
        logger.info("Left live writing")
    }

    private func teardown(code: URLSessionWebSocketTask.CloseCode) {
        receiving?.cancel()
        pinging?.cancel()
        task?.cancel(with: code, reason: nil)
        task = nil
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                guard let decoded = try? JSONDecoder().decode(LiveMessage.self, from: data) else {
                    logger.error("A live message didn't read: \(String(decoding: data.prefix(200), as: UTF8.self), privacy: .public)")
                    continue
                }
                if status != .live, decoded.t == "welcome" { attempts = 0 }
                handle(decoded)
            } catch {
                guard self.task === task else { return }
                closed(task, error: error)
                return
            }
        }
    }

    private func closed(_ task: URLSessionWebSocketTask, error: Error) {
        let code = task.closeCode.rawValue
        let http = (task.response as? HTTPURLResponse)?.statusCode
        teardown(code: .goingAway)
        peers = []
        drawingNow = [:]
        logger.notice("Live writing closed (code \(code), HTTP \(http ?? 0)): \(error.localizedDescription, privacy: .public)")
        // The session was refused: retrying with it can't work, and sync asks for a sign-in.
        if http == 401 {
            status = .closed("Sign in again to write together live.")
            return
        }
        // Unshared, never shared, or not this account's: nothing to retry.
        if code == 4003 || http == 403 || http == 404 {
            status = .closed(code == 4003 || http == 403 ? "This notebook is no longer shared with you." : "Not shared yet.")
            return
        }
        if http == 429 || code == 4029 {
            status = .paused("Live writing has used today's free share; your ink still saves and syncs.")
        } else if case .paused = status {
            // Stays paused: the room closed for the day's budget, and the next try says whether it's back.
        } else {
            status = .offline
        }
        attempts += 1
        let delay = min(60, pow(2, Double(min(attempts, 6))))
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.stopped else { return }
            self.connect()
        }
    }

    func handle(_ message: LiveMessage) {
        // What came from the room, without the ink itself (that's logged when it lands on the page as ink.applied).
        EventLog.shared.record("live.in", ["t": message.t, "from": message.from ?? "", "page": message.page ?? "",
                                           "points": (message.p?.count ?? 0) / 2, "bytes": message.d?.count ?? 0, "web": message.k != nil])
        settleRecent()
        switch message.t {
        case "welcome":
            me = message.you
            peers = message.peers ?? []
            status = .live
            logger.info("Writing live with \(self.peers.count) others")
        case "join":
            if let peer = message.peer, !peers.contains(where: { $0.id == peer.id }) { peers.append(peer) }
        case "leave":
            peers.removeAll { $0.id == message.id }
            drawingNow = drawingNow.filter { $0.value.peerID != message.id }
        case "page":
            if let index = peers.firstIndex(where: { $0.id == message.from }) { peers[index].page = message.page }
        case "pts":
            guard let from = message.from, let key = message.s, let page = message.page.flatMap(UUID.init(uuidString:)),
                  let flat = message.p else { return }
            let points = stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
            let id = "\(from)/\(key)"
            if var stroke = drawingNow[id] {
                stroke.points += points
                stroke.updatedAt = Date()
                drawingNow[id] = stroke
            } else {
                let color = message.c.flatMap(UIColor.init(hex:)) ?? peer(from)?.uiColor ?? .systemBlue
                drawingNow[id] = LiveStroke(id: id, peerID: from, pageID: page, points: points, color: color, width: CGFloat(message.w ?? 3))
            }
        case "end":
            guard let from = message.from, let key = message.s, var stroke = drawingNow["\(from)/\(key)"] else { return }
            stroke.ended = true
            stroke.updatedAt = Date()
            drawingNow["\(from)/\(key)"] = stroke
        case "add":
            guard let page = message.page.flatMap(UUID.init(uuidString:)) else { return }
            guard let encoded = message.d, let data = Data(base64Encoded: encoded) else {
                if let ink = message.k { showWebStrokes(ink, page: page, from: message.from) }
                return
            }
            do {
                let strokes = try PKDrawing(data: data).strokes
                let sender = message.from.flatMap(peer)
                let now = Date()
                finishDrawing(from: message.from, page: page)
                recent = recent.filter { now.timeIntervalSince($0.arrived) < $0.lasts } + strokes.map { stroke in
                    RecentRemoteStroke(id: stroke.id, pageID: page, points: stroke.path.map { $0.location.applying(stroke.transform) },
                                       color: stroke.ink.color, width: max(2, stroke.path.first?.size.width ?? 3), arrived: now,
                                       lasts: Self.heldSeconds, held: true)
                }
                logger.debug("\(strokes.count) strokes arrived live on page \(page.uuidString, privacy: .public)")
                onStrokes(page, strokes, sender)
            } catch {
                logger.error("Live strokes didn't read as ink: \(String(reflecting: error), privacy: .public)")
            }
        case "remove":
            guard let page = message.page.flatMap(UUID.init(uuidString:)) else { return }
            onErase(page, (message.ids ?? []).compactMap(UUID.init(uuidString:)))
        case "saved":
            onSaved(message.by)
        case "role":
            if let role = message.role.flatMap(ShareRole.init(rawValue:)) { onRole(role) }
        case "paused":
            status = .paused(message.reason ?? "Live writing is paused for today.")
        case "error":
            logger.error("The live room said: \(message.reason ?? "", privacy: .public)")
        default:
            break
        }
    }

    // Prunes tints that have run their course, and strokes in progress that went quiet (their "end" lost to the room's
    // rate limit); the overlay calls it as it draws.
    func settleRecent(now: Date = .now) {
        let kept = recent.filter { now.timeIntervalSince($0.arrived) < $0.lasts }
        if kept.count != recent.count { recent = kept }
        let drawing = drawingNow.filter {
            now.timeIntervalSince($0.value.updatedAt) < ($0.value.ended ? Self.endedStrokeSeconds : Self.quietStrokeSeconds)
        }
        if drawing.count != drawingNow.count { drawingNow = drawing }
    }

    // A finished stroke's points stay up this long for its "add", which normally follows within a frame or two.
    nonisolated static let endedStrokeSeconds: TimeInterval = 1.5

    // The finished strokes arrived: the lifted strokes in progress they replace are let go.
    private func finishDrawing(from: String?, page: UUID) {
        guard let from else { return }
        let kept = drawingNow.filter { !($0.value.peerID == from && $0.value.pageID == page && $0.value.ended) }
        if kept.count != drawingNow.count { drawingNow = kept }
    }

    // The page took the strokes that came for it: their stand-ins fade off over the real ink.
    func release(page: UUID, now: Date = .now) {
        guard recent.contains(where: { $0.held && $0.pageID == page }) else { return }
        recent = recent.map { stroke in
            guard stroke.held, stroke.pageID == page else { return stroke }
            var released = stroke
            released.held = false
            released.lasts = now.timeIntervalSince(stroke.arrived) + Self.fadeSeconds
            return released
        }
    }

    nonisolated static let quietStrokeSeconds: TimeInterval = 4

    // Strokes from the web are shown, not added: rebuilt here they'd get new ids, and the web's saved page would then
    // bring each one in a second time.
    private func showWebStrokes(_ ink: PortableInk, page: UUID, from: String?) {
        do {
            let strokes = try ink.drawing().strokes
            let now = Date()
            finishDrawing(from: from, page: page)
            recent = recent.filter { now.timeIntervalSince($0.arrived) < $0.lasts } + strokes.map { stroke in
                RecentRemoteStroke(id: UUID(), pageID: page, points: stroke.path.map { $0.location.applying(stroke.transform) },
                                   color: stroke.ink.color, width: max(2, stroke.path.first?.size.width ?? 3), arrived: now,
                                   lasts: Self.webStrokeSeconds)
            }
            logger.debug("\(strokes.count) web strokes arrived live on page \(page.uuidString, privacy: .public); shown until sync brings them")
        } catch {
            logger.error("Live web strokes didn't read as ink: \(String(reflecting: error), privacy: .public)")
        }
    }

    func peer(_ id: String) -> LivePeer? { peers.first { $0.id == id } }

    // MARK: Sending

    // Tests read what would go out here instead of a socket.
    var transport: ((LiveMessage) -> Void)?

    private func send(_ message: LiveMessage) {
        if let transport {
            transport(message)
            return
        }
        guard let task, status == .live else { return }
        guard let data = try? JSONEncoder().encode(message) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.logger.notice("A live message didn't send: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func sendPage(_ pageID: UUID) {
        send(LiveMessage(t: "page", page: pageID.uuidString))
    }

    // Points of a stroke being drawn, gathered and sent about 20 times a second.
    func sendPoints(_ points: [CGPoint], stroke key: String, pageID: UUID, color: UIColor, width: CGFloat, now: Date = .now) {
        var message = pendingPoints[key] ?? LiveMessage(t: "pts", page: pageID.uuidString, s: key, p: [], c: color.hexString, w: Double(width))
        message.p = (message.p ?? []) + points.flatMap { [($0.x * 10).rounded() / 10, ($0.y * 10).rounded() / 10] }
        pendingPoints[key] = message
        if let last = lastPointSend[key], now.timeIntervalSince(last) < Self.pointInterval {
            // The pen paused: what came since the last send goes once the interval is up, not at the next move.
            guard trailingFlush[key] == nil else { return }
            let wait = Self.pointInterval - now.timeIntervalSince(last)
            trailingFlush[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                self.trailingFlush[key] = nil
                self.flushPoints(key)
            }
            return
        }
        flushPoints(key, now: now)
    }

    private func flushPoints(_ key: String, now: Date = .now) {
        guard let message = pendingPoints.removeValue(forKey: key), message.p?.isEmpty == false else { return }
        lastPointSend[key] = now
        send(message)
    }

    func sendEnd(stroke key: String) {
        trailingFlush.removeValue(forKey: key)?.cancel()
        flushPoints(key)
        lastPointSend[key] = nil
        send(LiveMessage(t: "end", s: key))
    }

    func sendStrokes(_ strokes: [PKStroke], pageID: UUID) {
        guard !strokes.isEmpty else { return }
        var batch: [PKStroke] = []
        var size = 0
        func flush() {
            guard !batch.isEmpty else { return }
            let drawing = PKDrawing(strokes: batch)
            send(LiveMessage(t: "add", page: pageID.uuidString, d: drawing.dataRepresentation().base64EncodedString(), k: PortableInk(drawing: drawing)))
            batch = []
            size = 0
        }
        for stroke in strokes {
            let bytes = Self.estimatedBytes(stroke)
            if bytes > Self.maxStrokeBytes {
                logger.notice("A \(bytes)-byte stroke is too big to send live; it reaches the others by sync")
                continue
            }
            if size + bytes > Self.maxStrokeBytes { flush() }
            batch.append(stroke)
            size += bytes
        }
        flush()
    }

    // A stroke's share of a message, both forms, from its size alone: encoding each stroke twice just to measure it, then
    // again in its batch, was four encodes per stroke. Generous per point, so a batch stays under the room's limit.
    nonisolated static func estimatedBytes(_ stroke: PKStroke) -> Int {
        var maskElements = 0
        stroke.mask?.cgPath.applyWithBlock { _ in maskElements += 1 }
        return 600 + stroke.path.count * bytesPerPoint + maskElements * bytesPerMaskElement
    }

    nonisolated static let bytesPerPoint = 100
    nonisolated static let bytesPerMaskElement = 120

    func sendErase(_ ids: [UUID], pageID: UUID) {
        guard !ids.isEmpty else { return }
        send(LiveMessage(t: "remove", page: pageID.uuidString, ids: ids.map(\.uuidString)))
    }

    func sendSaved() {
        send(LiveMessage(t: "saved"))
    }
}

extension UIColor {
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
