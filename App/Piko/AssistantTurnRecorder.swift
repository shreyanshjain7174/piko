import Foundation
import PikoBrain
import PikoKit

enum AssistantTurnEvent: Sendable, Equatable {
    case answer(String)
    case question(String)
    case cancellation(String)
    case tool(ToolOutcome)
    case personalFactAnswer(key: String, revision: Int64?, sourceTurn: Int64?)
    case personalFactQuestion(key: String, revision: Int64?, sourceTurn: Int64?)
    case personalFactTool(
        ToolOutcome,
        key: String,
        revision: Int64?,
        sourceTurn: Int64?
    )
}

struct AssistantTurnRecorder: Sendable {
    typealias CurrentCheck = @Sendable () async -> Bool
    typealias AppendTurn = @Sendable (
        _ session: UUID,
        _ role: MemoryTurn.Role,
        _ text: String,
        _ at: Date,
        _ isCurrent: @escaping CurrentCheck
    ) async throws -> MemoryTurn

    private let memory: any Memory
    private let appendTurn: AppendTurn

    private enum AppendResult: Sendable {
        case persisted(MemoryTurn)
        case stale
    }

    init(memory: any Memory) {
        self.memory = memory
        appendTurn = { session, role, text, at, isCurrent in
            try await Self.appendCooperatively(
                memory: memory,
                session: session,
                role: role,
                text: text,
                at: at,
                isCurrent: isCurrent
            )
        }
    }

    init(memory: any Memory, appendTurn: @escaping AppendTurn) {
        self.memory = memory
        self.appendTurn = appendTurn
    }

    func record(
        _ event: AssistantTurnEvent,
        captureID: UUID,
        at: Date,
        isCurrent: @escaping CurrentCheck = { true }
    ) async throws {
        try Task.checkCancellation()
        _ = try await memory.captureTurn(forCapture: captureID)
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }

        let (role, text) = turn(for: event)
        try MemoryTurn.validate(text: text, at: at)
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
        _ = try await appendTurn(captureID, role, text, at, isCurrent)
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    private static func appendCooperatively(
        memory: any Memory,
        session: UUID,
        role: MemoryTurn.Role,
        text: String,
        at: Date,
        isCurrent: @escaping CurrentCheck
    ) async throws -> MemoryTurn {
        try await withThrowingTaskGroup(of: AppendResult.self) { group in
            group.addTask {
                .persisted(
                    try await memory.appendTurn(
                        session: session,
                        role: role,
                        text: text,
                        at: at
                    )
                )
            }
            group.addTask {
                while true {
                    try Task.checkCancellation()
                    guard await isCurrent() else { return .stale }
                    try await Task.sleep(for: .milliseconds(1))
                }
            }

            do {
                guard let first = try await group.next() else { throw CancellationError() }
                group.cancelAll()
                switch first {
                case .persisted(let turn):
                    return turn
                case .stale:
                    throw CancellationError()
                }
            } catch {
                group.cancelAll()
                throw error
            }
        }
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
        case let .personalFactQuestion(key, revision, sourceTurn):
            (
                .assistant,
                "kind=personal-fact-question;key=\(key);"
                    + "revision=\(lsn(revision));sourceTurn=\(lsn(sourceTurn))"
            )
        case let .personalFactTool(outcome, key, revision, sourceTurn):
            (
                .tool,
                "kind=personal-fact-tool-outcome;tool=\(outcome.call.tool);"
                    + "callID=\(outcome.call.id.uuidString);status=\(status(for: outcome));"
                    + "key=\(key);revision=\(lsn(revision));sourceTurn=\(lsn(sourceTurn))"
            )
        }
    }

    private func toolReceipt(for outcome: ToolOutcome) -> String {
        if outcome.call.tool == ToolName.remember || outcome.call.tool == ToolName.forget {
            let key = PersonalIntent.parse(outcome.call.text)?.key ?? "unknown"
            return "kind=personal-fact-tool-outcome;tool=\(outcome.call.tool);"
                + "callID=\(outcome.call.id.uuidString);status=\(status(for: outcome));"
                + "key=\(key);revision=\(lsn(outcome.call.expectedFactLSN));sourceTurn=nil"
        }
        let text = switch outcome.status {
        case let .done(message), let .skipped(message), let .failed(message): message
        }
        return "kind=tool-outcome;tool=\(outcome.call.tool);"
            + "callID=\(outcome.call.id.uuidString);status=\(status(for: outcome));text=\(text)"
    }

    private func status(for outcome: ToolOutcome) -> String {
        switch outcome.status {
        case .done: "done"
        case .skipped: "skipped"
        case .failed: "failed"
        }
    }

    private func lsn(_ value: Int64?) -> String {
        value.map(String.init) ?? "nil"
    }
}
