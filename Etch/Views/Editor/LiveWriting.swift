import Combine
import OSLog
import PencilKit
import SwiftUI

// Live writing in a shared notebook, between the editor and its LiveSession. Every change to a page's ink is sent as
// the strokes it added and erased (pen, eraser, undo and gestures alike); strokes from the others go onto the page
// once this iPad's own ink isn't mid-flight, so a stroke being written or a gesture being read is never disturbed.
@MainActor
final class LiveWriting: ObservableObject {
    @Published private(set) var live: LiveSession?
    // Nil: this account owns the notebook.
    @Published private(set) var role: ShareRole?

    var isBusy: @MainActor () -> Bool = { false }
    // Nil when the page's stored ink hasn't loaded: its strokes come by sync instead.
    var drawing: @MainActor (UUID) -> PKDrawing? = { _ in nil }
    var apply: @MainActor (PKDrawing, UUID) -> Void = { _, _ in }
    var roleChanged: @MainActor (ShareRole) -> Void = { _ in }
    // Changes for a page are on it now (or it hadn't loaded, and its file already has them).
    var taken: @MainActor (UUID) -> Void = { _ in }
    // The worker says a device saved this notebook to the server: sync now rather than at the next poll.
    var peerSaved: @MainActor () -> Void = {}

    // Each page's strokes as last sent or received: their ids in order, and each one's fingerprint by id.
    private struct Known {
        var ids: [UUID]
        var prints: [String: String]

