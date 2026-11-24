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
