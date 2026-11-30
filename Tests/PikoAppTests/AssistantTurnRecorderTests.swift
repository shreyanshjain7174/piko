import Foundation
@testable import PikoBrain
import PikoKit
import PikoMemory
import Testing
@testable import Piko

#if DEBUG
@Suite("Assistant turn recorder", .serialized)
struct AssistantTurnRecorderTests {
    @Test("Answers persist unchanged with the real capture session")
    func answerReceipt() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Can you do that?", shipped: "Can you do that?")
        await memory.record(capture)
        let at = Date(timeIntervalSince1970: 1_700_000_000)

        try await AssistantTurnRecorder(memory: memory).record(
            .answer("That works."), captureID: capture.id, at: at
        )

        let turns = try await memory.turns(in: capture.id, limit: 10)
        #expect(turns.count == 2)
        let receipt = try #require(turns.first)
        #expect(receipt.role == .assistant)
        #expect(receipt.session == capture.id)
        #expect(receipt.text == "That works.")
        #expect(receipt.at == at)

        let reopened = try SQLiteMemory(path: path)
        let persisted = try #require(try await reopened.turns(in: capture.id, limit: 10).first)
        #expect(persisted == receipt)
    }

    @Test("Questions and cancellations persist as assistant turns")
    func assistantRoleReceipts() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Set a reminder", shipped: "Set a reminder")
        await memory.record(capture)
        let recorder = AssistantTurnRecorder(memory: memory)

        try await recorder.record(
            .question("What time?"),
            captureID: capture.id,
            at: Date(timeIntervalSince1970: 1_700_000_001)
        )
        try await recorder.record(
            .cancellation("Okay, I won't do that."),
            captureID: capture.id,
            at: Date(timeIntervalSince1970: 1_700_000_002)
        )

        let receipts = try await memory.turns(in: capture.id, limit: 10)
            .filter { $0.role == .assistant }
        #expect(receipts.count == 2)
        #expect(receipts.map(\.role) == [.assistant, .assistant])
        #expect(receipts.map(\.text) == ["Okay, I won't do that.", "What time?"])
        #expect(receipts.allSatisfy { $0.session == capture.id })
    }

    @Test("Personal-fact questions and mutations persist metadata, never the visible value")
    func personalMutationReceiptsAreValueFree() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let secret = "Riya-PRIVATE-FACT-VALUE"
        let capture = CaptureResult(raw: "Remember my sister is \(secret)",
                                    shipped: "Remember my sister is \(secret)")
        await memory.record(capture)
        let source = try await memory.captureTurn(forCapture: capture.id)
        let call = ToolCall(
            tool: ToolName.remember,
            text: capture.shipped,
            sourceCaptureID: capture.id
        )
        let outcome = ToolOutcome(call: call, status: .done("Remembered: your sister is \(secret)"))
        let recorder = AssistantTurnRecorder(memory: memory)

        try await recorder.record(
            .personalFactQuestion(
                key: "my/sister",
                revision: nil,
                sourceTurn: source.lsn
            ),
            captureID: capture.id,
            at: Date(timeIntervalSince1970: 1_700_000_005)
        )
        try await recorder.record(
            .personalFactTool(
                outcome,
                key: "my/sister",
                revision: 4,
                sourceTurn: source.lsn
            ),
            captureID: capture.id,
            at: Date(timeIntervalSince1970: 1_700_000_006)
        )

        let receipts = try await memory.turns(in: capture.id, limit: 10)
            .filter { $0.role == .assistant || $0.role == .tool }
        #expect(receipts.count == 2)
        #expect(receipts.allSatisfy { !$0.text.contains(secret) })
        #expect(receipts.contains { $0.text.contains("kind=personal-fact-question") })
        #expect(receipts.contains { $0.text.contains("kind=personal-fact-tool-outcome") })
    }

    @Test("Tool outcomes each persist one deterministic tool receipt")
    func toolReceipts() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Handle all of these", shipped: "Handle all of these")
        await memory.record(capture)
        let recorder = AssistantTurnRecorder(memory: memory)
        let outcomes: [(ToolOutcome, String)] = [
            (
                .init(
                    call: ToolCall(
                        id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                        tool: "reminder",
                        text: "Call Riya"
                    ),
                    status: .done("Reminder saved")
                ),
                "kind=tool-outcome;tool=reminder;callID=00000000-0000-0000-0000-000000000101;status=done;text=Reminder saved"
            ),
            (
                .init(
                    call: ToolCall(
                        id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
                        tool: "calendar",
                        text: "Lunch"
                    ),
                    status: .skipped("Not approved")
                ),
                "kind=tool-outcome;tool=calendar;callID=00000000-0000-0000-0000-000000000102;status=skipped;text=Not approved"
            ),
            (
                .init(
                    call: ToolCall(
                        id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
                        tool: "shortcut",
                        text: "Run Focus"
                    ),
                    status: .failed("That didn't work")
                ),
                "kind=tool-outcome;tool=shortcut;callID=00000000-0000-0000-0000-000000000103;status=failed;text=That didn't work"
            ),
        ]

        for (index, item) in outcomes.enumerated() {
            try await recorder.record(
                .tool(item.0),
                captureID: capture.id,
                at: Date(timeIntervalSince1970: TimeInterval(1_700_000_010 + index))
            )
        }

        let receipts = try await memory.turns(in: capture.id, limit: 10)
            .filter { $0.role == .tool }
        #expect(receipts.count == 3)
        #expect(receipts.map(\.session) == Array(repeating: capture.id, count: 3))
        #expect(receipts.map(\.text).reversed() == outcomes.map(\.1))
    }

    @Test("Personal-fact answers persist only the key and citation LSNs")
    func personalFactReceiptIsValueFree() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let secretValue = "Riya-PRIVATE-FACT-VALUE"
        let capture = CaptureResult(
            raw: "Remember my sister is \(secretValue)",
            shipped: "Remember my sister is \(secretValue)"
        )
        await memory.record(capture)
        let source = try await memory.captureTurn(forCapture: capture.id)
        let fact = try await memory.setFact(
            MemoryFactInput(
                key: "my/sister",
                value: secretValue,
                sourceTurn: source.lsn,
                confidence: 1
            ),
            ifLSN: nil
        )

        try await AssistantTurnRecorder(memory: memory).record(
            .personalFactAnswer(
                key: "my/sister",
                revision: fact.lsn,
                sourceTurn: source.lsn
            ),
            captureID: capture.id,
            at: Date(timeIntervalSince1970: 1_700_000_020)
        )

        let receipt = try #require(
            try await memory.turns(in: capture.id, limit: 10)
                .first { $0.role == .assistant }
        )
        #expect(
            receipt.text
                == "kind=personal-fact-answer;key=my/sister;revision=\(fact.lsn);sourceTurn=\(source.lsn)"
        )
        #expect(!receipt.text.contains(secretValue))
        #expect(!receipt.text.contains("Your sister is"))
    }

    @Test("Missing and unverified captures fail before appending")
    func captureMustBeVerified() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let recorder = AssistantTurnRecorder(memory: memory)
        let at = Date(timeIntervalSince1970: 1_700_000_030)

        let missing = UUID()
        await #expect(throws: PersonalMemoryError.sourceCaptureMissing(missing)) {
            try await recorder.record(.answer("Should not persist"), captureID: missing, at: at)
        }
        #expect(try await memory.turns(in: missing, limit: 10).isEmpty)

        let fabricated = UUID()
        _ = try await memory.appendTurn(
            session: fabricated, role: .user, text: "Fabricated user turn", at: at
        )
        await #expect(throws: PersonalMemoryError.sourceCaptureMissing(fabricated)) {
            try await recorder.record(
                .cancellation("Should not persist"), captureID: fabricated, at: at
            )
        }
        let unchanged = try await memory.turns(in: fabricated, limit: 10)
        #expect(unchanged.count == 1)
        #expect(unchanged.first?.text == "Fabricated user turn")
    }

    @Test("Invalid turn text and timestamps use MemoryTurn validation")
    func memoryTurnValidation() async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let memory = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Say something", shipped: "Say something")
        await memory.record(capture)
        let recorder = AssistantTurnRecorder(memory: memory)
        let validAt = Date(timeIntervalSince1970: 1_700_000_040)
        let invalidTexts = ["  ", "bad\0text", String(repeating: "x", count: 65_537)]

        for text in invalidTexts {
            await #expect(throws: PersonalMemoryError.invalidTurn) {
                try await recorder.record(.answer(text), captureID: capture.id, at: validAt)
            }
        }
        for timestamp in [
            Date(timeIntervalSince1970: .nan),
            Date(timeIntervalSince1970: .infinity),
            Date(timeIntervalSince1970: -.infinity),
        ] {
            await #expect(throws: PersonalMemoryError.invalidTimestamp) {
                try await recorder.record(.answer("Valid text"), captureID: capture.id, at: timestamp)
            }
        }

        let turns = try await memory.turns(in: capture.id, limit: 10)
        #expect(turns.count == 1)
        #expect(turns.first?.role == .user)
    }

    @Test(arguments: ["stop", "dismissal"])
    func transitionDuringCaptureLookupCannotAppend(_ event: String) async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let underlying = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Wait for it", shipped: "Wait for it")
        await underlying.record(capture)
        let gate = RecorderLookupGate()
        let validity = RecorderValidity()
        let memory = RecorderGatedMemory(underlying: underlying, gate: gate)
        let recorder = AssistantTurnRecorder(memory: memory)
        let task = Task {
            try await recorder.record(
                .answer("Late answer"),
                captureID: capture.id,
                at: .now,
                isCurrent: { await validity.isCurrent }
            )
        }
        await gate.arrived()

        await validity.invalidate()
        task.cancel()
        await gate.release()

        do {
            try await task.value
            Issue.record("Expected the stale receipt to be cancelled")
        } catch is CancellationError {}
        #expect(try await underlying.turns(in: capture.id, limit: 10)
            .filter { $0.role == .assistant || $0.role == .tool }.isEmpty)
    }

    @Test(arguments: ["stop", "dismissal"])
    func transitionDuringAppendCannotCommit(_ event: String) async throws {
        let path = assistantRecorderFixturePath()
        defer { removeAssistantRecorderFixture(path) }
        let underlying = try SQLiteMemory(path: path)
        let capture = CaptureResult(raw: "Wait for append", shipped: "Wait for append")
        await underlying.record(capture)
        let gate = RecorderAppendGate()
        let validity = RecorderValidity()
        let permit = MemoryTurnCommitPermit()
        let memory = RecorderAppendGatedMemory(underlying: underlying, gate: gate)
        let recorder = AssistantTurnRecorder(
            memory: memory,
            appendTurn: { session, role, text, at, isCurrent, commitToken in
                guard let commitToken else { throw CancellationError() }
                return try await memory.appendTurn(
                    session: session,
                    role: role,
                    text: text,
                    at: at,
                    isCurrent: isCurrent,
                    commitToken: commitToken
                )
            }
        )
        let commitToken = permit.token()
        let task = Task {
            try await recorder.record(
                .answer("Late append"),
                captureID: capture.id,
                at: .now,
                isCurrent: { await validity.isCurrent },
                commitToken: commitToken
            )
        }
        await gate.arrived()

        if event == "stop" {
            task.cancel()
        } else {
            await validity.invalidate()
            permit.invalidate()
        }
        await gate.release()

        do {
            try await task.value
            Issue.record("Expected the append to be cancelled")
        } catch is CancellationError {}
        #expect(try await underlying.turns(in: capture.id, limit: 10)
            .filter { $0.role == .assistant || $0.role == .tool }.isEmpty)
    }
}