        init(_ drawing: PKDrawing) {
            ids = drawing.strokes.map(\.id)
            prints = InkMerge.fingerprints(of: drawing)
        }
    }
    private var known: [UUID: Known] = [:]
    // Pages changed while nobody else was in the room, so nothing was worked out for them; caught up when someone comes.
    private var stale: Set<UUID> = []
    private var peersWatch: AnyCancellable?
    private var queued: [(page: UUID, strokes: [PKStroke], erased: [UUID])] = []
    private var retry: Task<Void, Never>?
    private var strokeKey: String?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "live-writing")

    var isActive: Bool { live != nil }
    var canWrite: Bool { role != .view }

    // Who to write with: the owner's own devices, and everyone it's shared with. Any notebook of one's own has a room
    // once signed in, so the iPad and the phone write together the way two people in a shared notebook do.
    static func room(for notebook: Notebook, userID: String?) -> (owner: String, role: ShareRole?)? {
        if let from = notebook.sharedFrom { return (from.owner, from.role) }
        if let userID { return (userID, nil) }
        return nil
    }

    func start(notebook: Notebook, baseURL: URL?, userID: String?, connects: Bool = true) {
        guard live == nil, let baseURL, let room = Self.room(for: notebook, userID: userID) else { return }
        role = room.role
        let session = LiveSession(baseURL: baseURL, owner: room.owner, notebookID: notebook.id) { EtchAccount.currentToken() }
        session.onStrokes = { [weak self] page, strokes, _ in self?.receive(page: page, strokes: strokes, erased: []) }
        session.onErase = { [weak self] page, ids in self?.receive(page: page, strokes: [], erased: ids) }
        notebookID = notebook.id
        session.onSaved = { [weak self] by in self?.savedOnServer(by: by) }
        session.onRole = { [weak self] role in
            self?.role = role
            self?.roleChanged(role)
        }
        // Published before it changes, so the new list comes in the value rather than from the session.
        peersWatch = session.$peers.sink { [weak self] peers in
            MainActor.assumeIsolated { if !peers.isEmpty { self?.catchUpStalePages() } }
        }
        live = session
        logger.info("Starting live writing in notebook \(notebook.id.uuidString, privacy: .public) as \(room.role?.rawValue ?? "owner", privacy: .public)")
        if connects { session.connect() }
    }

    func stop() {
        retry?.cancel()
        peersWatch = nil
        live?.disconnect()
        live = nil
        known = [:]
        stale = []
        queued = []
    }

    // Nobody else in the room: nothing is sent, so a page's strokes aren't worked out until someone comes.
    private var isAlone: Bool { live?.peers.isEmpty ?? true }

    private func remember(_ drawing: PKDrawing, pageID: UUID) {
        if isAlone {
            known[pageID] = nil
            stale.insert(pageID)
        } else {
            known[pageID] = Known(drawing)
            stale.remove(pageID)
        }
    }

    // Someone came into the room: pages changed while alone are taken as they are now, as if just sent.
    private func catchUpStalePages() {
        guard !stale.isEmpty else { return }
        for pageID in stale {
            known[pageID] = drawing(pageID).map(Known.init)
        }
        logger.debug("Caught up \(self.stale.count) pages written alone before someone came")
        stale = []
    }

    // A page's stored ink loaded: what's on it isn't news to anyone.
    func seen(_ drawing: PKDrawing, pageID: UUID) {
        guard isActive else { return }
        remember(drawing, pageID: pageID)
    }

    // Any change to a page's ink here.
    func publish(_ drawing: PKDrawing, pageID: UUID) {
        guard isActive else { return }
        guard !isAlone, let before = known[pageID] else {
            remember(drawing, pageID: pageID)
            return
        }
        let strokes = drawing.strokes
        let now: Known
        let added: [PKStroke]
        let erased: [UUID]
        // Writing appends: with the page before as a prefix, only the new strokes need a fingerprint.
        if strokes.count >= before.ids.count, zip(before.ids, strokes).allSatisfy({ $0 == $1.id }) {
            added = Array(strokes[before.ids.count...])
            erased = []
            var appended = before
            appended.ids += added.map(\.id)
            for stroke in added { appended.prints[stroke.id.uuidString] = InkMerge.fingerprint(stroke) }
            now = appended
        } else {
            now = Known(drawing)
            added = strokes.filter { before.prints[$0.id.uuidString] != now.prints[$0.id.uuidString] }
            erased = before.prints.keys.filter { now.prints[$0] == nil }.compactMap(UUID.init(uuidString:))
        }
        known[pageID] = now
        guard canWrite, let live else { return }
        if !added.isEmpty { live.sendStrokes(added, pageID: pageID) }
        if !erased.isEmpty { live.sendErase(erased, pageID: pageID) }
        if !added.isEmpty || !erased.isEmpty {
            logger.debug("Sent \(added.count) strokes and \(erased.count) erasures live on page \(pageID.uuidString, privacy: .public)")
        }
    }

    func points(page: UUID, points: [CGPoint], ended: Bool, color: UIColor, width: CGFloat) {
        guard canWrite, let live, live.isLive, !live.peers.isEmpty else { return }
        if ended {
            if let strokeKey { live.sendEnd(stroke: strokeKey) }
            strokeKey = nil
            return
        }
        let key = strokeKey ?? UUID().uuidString
        strokeKey = key
        live.sendPoints(points, stroke: key, pageID: page, color: color, width: width)
    }

    func pageShown(_ pageID: UUID) {
        live?.sendPage(pageID)
    }

    // One write is several files, each announced: a burst is one round, a moment after the last notice.
    private var savedNotice: Task<Void, Never>?

    private var notebookID: UUID?
    // An older worker names no device; its notice for this device's own push arrives within about a second.
    nonisolated static let ownEchoSeconds: TimeInterval = 2

    // Why a "saved" notice is this device's own echo, or nil when a peer saved.
    nonisolated static func ownEchoReason(by: String?, device: String, lastOwnPush: Date?, now: Date) -> String? {
        if let by { return by == device ? "it names this device" : nil }
        if let lastOwnPush, now.timeIntervalSince(lastOwnPush) < ownEchoSeconds, now >= lastOwnPush { return "it came within \(Int(ownEchoSeconds)) s of this device's own push" }
        return nil
    }

    private func savedOnServer(by: String?) {
        let last = notebookID.flatMap { OwnPushes.last(notebook: $0) }
        if let reason = Self.ownEchoReason(by: by, device: InstallID.id, lastOwnPush: last, now: Date()) {
            logger.info("Ignored a saved notice from the server: \(reason, privacy: .public)")
            return
        }
        savedNotice?.cancel()
        savedNotice = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.logger.info("The notebook was saved on the server; syncing now")
            self.peerSaved()
        }
    }

    // Ink sync brought for a page, taken the way live strokes are, live or not: never under a stroke in flight.
    func absorb(page: UUID, strokes: [PKStroke], erased: [UUID]) {
        receive(page: page, strokes: strokes, erased: erased)
    }

    private func receive(page: UUID, strokes: [PKStroke], erased: [UUID]) {
        queued.append((page, strokes, erased))
        applyQueued()
    }

    // Waits out a stroke in flight or a gesture being read, checking again shortly.
    func applyQueued() {
        guard !queued.isEmpty else { return }
        if isBusy() {
            guard retry == nil else { return }
            retry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                self?.retry = nil
                self?.applyQueued()
            }
            return
        }
        let batch = queued
        queued = []
        var pages: [UUID: PKDrawing] = [:]
        for change in batch {
            guard var drawing = pages[change.page] ?? self.drawing(change.page) else {
                logger.debug("Live ink for page \(change.page.uuidString, privacy: .public), which hasn't loaded here; sync brings it")
                continue
            }
            drawing = InkMerge.applying(added: change.strokes, erased: change.erased, to: drawing)
            pages[change.page] = drawing
        }
        for (page, drawing) in pages {
            // Recorded first, so applying it here doesn't send it straight back.
            remember(drawing, pageID: page)
            apply(drawing, page)
        }
        for page in Set(batch.map(\.page)) {
            taken(page)
            live?.release(page: page)
        }
    }
}

