import Foundation
import PikoBrain
import PikoKit
import PikoMemory
import SQLite3
import Testing
@testable import Piko

#if DEBUG
private actor SessionDecisionFixture {
    private var responses: [DecisionResult]
    private(set) var requests: [(String, DecisionContext)] = []

    init(_ responses: [DecisionResult]) {
        self.responses = responses
    }

    func next(_ request: String, context: DecisionContext) -> DecisionResult {
        requests.append((request, context))
        return responses.isEmpty
            ? .init(decision: .unknown("No evidence."), source: .rules(reason: "Fixture empty"))
            : responses.removeFirst()
    }
}

private struct SessionFixtureDecider: AssistantDeciding {
    let fixture: SessionDecisionFixture

    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        await fixture.next(request, context: context)
    }
}

private actor SessionDecisionGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    func pause() async {
        hasArrived = true
        observer?.resume()
        observer = nil
        await withCheckedContinuation { waiting = $0 }
    }

    func arrived() async {
        if hasArrived { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

private final class SessionAppendCommitGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var armed: Bool
    private var didArrive = false
    private var shouldRelease = false
    private var observer: CheckedContinuation<Void, Never>?

    init(armed: Bool = true) {
        self.armed = armed
    }

    func pause() {
        condition.lock()
        guard armed else {
            condition.unlock()
            return
        }
        didArrive = true
        observer?.resume()
        observer = nil
        while !shouldRelease { condition.wait() }
        condition.unlock()
    }

    func arm() {
        condition.lock()
        armed = true
        condition.unlock()
    }

    func waitUntilArrived() async {
        await withCheckedContinuation { continuation in
            condition.lock()
            if didArrive {
                condition.unlock()
                continuation.resume()
            } else {
                observer = continuation
                condition.unlock()
            }
        }
    }

    func release() {
        condition.lock()
        shouldRelease = true
        condition.broadcast()
        condition.unlock()
    }
}

private actor StaleSessionDecider: AssistantDeciding {
    private let gate: SessionDecisionGate
    private var calls = 0

    init(gate: SessionDecisionGate) {
        self.gate = gate
    }

    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        calls += 1
        if calls == 1 {
            await gate.pause()
            return .init(decision: .answer("Late reply"), source: .model)
        }
        return .init(decision: .answer("Current reply"), source: .model)
    }
}

private enum SessionToolFixtureError: Error {
    case failed
}

private final class SessionToolRisk: @unchecked Sendable {
    private let lock = NSLock()
    private var external = false

    var risk: ToolRisk {
        lock.lock()
        defer { lock.unlock() }
        return external ? .external : .local
    }

    func makeExternal() {
        lock.lock()
        external = true
        lock.unlock()
    }
}

private struct SessionTransitionTool: PikoTool {
    let descriptor: ToolDescriptor
    let runBlock: @Sendable (ToolCall) async throws -> String

    func run(_ call: ToolCall) async throws -> String {
        try await runBlock(call)
    }
}

private struct SessionSkippingTool: PikoTool {
    let state: SessionToolRisk

    var descriptor: ToolDescriptor {
        .init(name: "fixture.skip", summary: "Skip fixture", risk: state.risk)
    }

    func run(_ call: ToolCall) async throws -> String {
        "Unexpectedly ran"
    }
}

private actor SessionToolLedger {
    private(set) var ran: [String] = []

    func add(_ value: String) {
        ran.append(value)
    }
}

private final class SessionRawDatabase {
    private var handle: OpaquePointer?

    init(path: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            throw SessionToolFixtureError.failed
        }
        handle = db
    }

    deinit {
        sqlite3_close(handle)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SessionToolFixtureError.failed
        }
    }

    func rows(_ sql: String) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SessionToolFixtureError.failed
        }
        defer { sqlite3_finalize(statement) }
        var values: [[String]] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let row = (0..<sqlite3_column_count(statement)).map { column -> String in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "<NULL>"
            }
            values.append(row)
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw SessionToolFixtureError.failed }
        return values
    }
}

