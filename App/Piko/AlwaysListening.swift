import Foundation
import PikoAudio
import PikoKit
import PikoTranscribe

/// Keeps Piko ready for "Hey Piko" while the user has that switched on. Everything heard while
/// waiting is dropped on this iPhone; only a request that follows the call is kept.
@MainActor
final class AlwaysListening {
    static let key = "PikoAlwaysListening"

    private let session: SessionCoordinator
    private let listener: any WakeListener
    private var waiting: Task<Void, Never>?
    private var phases: Task<Void, Never>?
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