// The others' strokes while their pencils are down, in their colors with their initial at the tip, and strokes just
// finished tinted in that color for a moment over their own ink.
struct LiveInkOverlay: View {
    @ObservedObject var live: LiveSession
    @ObservedObject var viewport: NotebookCanvasViewport
    let controller: NotebookCanvasController

    var body: some View {
        let _ = viewport.revision
        ZStack {
            if !live.recent.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    Canvas { graphics, _ in
                        for stroke in live.recent {
                            let opacity = stroke.opacity(at: context.date)
                            guard opacity > 0 else { continue }
                            draw(stroke.points, on: stroke.pageID, color: stroke.color.withAlphaComponent(opacity), width: stroke.width, in: &graphics)
                        }
                    }
                    .onChange(of: Int(context.date.timeIntervalSince1970 * 2)) { _, _ in live.settleRecent(now: context.date) }
                }
            }
            Canvas { graphics, _ in
                for stroke in live.drawingNow.values {
                    draw(stroke.points, on: stroke.pageID, color: stroke.color, width: stroke.width, in: &graphics)
                }
            }
            ForEach(Array(live.drawingNow.values)) { stroke in
                if let tip = stroke.points.last, let point = controller.viewPaths(for: [[tip]], on: stroke.pageID).first?.first,
                   let peer = live.peer(stroke.peerID) {
                    PeerBadge(peer: peer, size: 20)
                        .position(x: point.x + 14, y: point.y - 14)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ points: [CGPoint], on page: UUID, color: UIColor, width: CGFloat, in graphics: inout GraphicsContext) {
        guard let path = controller.viewPaths(for: [points], on: page).first, path.count > 1 else { return }
        var line = Path()
        line.addLines(path)
        let scale = max(controller.zoomScale, 0.2)
        graphics.stroke(line, with: .color(Color(uiColor: color)), style: StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round))
    }
}

struct PeerBadge: View {
    let peer: LivePeer
    var size: CGFloat = 26

