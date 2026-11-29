import Foundation
import Testing
import PikoBrain
import PikoKit
@testable import PikoCaptureCore

@Suite("Live Activity content — pure functions")
struct LiveActivityContentTests {
    @Test func wordCountBasic() {
        #expect(LiveActivityContent.wordCount(in: "hello world") == 2)
    }

    @Test func wordCountEmptyAndWhitespaceOnly() {
        #expect(LiveActivityContent.wordCount(in: "") == 0)
        #expect(LiveActivityContent.wordCount(in: "   ") == 0)
    }

    @Test func wordCountIrregularWhitespace() {
        #expect(LiveActivityContent.wordCount(in: "hello   world\tfoo\nbar") == 4)
    }

    @Test func placeholderLevelsHasEightEntries() {
        #expect(LiveActivityContent.placeholderLevels().count == 8)
    }

    @Test func heartbeatRunsOnlyWhileTheSessionIsLive() {
        #expect(LiveActivityContent.beatInterval(for: .idle) == nil)
        #expect(LiveActivityContent.beatInterval(for: .armed) == .seconds(3))
        #expect(LiveActivityContent.beatInterval(for: .capturing)! < LiveActivityContent.beatInterval(for: .armed)!)
        #expect(LiveActivityContent.beatInterval(for: .tidying)! < LiveActivityContent.beatInterval(for: .armed)!)
    }

    @Test func shouldEndActivityOnlyForIdle() {
        #expect(LiveActivityContent.shouldEndActivity(for: .idle) == true)
    }

    @Test func shouldNotEndActivityForNonIdlePhases() {
        for phase: SessionPhase in [.armed, .capturing, .tidying] {
            #expect(LiveActivityContent.shouldEndActivity(for: phase) == false)
        }
    }

    @Test func effectivePhaseTidyingOverrideWinsOverNonIdle() {
        for phase: SessionPhase in [.armed, .capturing, .tidying] {
            #expect(LiveActivityContent.effectivePhase(sessionPhase: phase, isTidying: true) == .tidying)
        }
    }

    @Test func effectivePhaseRealIdleWinsOverStaleTidyingOverride() {
        #expect(LiveActivityContent.effectivePhase(sessionPhase: .idle, isTidying: true) == .idle)
    }

    // MARK: - Assistant turn

    @Test func thinkingIsTheBriefLabel() {
        #expect(LiveActivityContent.thinkingStatus == AssistantIslandStatus(kind: .thinking, label: "Thinking"))
    }

    @Test func anAnswerIsDoneWithAGenericLabel() {
        let status = LiveActivityContent.islandStatus(for: .answer("Your passport number is K1234567."))
        #expect(status == AssistantIslandStatus(kind: .done, label: "Answer ready"))
    }

