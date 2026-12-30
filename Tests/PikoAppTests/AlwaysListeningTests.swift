import AVFAudio
import PikoAudio
import PikoBridge
import PikoKit
import PikoTranscribe
import Testing
@testable import Piko

@Suite(.serialized) @MainActor
struct AlwaysListeningTests {
    /// Hears the name in the first wait only.
    private actor OneCall: WakeListener {
        private(set) var waits = 0
        func waitForCall(in buffers: AsyncStream<AVAudioPCMBuffer>) async -> Bool {
            waits += 1
            if waits == 1 { return true }
            for await _ in buffers {}
            return false
        }
        func waitForSomeone(in buffers: AsyncStream<AVAudioPCMBuffer>, while piko: String) async -> Bool { false }
    }

    /// Hears someone at once, as if they talked over Piko.
    private struct Interrupting: WakeListener {
        func waitForCall(in buffers: AsyncStream<AVAudioPCMBuffer>) async -> Bool { false }
        func waitForSomeone(in buffers: AsyncStream<AVAudioPCMBuffer>, while piko: String) async -> Bool { true }
    }

    private func makeSession() throws -> SessionCoordinator {
        SessionCoordinator(channel: try #require(DarwinChannel()), interruptions: NullInterruptionSource(),
                           audioSession: .init(activate: {}, deactivate: {}), isForeground: { true })
    }

    @Test func aCallIsAnsweredOnceAndPikoWaitsAgain() async throws {
        let session = try makeSession(), listener = OneCall()
        let listening = AlwaysListening(session: session, listener: listener)
        defer { listening.set(false) }
        var answered = 0
        listening.onCall = { answered += 1 }
        listening.set(true)
        try await session.arm()
        for _ in 0..<40 where await listener.waits < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(answered == 1)
        #expect(await listener.waits == 2)
        await session.disarm()
    }

    @Test func nothingListensWhileSwitchedOff() async throws {
        let session = try makeSession(), listener = OneCall()
        let listening = AlwaysListening(session: session, listener: listener)
        listening.set(false)
        try await session.arm()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await listener.waits == 0)
        await session.disarm()
    }

    /// "Speaks" without a sound until it is stopped.
    private final class SilentVoice: ReplyVoice {
        let isEnabled = true
        private(set) var isSpeaking = false
        func say(_ text: String, personality: PikoPersonality) async {
            isSpeaking = true
            for _ in 0..<200 where isSpeaking { try? await Task.sleep(for: .milliseconds(10)) }
        }
        func stop() { isSpeaking = false }
    }

    @Test func talkingOverPikoStopsTheReply() async throws {
        let session = try makeSession(), voice = SilentVoice()
        let listening = AlwaysListening(session: session, listener: Interrupting())
        listening.set(false)
        try await session.arm()
        #expect(await listening.say("The sky is blue.", with: voice))
        #expect(!voice.isSpeaking)
        await session.disarm()
    }

    /// The tests run on someone's Mac.
    @Test func testsNeverTalkOutLoud() { #expect(!Speaker().isEnabled) }
}
