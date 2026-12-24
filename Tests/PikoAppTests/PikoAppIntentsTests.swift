import AlarmKit
import Contacts
import EventKit
import Foundation
import MediaPlayer
import PikoBrain
import PikoKit
import PikoMemory
import Testing
@testable import Piko

#if DEBUG
private func intentFixturePath() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
}

private func removeIntentFixture(_ path: URL) {
    for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path.path + suffix)
    }
}

private actor IntentStubDecider: AssistantDeciding {
    let result: DecisionResult

    init(_ result: DecisionResult) { self.result = result }

    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        result
    }
}

private let allAuthorized = Dictionary(uniqueKeysWithValues: ToolPermission.allCases.map {
    ($0, ToolAuthorization.authorized)
})

private struct IntentClashCalendar: CalendarContext {
    func busy(from start: Date, to end: Date) async -> [String] { ["Standup"] }
}

private actor IntentExternalSpy {
    private(set) var ran = 0
    func record() { ran += 1 }
}

private struct IntentSpyTool: PikoTool {
    let descriptor: ToolDescriptor
    let spy: IntentExternalSpy

    func run(_ call: ToolCall) async throws -> String {
        await spy.record()
        return "Ran \(call.text)"
    }
}

@Suite("Siri and Shortcuts intent runner", .serialized)
@MainActor
struct PikoAppIntentsTests {
    @Test("Save note persists directly to local item store and rejects empty input")
    func saveNotePersistsLocally() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)

        await #expect(throws: PikoIntentError.self) {
            _ = try await PikoIntentRunner.saveNote("   ", items: store)
        }

        let response = try await PikoIntentRunner.saveNote("Buy espresso beans", items: store)
        #expect(response == "Saved note: Buy espresso beans")
        let notes = await store.items(kind: .note, limit: 5)
        #expect(notes.map(\.text) == ["Buy espresso beans"])
    }

    @Test("Search memory answers confirmed facts, forgets honestly, and recalls captures")
    func searchMemoryUsesConfirmedFactsAndCaptures() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)

        let capture = CaptureResult(raw: "Remember my sister is Riya", shipped: "Remember my sister is Riya")
        await store.record(capture)
        let source = try await store.captureTurn(forCapture: capture.id)
        let saved = try await store.setFact(
            MemoryFactInput(key: "my/sister", value: "Riya", sourceTurn: source.lsn,
                            confidence: 1, lastUsed: .now),
            ifLSN: nil
        )

        let found = try await PikoIntentRunner.searchMemory("Who is my sister?", memory: store)
        #expect(found.contains("Riya"))

        try await store.forgetFact(forKey: "my/sister", ifLSN: saved.lsn)
        let afterForget = try await PikoIntentRunner.searchMemory("Who is my sister?", memory: store)
        #expect(!afterForget.contains("Riya"))

        let recallCapture = CaptureResult(raw: "Blue umbrella is in the trunk",
                                          shipped: "Blue umbrella is in the trunk")
        await store.record(recallCapture)
        let recalled = try await PikoIntentRunner.searchMemory("umbrella", memory: store)
        #expect(recalled.contains("umbrella"))
    }

    @Test("Ask intent runs local notes but never auto-runs external actions without confirmation")
    func askIntentRespectsConfirmationBoundary() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()

        let localNote = IntentSpyTool(
            descriptor: .init(name: ToolName.note, summary: "Save a note", risk: .local),
            spy: spy
        )
        let externalMessage = IntentSpyTool(
            descriptor: .init(name: ToolName.message, summary: "Draft a message", risk: .external),
            spy: spy
        )
        let harness = ToolHarness(tools: [localNote, externalMessage])

        let externalDecider = IntentStubDecider(.init(
            decision: .act([ToolCall(tool: ToolName.message, text: "Riya: Running late")]),
            source: .model
        ))
        let externalReply = try await PikoIntentRunner.ask(
            "text Riya Running late",
            memory: store,
            decider: externalDecider,
            harness: harness
        )
        #expect(externalReply.contains("Open Piko to confirm"))
        #expect(externalReply.contains("open a message draft to Riya"))
        #expect(await spy.ran == 0)

        let localDecider = IntentStubDecider(.init(
            decision: .act([ToolCall(tool: ToolName.note, text: "Pick up dry cleaning")]),
            source: .model
        ))
        let localReply = try await PikoIntentRunner.ask(
            "save a note pick up dry cleaning",
            memory: store,
            decider: localDecider,
            harness: harness
        )
        #expect(localReply == "Ran Pick up dry cleaning")
        #expect(await spy.ran == 1)

        let factWriteReply = try await PikoIntentRunner.ask(
            "Remember my sister is Riya",
            memory: store,
            decider: localDecider,
            harness: harness
        )
        #expect(factWriteReply.contains("Open Piko to confirm"))
        #expect(try await store.fact(forKey: "my/sister") == nil)
    }

    @Test("Off screen, a photo request waits for Home and never reaches the model")
    func askIntentQueuesPhotoRequests() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        var queued: [String] = []
        var statuses: [AssistantIslandStatus] = []
        let reply = try await PikoIntentRunner.ask(
            "find the photo of me under a tree",
            memory: store,
            decider: IntentStubDecider(.init(decision: .answer("model was asked"), source: .model)),
            harness: ToolHarness(tools: []),
            island: { statuses.append($0) },
            queueForHome: { queued.append($0) }
        )
        #expect(reply == "Open Piko and I'll show you.")
        #expect(queued == ["find the photo of me under a tree"])
        #expect(statuses.last == LiveActivityContent.finishStatus)
    }

    @Test("Off screen, a granted timer runs now and a granted message draft waits for Home")
    func askIntentHonoursGrantsAndTheForegroundSplit() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()
        let harness = ToolHarness(tools: [
            IntentSpyTool(descriptor: .init(name: ToolName.timer, summary: "Timer", risk: .external), spy: spy),
            IntentSpyTool(descriptor: .init(name: ToolName.message, summary: "Message", risk: .external), spy: spy),
        ])

        var statuses: [AssistantIslandStatus] = []
        var queued: [String] = []
        _ = try await PikoIntentRunner.ask(
            "set a timer for 10 minutes", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.timer, text: "10 minutes")]), source: .model)),
            harness: harness, grants: ToolGrants(), authorization: allAuthorized,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 1)
        #expect(queued.isEmpty)
        #expect(statuses.last?.kind == .done)

        statuses = []
        let reply = try await PikoIntentRunner.ask(
            "text Riya running late", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.message, text: "Riya: Running late")]), source: .model)),
            harness: harness, grants: ToolGrants(), authorization: allAuthorized,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 1)
        #expect(queued == ["text Riya running late"])
        #expect(statuses.last == LiveActivityContent.finishStatus)
        #expect(reply.contains("Open Piko to finish"))
    }

    @Test("Off screen, an ungranted shortcut waits on its confirm, not on Open to finish")
    func ungrantedShortcutConfirms() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()
        let harness = ToolHarness(tools: [
            IntentSpyTool(descriptor: .init(name: ToolName.shortcut, summary: "Shortcut", risk: .external), spy: spy),
        ])
        var statuses: [AssistantIslandStatus] = []
        var queued: [String] = []
        let reply = try await PikoIntentRunner.ask(
            "run my Focus shortcut", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.shortcut, text: "Focus")]), source: .model)),
            harness: harness, grants: ToolGrants(), authorization: allAuthorized,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 0)
        #expect(reply.contains("Open Piko to confirm"))
        #expect(statuses.last == LiveActivityContent.confirmStatus)
        #expect(statuses.last != LiveActivityContent.finishStatus)
        #expect(queued == ["run my Focus shortcut"])
    }

    @Test("Off screen, a parser act that overrode a model reply confirms even for a granted tool")
    func parserOverrideConfirmsFromSiri() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()
        let harness = ToolHarness(tools: [
            IntentSpyTool(descriptor: .init(name: ToolName.music, summary: "Music", risk: .external), spy: spy),
        ])
        #expect(ToolGrants().allows(ToolName.music))
        let reply = try await PikoIntentRunner.ask(
            "Play Deep Focus", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.music, text: "Deep Focus")]),
                source: .rules(reason: "Parser matched explicit music.play request"),
                requiresExplicitConfirmation: true)),
            harness: harness, grants: ToolGrants(), authorization: allAuthorized,
            island: { _ in }, queueForHome: { _ in })
        #expect(await spy.ran == 0)
        #expect(reply.contains("Open Piko to confirm"))
    }

    @Test("The clash check never asks for calendar access; without full access it finds no clashes",
          .timeLimit(.minutes(1)))
    func clashCheckNeverPrompts() async {
        guard EKEventStore.authorizationStatus(for: .event) != .fullAccess else { return }
        let start = Date.now
        #expect(await EventKitCalendar().busy(from: start, to: start.addingTimeInterval(3_600)).isEmpty)
    }

    @Test("Off screen, a granted tool whose permission is not yet determined waits for Home")
    func undeterminedPermissionWaitsForHome() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()
        let harness = ToolHarness(tools: [
            IntentSpyTool(descriptor: .init(name: ToolName.timer, summary: "Timer", risk: .external), spy: spy),
        ])
        var state = allAuthorized
        state[.alarms] = .notDetermined
        var statuses: [AssistantIslandStatus] = []
        var queued: [String] = []
        let reply = try await PikoIntentRunner.ask(
            "set a timer for 10 minutes", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.timer, text: "10 minutes")]), source: .model)),
            harness: harness, grants: ToolGrants(), authorization: state,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 0)
        #expect(reply.contains("Open Piko to finish"))
        #expect(statuses.last == LiveActivityContent.finishStatus)
        #expect(queued == ["set a timer for 10 minutes"])
    }

    @Test("Off screen, a calendar clash becomes a question for Home; without access it is not checked")
    func offScreenCalendarClash() async throws {
        let path = intentFixturePath()
        defer { removeIntentFixture(path) }
        let store = try SQLiteMemory(path: path)
        let spy = IntentExternalSpy()
        let harness = ToolHarness(tools: [
            IntentSpyTool(descriptor: .init(name: ToolName.calendar, summary: "Calendar", risk: .external), spy: spy),
        ])
        let when = Date().addingTimeInterval(86_400)
        let decider = IntentStubDecider(.init(
            decision: .act([ToolCall(tool: ToolName.calendar, text: "Dentist", when: when, timeKnown: true)]),
            source: .model))
        var statuses: [AssistantIslandStatus] = []
        var queued: [String] = []
        let clash = try await PikoIntentRunner.ask(
            "add dentist tomorrow", memory: store, decider: decider,
            harness: harness, grants: ToolGrants(), calendar: IntentClashCalendar(), authorization: allAuthorized,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 0)
        #expect(clash.contains("Standup"))
        #expect(statuses.last == LiveActivityContent.confirmStatus)
        #expect(queued == ["add dentist tomorrow"])

        var noAccess = allAuthorized
        noAccess[.calendar] = .notDetermined
        statuses = []
        let held = try await PikoIntentRunner.ask(
            "add dentist tomorrow", memory: store, decider: decider,
            harness: harness, grants: ToolGrants(), calendar: IntentClashCalendar(), authorization: noAccess,
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 0)
        #expect(!held.contains("Standup"))
        #expect(statuses.last == LiveActivityContent.finishStatus)
    }

    @Test("Framework permission states map to run, deny or wait for Home")
    func authorizationMapping() {
        #expect(OffScreenAuthorization.alarms(.authorized) == .authorized)
        #expect(OffScreenAuthorization.alarms(.denied) == .denied)
        #expect(OffScreenAuthorization.alarms(.notDetermined) == .notDetermined)
        #expect(OffScreenAuthorization.mediaLibrary(.authorized) == .authorized)
        #expect(OffScreenAuthorization.mediaLibrary(.restricted) == .denied)
        #expect(OffScreenAuthorization.mediaLibrary(.notDetermined) == .notDetermined)
        #expect(OffScreenAuthorization.contacts(.limited) == .authorized)
        #expect(OffScreenAuthorization.contacts(.denied) == .denied)
        #expect(OffScreenAuthorization.contacts(.notDetermined) == .notDetermined)
        #expect(OffScreenAuthorization.eventKit(.fullAccess) == .authorized)
        #expect(OffScreenAuthorization.eventKit(.writeOnly) == .notDetermined)
        #expect(OffScreenAuthorization.eventKit(.restricted) == .denied)
        #expect(OffScreenAuthorization.eventKit(.notDetermined) == .notDetermined)
        #expect(Set(OffScreenAuthorization.current().keys) == Set(ToolPermission.allCases))
    }
}
#endif
