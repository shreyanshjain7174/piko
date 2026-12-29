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

    @Test func talkingOverPikoStopsTheReply() async throws {
        let session = try makeSession(), speaker = Speaker()
        let listening = AlwaysListening(session: session, listener: Interrupting())
        listening.set(false)
        try await session.arm()
        var isSpeaking = false
        speaker.onSpeakingChange = { isSpeaking = $0 }
        let spoken = speaker.isEnabled
        UserDefaults.standard.set(true, forKey: Speaker.enabledKey)
        defer { UserDefaults.standard.set(spoken, forKey: Speaker.enabledKey) }
        let reply = String(repeating: "This is a very long reply. ", count: 40)
        let started = ContinuousClock.now
        #expect(await listening.say(reply, with: speaker))
        #expect(started.duration(to: .now) < .seconds(10))
        #expect(!isSpeaking)
        await session.disarm()
    }
}
