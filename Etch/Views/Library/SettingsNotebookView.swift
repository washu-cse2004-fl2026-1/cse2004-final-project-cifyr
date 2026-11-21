import OSLog
import SwiftUI

// Every setting on one page of the binder, lettered in pencil like the rest of the notebook. Opened from the
// index's footer, and from the editor's controls sheet, which pushes this same page.
struct SettingsNotebookView: View {
    @Environment(\.dismiss) private var dismiss
    // Nil in previews and unit tests, where there's nothing to sync with; the section is left out.
    var sync: SyncController? = SyncController.current
    @StateObject private var settings = EtchSettings()
    var handwriting: HandwritingStore = .shared
    // The editor shares its own live trace; opened from the index, the page shares the trace file itself.
    var onShareGestureTrace: (() -> Void)?
    // Set when the page is opened over a notebook: adds a page holding a picture to it. It used to sit behind the ink
    // menu's "…", which is gone.
    var onAddImagePage: (() -> Void)?

    @State private var knownGlyphs = 0
    @State private var lessonOpen = false
    @State private var confirmingForget = false
    @State private var sharingTrace = false
    @State private var traceProblem: String?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "settings")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                header
                if let onAddImagePage { notebookSection(addImagePage: onAddImagePage) }
                writingSection
                mathSection
                handwritingSection
                if let sync { SyncSettingsSection(sync: sync) }
                diagnosticsSection
            }
            .padding(.leading, 72)
            .padding(.trailing, 40)
            .padding(.vertical, 36)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(alignment: .leading) {
            // The margin rule of a notebook page, in faint red pencil.
            SketchLine(from: .top, to: .bottom, seed: "settings-margin", lineWidth: 1, ink: .pencilRed, roughness: 0.2)
                .frame(width: 6)
                .opacity(0.35)
                .padding(.leading, 48)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .graphitePaper()
        .environment(\.colorScheme, .light)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-page")
        .onAppear(perform: appear)
        .onChange(of: lessonOpen) { if !lessonOpen { refreshHandwriting() } }
        .sheet(isPresented: $lessonOpen) { HandwritingLessonView(store: handwriting) }
        .sheet(isPresented: $sharingTrace) { ShareSheet(items: [Self.traceURL]) }
        .confirmationDialog("Forget your handwriting?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) {
                logger.info("Forgetting the writer's handwriting (\(knownGlyphs) characters) from settings")
                handwriting.reset()
                refreshHandwriting()
            }
        } message: {
            Text("Answers go back to Etch's own hand until it learns yours again.")
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Settings")
                .font(.graphiteLabel(size: 38, relativeTo: .largeTitle))
                .foregroundStyle(GraphitePalette.graphite)
                .graphiteUnderline(seed: "settings-title", lineWidth: 1.4, ink: .graphiteSoft)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 16)
            Button { dismiss() } label: {
                Text("done")
                    .font(.graphiteLabel(size: 19))
                    .foregroundStyle(GraphitePalette.pencilBlue)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done")
            .accessibilityIdentifier("settings-done")
        }
    }

    private func notebookSection(addImagePage: @escaping () -> Void) -> some View {
        GraphiteFormSection(title: "This notebook", note: "A photo or scan becomes a page of its own, to write over.") {
            GraphiteFormButton(title: "Add Image as Page", icon: .picture) {
                logger.info("Add image as page chosen in settings")
                dismiss()
                addImagePage()
            }
            .accessibilityIdentifier("settings-add-image-page")
        }
    }

    private var writingSection: some View {
        GraphiteFormSection(title: "Writing", note: "Tools, undo and redo sit on the side of your other hand.") {
            GraphiteMenuPicker(title: "Writing hand", selection: $settings.writingHand,
                               options: WritingHand.allCases.map { ($0, $0.title) }, identifier: "writing-hand-picker")
        }
    }

    private var mathSection: some View {
        GraphiteFormSection(title: "Math", note: mathNote) {
            GraphiteMenuPicker(title: "Worked out by", selection: $settings.mathEngine,
                               options: MathEngine.allCases.map { ($0, $0.title) }, identifier: "math-engine-picker")

            if settings.isOllama {
                GraphiteTextField(title: "Mac address", text: $settings.ollamaURL, prompt: "name.ts.net or https://…", keyboard: .URL,
                                  identifier: "math-ollama-url")
                if let problem = settings.ollamaURLProblem {
                    GraphiteFormNote(text: problem, isProblem: true)
                }
                GraphiteTextField(title: "Model", text: $settings.ollamaModel, prompt: OllamaMathReader.defaultModel,
                                  identifier: "math-ollama-model")
            }
            if settings.isGemini {
                GraphiteTextField(title: "Model", text: $settings.geminiModel, prompt: GeminiMathReader.defaultModel,
                                  identifier: "math-gemini-model")
            }

            if settings.hasSecret {
                GraphiteFormNote(text: settings.isOllama ? "Token saved on this iPad." : "Key saved on this iPad.")
                    .accessibilityIdentifier("math-key-saved")
                GraphiteFormButton(title: settings.isOllama ? "Remove Token" : "Remove Key", icon: .trash, isDestructive: true,
                                   action: settings.removeSecret)
                    .accessibilityIdentifier("math-key-remove")
            } else {
                GraphiteTextField(title: secretTitle, text: $settings.secretDraft, prompt: secretPrompt, isSecure: true,
                                  identifier: "math-key-field", onSubmit: settings.saveSecret)
                GraphiteFormButton(title: settings.isOllama ? "Save Token" : "Save Key", isEnabled: settings.canSaveSecret,
                                   action: settings.saveSecret)
                    .accessibilityIdentifier("math-key-save")
            }
            if let problem = settings.problem {
                GraphiteFormNote(text: problem, isProblem: true)
            }
        }
    }

    private var mathNote: String {
        switch settings.mathEngine {
        case .ollama:
            "Sums are worked out on this iPad. Integrals, derivatives, equations and matrices are sent as a picture of just that handwriting to the Ollama on your Mac, and an answer is offered only after the iPad checks it."
        case .gemini:
            "Sums are worked out on this iPad. With a key from aistudio.google.com, integrals, derivatives, equations and matrices are sent to Google as a picture of just that handwriting, and an answer is offered only after the iPad checks it. On Google's free tier, Google may use those pictures to improve its products."
        case .claude:
            "Sums are worked out on this iPad. With a key, integrals, derivatives, equations and matrices are sent to Anthropic as a picture of just that handwriting, and an answer is offered only after the iPad checks it."
        }
    }

    private var secretTitle: String {
        switch settings.mathEngine {
        case .ollama: "Tunnel token"
        case .gemini: "Gemini API key"
        case .claude: "Anthropic API key"
        }
    }

    private var secretPrompt: String {
        switch settings.mathEngine {
        case .ollama: "paste the token"
        case .gemini: "paste the key"
        case .claude: "sk-ant-…"
        }
    }

    private var handwritingSection: some View {
        GraphiteFormSection(
            title: "Handwriting",
            note: knownGlyphs == 0
                ? "Answers and dictation are written in Etch's own hand until it learns yours: from your writing as you go, words you circle and tap, math you keep, or a short lesson."
                : "Etch writes answers and dictation in your hand. It knows \(knownGlyphs) characters and keeps learning as you write.",
            noteID: "handwriting-known"
        ) {
            GraphiteFormButton(title: "Teach Etch My Handwriting", icon: .pencil) { lessonOpen = true }
                .accessibilityIdentifier("handwriting-teach")
            if knownGlyphs > 0 {
                GraphiteFormButton(title: "Forget My Handwriting", icon: .trash, isDestructive: true) { confirmingForget = true }
                    .accessibilityIdentifier("handwriting-forget")
            }
        }
    }

    private var diagnosticsSection: some View {
        GraphiteFormSection(title: "Diagnostics",
                            note: "Shows why a loop or command was not recognized and records each attempt for tuning.") {
            GraphiteToggle(title: "Record gesture diagnostics", isOn: $settings.gestureDiagnostics)
                .accessibilityIdentifier("gesture-diagnostics-toggle")
            if settings.gestureDiagnostics {
                GraphiteFormButton(title: "Share Gesture Trace", icon: .share, action: shareTrace)
                    .accessibilityIdentifier("gesture-trace-share")
                if let traceProblem {
                    GraphiteFormNote(text: traceProblem, isProblem: true)
                }
            }
        }
    }

    // MARK: Behaviour

    private func appear() {
        logger.debug("Settings opened: math by \(settings.mathEngine.rawValue, privacy: .public), \(settings.writingHand.rawValue, privacy: .public) hand")
        settings.refreshSecrets()
        refreshHandwriting()
    }

    private func refreshHandwriting() {
        knownGlyphs = handwriting.profile.glyphCount
    }

    private func shareTrace() {
        if let onShareGestureTrace {
            onShareGestureTrace()
            return
        }
        let url = Self.traceURL
        InkGestureTrace.drain()
        guard FileManager.default.fileExists(atPath: url.path) else {
            logger.info("No gesture trace to share yet at \(url.path, privacy: .public)")
            traceProblem = "Nothing recorded yet. Try a gesture, then share."
            return
        }
        traceProblem = nil
        sharingTrace = true
    }

    // Where the editor's trace writes, read without starting a trace of our own.
    private static var traceURL: URL { InkGestureTrace().fileURL }
}

