import Foundation
import PikoKit

/// Pure reuse-and-throttle state for a single prewarmed decision session.
/// Kept platform-independent so unit tests exercise it directly on macOS and iOS.
struct DecisionSessionCache<Session> {
    static var defaultThrottleInterval: Duration { .seconds(20) }

    private struct Prepared {
        let instructions: String
        let session: Session
    }

    private let minimumInterval: Duration
    private let now: () -> ContinuousClock.Instant
    private let isAvailable: () -> Bool
    private let makeSession: (String) -> Session
    private let prewarmSession: (Session, String) -> Void

    private var prepared: Prepared?
    private var lastPrewarmAt: ContinuousClock.Instant?

    init(
        minimumInterval: Duration = Self.defaultThrottleInterval,
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        isAvailable: @escaping () -> Bool,
        makeSession: @escaping (String) -> Session,
        prewarmSession: @escaping (Session, String) -> Void
    ) {
        self.minimumInterval = minimumInterval
        self.now = now
        self.isAvailable = isAvailable
        self.makeSession = makeSession
        self.prewarmSession = prewarmSession
    }

    @discardableResult
    mutating func prewarm(personality: PikoPersonality, tools: [ToolDescriptor]) -> Bool {
        prewarm(
            instructions: DecisionPrompt.instructions(for: personality),
            promptPrefix: DecisionPrompt.promptPrefix(tools: tools)
        )
    }

    /// Creates and prewarms one session for `instructions` and `promptPrefix`, unless the
    /// model is unavailable or a prewarm already ran within `minimumInterval`.
    @discardableResult
    mutating func prewarm(instructions: String, promptPrefix: String) -> Bool {
        guard isAvailable() else {
            prepared = nil
            return false
        }
        let current = now()
        if let lastPrewarmAt, lastPrewarmAt.duration(to: current) < minimumInterval {
            return false
        }
        let session = makeSession(instructions)
        prewarmSession(session, promptPrefix)
        prepared = Prepared(instructions: instructions, session: session)
        lastPrewarmAt = current
        return true
    }

    /// Returns the prepared session if its instructions match `instructions` exactly, once,
    /// then drops it. Otherwise drops any stale prepared session and creates a fresh one.
    mutating func takeOrCreate(instructions: String) -> Session {
        let entry = prepared
        prepared = nil
        if let entry, entry.instructions == instructions {
            return entry.session
        }
        return makeSession(instructions)
    }
}

#if os(iOS)
import FoundationModels

/// Main-actor-safe prewarmer for the on-device decision model.
/// Keeps at most one prepared `LanguageModelSession` on a single actor so the next matching
/// decision reuses it once and drops it before any transcript can accumulate.
@available(iOS 26.0, *)
public actor DecisionModelWarmer {
    public static let shared = DecisionModelWarmer()

    private var cache: DecisionSessionCache<LanguageModelSession>

    private init() {
        cache = DecisionSessionCache(
            isAvailable: {
                if case .available = SystemLanguageModel.default.availability {
                    return true
                }
                return false
            },
            makeSession: { instructions in
                LanguageModelSession(instructions: instructions)
            },
            prewarmSession: { session, promptPrefix in
                session.prewarm(promptPrefix: Prompt(promptPrefix))
            }
        )
    }

    /// Prewarms one decision session for `personality` and `tools`, throttled to at most once
    /// per 20 seconds. Skips when the on-device model is unavailable.
    @discardableResult
    public func prewarm(personality: PikoPersonality, tools: [ToolDescriptor]) -> Bool {
        cache.prewarm(personality: personality, tools: tools)
    }

    /// Non-blocking entry point for `@MainActor` UI and capture hooks.
    @MainActor
    public static func prewarm(personality: PikoPersonality, tools: [ToolDescriptor]) {
        Task {
            await shared.prewarm(personality: personality, tools: tools)
        }
    }

    func takeOrCreateSession(instructions: String) -> LanguageModelSession {
        cache.takeOrCreate(instructions: instructions)
    }
}
#endif
