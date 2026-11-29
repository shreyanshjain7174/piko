import Foundation

/// What Piko is doing on Home, from the model's real state.
public enum PikoPetActivity: Sendable, Equatable {
    case idle, listening, thinking, speaking, happy
}

/// Piko's expression. Mood changes the face, never its colour (that is `PikoTint`).
public enum PikoMood: String, Sendable, CaseIterable, Hashable {
    /// Calm and open-eyed.
    case rest
    /// Rest with the eyes shut for a moment.
    case blink
    /// A cornflower glow and taller eyes.
    case listening
    /// A small tilt and a sideways glance.
    case thinking
    /// Happy arc eyes and a deeper smile.
    case done
    /// Shut line eyes and no smile.
    case sleepy

    /// The waiting loop the Island steps through one beat at a time.
    public static let waitingLoop: [PikoMood] = [.rest, .rest, .blink, .rest]

    /// Piko in the Dynamic Island and on the Lock Screen. An assistant turn wins over the session
    /// phase; while waiting, `beat` steps through `waitingLoop`. With Reduce Motion Piko holds
    /// beat 0, the resting face, and never blinks.
    public static func island(phase: SessionPhase,
                              assistant: AssistantIslandStatus.Kind?,
                              beat: Int,
                              reduceMotion: Bool = false) -> PikoMood {
        let beat = reduceMotion ? 0 : beat
        if let assistant {
            switch assistant {
            case .thinking:     return .thinking
            case .done:         return .done
            case .needsConfirm: return .listening
            case .failed:       return .thinking
            }
        }
        switch phase {
        case .idle, .armed:
            let loop = waitingLoop
            return loop[((beat % loop.count) + loop.count) % loop.count]
        case .capturing: return .listening
        case .tidying:   return .thinking
        }
    }

    /// Piko on Home. A pat shows `done` only while Piko is otherwise idle, so listening, thinking,
    /// speech and a real completion keep priority. `blinking` turns a resting face into a blink.
    public static func home(_ activity: PikoPetActivity,
                            patted: Bool = false,
                            blinking: Bool = false) -> PikoMood {
        switch activity {
        case .idle:
            if patted { return .done }
            return blinking ? .blink : .rest
        case .listening, .speaking: return .listening
        case .thinking:             return .thinking
        case .happy:                return .done
        }
    }
}

/// Home's gentle idle life: a slow breath and a blink every few seconds. Pure functions of time.
public enum PikoFaceRhythm {
    /// Seconds between blinks.
    public static let blinkPeriod: TimeInterval = 4
    /// How long the eyes stay shut.
    public static let blinkLength: TimeInterval = 0.15
    /// Seconds per breath.
    public static let breathPeriod: TimeInterval = 4
    /// How far a breath scales Piko each way.
    public static let breathDepth = 0.02

    public static func isBlinking(at time: TimeInterval) -> Bool {
        guard time.isFinite else { return false }
        let into = time.truncatingRemainder(dividingBy: blinkPeriod)
        return (into < 0 ? into + blinkPeriod : into) < blinkLength
    }

    /// 1 ± `breathDepth`.
    public static func breathScale(at time: TimeInterval) -> Double {
        guard time.isFinite else { return 1 }
        return 1 + breathDepth * sin(2 * .pi * time.truncatingRemainder(dividingBy: breathPeriod) / breathPeriod)
    }
}
