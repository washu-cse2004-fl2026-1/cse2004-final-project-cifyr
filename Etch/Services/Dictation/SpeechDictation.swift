import AVFoundation
import Foundation
import OSLog
import Speech

private let speechLog = Logger(subsystem: "com.cadenwarren.etch", category: "dictation")

// What a listener hears, as it hears it. A phrase is final once the speaker pauses; partial text may still change.
enum DictationEvent: Equatable, Sendable {
    case partial(String)
    case phrase(String)
    // Listening ended on its own; the reason is for the writer when it wasn't asked for.
    case stopped(reason: String?)
}

// The request the microphone feeds, swapped between phrases; the audio thread appends to whichever is current.
private final class FeedingRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ new: SFSpeechAudioBufferRecognitionRequest?) { lock.withLock { request = new } }
    func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { request?.append(buffer) } }
}

@MainActor
protocol DictationListening: AnyObject {
    func start(_ onEvent: @escaping @MainActor (DictationEvent) -> Void) async
    func stop()
}

// Speech to text with Apple's recognizer, on the iPad itself when it can be, so speech never leaves the device there.
// Each pause closes a phrase: the recognizer's running text is taken as final and a fresh request begins, which also
// keeps every request well under the recognizer's one-minute limit.
@MainActor
final class SpeechDictation: DictationListening {
    static let pause: Duration = .milliseconds(1300)

    // English always, in the iPad's own variant when its language is English: the writer's iPad lists Spanish too, and
    // English spoken to a Spanish recognizer comes back as Spanish words.
    static var listeningLocale: Locale {
        Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
    }

