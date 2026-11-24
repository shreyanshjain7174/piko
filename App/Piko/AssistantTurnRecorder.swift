import Foundation
import PikoBrain
import PikoKit

enum AssistantTurnEvent: Sendable, Equatable {
    case answer(String)
    case question(String)
    case cancellation(String)
    case tool(ToolOutcome)
    case personalFactAnswer(key: String, revision: Int64?, sourceTurn: Int64?)
}

struct AssistantTurnRecorder: Sendable {
    private let memory: any Memory

    init(memory: any Memory) {
        self.memory = memory
    }

    func record(
        _ event: AssistantTurnEvent,
        captureID: UUID,
        at: Date
    ) async throws {
        _ = try await memory.captureTurn(forCapture: captureID)

        let (role, text) = turn(for: event)
        try MemoryTurn.validate(text: text, at: at)
        _ = try await memory.appendTurn(session: captureID, role: role, text: text, at: at)
    }

    private func turn(for event: AssistantTurnEvent) -> (MemoryTurn.Role, String) {
        switch event {
        case let .answer(text), let .question(text), let .cancellation(text):
            (.assistant, text)
        case let .tool(outcome):
            (.tool, toolReceipt(for: outcome))
        case let .personalFactAnswer(key, revision, sourceTurn):
            (
                .assistant,
                "kind=personal-fact-answer;key=\(key);"
                    + "revision=\(lsn(revision));sourceTurn=\(lsn(sourceTurn))"
            )
        }
    }

    private func toolReceipt(for outcome: ToolOutcome) -> String {
        let status: String
        let text: String
        switch outcome.status {
        case let .done(message):
            status = "done"
            text = message
        case let .skipped(message):
            status = "skipped"
            text = message
        case let .failed(message):
            status = "failed"
            text = message
        }
        return "kind=tool-outcome;tool=\(outcome.call.tool);"
            + "callID=\(outcome.call.id.uuidString);status=\(status);text=\(text)"
    }

    private func lsn(_ value: Int64?) -> String {
        value.map(String.init) ?? "nil"
    }
}