private actor RecorderLookupGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    func pause() async {
        hasArrived = true
        observer?.resume()
        observer = nil
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting = $0 }
        } onCancel: {
            Task { await self.releaseForCancellation() }
        }
    }

    func arrived() async {
        if hasArrived { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }

    private func releaseForCancellation() {
        release()
    }
}

private actor RecorderValidity {
    private(set) var isCurrent = true

    func invalidate() {
        isCurrent = false
    }
}

private actor RecorderAppendGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    func pause() async {
        hasArrived = true
        observer?.resume()
        observer = nil
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting = $0 }
        } onCancel: {
            Task { await self.releaseForCancellation() }
        }
    }

    func arrived() async {
        if hasArrived { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }

    private func releaseForCancellation() {
        release()
    }
}

private actor RecorderGatedMemory: Memory {
    let underlying: SQLiteMemory
    let gate: RecorderLookupGate

    init(underlying: SQLiteMemory, gate: RecorderLookupGate) {
        self.underlying = underlying
        self.gate = gate
    }

    func record(_ result: CaptureResult) async { await underlying.record(result) }
    func recordEdit(_ pair: EditPair) async { await underlying.recordEdit(pair) }
    func lexicon(limit: Int) async -> [String] { await underlying.lexicon(limit: limit) }
    func nearestEdits(to text: String, limit: Int) async -> [EditPair] {
        await underlying.nearestEdits(to: text, limit: limit)
    }
    func search(_ query: String, limit: Int) async -> [CaptureResult] {
        await underlying.search(query, limit: limit)
    }
    func delete(_ id: UUID) async { await underlying.delete(id) }
    func appendTurn(session: UUID, role: MemoryTurn.Role, text: String, at: Date) async throws -> MemoryTurn {
        try await underlying.appendTurn(session: session, role: role, text: text, at: at)
    }
    func captureTurn(forCapture id: UUID) async throws -> MemoryTurn {
        await gate.pause()
        return try await underlying.captureTurn(forCapture: id)
    }
    func turn(lsn: Int64) async throws -> MemoryTurn? { try await underlying.turn(lsn: lsn) }
    func turns(in session: UUID, limit: Int) async throws -> [MemoryTurn] {
        try await underlying.turns(in: session, limit: limit)
    }
    func setFact(_ input: MemoryFactInput, ifLSN: Int64?) async throws -> MemoryFact {
        try await underlying.setFact(input, ifLSN: ifLSN)
    }
    func fact(forKey key: String) async throws -> MemoryFact? {
        try await underlying.fact(forKey: key)
    }
    func facts(matching query: String?, limit: Int) async throws -> [MemoryFact] {
        try await underlying.facts(matching: query, limit: limit)
    }
    func touchFact(forKey key: String, ifLSN: Int64, at: Date) async throws -> MemoryFact {
        try await underlying.touchFact(forKey: key, ifLSN: ifLSN, at: at)
    }
    func forgetFact(forKey key: String, ifLSN: Int64) async throws {
        try await underlying.forgetFact(forKey: key, ifLSN: ifLSN)
    }
    func createEntity(_ entity: MemoryEntity) async throws {
        try await underlying.createEntity(entity)
    }
    func entity(id: String) async throws -> MemoryEntity? {
        try await underlying.entity(id: id)
    }
    func entities(matching query: String?, limit: Int) async throws -> [MemoryEntity] {
        try await underlying.entities(matching: query, limit: limit)
    }
    func forgetEntity(id: String) async throws {
        try await underlying.forgetEntity(id: id)
    }
}