    @Test func aQuestionNeedsYouAndAnUnknownFails() {
        #expect(LiveActivityContent.islandStatus(for: .ask("Which Riya, from work or college?"))
                == AssistantIslandStatus(kind: .needsConfirm, label: "Open to confirm"))
        #expect(LiveActivityContent.islandStatus(for: .unknown("I can't book flights yet."))
                == AssistantIslandStatus(kind: .failed, label: "That didn't work"))
        #expect(LiveActivityContent.islandStatus(for: .act([ToolCall(tool: ToolName.note, text: "x")])) == nil)
    }

    @Test func aLocalActDoneShowsTheContentFreeReadBack() {
        let call = ToolCall(tool: ToolName.note, text: "the blue umbrella is in the car")
        let status = LiveActivityContent.islandStatus(
            for: .run("Saved."), plan: [call], outcomes: [.init(call: call, status: .done("Note saved"))]
        )
        #expect(status == AssistantIslandStatus(kind: .done, label: "Note saved"))
    }

    @Test func anExternalActNeedsConfirm() {
        let timer = ToolCall(tool: ToolName.timer, text: "10 minutes for pasta")
        let status = LiveActivityContent.islandStatus(
            for: .confirm("I'll set a 10 minute timer for pasta. Shall I go ahead?"), plan: [timer]
        )
        #expect(status == AssistantIslandStatus(kind: .needsConfirm, label: "Open to confirm"))
    }

    @Test func aMessageOrMailConfirmSaysADraftIsReady() {
        let draft = AssistantIslandStatus(kind: .needsConfirm, label: "Draft ready to send")
        for tool in [ToolName.message, ToolName.mail] {
            let call = ToolCall(tool: tool, text: "Running late, see you at 8")
            #expect(LiveActivityContent.islandStatus(
                for: .confirm("I'll send Riya \"Running late, see you at 8\". Shall I go ahead?"), plan: [call]
            ) == draft)
        }
    }

    @Test func aFailureShowsAShortReasonAndWinsOverDone() {
        let call = ToolCall(tool: ToolName.reminder, text: "buy milk")
        let status = LiveActivityContent.islandStatus(for: .run("On it."), plan: [call], outcomes: [
            .init(call: call, status: .done("Reminder added: buy milk")),
            .init(call: call, status: .failed("Reminders is off")),
        ])
        #expect(status == AssistantIslandStatus(kind: .failed, label: "Reminders is off"))
        #expect(LiveActivityContent.islandStatus(for: [.init(call: call, status: .skipped("Not approved"))])
                == AssistantIslandStatus(kind: .failed, label: "Not approved"))
        #expect(LiveActivityContent.failureStatus == AssistantIslandStatus(kind: .failed, label: "That didn't work"))
    }

    @Test func aLongFailureReasonIsCutToTheIslandLimit() {
        let call = ToolCall(tool: ToolName.timer, text: "10 minutes")
        let status = LiveActivityContent.islandStatus(for: [.init(call: call, status: .failed(
            "Piko needs Alarms & Timers access to start timers. You can allow it in Settings."
        ))])
        #expect(status.kind == .failed)
        #expect(status.label.count == AssistantIslandStatus.maxLabelLength)
        #expect(status.label.hasPrefix("Piko needs Alarms & Timers access"))
        #expect(status.label.hasSuffix("…"))
    }

    @Test func readBacksNeverCarryWhatTheUserSaid() {
        let cases: [(tool: String, message: String, label: String)] = [
            (ToolName.reminder, "Reminder added: call the umbrella shop", "Reminder added"),
            (ToolName.calendar, "Added to calendar: umbrella shop at 5", "Added to calendar"),
            (ToolName.message, "Message sent to Umbrella Riya", "Message sent"),
            (ToolName.mail, "Opened email draft to umbrella@example.com", "Email draft opened"),
            (ToolName.timer, "Timer set: 10 min for umbrella", "Timer set"),
            (ToolName.music, "Playing Umbrella", "Playing music"),
            (ToolName.maps, "Opened directions to Umbrella Street in Maps", "Directions open in Maps"),
            (ToolName.maps, "Opened Umbrella Street in Maps", "Opened in Maps"),
            (ToolName.contact, "Umbrella Riya: +91 98765 43210", "Contact found"),
            (ToolName.shortcut, "Running shortcut: Umbrella", "Shortcut started"),
            (ToolName.remember, "Remembered: your umbrella is blue", "Remembered"),
            ("custom.tool", "Did the umbrella thing", "Done"),
        ]
        for item in cases {
            let call = ToolCall(tool: item.tool, text: "umbrella")
            let status = LiveActivityContent.islandStatus(for: [.init(call: call, status: .done(item.message))])
            #expect(status == AssistantIslandStatus(kind: .done, label: item.label))
            #expect(!status.label.lowercased().contains("umbrella"))
        }
        let quoted = LiveActivityContent.islandStatus(for: [.init(
            call: ToolCall(tool: ToolName.music, text: "umbrella"),
            status: .failed("I couldn't find \"umbrella\" in your on-device Music library.")
        )])
        #expect(quoted == AssistantIslandStatus(kind: .failed, label: "That didn't work"))
    }

    @Test func anEmptyRunIsDoneAndACancelIsCalm() {
        #expect(LiveActivityContent.islandStatus(for: .run("Saved."), outcomes: [])
                == AssistantIslandStatus(kind: .done, label: "Done"))
        #expect(LiveActivityContent.islandStatus(for: .cancelled("Okay, I won't do that."))
                == AssistantIslandStatus(kind: .done, label: "Cancelled"))
        #expect(LiveActivityContent.islandStatus(for: .ask("What time should I put umbrella on your calendar?"))
                == AssistantIslandStatus(kind: .needsConfirm, label: "Open to confirm"))
    }

    @Test func onlyFinishedTurnsClearThemselvesAfterSixSeconds() {
        #expect(LiveActivityContent.clearDelay(for: .done) == .seconds(6))
        #expect(LiveActivityContent.clearDelay(for: .failed) == .seconds(6))
        #expect(LiveActivityContent.clearDelay(for: .thinking) == nil)
        #expect(LiveActivityContent.clearDelay(for: .needsConfirm) == nil)
    }

    @Test func aQueuedNeedsYouClearsWhenItsQueuedAskExpires() {
        #expect(LiveActivityContent.queuedAskClearDelay == .seconds(CaptureLaunchRequest.askLifetime))
        #expect(LiveActivityContent.clearDelay(for: .needsConfirm, queuedForHome: true)
                == .seconds(CaptureLaunchRequest.askLifetime))
        // Home's own card waits as long as Home shows it.
        #expect(LiveActivityContent.clearDelay(for: .needsConfirm, queuedForHome: false) == nil)
        // Queuing changes nothing for the other kinds.
        #expect(LiveActivityContent.clearDelay(for: .done, queuedForHome: true) == .seconds(6))
        #expect(LiveActivityContent.clearDelay(for: .failed, queuedForHome: true) == .seconds(6))
        #expect(LiveActivityContent.clearDelay(for: .thinking, queuedForHome: true) == nil)
    }

    @Test func aSiriTurnIsQueuedForHomeOnlyWhenItWaitsOnTheUser() {
        let timer = ToolCall(tool: ToolName.timer, text: "10 minutes")
        let message = ToolCall(tool: ToolName.message, text: "On my way")
        let note = ToolCall(tool: ToolName.note, text: "umbrella")
        let waits: [AssistantIslandStatus] = [
            LiveActivityContent.islandStatus(for: .confirm("I'll set a timer. Shall I go ahead?"), plan: [timer]),
            LiveActivityContent.islandStatus(for: .confirm("I'll send it. Shall I go ahead?"), plan: [message]),
            LiveActivityContent.islandStatus(for: .ask("What time?"), plan: [timer]),
            LiveActivityContent.islandStatus(for: .ask("Which Riya?")) ?? LiveActivityContent.failureStatus,
            LiveActivityContent.confirmStatus,   // personal remember / forget
        ]
        let finished: [AssistantIslandStatus] = [
            LiveActivityContent.islandStatus(for: .answer("Canberra.")) ?? LiveActivityContent.confirmStatus,
            LiveActivityContent.islandStatus(for: .unknown("Can't.")) ?? LiveActivityContent.confirmStatus,
            LiveActivityContent.islandStatus(for: .run("Saved."), plan: [note],
                                             outcomes: [.init(call: note, status: .done("Note saved"))]),
            LiveActivityContent.islandStatus(for: .cancelled("Okay, I won't do that.")),
            LiveActivityContent.failureStatus,
            LiveActivityContent.thinkingStatus,
        ]
        for status in waits { #expect(LiveActivityContent.queuesForHome(status), "\(status)") }
        for status in finished { #expect(!LiveActivityContent.queuesForHome(status), "\(status)") }
    }

    @Test func aGrantedActionQueuedFromTheBackgroundSaysOpenToFinish() {
        let status = LiveActivityContent.finishStatus
        #expect(status == AssistantIslandStatus(kind: .needsConfirm, label: "Open to finish"))
        #expect(status.label.count <= 40)
        #expect(status != LiveActivityContent.confirmStatus)
        // It waits on Home's card, so it is queued and clears with the queued ask.
        #expect(LiveActivityContent.queuesForHome(status))
        #expect(LiveActivityContent.clearDelay(for: status.kind, queuedForHome: true)
                == .seconds(CaptureLaunchRequest.askLifetime))
    }
}
