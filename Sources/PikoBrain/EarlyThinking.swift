import Foundation
import PikoKit

/// Finds the user's own note that answers a question.
public protocol NoteAnswering: Sendable {
    func note(answering question: String, asking: UUID?) async -> NoteAnswer.Found?
}

extension NoteAnswer: NoteAnswering {}

/// Starts on a reply while the user may still be about to say more. If they were finished, the reply is
/// already on its way; if not, it is dropped. It only thinks: nothing is saved, done or shown until the
/// finished request asks for it with the same words and the same facts.
public actor EarlyThinking: AssistantDeciding, NoteAnswering {
    private struct Draft {
        let text: String
        let context: DecisionContext
        let tools: [ToolDescriptor]
        let started = ContinuousClock.now
        let note: Task<NoteAnswer.Found?, Never>?
        let decision: Task<DecisionResult, any Error>

        func cancel() {
            note?.cancel()
            decision.cancel()
        }

        /// A final "?" belongs in a message they dictated. A final "." says nothing new.
        func hasTheWordsOfAnAction(_ request: String) -> Bool {
            let ending = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "."))
            return text.trimmingCharacters(in: ending) == request.trimmingCharacters(in: ending)
        }
    }

    private let decider: any AssistantDeciding
    private let notes: any NoteAnswering
    /// The same words much later are a new request: "What time is it?"
    private let shelfLife: Duration
    private var draft: Draft?

    public init(decider: any AssistantDeciding, notes: any NoteAnswering, shelfLife: Duration = .seconds(10)) {
        self.decider = decider
        self.notes = notes
        self.shelfLife = shelfLife
    }

    public nonisolated var usesOnDeviceModel: Bool { decider.usesOnDeviceModel }

    public func start(_ text: String, context: DecisionContext, tools: [ToolDescriptor], now: Date) {
        draft?.cancel()
        // One after the other, as a finished request does it, so the two never compete for the model.
        let note = NoteAnswer.isQuestion(text) ? Task { [notes] in await notes.note(answering: text, asking: nil) } : nil
        let decision = Task { [decider] in
            if await note?.value?.isSure == true { throw CancellationError() }
            try Task.checkCancellation()
            return try await decider.decide(text, context: context, tools: tools, now: now)
        }
        draft = Draft(text: text, context: context, tools: tools, note: note, decision: decision)
    }

    public func note(answering question: String, asking: UUID?) async -> NoteAnswer.Found? {
        if let note = fresh(question)?.note { return await note.value }
        return await notes.note(answering: question, asking: asking)
    }

    public func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                       now: Date) async throws -> DecisionResult {
        let early = fresh(request)
        draft = nil
        if let early, early.context == context, early.tools == tools {
            let reply = await withTaskCancellationHandler {
                try? await early.decision.value
            } onCancel: {
                early.decision.cancel()
            }
            try Task.checkCancellation()
            if let reply, !reply.isAction || early.hasTheWordsOfAnAction(request) { return reply }
        }
        early?.cancel()
        return try await decider.decide(request, context: context, tools: tools, now: now)
    }

    /// The draft for these words. A draft for other words is stopped, or it would slow the real reply.
    private func fresh(_ text: String) -> Draft? {
        guard let draft, SpokenRequest.isSame(draft.text, text),
              draft.started.duration(to: .now) < shelfLife else {
            draft?.cancel()
            draft = nil
            return nil
        }
        return draft
    }
}

private extension DecisionResult {
    var isAction: Bool {
        if case .act = decision { true } else { false }
    }
}