    var body: some View {
        Text(peer.initial)
            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(uiColor: peer.uiColor)))
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
    }
}

// Who's in the notebook, in the page's top corner beside the dog-ear. Sharing it is in the index's footer.
struct LivePresenceBar: View {
    @ObservedObject var live: LiveSession
    let role: ShareRole?

    var body: some View {
        HStack(spacing: -6) {
            ForEach(live.peers) { peer in
                PeerBadge(peer: peer)
                    .accessibilityLabel("\(peer.name) is here\(peer.role == "view" ? ", viewing" : "")")
            }
            statusChip
                .padding(.leading, live.peers.isEmpty ? 0 : 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-presence")
    }

    @ViewBuilder
    private var statusChip: some View {
        let text: String? = switch live.status {
        case .live: role == .view ? "view only" : nil
        case .connecting: "joining"
        case .offline: "offline; saving here"
        case .paused: "live paused"
        case .closed(let why): why
        }
        if let text {
            Text(text)
                .font(.graphiteSmall)
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .padding(.horizontal, 8)
                .accessibilityIdentifier("live-status")
        }
    }
}

// The owner's list of who a notebook is shared with: add by Google email as Edit or View, change a role, remove.
struct ShareNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    let notebook: Notebook
    let api: WorkerSyncRemote
    // Called with whether anyone is left, so the notebook's shared mark follows.
    let onMembersChanged: (Bool) async -> Void
    @State private var members: [WorkerSyncRemote.Member] = []
    @State private var email = ""
    @State private var role: ShareRole = .edit
    @State private var isWorking = false
    @State private var problem: String?
    @State private var loaded = false
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "share-sheet")

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("their Google email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .onSubmit(add)
                        .accessibilityIdentifier("share-email")
                    Picker("They can", selection: $role) {
                        Text("Edit").tag(ShareRole.edit)
                        Text("View").tag(ShareRole.view)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("share-role")
                    Button(isWorking ? "Sharing…" : "Share", action: add)
                        .disabled(isWorking || !email.contains("@"))
                        .accessibilityIdentifier("share-add")
                } footer: {
                    Text("They'll find it under Shared with you once they sign in to Etch with that Google account. Edit lets them write in it with you, live; View lets them watch.")
                }
                Section("Shared with") {
                    if !loaded {
                        ProgressView()
                    } else if members.isEmpty {
                        Text("Nobody yet").foregroundStyle(.secondary)
                    }
                    ForEach(members, id: \.email) { member in
                        HStack {
                            Text(member.email).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Menu(member.role == .edit ? "Can edit" : "Can view") {
                                Button("Can edit") { change(member, to: .edit) }
                                Button("Can view") { change(member, to: .view) }
                                Button("Remove", role: .destructive) { remove(member) }
                            }
                            .accessibilityIdentifier("share-member-role")
                        }
                        .accessibilityIdentifier("share-member")
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red).accessibilityIdentifier("share-problem") }
                }
            }
            .navigationTitle("Share \(notebook.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        do {
            members = try await api.members(of: notebook.id)
            problem = nil
        } catch {
            logger.error("Couldn't read who notebook \(notebook.id.uuidString, privacy: .public) is shared with: \(String(reflecting: error), privacy: .public)")
            problem = error.localizedDescription
        }
        loaded = true
    }

    private func add() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@"), !isWorking else { return }
        run { members = try await api.share(notebook.id, name: notebook.name, with: address, role: role); email = "" }
    }

    private func change(_ member: WorkerSyncRemote.Member, to role: ShareRole) {
        run { members = try await api.share(notebook.id, name: notebook.name, with: member.email, role: role) }
    }

    private func remove(_ member: WorkerSyncRemote.Member) {
        run { members = try await api.unshare(notebook.id, from: member.email) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            do {
                try await work()
                problem = nil
                await onMembersChanged(!members.isEmpty)
            } catch {
                logger.error("Sharing notebook \(notebook.id.uuidString, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }
}
