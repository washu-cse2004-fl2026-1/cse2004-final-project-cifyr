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

    // A pause the writer took ends a request after seconds; the same error at once (the simulator, where speech can't
    // start) must still count, or requests restart forever: that hung and killed the app in the dictation UI test.
    @Test func onlyAPauseThatRanAWhileIsNotAFailure() {
        let silence = #"Error Domain=kAFAssistantErrorDomain Code=1110 "No speech detected""#
        #expect(!SpeechDictation.countsAsFailure(silence, lasted: .seconds(5)))
        #expect(SpeechDictation.countsAsFailure(silence, lasted: .milliseconds(40)))
        #expect(SpeechDictation.countsAsFailure("Failed to initialize recognizer", lasted: .seconds(5)))
    }

    @Test func itAlwaysListensForEnglish() {
        #expect(SpeechDictation.listeningLocale.language.languageCode == .english)
    }

    @Test func voiceAndSpeakAreDictation() {
        #expect(InkGestureSemanticParser.parse("voice") == .dictate)
        #expect(InkGestureSemanticParser.parse("speak") == .dictate)
    }

    @Test func silenceIsNotAFailure() {
        #expect(SpeechDictation.isSilence(#"Error Domain=kAFAssistantErrorDomain Code=1110 "No speech detected""#))
        #expect(!SpeechDictation.isSilence(#"Error Domain=kLSRErrorDomain Code=300 "Failed to initialize recognizer""#))
    }
}