@Suite("Native Home session turn persistence", .serialized)
@MainActor
struct SessionTurnPersistenceTests {
    private func fixture(
        _ decider: any AssistantDeciding,
        harness: ToolHarness? = nil,
        turnAppendBeforeCommit: (@Sendable () -> Void)? = nil
    )
        throws -> (URL, AppComposition, HomeViewModel) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".session-turns.sqlite")
        let app = try AppComposition.isolatedForTests(
            historyPath: path,
            decider: decider,
            harness: harness,
            turnAppendBeforeCommit: turnAppendBeforeCommit
        )
        // These tests pin the confirm boundary: every external step reads back unless a test
        // grants it. The host's saved (default) grants would run a reminder unasked and prompt
        // for Reminders access, which stalls the run on the simulator.
        return (path, app, HomeViewModel(app: app, toolGrants: .none))
    }

    private func clean(_ path: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path.path + suffix)
        }
    }

    private func capture(_ text: String, in memory: any Memory) async throws -> CaptureResult {
        let matches = await memory.search(text, limit: 20)
        return try #require(matches.first { $0.shipped == text })
    }

    private func voice(_ text: String, model: HomeViewModel, app: AppComposition) async -> CaptureResult {
        let capture = CaptureResult(raw: text, shipped: text)
        await app.memory.record(capture)
        await model.respond(to: capture)
        return capture
    }

    private func persistedAssistantAndToolTexts(at path: URL) throws -> [String] {
        try SessionRawDatabase(path: path)
            .rows("SELECT text FROM turns WHERE role IN ('assistant','tool') ORDER BY lsn")
            .compactMap(\.first)
    }

    @Test(arguments: [false, true])
    func normalModelOrRulesAnswerPersistsOneAssistantTurn(_ rules: Bool) async throws {
        let source: EngineSource = rules ? .rules(reason: "Fixture") : .model
        let decisions = SessionDecisionFixture([
            .init(decision: .answer("A durable answer."), source: source),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }

        #expect(await model.submitTypedRequest("Tell me something useful"))

        let capture = try await self.capture("Tell me something useful", in: app.memory)
        let turns = try await app.memory.turns(in: capture.id, limit: 10)
        #expect(turns.filter { $0.role == .user }.map(\.text) == ["Tell me something useful"])
        #expect(turns.filter { $0.role == .assistant }.map(\.text) == ["A durable answer."])
        #expect(turns.filter { $0.role == .assistant }.allSatisfy { $0.session == capture.id })
    }

    @Test
    func clarificationPersistsTheQuestionAndOnlyRealUserCaptures() async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .ask("Which cup?"), source: .model),
            .init(decision: .answer("The blue one is ready."), source: .model),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }

        #expect(await model.submitTypedRequest("Bring me a cup"))
        let questionCapture = try await self.capture("Bring me a cup", in: app.memory)
        #expect(model.assistant == .clarifying("Which cup?"))
        #expect(try await app.memory.turns(in: questionCapture.id, limit: 10)
            .filter { $0.role == .assistant }.map(\.text) == ["Which cup?"])

        #expect(await model.submitTypedRequest("The blue one"))
        let answerCapture = try await self.capture("The blue one", in: app.memory)
        #expect(try await app.memory.turns(in: answerCapture.id, limit: 10)
            .filter { $0.role == .assistant }.map(\.text) == ["The blue one is ready."])
        let requests = await decisions.requests
        #expect(requests.count == 2)
        #expect(requests[1].0 == "Bring me a cup\nThe blue one")
        #expect(requests[1].1.pendingClarification?.question == "Which cup?")
        let db = try SessionRawDatabase(path: path)
        #expect(try db.rows("SELECT count(*) FROM turns WHERE role = 'user' AND text = 'Which cup?'")
            == [["0"]])
    }

    @Test
    func typedRequestPersistsButDoesNotInheritOrRestartVoiceContext() async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .answer("Voice answer"), source: .model),
            .init(decision: .answer("Typed answer"), source: .model),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }
        model.suppressAutomaticCaptureForTests = true
        model.setSpokenReplies(false)
        model.setQuietMode(false)
        model.setCompanionActive(true)
        defer { model.setCompanionActive(false) }

        let voiceCapture = await voice("Keep this exchange", model: model, app: app)
        #expect(model.voiceSession.recent.count == 1)
        #expect(await model.submitTypedRequest("Answer only this"))

        let typedCapture = try await self.capture("Answer only this", in: app.memory)
        let requests = await decisions.requests
        #expect(requests.count == 2)
        #expect(requests[1].1.recent.isEmpty)
        #expect(model.voiceSession.owner == nil)
        #expect(model.phase != .capturing)
        #expect(try await app.memory.turns(in: voiceCapture.id, limit: 10)
            .filter { $0.role == .assistant }.map(\.text) == ["Voice answer"])
        #expect(try await app.memory.turns(in: typedCapture.id, limit: 10)
            .filter { $0.role == .assistant }.map(\.text) == ["Typed answer"])
    }

    @Test
    func mixedActionOutcomesEachPersistExactlyOneToolTurn() async throws {
        let skipRisk = SessionToolRisk()
        let tools: [any PikoTool] = [
            SessionTransitionTool(
                descriptor: .init(name: "fixture.done", summary: "Done fixture", risk: .local),
                runBlock: { _ in
                    skipRisk.makeExternal()
                    return "Done"
                }
            ),
            SessionSkippingTool(state: skipRisk),
            SessionTransitionTool(
                descriptor: .init(name: "fixture.fail", summary: "Failure fixture", risk: .local),
                runBlock: { _ in throw SessionToolFixtureError.failed }
            ),
        ]
        let decisions = SessionDecisionFixture([
            .init(
                decision: .act([
                    .init(tool: "fixture.done", text: "first"),
                    .init(tool: "fixture.skip", text: "second"),
                    .init(tool: "fixture.fail", text: "third"),
                ]),
                source: .model
            ),
        ])
        let harness = ToolHarness(tools: tools)
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions), harness: harness)
        defer { clean(path) }

        #expect(await model.submitTypedRequest("Run the fixture plan"))
        guard case .done(let outcomes) = model.assistant else {
            Issue.record("Expected visible mixed outcomes")
            return
        }
        #expect(outcomes.count == 3)
        #expect(outcomes[0].status == .done("Done"))
        #expect(outcomes[1].status == .skipped("Not approved"))
        #expect(outcomes[2].status == .failed("That didn't work"))
        let capture = try await self.capture("Run the fixture plan", in: app.memory)
        let receipts = try await app.memory.turns(in: capture.id, limit: 20)
            .filter { $0.role == .tool }
        #expect(receipts.count == 3)
        #expect(receipts.filter { $0.text.contains("status=done;") }.count == 1)
        #expect(receipts.filter { $0.text.contains("status=skipped;") }.count == 1)
        #expect(receipts.filter { $0.text.contains("status=failed;") }.count == 1)
    }

    @Test(arguments: ["stale", "stop", "dismissal", "quiet", "background", "cancellation"])
    func staleAwaitNeverAppendsAnAssistantOrToolTurn(_ event: String) async throws {
        let gate = SessionDecisionGate()
        let (path, app, model) = try fixture(StaleSessionDecider(gate: gate))
        defer { clean(path) }
        model.setQuietMode(false)
        model.setCompanionActive(true)
        defer { model.setCompanionActive(false) }
        let task = Task { await model.submitTypedRequest("Late request") }
        await gate.arrived()

        switch event {
        case "stale":
            let current = CaptureResult(raw: "Current request", shipped: "Current request")
            await app.memory.record(current)
            await model.respond(to: current, voiceFollowUp: false)
        case "stop":
            app.onStopRequested?()
        case "dismissal":
            model.dismissAssistant()
        case "quiet":
            model.setQuietMode(true)
        case "background":
            model.setCompanionActive(false)
        default:
            task.cancel()
        }
        await gate.release()
        _ = await task.value

        let stale = try await self.capture("Late request", in: app.memory)
        let late = try await app.memory.turns(in: stale.id, limit: 20)
            .filter { $0.role == .assistant || $0.role == .tool }
        #expect(late.isEmpty)
    }

    @Test(arguments: ["stop", "dismissal", "background", "quiet"])
    func realAppAppendCancelsAndRollsBackBeforeCommit(_ event: String) async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .answer("Visible but not committed"), source: .model),
        ])
        let appendGate = SessionAppendCommitGate()
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: decisions),
            turnAppendBeforeCommit: { appendGate.pause() }
        )
        defer { clean(path) }
        model.setQuietMode(false)
        model.setCompanionActive(true)
        defer { model.setCompanionActive(false) }

        let task = Task {
            await model.submitTypedRequest("Persist through the real app chain")
        }
        await appendGate.waitUntilArrived()
        #expect(model.assistant == .answer("Visible but not committed"))
        switch event {
        case "stop":
            app.onStopRequested?()
        case "dismissal":
            model.dismissAssistant()
        case "background":
            model.setCompanionActive(false)
        default:
            model.setQuietMode(true)
        }
        appendGate.release()
        #expect(await task.value == false)
        #expect(model.assistant == nil)
        #expect(model.engineCaption == nil)

        let capture = try await self.capture(
            "Persist through the real app chain",
            in: app.memory
        )
        do {
            let late = try await app.memory.turns(in: capture.id, limit: 10)
                .filter { $0.role == .assistant || $0.role == .tool }
            #expect(late.isEmpty, "Late turns: \(late.map(\.text))")
        } catch {
            Issue.record("Could not inspect the cancelled capture: \(error)")
        }
    }

    @Test(arguments: ["dismissal", "background", "quiet"])
    func transitionDuringTypedToolExecutionPersistsNoLateOutcome(_ event: String) async throws {
        let gate = SessionDecisionGate()
        let ledger = SessionToolLedger()
        let tool = SessionTransitionTool(
            descriptor: .init(name: "fixture.gated", summary: "Gated action", risk: .local),
            runBlock: { call in
                if call.text == "first" { await gate.pause() }
                await ledger.add(call.text)
                return "Did \(call.text)"
            }
        )
        let decisions = SessionDecisionFixture([
            .init(
                decision: .act([
                    ToolCall(tool: "fixture.gated", text: "first"),
                    ToolCall(tool: "fixture.gated", text: "second"),
                ]),
                source: .model
            ),
        ])
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: decisions),
            harness: ToolHarness(tools: [tool])
        )
        defer { clean(path) }
        model.setQuietMode(false)
        model.setCompanionActive(true)

        let task = Task { await model.submitTypedRequest("Run both actions") }
        await gate.arrived()
        #expect(model.isExecutingTools)

        switch event {
        case "dismissal":
            model.dismissAssistant()
        case "background":
            model.setCompanionActive(false)
        default:
            model.setQuietMode(true)
        }
        await gate.release()
        #expect(await task.value == false)
        #expect(await ledger.ran == ["first"])
        #expect(model.assistant == nil)
        #expect(!model.isExecutingTools)

        let capture = try await self.capture("Run both actions", in: app.memory)
        let persisted = try await app.memory.turns(in: capture.id, limit: 20)
            .filter { $0.role == .assistant || $0.role == .tool }
        #expect(persisted.isEmpty)
    }

    @Test(arguments: ["dismissal", "background", "quiet"])
    func completedVisibleActionSurvivesCancellationWithoutALateReceipt(_ event: String) async throws {
        let decisions = SessionDecisionFixture([
            .init(
                decision: .act([ToolCall(tool: ToolName.note, text: "Keep the action")]),
                source: .model
            ),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }
        model.setQuietMode(false)
        model.setCompanionActive(true)
        let gate = SessionDecisionGate()
        model.pauseBeforeRecordingForTests = { await gate.pause() }
        let task = Task { await model.submitTypedRequest("Save the action") }
        await gate.arrived()
        guard case .done(let visible) = model.assistant else {
            Issue.record("Expected the completed visible action before cancellation")
            return
        }
        #expect(visible.count == 1)

        switch event {
        case "dismissal":
            model.dismissAssistant()
        case "background":
            model.setCompanionActive(false)
        default:
            model.setQuietMode(true)
        }
        await gate.release()
        _ = await task.value
        model.pauseBeforeRecordingForTests = nil

        guard case .done(let retained) = model.assistant else {
            Issue.record("Cancellation erased an already completed action result")
            return
        }
        #expect(retained == visible)
        #expect(await app.items.items(kind: .note, limit: 10).contains { $0.text == "Keep the action" })
        let capture = try await self.capture("Save the action", in: app.memory)
        #expect(try await app.memory.turns(in: capture.id, limit: 20)
            .filter { $0.role == .tool }.isEmpty)
    }

    @Test
    func directProposalDismissalDuringReceiptAppendInvalidatesTheTransition() async throws {
        let appendGate = SessionAppendCommitGate(armed: false)
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([])),
            turnAppendBeforeCommit: { appendGate.pause() }
        )
        defer { clean(path) }
        #expect(await model.submitTypedRequest("Riya's usual is tea"))
        guard case .contextProposals(let card) = model.assistant,
              let row = card.items.first else {
            Issue.record("Expected a pending E1 proposal")
            return
        }
        appendGate.arm()
        let save = Task {
            await model.saveProposal(card.id, row: row.id)
        }
        await appendGate.waitUntilArrived()
        model.dismissProposalCard(card.id)
        appendGate.release()
        await save.value

        #expect(model.assistant == nil)
        let capture = try await self.capture("Riya's usual is tea", in: app.memory)
        let persisted = try await app.memory.turns(in: capture.id, limit: 20)
            .filter { $0.role == .tool }
        #expect(persisted.isEmpty)
    }

    @Test
    func doubleTypedE1ConfirmationIsExclusive() async throws {
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([]))
        )
        defer { clean(path) }
        #expect(await model.submitTypedRequest("Riya's usual is tea"))
        guard case .contextProposals = model.assistant else {
            Issue.record("Expected a pending E1 proposal")
            return
        }
        let gate = SessionDecisionGate()
        model.pauseTypedRequestBeforeRouteForTests = { await gate.pause() }
        let first = Task { await model.submitTypedRequest("yes") }
        await gate.arrived()
        #expect(model.isBusy)
        #expect(model.assistant == .thinking)
        #expect(await model.submitTypedRequest("yes") == false)
        await gate.release()
        #expect(await first.value)
        model.pauseTypedRequestBeforeRouteForTests = nil

        #expect(try await app.memory.fact(forKey: "person/riya/usual")?.value == "tea")
        #expect(await app.memory.search("yes", limit: 20).count == 1)
    }

    @Test
    func parentCancellationClearsThinkingAndReturnsFalse() async throws {
        let (path, _, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([]))
        )
        defer { clean(path) }
        let gate = SessionDecisionGate()
        model.pauseTypedRequestBeforeRouteForTests = { await gate.pause() }
        let task = Task { await model.submitTypedRequest("A request to cancel") }
        await gate.arrived()
        #expect(model.assistant == .thinking)
        task.cancel()
        await gate.release()

        #expect(await task.value == false)
        #expect(model.assistant == nil)
        #expect(model.engineCaption == nil)
        #expect(!model.isBusy)
    }

    @Test(arguments: ["answer", "proposed"])
    func cancellationAfterVisibleTransitionClearsOnlyOwnedState(_ transition: String) async throws {
        let decisions = SessionDecisionFixture([
            transition == "answer"
                ? .init(decision: .answer("Visible answer"), source: .model)
                : .init(
                    decision: .act([
                        ToolCall(
                            tool: ToolName.reminder,
                            text: "Visible proposal",
                            when: .now,
                            timeKnown: true
                        ),
                    ]),
                    source: .model
                ),
        ])
        let (path, _, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }

        let gate = SessionDecisionGate()
        model.pauseBeforeRecordingForTests = { await gate.pause() }
        let cancelled = Task { await model.submitTypedRequest("Cancel this visible request") }
        await gate.arrived()
        if transition == "answer" {
            #expect(model.assistant == .answer("Visible answer"))
        } else {
            guard case .proposed = model.assistant else {
                Issue.record("Expected a visible proposal")
                return
            }
        }
        cancelled.cancel()
        await gate.release()

        #expect(await cancelled.value == false)
        #expect(model.assistant == nil)
        #expect(model.engineCaption == nil)
    }

    @Test
    func cancelledVisibleProposalCannotRunAfterLaterYes() async throws {
        let ledger = SessionToolLedger()
        let tool = SessionTransitionTool(
            descriptor: .init(
                name: "fixture.confirmed",
                summary: "Confirmed fixture action",
                risk: .external
            ),
            runBlock: { call in
                await ledger.add(call.text)
                return "Ran \(call.text)"
            }
        )
        let decisions = SessionDecisionFixture([
            .init(
                decision: .act([ToolCall(tool: "fixture.confirmed", text: "must not run")]),
                source: .model
            ),
            .init(decision: .unknown("New request only"), source: .model),
        ])
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: decisions),
            harness: ToolHarness(tools: [tool])
        )
        defer { clean(path) }
        let gate = SessionDecisionGate()
        model.pauseBeforeRecordingForTests = { await gate.pause() }
        let pending = Task { await model.submitTypedRequest("Do the confirmed action") }
        await gate.arrived()
        guard case .proposed = model.assistant else {
            Issue.record("Expected the confirmation to be visible")
            return
        }
        pending.cancel()
        await gate.release()
        #expect(await pending.value == false)
        model.pauseBeforeRecordingForTests = nil
        #expect(model.assistant == nil)

        #expect(await model.submitTypedRequest("yes"))
        #expect(await ledger.ran.isEmpty)
        #expect(model.assistant == .answer("New request only"))
        let captures = await app.memory.search("Do the confirmed action", limit: 10)
        #expect(captures.count == 1)
        let capture = try #require(captures.first)
        #expect(try await app.memory.turns(in: capture.id, limit: 20)
            .filter { $0.role == .tool }.isEmpty)
    }

    @Test
    func cancelledOlderRequestNeverClearsNewerVisibleAnswer() async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .answer("Older visible answer"), source: .model),
            .init(decision: .answer("Newer visible answer"), source: .model),
        ])
        let (path, _, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }
        let gate = SessionDecisionGate()
        model.pauseBeforeRecordingForTests = { await gate.pause() }
        let older = Task { await model.submitTypedRequest("Older request") }
        await gate.arrived()
        #expect(model.assistant == .answer("Older visible answer"))
        model.pauseBeforeRecordingForTests = nil
        older.cancel()
        let newer = Task { await model.submitTypedRequest("Newer request") }
        #expect(await newer.value)
        #expect(model.assistant == .answer("Newer visible answer"))
        await gate.release()
        #expect(await older.value == false)
        #expect(model.assistant == .answer("Newer visible answer"))
    }

    @Test
    func failedAnswerReceiptKeepsTheVisibleAnswerAndShowsANotice() async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .answer("Still visible."), source: .model),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }
        let db = try SessionRawDatabase(path: path)
        try db.execute("""
            CREATE TRIGGER reject_home_assistant BEFORE INSERT ON turns
            WHEN new.role = 'assistant'
            BEGIN SELECT RAISE(ABORT, 'synthetic receipt failure'); END;
            """)

        #expect(await model.submitTypedRequest("Persist this answer"))
        #expect(model.assistant == .answer("Still visible."))
        #expect(model.notice == "Piko showed the result, but could not save this conversation turn.")
        let capture = try await self.capture("Persist this answer", in: app.memory)
        #expect(try await app.memory.turns(in: capture.id, limit: 10)
            .filter { $0.role == .assistant }.isEmpty)
    }

    @Test
    func failedActionReceiptKeepsTheExternalOutcomeVisible() async throws {
        let decisions = SessionDecisionFixture([
            .init(decision: .act([ToolCall(tool: ToolName.note, text: "Do not lose this")]),
                  source: .model),
        ])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }
        let db = try SessionRawDatabase(path: path)
        try db.execute("""
            CREATE TRIGGER reject_home_tool BEFORE INSERT ON turns
            WHEN new.role = 'tool'
            BEGIN SELECT RAISE(ABORT, 'synthetic receipt failure'); END;
            """)

        #expect(await model.submitTypedRequest("Save a note"))
        guard case .done(let outcomes) = model.assistant,
              case .done("Note saved") = outcomes.first?.status else {
            Issue.record("The action outcome should remain visible")
            return
        }
        #expect(model.notice == "Piko showed the result, but could not save this conversation turn.")
        #expect(await app.items.items(kind: .note, limit: 10).contains { $0.text == "Do not lose this" })
    }

    @Test
    func personalFactAnswersStayValueFreeAndRemainUnknownAfterForget() async throws {
        let (path, app, model) = try fixture(SessionFixtureDecider(
            fixture: SessionDecisionFixture([])
        ))
        defer { clean(path) }

        #expect(await model.submitTypedRequest("Remember my sister is Riya"))
        #expect(await model.submitTypedRequest("yes"))
        #expect(await model.submitTypedRequest("Who is my sister?"))
        let knownCapture = try await self.capture("Who is my sister?", in: app.memory)
        let known = try await app.memory.turns(in: knownCapture.id, limit: 10)
            .filter { $0.role == .assistant }
        #expect(known.count == 1)
        #expect(known[0].text.contains("kind=personal-fact-answer"))
        #expect(!known[0].text.contains("Riya"))

        #expect(await model.submitTypedRequest("Forget my sister"))
        #expect(await model.submitTypedRequest("yes"))
        #expect(try await app.memory.fact(forKey: "my/sister") == nil)
        #expect(await model.submitTypedRequest("Who is my sister?"))
        #expect(model.assistant == .personalAnswer("I don't know your sister yet.", source: nil))
        let requests = await app.memory.search("Who is my sister?", limit: 20)
        let unknownCapture = try #require(requests.first { $0.id != knownCapture.id })
        let unknown = try await app.memory.turns(in: unknownCapture.id, limit: 10)
            .filter { $0.role == .assistant }
        #expect(unknown.count == 1)
        #expect(unknown[0].text.contains("kind=personal-fact-answer"))
        #expect(!unknown[0].text.contains("Riya"))
    }

    @Test
    func rememberConfirmationNeverPersistsTheValue() async throws {
        let (path, _, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([]))
        )
        defer { clean(path) }
        #expect(await model.submitTypedRequest("Remember my sister is Riya"))
        guard case .proposed(_, let prompt, _) = model.assistant else {
            Issue.record("Expected the visible remember confirmation")
            return
        }
        #expect(prompt.contains("Riya"))

        let persisted = try persistedAssistantAndToolTexts(at: path)
        #expect(persisted.allSatisfy { !$0.contains("Riya") })
        #expect(persisted.contains { $0.contains("kind=personal-fact-question") })
    }

    @Test
    func rememberOutcomeNeverPersistsTheValue() async throws {
        let (path, app, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([]))
        )
        defer { clean(path) }
        #expect(await model.submitTypedRequest("Remember my sister is Riya"))
        #expect(await model.submitTypedRequest("yes"))
        guard case .done(let outcomes) = model.assistant,
              case .done(let visible) = outcomes.first?.status else {
            Issue.record("Expected the visible remember outcome")
            return
        }
        #expect(visible.contains("Riya"))
        #expect(try await app.memory.fact(forKey: "my/sister")?.value == "Riya")

        let persisted = try persistedAssistantAndToolTexts(at: path)
        #expect(persisted.allSatisfy { !$0.contains("Riya") })
        #expect(persisted.contains { $0.contains("kind=personal-fact-tool-outcome") })
    }

    @Test
    func contextPersonalAnswerNeverPersistsTheValue() async throws {
        let (path, _, model) = try fixture(
            SessionFixtureDecider(fixture: SessionDecisionFixture([]))
        )
        defer { clean(path) }
        #expect(await model.submitTypedRequest("Riya's usual is tea"))
        #expect(await model.submitTypedRequest("yes"))
        #expect(await model.submitTypedRequest("what does Riya drink?"))
        guard case .personalAnswer(let visible, _) = model.assistant else {
            Issue.record("Expected the visible personal-context answer")
            return
        }
        #expect(visible.contains("tea"))

        let persisted = try persistedAssistantAndToolTexts(at: path)
        #expect(persisted.allSatisfy { !$0.contains("tea") })
        #expect(persisted.contains { $0.contains("kind=personal-fact-answer") })
    }

    @Test
    func savedProposalAndTypedConfirmationPersistARealToolReceipt() async throws {
        let decisions = SessionDecisionFixture([])
        let (path, app, model) = try fixture(SessionFixtureDecider(fixture: decisions))
        defer { clean(path) }

        #expect(await model.submitTypedRequest("Riya's usual is tea"))
        guard case .contextProposals(let card) = model.assistant else {
            Issue.record("Expected an E1 proposal card")
            return
        }
        #expect(try await app.memory.fact(forKey: "person/riya/usual") == nil)
        let proposalCapture = try await self.capture("Riya's usual is tea", in: app.memory)
        #expect(try await app.memory.turns(in: proposalCapture.id, limit: 10)
            .filter { $0.role == .assistant }.contains { $0.text.contains("Save them?") })
        #expect(card.items.allSatisfy { $0.status == .pending })

        #expect(await model.submitTypedRequest("yes"))
        let confirmationCapture = try await self.capture("yes", in: app.memory)
        #expect(try await app.memory.fact(forKey: "person/riya/usual")?.value == "tea")
        let confirmationTurns = try await app.memory.turns(in: confirmationCapture.id, limit: 20)
        #expect(confirmationTurns.contains {
            $0.role == .tool
                && $0.text.contains("kind=tool-outcome;tool=memory.fact.set;")
                && $0.text.contains("status=done;")
        })
        #expect(await decisions.requests.isEmpty)
    }
}
#endif
