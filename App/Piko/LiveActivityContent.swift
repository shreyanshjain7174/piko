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
    //
    // The ContentState is mirrored to the Lock Screen, Watch, CarPlay and Mac, so these labels never
    // carry the user's request, a note body, message text, a contact's details or a model answer.
    // Every label is a fixed phrase or the content-free head of a tool's own read-back.

    /// Shown the moment a request goes to the model.
    public static let thinkingStatus = AssistantIslandStatus(kind: .thinking, label: "Thinking")

    /// Shown for any answer, whatever it says.
    public static let answerStatus = AssistantIslandStatus(kind: .done, label: "Answer ready")

    /// Shown when Piko waits on the user in the app: a confirm or a question.
    public static let confirmStatus = AssistantIslandStatus(kind: .needsConfirm, label: "Open to confirm")

    /// Shown when an action the user lets Piko do without asking needs the screen (Maps, a draft
    /// sheet, a shortcut) and was queued from Siri or a background Talk turn for Home.
    public static let finishStatus = AssistantIslandStatus(kind: .needsConfirm, label: "Open to finish")

    /// Shown when a message or email draft waits for a yes.
    public static let draftStatus = AssistantIslandStatus(kind: .needsConfirm, label: "Draft ready to send")

    /// Shown when the turn threw, or the model could not help, before Piko could say anything.
    public static let failureStatus = AssistantIslandStatus(kind: .failed, label: "That didn't work")

    /// Shown when the user said no to a proposed action.
    public static let cancelledStatus = AssistantIslandStatus(kind: .done, label: "Cancelled")

    /// How long a finished turn stays on the Island before Piko goes back to its face.
    public static let assistantClearDelay: Duration = .seconds(6)

    /// A needs-you whose request was queued for Home stays only as long as that queued ask, so
    /// "Open to confirm" never outlives the card it opens.
    public static let queuedAskClearDelay: Duration = .seconds(CaptureLaunchRequest.askLifetime)

    /// `assistantClearDelay` for done and failed. A needs-you queued for Home clears with its
    /// queued ask; one Home shows itself, and thinking, wait (nil).
    public static func clearDelay(for kind: AssistantIslandStatus.Kind,
                                  queuedForHome: Bool = false) -> Duration? {
        switch kind {
        case .done, .failed: assistantClearDelay
        case .needsConfirm: queuedForHome ? queuedAskClearDelay : nil
        case .thinking: nil
        }
    }

    /// A Siri / Shortcuts turn that ends waiting on the user is queued for Home, so "Open to confirm"
    /// lands on its card. Answers, saves and failures are finished and queue nothing.
    public static func queuesForHome(_ status: AssistantIslandStatus) -> Bool {
        status.kind == .needsConfirm
    }

    /// The island status for a decision that needs no tool run. `nil` for `.act`, whose status
    /// comes from the conversation and the tool outcomes instead.
    public static func islandStatus(for decision: Decision) -> AssistantIslandStatus? {
        switch decision {
        case .answer: answerStatus
        case .ask: confirmStatus
        case .unknown: failureStatus
        case .act: nil
        }
    }

    /// The island status after `Conversation.begin` (and, for `.run`, the harness outcomes).
    /// A confirm or a question means Piko is waiting on the user; any failed step wins over done.
    public static func islandStatus(for reply: Conversation.Reply, plan: [ToolCall] = [],
                                    outcomes: [ToolOutcome] = []) -> AssistantIslandStatus {
        switch reply {
        case .confirm: confirmStatus(for: plan)
        case .ask: confirmStatus
        case .cancelled: cancelledStatus
        case .run: islandStatus(for: outcomes)
        }
    }

    /// What waits for a yes: a message or email draft says so; anything else just asks to open Piko.
    public static func confirmStatus(for plan: [ToolCall]) -> AssistantIslandStatus {
        plan.contains { $0.tool == ToolName.message || $0.tool == ToolName.mail } ? draftStatus : confirmStatus
    }

    /// The island status for a finished tool run. Any failure wins, then done, then a skipped step.
    public static func islandStatus(for outcomes: [ToolOutcome]) -> AssistantIslandStatus {
        for outcome in outcomes {
            if case .failed(let message) = outcome.status {
                return AssistantIslandStatus(kind: .failed, label: failureLabel(from: message))
            }
        }
        for outcome in outcomes {
            if case .done(let message) = outcome.status {
                return AssistantIslandStatus(kind: .done, label: doneLabel(from: message, tool: outcome.call.tool))
            }
        }
        for outcome in outcomes {
            if case .skipped(let message) = outcome.status {
                return AssistantIslandStatus(kind: .failed, label: failureLabel(from: message))
            }
        }
        return AssistantIslandStatus(kind: .done, label: "Done")
    }

    /// Content-free heads of the tools' read-backs. "Reminder added: buy milk" shows as
    /// "Reminder added". Longer heads come first where one head starts another.
    private static let doneLabels: [(prefix: String, label: String)] = [
        ("Note saved", "Note saved"),
        ("Journal entry saved", "Journal entry saved"),
        ("Reminder added", "Reminder added"),
        ("Added to calendar", "Added to calendar"),
        ("Piko will check in", "Check-in scheduled"),
        ("Running shortcut", "Shortcut started"),
        ("Remembered", "Remembered"),
        ("Forgot", "Forgotten"),
        ("Saved context fact", "Saved"),
        ("Message sent", "Message sent"),
        ("Message draft cancelled", "Message draft cancelled"),
        ("Message draft closed", "Message draft closed"),
        ("Email sent", "Email sent"),
        ("Email saved to drafts", "Email saved to drafts"),
        ("Email draft cancelled", "Email draft cancelled"),
        ("Email draft closed", "Email draft closed"),
        ("Opened email draft", "Email draft opened"),
        ("Opened directions to", "Directions open in Maps"),
        ("Timer set", "Timer set"),
        ("Music paused", "Music paused"),
        ("Music resumed", "Music resumed"),
        ("Skipped to next track", "Skipped to next track"),
        ("Went back to previous track", "Went back a track"),
        ("Playing", "Playing music"),
    ]

    /// For tools whose read-back has no safe head of its own.
    private static let doneLabelsByTool: [String: String] = [
        ToolName.maps: "Opened in Maps",
        ToolName.contact: "Contact found",
    ]

    /// A done read-back cut to its content-free head; "Done" when Piko does not know the shape.
    public static func doneLabel(from message: String, tool: String) -> String {
        doneLabels.first { message.hasPrefix($0.prefix) }?.label ?? doneLabelsByTool[tool] ?? "Done"
    }

    /// Failure reasons are Piko's own sentences; one that quotes or lists something the user said
    /// ("I couldn't find "…" in your library") falls back to the generic failure.
    public static func failureLabel(from message: String) -> String {
        let quoting = CharacterSet(charactersIn: "\"“”:")
        return message.rangeOfCharacter(from: quoting) == nil ? message : failureStatus.label
    }
}