private actor RecorderAppendGatedMemory: Memory {
    let underlying: SQLiteMemory
    let gate: RecorderAppendGate

    init(underlying: SQLiteMemory, gate: RecorderAppendGate) {
        self.underlying = underlying
        self.gate = gate
    }

    func record(_ result: CaptureResult) async { await underlying.record(result) }
    func recordEdit(_ pair: EditPair) async { await underlying.recordEdit(pair) }
    func lexicon(limit: Int) async -> [String] { await underlying.lexicon(limit: limit) }
    func nearestEdits(to text: String, limit: Int) async -> [EditPair] {
        await underlying.nearestEdits(to: text, limit: limit)
    }
    func search(_ query: String, limit: Int) async -> [CaptureResult] {
        await underlying.search(query, limit: limit)
    }
    func delete(_ id: UUID) async { await underlying.delete(id) }
    func appendTurn(session: UUID, role: MemoryTurn.Role, text: String,
                    at: Date) async throws -> MemoryTurn {
        await gate.pause()
        return try await underlying.appendTurn(session: session, role: role, text: text, at: at)
    }
    func appendTurn(
        session: UUID,
        role: MemoryTurn.Role,
        text: String,
        at: Date,
        isCurrent: @escaping @Sendable () async -> Bool,
        commitToken: MemoryTurnCommitToken
    ) async throws -> MemoryTurn {
        await gate.pause()
        return try await underlying.appendTurn(
            session: session,
            role: role,
            text: text,
            at: at,
            isCurrent: isCurrent,
            commitToken: commitToken
        )
    }
    func captureTurn(forCapture id: UUID) async throws -> MemoryTurn {
        try await underlying.captureTurn(forCapture: id)
    }
    func turn(lsn: Int64) async throws -> MemoryTurn? { try await underlying.turn(lsn: lsn) }
    func turns(in session: UUID, limit: Int) async throws -> [MemoryTurn] {
        try await underlying.turns(in: session, limit: limit)
    }
    func setFact(_ input: MemoryFactInput, ifLSN: Int64?) async throws -> MemoryFact {
        try await underlying.setFact(input, ifLSN: ifLSN)
    }
    func fact(forKey key: String) async throws -> MemoryFact? {
        try await underlying.fact(forKey: key)
    }
    func facts(matching query: String?, limit: Int) async throws -> [MemoryFact] {
        try await underlying.facts(matching: query, limit: limit)
    }
    func touchFact(forKey key: String, ifLSN: Int64, at: Date) async throws -> MemoryFact {
        try await underlying.touchFact(forKey: key, ifLSN: ifLSN, at: at)
    }
    func forgetFact(forKey key: String, ifLSN: Int64) async throws {
        try await underlying.forgetFact(forKey: key, ifLSN: ifLSN)
    }
    func createEntity(_ entity: MemoryEntity) async throws {
        try await underlying.createEntity(entity)
    }
    func entity(id: String) async throws -> MemoryEntity? {
        try await underlying.entity(id: id)
    }
    func entities(matching query: String?, limit: Int) async throws -> [MemoryEntity] {
        try await underlying.entities(matching: query, limit: limit)
    }
    func forgetEntity(id: String) async throws {
        try await underlying.forgetEntity(id: id)
    }
}

private func assistantRecorderFixturePath() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".assistant-turn-recorder.sqlite")
}

private func removeAssistantRecorderFixture(_ path: URL) {
    for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path.path + suffix)
    }
}
#endif
