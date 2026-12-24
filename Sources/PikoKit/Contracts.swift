import Foundation

/// Identifiers shared by the app, the keyboard extension and the widget extension.
/// Change these in one place or the processes stop seeing each other.
public enum AppGroup {
    /// Must match `com.apple.security.application-groups` in every target's entitlements;
    /// mirrored by hand in `App/project.yml` since XcodeGen cannot read this constant.
    public static let identifier = "group.dev.piko.shared"
    public static let draftFile = "draft.json"
    public static let resultFile = "result.json"
    public static let stateFile = "state.json"
    public static let captureRequestFile = "capture-request.json"
    public static let audioLevelFile = "audio-level.json"
    public static let suggestionsFile = "suggestions.json"
}

/// Settings shared through the App Group's `UserDefaults`.
public enum KeyboardPreferences {
    public static let autoListenKey = "PikoAutoListenOnKeyboard"
    public static let suggestionsEnabledKey = "PikoSuggestionsEnabled"

    /// A single global switch; the keyboard cannot identify the host app.
    public static func suggestionsEnabled(in defaults: UserDefaults?) -> Bool {
        defaults?.object(forKey: suggestionsEnabledKey) as? Bool ?? true
    }

    /// While a session is armed, start listening as soon as the Piko keyboard appears.
    /// On unless the user turns it off.
    public static func autoListen(in defaults: UserDefaults?) -> Bool {
        defaults?.object(forKey: autoListenKey) as? Bool ?? true
    }
}

/// Darwin notification names. Cross-process, no payload — the payload goes through the App Group.
public enum Signal: String, Sendable, CaseIterable {
    case captureStart  = "dev.piko.capture.start"
    case captureStop   = "dev.piko.capture.stop"
    case draftUpdated  = "dev.piko.draft.updated"
    case resultReady   = "dev.piko.result.ready"
    case stateChanged  = "dev.piko.state.changed"
    case stopRequested = "dev.piko.stop.requested"
    case captureRequested = "dev.piko.capture.requested"
    case audioLevelUpdated = "dev.piko.audio.level.updated"
}

/// A durable request created by a system surface before the container app starts capture.
/// The UUID prevents an older consumer from clearing a newer cross-process request.
///
/// With `ask` set, the request is a Siri / Shortcuts "Ask Piko" turn that ended waiting on the user
/// (a confirm or a question). Home re-runs that text to its card instead of starting a capture.
/// The text lives only in this App Group file on the device, never in the Live Activity state.
public struct CaptureLaunchRequest: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    /// The user's request to re-run on Home; nil for a plain Talk to Piko launch.
    public var ask: String?
    /// How long this request stays valid. Nil uses the store's default (30 s, the Talk rule).
    public var lifetime: TimeInterval?

    /// An "Open to confirm" may be tapped well after Siri answered, so a queued ask outlives the
    /// 30 s Talk window. Ten minutes keeps it useful without leaving a stale request around for long.
    public static let askLifetime: TimeInterval = 10 * 60

    public init(id: UUID = UUID(), createdAt: Date = .now, ask: String? = nil, lifetime: TimeInterval? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.ask = ask
        self.lifetime = lifetime
    }

    /// A Siri ask waiting for Home, valid for `askLifetime`.
    public static func ask(_ text: String, now: Date = .now) -> CaptureLaunchRequest {
        CaptureLaunchRequest(createdAt: now, ask: text, lifetime: askLifetime)
    }
}

public enum SessionPhase: String, Codable, Sendable, Hashable, CaseIterable {
    case idle       // app not holding an audio session
    case armed      // session active, mic not capturing
    case capturing  // buffering audio
    case tidying    // capture finished, brain working
}

public struct SessionState: Codable, Sendable, Equatable {
    public var phase: SessionPhase
    public var heartbeat: Date
    public var skin: Skin
    public var profile: Profile
    /// The colour of Piko's face. Shared with the widget process like `skin`.
    public var tint: PikoTint

    public init(phase: SessionPhase = .idle,
                heartbeat: Date = .now,
                skin: Skin = .cute,
                profile: Profile = .message,
                tint: PikoTint = .white) {
        self.phase = phase
        self.heartbeat = heartbeat
        self.skin = skin
        self.profile = profile
        self.tint = tint
    }

    private enum CodingKeys: String, CodingKey { case phase, heartbeat, skin, profile, tint }

    /// State written before the face colour existed carries no `tint`; it reads as white.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = try container.decode(SessionPhase.self, forKey: .phase)
        heartbeat = try container.decode(Date.self, forKey: .heartbeat)
        skin = try container.decode(Skin.self, forKey: .skin)
        profile = try container.decode(Profile.self, forKey: .profile)
        tint = (try? container.decodeIfPresent(PikoTint.self, forKey: .tint)) ?? .white
    }

    /// The keyboard shows "tap to arm" rather than a mic button when this is false.
    /// The app is expected to refresh `heartbeat` at least every 2 seconds while armed.
    public func isLive(now: Date = .now, tolerance: TimeInterval = 5) -> Bool {
        phase != .idle && now.timeIntervalSince(heartbeat) < tolerance
    }
}

