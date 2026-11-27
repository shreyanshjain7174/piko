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

    @Test func thinkingStatusIsShortAndThinking() {
        #expect(LiveActivityContent.thinkingStatus.kind == .thinking)
        #expect(LiveActivityContent.thinkingStatus.label == "Thinking…")
        #expect(LiveActivityContent.failureStatus.kind == .failed)
    }

    @Test func answersAreDoneQuestionsNeedYouUnknownsFail() {
        #expect(LiveActivityContent.islandStatus(for: .answer("Canberra."))
                == AssistantIslandStatus(kind: .done, label: "Canberra."))
        #expect(LiveActivityContent.islandStatus(for: .ask("Which Riya?"))
                == AssistantIslandStatus(kind: .needsConfirm, label: "Which Riya?"))
        #expect(LiveActivityContent.islandStatus(for: .unknown("I can't do that yet."))
                == AssistantIslandStatus(kind: .failed, label: "I can't do that yet."))
        #expect(LiveActivityContent.islandStatus(for: .act([ToolCall(tool: ToolName.note, text: "x")])) == nil)
    }

    @Test func confirmReadBackBecomesAShortQuestion() {
        let status = LiveActivityContent.islandStatus(
            for: .confirm("I'll set a 10 minute timer for pasta. Shall I go ahead?")
        )
        #expect(status == AssistantIslandStatus(kind: .needsConfirm, label: "Set a 10 minute timer for pasta?"))
    }

    @Test func longConfirmReadBackIsCutToTheIslandLimit() {
        let status = LiveActivityContent.islandStatus(
            for: .confirm("I'll open Maps with directions to Bengaluru Airport. Shall I go ahead?")
        )
        #expect(status.kind == .needsConfirm)
        #expect(status.label.count <= AssistantIslandStatus.maxLabelLength)
        #expect(status.label.hasPrefix("Open Maps with directions to"))
        #expect(status.label.hasSuffix("…"))
    }

    @Test func unfamiliarConfirmTextIsShownAsIs() {
        #expect(LiveActivityContent.confirmLabel(from: "Go ahead?") == "Go ahead?")
    }

    @Test func questionsFromTheConversationNeedYou() {
        #expect(LiveActivityContent.islandStatus(for: .ask("What time?")).kind == .needsConfirm)
    }

    @Test func aRunShowsTheToolReadBackAndAnyFailureWins() {
        let call = ToolCall(tool: ToolName.note, text: "umbrella in the car")
        #expect(LiveActivityContent.islandStatus(for: .run("Saved."), outcomes: [.init(call: call, status: .done("Note saved"))])
                == AssistantIslandStatus(kind: .done, label: "Note saved"))
        #expect(LiveActivityContent.islandStatus(for: .run("Saved."), outcomes: [
            .init(call: call, status: .done("Note saved")),
            .init(call: call, status: .failed("Reminders is off")),
        ]) == AssistantIslandStatus(kind: .failed, label: "Reminders is off"))
        #expect(LiveActivityContent.islandStatus(for: .run("Saved."), outcomes: [])
                == AssistantIslandStatus(kind: .done, label: "Saved."))
        #expect(LiveActivityContent.islandStatus(for: .run("Saved."), outcomes: [
            .init(call: call, status: .skipped("Piko can't do that yet")),
        ]).kind == .failed)
    }

    @Test func aCancelledTurnIsCalmlyDone() {
        #expect(LiveActivityContent.islandStatus(for: .cancelled("Okay, I won't do that.")).kind == .done)
    }
}
