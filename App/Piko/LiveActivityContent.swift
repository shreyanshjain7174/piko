import Foundation
import PikoBrain
import PikoKit

/// Pure decision logic for Live Activity content — no ActivityKit dependency, so it can be
/// unit-tested on macOS and iOS alike. `LiveActivityController` is the only consumer.
public enum LiveActivityContent {
    /// Counts words in `text`, discarding empty substrings from irregular whitespace.
    public static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Stub per 07-RESEARCH.md — real waveform-accurate levels are out of scope for this plan.
    public static func placeholderLevels() -> [Int] {
        Array(repeating: 0, count: 8)
    }

    /// How long Piko holds each frame in the Dynamic Island. Slow while waiting, so the island
    /// reads as alive without fidgeting; quicker while listening or thinking. `nil` means no
    /// heartbeat at all. These are local updates from the running app, which ActivityKit may
    /// still coalesce; a dropped beat just holds the current face a little longer.
    public static func beatInterval(for phase: SessionPhase) -> Duration? {
        switch phase {
        case .idle:      nil
        case .armed:     .seconds(3)
        case .capturing: .milliseconds(1200)
        case .tidying:   .seconds(1)
        }
    }

    /// `.idle` ends the Activity; every other phase updates it.
    public static func shouldEndActivity(for phase: SessionPhase) -> Bool {
        phase == .idle
    }

    /// The only place `.tidying` is ever produced — `SessionPhase` itself never emits it.
    /// A real `.idle` always wins over a stale tidying override.
    public static func effectivePhase(sessionPhase: SessionPhase, isTidying: Bool) -> SessionPhase {
        if sessionPhase == .idle { return .idle }
        return isTidying ? .tidying : sessionPhase
    }

    // MARK: - Assistant turn

    /// Shown the moment a request goes to the model.
    public static let thinkingStatus = AssistantIslandStatus(kind: .thinking, label: "Thinking…")

    /// Shown when the turn threw before Piko could say anything.
    public static let failureStatus = AssistantIslandStatus(kind: .failed, label: "That didn't work")

    /// The island status for a decision that needs no tool run. `nil` for `.act`, whose status
    /// comes from the conversation and the tool outcomes instead.
    public static func islandStatus(for decision: Decision) -> AssistantIslandStatus? {
        switch decision {
        case .answer(let text): AssistantIslandStatus(kind: .done, label: text)
        case .ask(let text): AssistantIslandStatus(kind: .needsConfirm, label: text)
        case .unknown(let text): AssistantIslandStatus(kind: .failed, label: text)
        case .act: nil
        }
    }

    /// The island status after `Conversation.begin` (and, for `.run`, the harness outcomes).
    /// A confirm or a question means Piko is waiting on the user; any failed step wins over done.
    public static func islandStatus(for reply: Conversation.Reply, outcomes: [ToolOutcome] = []) -> AssistantIslandStatus {
        switch reply {
        case .confirm(let prompt):
            return AssistantIslandStatus(kind: .needsConfirm, label: confirmLabel(from: prompt))
        case .ask(let question):
            return AssistantIslandStatus(kind: .needsConfirm, label: question)
        case .cancelled(let text):
            return AssistantIslandStatus(kind: .done, label: text)
        case .run(let text):
            for outcome in outcomes {
                if case .failed(let message) = outcome.status {
                    return AssistantIslandStatus(kind: .failed, label: message)
                }
            }
            for outcome in outcomes {
                if case .done(let message) = outcome.status {
                    return AssistantIslandStatus(kind: .done, label: message)
                }
            }
            for outcome in outcomes {
                if case .skipped(let message) = outcome.status {
                    return AssistantIslandStatus(kind: .failed, label: message)
                }
            }
            return AssistantIslandStatus(kind: .done, label: text)
        }
    }

    /// Turns the spoken read-back "I'll set a 10 minute timer. Shall I go ahead?" into the
    /// island's "Set a 10 minute timer?". Anything else is shown as-is.
    public static func confirmLabel(from prompt: String) -> String {
        let lead = "I'll "
        let tail = ". Shall I go ahead?"
        guard prompt.hasPrefix(lead), prompt.hasSuffix(tail) else { return prompt }
        let core = prompt.dropFirst(lead.count).dropLast(tail.count)
        guard let first = core.first else { return prompt }
        return first.uppercased() + core.dropFirst() + "?"
    }
}