/// A streaming partial transcript.
///
/// `stablePrefix` is the number of leading characters the transcriber will not revise.
/// The keyboard inserts up to that point and only rewrites what follows — this is the
/// difference between text that arrives and text that thrashes.
public struct CaptureDraft: Codable, Sendable, Equatable {
    /// Bumped once per `arm()`, never reset mid-session. Compared before `sequence` so a
    /// new session's drafts always outrank a stale high-water mark left by the previous one.
    public var sessionEpoch: Int
    public var sequence: Int
    public var text: String
    public var stablePrefix: Int
    public var startedAt: Date

    public init(sessionEpoch: Int = 0, sequence: Int, text: String, stablePrefix: Int, startedAt: Date = .now) {
        self.sessionEpoch = sessionEpoch
        self.sequence = sequence
        self.text = text
        self.stablePrefix = stablePrefix
        self.startedAt = startedAt
    }

    /// The shared "is this newer" rule both processes must agree on. A `nil` previous draft is
    /// always superseded. A higher `sessionEpoch` always wins regardless of `sequence` — this is
    /// what closes the silent-drop bug where a new session's counter restarting at 0 would
    /// otherwise lose to the previous session's leftover high-water mark.
    public func isNewer(than previous: CaptureDraft?) -> Bool {
        guard let previous else { return true }
        if sessionEpoch != previous.sessionEpoch { return sessionEpoch > previous.sessionEpoch }
        return sequence > previous.sequence
    }
}

public enum Route: String, Codable, Sendable {
    case write    // text goes into the field the user is standing in
    case command  // an action to run — v0.2
    case recall   // a question about their own history — v0.2
}

public struct CaptureResult: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var raw: String          // what the transcriber heard, kept for edit-pair learning
    public var shipped: String      // what we inserted
    public var route: Route
    public var profile: Profile
    public var createdAt: Date
    public var timings: Timings

    public struct Timings: Codable, Sendable, Equatable {
        public var firstWordMS: Int
        public var transcribeMS: Int
        public var brainMS: Int
        public init(firstWordMS: Int = 0, transcribeMS: Int = 0, brainMS: Int = 0) {
            self.firstWordMS = firstWordMS
            self.transcribeMS = transcribeMS
            self.brainMS = brainMS
        }
    }

    public init(id: UUID = UUID(), raw: String, shipped: String, route: Route = .write,
                profile: Profile = .message, createdAt: Date = .now, timings: Timings = .init()) {
        self.id = id
        self.raw = raw
        self.shipped = shipped
        self.route = route
        self.profile = profile
        self.createdAt = createdAt
        self.timings = timings
    }
}

/// One correction the user made. The training signal for both the prompt and any later fine-tune.
public struct EditPair: Codable, Sendable, Equatable, Hashable {
    public var raw: String
    public var shipped: String
    public var final: String
    public var profile: Profile
    public var createdAt: Date

    public init(raw: String, shipped: String, final: String,
                profile: Profile = .message, createdAt: Date = .now) {
        self.raw = raw
        self.shipped = shipped
        self.final = final
        self.profile = profile
        self.createdAt = createdAt
    }
}

/// A tone. The keyboard cannot see the host app (CONSTRAINTS C7), so the user picks this.
public enum Profile: String, Codable, Sendable, CaseIterable {
    case message, email, note, code
    /// Shapes text a machine will parse for instructions. `.code` shapes text a human
    /// will read in a commit or a file.
    case agent

    public var styleHint: String {
        switch self {
        case .message: "Short and casual. Contractions fine. No greeting or sign-off."
        case .email:   "Polite and complete. Greeting and sign-off if the speaker implied one."
        case .note:    "Terse. Fragments fine. No pleasantries."
        case .code:    "Imperative mood, present tense, conventional-commit shape when it reads like a commit."
        case .agent:   "Imperative, unambiguous, no filler words or hedging. State the concrete file/symbol/action if the speaker named one. No greeting, no pleasantries, no restating the obvious."
        }
    }
}

public enum Skin: String, Codable, Sendable, CaseIterable, Hashable {
    case cute, cool, hero, sparkle
}

/// The colour of Piko's face, picked by the user. Separate from `Skin`: the skin paints the room,
/// the tint paints Piko. Mood changes Piko's expression, never this colour.
public enum PikoTint: String, Codable, Sendable, CaseIterable, Hashable {
    case white, babyPink, butterYellow, coolIndigo

    public var displayName: String {
        switch self {
        case .white:        "Cloud blue"
        case .babyPink:     "Baby pink"
        case .butterYellow: "Butter yellow"
        case .coolIndigo:   "Cool indigo"
        }
    }
}