// Watches the controller and the account, so the status line and sign-in state update while the page is open.
private struct SyncSettingsSection: View {
    @ObservedObject var sync: SyncController

    var body: some View {
        GraphiteFormSection(title: "Sync",
                            note: "Signed in, your notebooks are kept on Etch's server and merged with your other devices, and you'll "
                                + "be able to open them in a browser. Nothing is deleted because it's missing; when two devices change "
                                + "the same page, both versions are kept. Each Google account keeps its own notebooks: signing in to "
                                + "another sets this iPad's aside, and they come back when you sign in to theirs again.") {
            if let account = sync.account {
                SyncAccountRows(sync: sync, account: account)
            } else {
                GraphiteFormNote(text: "Sync isn't available in this build.")
                    .accessibilityIdentifier("sync-unavailable")
            }
        }
    }
}

private struct SyncAccountRows: View {
    @ObservedObject var sync: SyncController
    @ObservedObject var account: EtchAccount
    @State private var notUploaded: String?

    var body: some View {
        if account.needsSignIn {
            GraphiteFormNote(text: "Your sign-in ran out; sign in again to keep syncing.", isProblem: true)
                .accessibilityIdentifier("sync-needs-sign-in")
            GraphiteFormButton(title: account.isSigningIn ? "Signing In…" : "Sign in with Google", icon: .sync,
                               isEnabled: !account.isSigningIn) { account.signIn() }
                .accessibilityIdentifier("sync-sign-in")
        } else if let session = account.session {
            GraphiteFormNote(text: "Signed in as \(session.email ?? "your Google account")")
                .accessibilityIdentifier("sync-account")
            GraphiteFormNote(text: sync.statusText, isProblem: sync.lastError != nil)
                .accessibilityIdentifier("sync-status")
            GraphiteFormButton(title: "Sync Now", icon: .sync) { sync.syncNow() }
                .disabled(sync.isSyncing)
                .accessibilityIdentifier("sync-now")
            GraphiteFormButton(title: sync.isSigningOut ? "Uploading, Then Signing Out…" : "Sign Out", icon: .back, isDestructive: true,
                               isEnabled: !sync.isSigningOut) {
                Task {
                    if case .notUploaded(let why) = await sync.signOut() { notUploaded = why }
                }
            }
            .accessibilityIdentifier("sync-sign-out")
            .confirmationDialog("Some changes haven't reached your account",
                                isPresented: Binding(get: { notUploaded != nil }, set: { if !$0 { notUploaded = nil } }),
                                titleVisibility: .visible) {
                Button("Sign Out Anyway", role: .destructive) {
                    notUploaded = nil
                    Task { await sync.signOut(force: true) }
                }
                Button("Stay Signed In", role: .cancel) { notUploaded = nil }
            } message: {
                Text("\(notUploaded ?? ""). They stay on this iPad and go up the next time you sign in to this account.")
            }
        } else {
            GraphiteFormButton(title: account.isSigningIn ? "Signing In…" : "Sign in with Google", icon: .sync,
                               isEnabled: !account.isSigningIn) { account.signIn() }
                .accessibilityIdentifier("sync-sign-in")
        }
        if let shared = sync.shared, account.session != nil {
            SharedSyncNote(shared: shared)
        }
        if let problem = sync.accountProblem {
            GraphiteFormNote(text: problem, isProblem: true)
                .accessibilityIdentifier("sync-account-problem")
        }
        if let problem = account.problem {
            GraphiteFormNote(text: problem, isProblem: true)
                .accessibilityIdentifier("sync-problem")
        }
    }
}

// Why notebooks shared with this account aren't syncing, when they aren't.
private struct SharedSyncNote: View {
    @ObservedObject var shared: SharedSync

    var body: some View {
        if let problem = shared.problem {
            GraphiteFormNote(text: "Shared notebooks: \(problem)", isProblem: true)
                .accessibilityIdentifier("sync-shared-problem")
        } else if !shared.entries.isEmpty {
            GraphiteFormNote(text: shared.entries.count == 1 ? "1 notebook is shared with you." : "\(shared.entries.count) notebooks are shared with you.")
                .accessibilityIdentifier("sync-shared-count")
        }
    }
}
