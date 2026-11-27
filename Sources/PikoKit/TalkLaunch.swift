import Foundation

/// How "Talk to Piko" from Control Center, the Action Button or Siri reaches a listening Piko.
/// The intent first tries to listen without opening the app. Anything short of that opens Piko,
/// so the user never taps the control and gets nothing.
public enum TalkLaunch {
    /// What the app managed while the intent ran in the background.
    public enum Attempt: Sendable, Equatable {
        /// The Live Activity is up and the microphone is capturing.
        case listening
        /// A turn is already capturing or tidying. Leave it alone.
        case busy
        /// Stop arrived while the turn was starting. Respect it.
        case stopped
        /// The system or a missing precondition (permission, speech assets, Live Activity,
        /// background audio) blocked listening off screen.
        case refused
    }

    public enum NextStep: Sendable, Equatable {
        case done
        case continueInForeground
        /// Cannot listen and cannot open Piko from here. Tell the user to open it.
        case giveUp
    }

    public static func nextStep(after attempt: Attempt, canContinueInForeground: Bool) -> NextStep {
        switch attempt {
        case .listening, .busy, .stopped:
            return .done
        case .refused:
            return canContinueInForeground ? .continueInForeground : .giveUp
        }
    }
}

/// When a voice turn with nobody watching the screen should stop listening on its own.
public enum EndOfTurn {
    /// Silence after speech that ends a turn. Matches Home's pause rule.
    public static let pause: TimeInterval = 1.6
    /// Give up when nothing was heard for this long.
    public static let silenceTimeout: TimeInterval = 10
    /// Hard cap, so steady background noise or music can never keep the mic open.
    public static let maximumTurn: TimeInterval = 60

    public static func shouldStop(heard: Bool, quietFor: TimeInterval, waited: TimeInterval) -> Bool {
        if waited >= maximumTurn { return true }
        return heard ? quietFor >= pause : waited >= silenceTimeout
    }
}
