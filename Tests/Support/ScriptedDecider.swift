import Foundation
import PikoBrain
import PikoKit

/// Stands in for the model. Gives the replies in order, then `otherwise`, and keeps what it was asked.
public actor ScriptedDecider: AssistantDeciding {
    public private(set) var requests: [(String, DecisionContext)] = []
    private var replies: [DecisionResult]
    private let otherwise: DecisionResult
    private let gate: Gate?

    /// `gate` holds the first reply.
    public init(_ replies: [DecisionResult] = [],
                otherwise: DecisionResult = .init(decision: .unknown("No evidence."), source: .rules(reason: "Scripted")),
                heldBy gate: Gate? = nil) {
        self.replies = replies
        self.otherwise = otherwise
        self.gate = gate
    }

    /// Always the same answer.
    public init(answer: String) {
        self.init(otherwise: .init(decision: .answer(answer), source: .model))
    }

    public func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                       now: Date) async throws -> DecisionResult {
        requests.append((request, context))
        let reply = replies.isEmpty ? otherwise : replies.removeFirst()
        if requests.count == 1 { await gate?.pause() }
        return reply
    }
}
