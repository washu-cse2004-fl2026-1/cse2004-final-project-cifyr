import Foundation
import Testing
@testable import Etch

@MainActor
struct SpeechDictationTests {
    // Found in review: a stop while the permission prompt was up was ignored, and the mic opened afterwards.
    @Test func aStopWhileAskingForPermissionEndsWithoutListening() async {
        let dictation = SpeechDictation()
        var release: CheckedContinuation<Bool, Never>?
        dictation.authorize = { await withCheckedContinuation { release = $0 } }
        var events: [DictationEvent] = []
        let started = Task { await dictation.start { events.append($0) } }
        while release == nil { await Task.yield() }
        dictation.stop()
        release?.resume(returning: true)
        await started.value
        #expect(events == [.stopped(reason: nil)], "one stop, and nothing heard or opened: \(events)")
    }

    @Test func silenceIsNotAFailure() {
        #expect(SpeechDictation.isSilence(#"Error Domain=kAFAssistantErrorDomain Code=1110 "No speech detected""#))
        #expect(!SpeechDictation.isSilence(#"Error Domain=kLSRErrorDomain Code=300 "Failed to initialize recognizer""#))
    }
}
