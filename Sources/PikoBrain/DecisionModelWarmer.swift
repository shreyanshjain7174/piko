import Foundation
import PikoKit

/// Outcome of an attempt to prewarm the on-device decision session.
public enum DecisionPrewarmOutcome: Equatable, Sendable {
    case fired
    case skippedUnavailable
    case skippedThrottled
}

/// Pure reuse-and-throttle state for a single prewarmed decision session.
/// Kept platform-independent so unit tests exercise it directly on macOS and iOS.
struct DecisionSessionCache<Session> {
    static var defaultThrottleInterval: Duration { .seconds(20) }

    private struct Prepared {
        let instructions: String
        let session: Session
        let warmedAt: ContinuousClock.Instant
    }

    private let minimumInterval: Duration
    private let now: () -> ContinuousClock.Instant
    private let isAvailable: () -> Bool
    private let makeSession: (String) -> Session
    private let prewarmSession: (Session, String) -> Void

    private var prepared: Prepared?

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
        prewarmWithOutcome(personality: personality, tools: tools) == .fired
    }

    mutating func prewarmWithOutcome(personality: PikoPersonality, tools: [ToolDescriptor]) -> DecisionPrewarmOutcome {
        prewarmWithOutcome(
            instructions: DecisionPrompt.instructions(for: personality),
            promptPrefix: DecisionPrompt.promptPrefix(tools: tools)
        )
    }

    /// Creates and prewarms one session for `instructions` and `promptPrefix`, unless the
    /// model is unavailable or a prepared session with the same instructions is still waiting
    /// within `minimumInterval`. Once consumed or when instructions differ, re-warms immediately.
    mutating func prewarmWithOutcome(instructions: String, promptPrefix: String) -> DecisionPrewarmOutcome {
        guard isAvailable() else {
            prepared = nil
            return .skippedUnavailable
        }
        let current = now()
        if let prepared,
           prepared.instructions == instructions,
           prepared.warmedAt.duration(to: current) < minimumInterval {
            return .skippedThrottled
        }
        let session = makeSession(instructions)
        prewarmSession(session, promptPrefix)
        prepared = Prepared(instructions: instructions, session: session, warmedAt: current)
        return .fired
    }

    /// Returns the prepared session if its instructions match `instructions` exactly, once,
    /// then drops it. Otherwise drops any stale prepared session and creates a fresh one.
    mutating func takeOrCreateWithStatus(instructions: String) -> (session: Session, reused: Bool) {
        let entry = prepared
        prepared = nil
        if let entry, entry.instructions == instructions {
            return (entry.session, true)
        }
        return (makeSession(instructions), false)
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

    private var cache = DecisionModelWarmer.makeCache()
    /// Talk has its own instructions, and which of the two is needed is only known once they have spoken.
    private var talkCache = DecisionModelWarmer.makeCache()

    private init() {}

    private static func makeCache() -> DecisionSessionCache<LanguageModelSession> {
        DecisionSessionCache(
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

    /// Prewarms one decision session for `personality` and `tools`, skipping as throttled only
    /// while a prepared session with the same instructions is still waiting within 20 seconds.
    /// Re-warms immediately once consumed or when instructions change, and skips when unavailable.
    @discardableResult
    public func prewarm(personality: PikoPersonality, tools: [ToolDescriptor]) -> Bool {
        prewarmWithOutcome(personality: personality, tools: tools) == .fired
    }

    /// Prewarms one decision session and one for talk, and reports whether it fired or why it was skipped.
    public func prewarmWithOutcome(personality: PikoPersonality, tools: [ToolDescriptor]) -> DecisionPrewarmOutcome {
        _ = talkCache.prewarmWithOutcome(
            instructions: Talk.instructions(for: personality, tools: DecisionPrompt.actionTools(tools)),
            promptPrefix: "")
        return cache.prewarmWithOutcome(personality: personality, tools: tools)
    }

    /// Non-blocking entry point for `@MainActor` UI and capture hooks.
    @MainActor
    public static func prewarm(personality: PikoPersonality, tools: [ToolDescriptor]) {
        Task {
            await shared.prewarm(personality: personality, tools: tools)
        }
    }

    func takeOrCreateSession(instructions: String) -> (session: LanguageModelSession, reused: Bool) {
        cache.takeOrCreateWithStatus(instructions: instructions)
    }

    func takeOrCreateTalkSession(instructions: String) -> LanguageModelSession {
        talkCache.takeOrCreateWithStatus(instructions: instructions).session
    }
}
#endif
