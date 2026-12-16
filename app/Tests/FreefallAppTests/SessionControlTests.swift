import Foundation
import FreefallClient
import FreefallCore
import Testing
@testable import FreefallApp

@MainActor
struct SessionControlTests {
    @Test func activeTaskWithClosedMicDoesNotReportVoiceStreaming() {
        let state = onboardingState()
        state.status = .connected
        state.label = .working
        state.speechInput = .automatic
        #expect(state.sendingText.contains("Mic off"))
        state.listening = true
        #expect(state.sendingText.contains("voice and app text"))
        #expect(PopoverView(state: state).statusText.0 == "Working · Mic on")
    }

    @Test func connectingVoiceCanBeStoppedBeforeTheMicOpens() {
        let state = onboardingState()
        state.status = .connected
        state.label = .listening
        state.live = true
        #expect(state.canStop)
        #expect(!state.menuBarActivity.microphoneOpen)
        #expect(PopoverView(state: state).statusText.0 == "Starting voice")
        state.stop()
        #expect(!state.live && !state.canStop)
    }

    @Test func stopDropsDeferredTextAndVoiceEvenBeforeConnecting() {
        let state = onboardingState()
        state.pendingText = ["queued"]
        state.wantsLive = true
        #expect(state.canStop)
        state.stop()
        #expect(state.pendingText.isEmpty && !state.wantsLive && !state.canStop)
    }

    @Test func stopDuringFocusDelayCannotResumeAnInsert() async {
        let state = onboardingState()
        let session = ClientSession(config: SessionConfig(), overlay: state.overlay)
        state.bindSession(session)
        state.status = .connected
        state.answer = "test answer"
        state.insertAnswer(after: 0)
        #expect(state.canStop)
        state.stop()
        let count = session.connection.sentEvents
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(session.stopped && !state.insertPending && !state.canStop)
        #expect(session.connection.sentEvents == count)
    }
}
