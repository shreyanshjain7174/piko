import Foundation
import PikoAudio
import PikoKit
import PikoTranscribe

/// Says replies out loud. Tests use a silent one.
@MainActor
protocol ReplyVoice {
    var isEnabled: Bool { get }
    /// Returns when the reply is over or stopped.
    func say(_ text: String, personality: PikoPersonality) async
    func stop()
}

/// Keeps Piko ready for "Hey Piko" while the user has that switched on, and for someone talking over a
/// reply. Everything heard while waiting is dropped on this iPhone; only a request that follows is kept.
@MainActor
final class AlwaysListening {
    static let key = "PikoAlwaysListening"

    private let session: SessionCoordinator
    private let listener: any WakeListener
    private var waiting: Task<Void, Never>?
    private var phases: Task<Void, Never>?
    private var isTalkedOver = false
    /// How listening during the last spoken reply went. Settings shows it in test builds.
    private(set) var lastTalkOver = "No reply spoken yet"
    /// Someone said "Hey Piko".
    var onCall: (@MainActor () async -> Void)?

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    init(session: SessionCoordinator, listener: any WakeListener) {
        self.session = session
        self.listener = listener
        session.staysArmed = Self.isOn
        let changes = session.phase   // Subscribe now: the session may be armed before the task runs.
        phases = Task { [weak self] in
            for await phase in changes {
                guard let self else { return }
                if phase == .armed { self.wait() } else { self.stopWaiting() }
            }
        }
    }

    deinit {
        phases?.cancel()
        waiting?.cancel()
    }

    func set(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.key)
        session.staysArmed = on
        if on { wait() } else { stopWaiting() }
    }

    /// Starts waiting for the name, if switched on and the microphone is ready.
    func wait() {
        stopWaiting()
        guard Self.isOn, session.currentPhase == .armed else { return }
        waiting = Task { [weak self, session, listener] in
            while !Task.isCancelled, session.currentPhase == .armed {
                let called = await listener.waitForCall(in: session.waitingBuffers())
                guard !Task.isCancelled, let self else { return }
                if called {
                    // Its own task: answering changes the phase, which cancels this one.
                    Task { await self.answer() }
                    return
                }
                // Speech was not available just then. Do not spin on it.
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Says a reply, and stops when someone talks over it. Returns true then; what they said so far is kept.
    func say(_ reply: String, with speaker: any ReplyVoice, personality: PikoPersonality = .warm) async -> Bool {
        isTalkedOver = false
        guard speaker.isEnabled, session.canHearOverPlayback else {
            lastTalkOver = session.currentPhase == .armed ? "No echo cancelling" : "Microphone was off"
            await speaker.say(reply, personality: personality)
            return false
        }
        stopWaiting()
        lastTalkOver = "Heard nobody"
        let listening = Task {
            let heard = await listener.waitForSomeone(in: session.waitingBuffers(), while: reply)
            guard !Task.isCancelled else { return }
            lastTalkOver = heard ? "Heard someone" : "Speech recognition stopped"
            guard heard else { return }
            isTalkedOver = true
            speaker.stop()
        }
        await speaker.say(reply, personality: personality)
        listening.cancel()
        if Self.isOn { wait() } else if !isTalkedOver { session.stopWaiting() }
        return isTalkedOver
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func answer() async {
        guard session.currentPhase == .armed else { return }
        await onCall?()
        // Piko could not take the call (busy, or the system refused): be ready for the next one.
        if session.currentPhase == .armed { wait() }
    }
}
