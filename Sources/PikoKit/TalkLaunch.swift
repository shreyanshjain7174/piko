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
    /// No new words for this long ends a turn, whatever the microphone hears. Words come about a second
    /// late, so after a pause for thought they can stall for 2 seconds while the user is talking again.
    public static let pause: TimeInterval = 2.5
    /// Give up when nothing was heard for this long.
    public static let silenceTimeout: TimeInterval = 10
    /// Hard cap, so steady background noise or music can never keep the mic open.
    public static let maximumTurn: TimeInterval = 60

    public static func shouldStop(heard: Bool, quietFor: TimeInterval, waited: TimeInterval) -> Bool {
        if waited >= maximumTurn { return true }
        return heard ? quietFor >= pause : waited >= silenceTimeout
    }

    /// The transcriber sends words about once a second, so once the microphone has been quiet this
    /// long every word is in `text`. Waiting on the words alone takes about 3 seconds.
    static let settled: TimeInterval = 1.1
    /// "Remind me to…" is someone thinking, not someone finished.
    static let thinking: TimeInterval = 2

    /// `micQuietFor` is nil until the microphone has heard something. A noisy room never goes quiet,
    /// so `shouldStop` still ends those turns.
    public static func isFinished(_ text: String, micQuietFor: TimeInterval?) -> Bool {
        guard let micQuietFor,
              let last = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).last
        else { return false }
        return micQuietFor >= (leadsOn.contains(String(last)) ? thinking : settled)
    }

    private static let leadsOn: Set<String> = [
        "a", "an", "the", "to", "for", "of", "and", "or", "but", "so", "that", "with", "at", "on", "in", "from",
        "about", "if", "when", "because", "my", "your", "his", "her", "our", "their", "is", "are", "was", "were",
        "um", "umm", "uh", "uhh", "er", "erm", "hmm",
    ]
}

/// A request spoken to Piko is understood as it was said. Only fillers and spoken corrections are
/// worth the extra model run that dictated text gets.
public enum SpokenRequest {
    public static func needsTidying(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).joined(separator: " ")
        return [" um ", " umm ", " uh ", " uhh ", " er ", " erm ", " hmm ", " i mean ", " you know ",
                " no wait ", " scratch that ", " sorry "].contains { " \(words) ".contains($0) }
    }
}
