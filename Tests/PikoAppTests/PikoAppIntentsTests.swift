import Foundation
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
            harness: harness, grants: ToolGrants(),
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 1)
        #expect(queued.isEmpty)
        #expect(statuses.last?.kind == .done)

        statuses = []
        let reply = try await PikoIntentRunner.ask(
            "text Riya running late", memory: store,
            decider: IntentStubDecider(.init(
                decision: .act([ToolCall(tool: ToolName.message, text: "Riya: Running late")]), source: .model)),
            harness: harness, grants: ToolGrants(),
            island: { statuses.append($0) }, queueForHome: { queued.append($0) })
        #expect(await spy.ran == 1)
        #expect(queued == ["text Riya running late"])
        #expect(statuses.last == LiveActivityContent.finishStatus)
        #expect(reply.contains("Open Piko to finish"))
    }
}
#endif