    private let recognizer = SFSpeechRecognizer(locale: SpeechDictation.listeningLocale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let feeding = FeedingRequest()
    private var task: SFSpeechRecognitionTask?
    private var heard = ""
    private var pauseTimer: Task<Void, Never>?
    private var onEvent: (@MainActor (DictationEvent) -> Void)?
    private var listening = false
    private var failures = 0
    // On-device first; when its model won't load (seen on the simulator: "Failed to initialize recognizer"), Apple's
    // regular dictation service takes over for the rest of the session.
    private var onDevice = true
    static let failureLimit = 5
    // A stop asked for while the permission prompt is up: the start finishes by stopping instead of opening the mic.
    private var stopRequested = false
    private var phraseStarted = ContinuousClock.now
    // A call or Siri takes the microphone and stops the engine without telling it; listening ends then.
    private var interruption: NSObjectProtocol?
    // Injectable so a test can hold the permission prompt open.
    var authorize: @MainActor () async -> Bool = { await SpeechDictation.authorized() }

    func start(_ onEvent: @escaping @MainActor (DictationEvent) -> Void) async {
        self.onEvent = onEvent
        stopRequested = false
        let allowed = await authorize()
        guard !stopRequested else {
            // Seen in review: without this the mic opened after the writer had already stopped, ducking other audio
            // with no way to end it.
            speechLog.info("Stopped before listening began")
            self.onEvent = nil
            onEvent(.stopped(reason: nil))
            return
        }
        guard allowed else {
            onEvent(.stopped(reason: "Allow Microphone and Speech Recognition for Etch in Settings"))
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            speechLog.error("Speech recognition isn't available for \(Self.listeningLocale.identifier, privacy: .public)")
            onEvent(.stopped(reason: "Speech recognition isn't available right now"))
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(feeding: feeding))
            engine.prepare()
            try engine.start()
        } catch {
            speechLog.error("Couldn't start the microphone: \(String(reflecting: error), privacy: .public)")
            // Undone so other apps' audio isn't left ducked by a session that never listened.
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                speechLog.error("Couldn't release the audio session after a failed start: \(String(reflecting: error), privacy: .public)")
            }
            self.onEvent = nil
            onEvent(.stopped(reason: "Couldn't start the microphone"))
            return
        }
        listening = true
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                                              queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init) == .began else { return }
            MainActor.assumeIsolated {
                speechLog.notice("The microphone was taken by another app or a call")
                self?.stop(reason: "Dictation stopped: the microphone was needed elsewhere")
            }
        }
        speechLog.info("Listening (on device: \(recognizer.supportsOnDeviceRecognition, privacy: .public))")
        beginPhrase()
    }

    func stop() { stop(reason: nil) }

    // One `.stopped` event, carrying why when it wasn't asked for.
    private func stop(reason: String?) {
        guard listening else {
            stopRequested = true
            return
        }
        listening = false
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        finishPhrase()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        speechLog.info("Stopped listening\(reason.map { ": \($0)" } ?? "", privacy: .public)")
        onEvent?(.stopped(reason: reason))
        onEvent = nil
    }

    private func beginPhrase() {
        guard listening, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition, onDevice { request.requiresOnDeviceRecognition = true }
        self.request = request
        phraseStarted = .now
        feeding.set(request)
        heard = ""
        task = recognizer.recognitionTask(with: request, resultHandler: Self.results(for: self, phraseID: ObjectIdentifier(request)))
    }

    // The audio tap, recognition results and permission replies arrive on the framework's own queues. Closures made
    // inside this main-actor class would be main-actor isolated, and Swift traps when one runs elsewhere (a crash
    // seen in the UI test), so they're made here, outside the actor, and hop back explicitly.
    nonisolated private static func tap(feeding: FeedingRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in feeding.append(buffer) }
    }

    nonisolated private static func results(for listener: SpeechDictation, phraseID: ObjectIdentifier)
        -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { [weak listener] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error.map { String(reflecting: $0) }
            Task { @MainActor in listener?.handle(text: text, isFinal: isFinal, failure: failure, phraseID: phraseID) }
        }
    }

    nonisolated private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private func handle(text: String?, isFinal: Bool, failure: String?, phraseID: ObjectIdentifier) {
        // Results of a phrase already closed arrive late; only the current request's count.
        guard let request, ObjectIdentifier(request) == phraseID else { return }
        if let text, !text.isEmpty {
            failures = 0
            heard = text
            onEvent?(.partial(text))
            pauseTimer?.cancel()
            pauseTimer = Task { [weak self] in
                try? await Task.sleep(for: Self.pause)
                guard !Task.isCancelled else { return }
                self?.finishPhrase()
                self?.beginPhrase()
            }
        }
        if isFinal {
            finishPhrase()
            beginPhrase()
        } else if let failure, listening {
            // "No speech detected" ends a request after silence; listening goes on with a new one, unless requests
            // keep failing with nothing heard, which would only spin.
            if Self.countsAsFailure(failure, lasted: .now - phraseStarted) { failures += 1 }
            if onDevice, heard.isEmpty, failure.contains("Failed to initialize") {
                speechLog.notice("On-device speech recognition won't start; using Apple's dictation service")
                onDevice = false
            }
            speechLog.debug("Recognition request ended (\(self.failures) in a row): \(failure, privacy: .public)")
            finishPhrase()
            if failures >= Self.failureLimit {
                speechLog.error("Speech recognition failed \(self.failures) times in a row; stopping: \(failure, privacy: .public)")
                stop(reason: "Speech recognition stopped working")
            } else {
                beginPhrase()
            }
        }
    }

    private func finishPhrase() {
        pauseTimer?.cancel()
        pauseTimer = nil
        let phrase = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        heard = ""
        request?.endAudio()
        request = nil
        feeding.set(nil)
        task?.cancel()
        task = nil
        if !phrase.isEmpty {
            speechLog.info("Heard a phrase of \(phrase.split(separator: " ").count) words")
            onEvent?(.phrase(phrase))
        }
    }

    // Apple's recognizer ends a request after silence with kAFAssistantErrorDomain 1110, "No speech detected".
    nonisolated static func isSilence(_ failure: String) -> Bool {
        failure.contains("Code=1110") || failure.localizedCaseInsensitiveContains("no speech detected")
    }

    // A real pause runs a few seconds before the recognizer gives up, and isn't a failure: counting it stopped
    // dictation while the writer was thinking. The same error at once means the recognizer can't run at all (seen on
    // the simulator), and not counting that restarted requests forever until the app was killed.
    nonisolated static let shortestPause: Duration = .seconds(2)

    nonisolated static func countsAsFailure(_ failure: String, lasted: Duration) -> Bool {
        !(isSilence(failure) && lasted >= shortestPause)
    }

    static func authorized() async -> Bool {
        let speech = await speechAuthorization()
        guard speech == .authorized else {
            speechLog.notice("Speech recognition not authorized: \(speech.rawValue)")
            return false
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        if !microphone { speechLog.notice("Microphone not authorized") }
        return microphone
    }
}
