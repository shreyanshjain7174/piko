import Foundation
import PikoKit
import Testing
@testable import PikoBrain

@Suite("Thinking while the user finishes")
struct EarlyThinkingTests {
    private actor Asked: AssistantDeciding {
        private(set) var requests: [String] = []
        func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                    now: Date) async throws -> DecisionResult {
            requests.append(request)
            return .init(decision: request.hasPrefix("Text") ? .act([]) : .answer("Reply \(requests.count)"), source: .model)
        }
    }

    private let note = CaptureResult(raw: "", shipped: "I parked the car on level 3")
    private func thinking(_ asked: Asked, noteIsSure: Bool = true,
                          shelfLife: Duration = .seconds(10)) -> EarlyThinking {
        EarlyThinking(decider: asked, notes: NoteAnswer(closest: { [note] _, _ in [note] }, pick: { _, _ in
            .init(position: 0, isSure: noteIsSure)
        }), shelfLife: shelfLife)
    }

    @Test("The early reply is used when only the closing punctuation changed, and only once")
    func reuses() async throws {
        let asked = Asked()
        let thinking = thinking(asked)
        await thinking.start("Tell me a joke", context: .init(), tools: [], now: .now)
        let reply = try await thinking.decide("Tell me a joke.", context: .init(), tools: [], now: .now)
        #expect(reply.decision == .answer("Reply 1"))
        #expect(await asked.requests == ["Tell me a joke"])
        _ = try await thinking.decide("Tell me a joke.", context: .init(), tools: [], now: .now)
        #expect(await asked.requests.count == 2)
    }

    @Test("Other words, other facts or an old reply are thought about again",
          arguments: ["words", "facts", "old"])
    func thinksAgain(what: String) async throws {
        let asked = Asked()
        let thinking = thinking(asked, shelfLife: what == "old" ? .zero : .seconds(10))
        await thinking.start("Text Sam I am late", context: .init(), tools: [], now: .now)
        while await asked.requests.isEmpty { await Task.yield() }
        let said = what == "words" ? "Text Sam I am not late" : "Text Sam I am late"
        let context = DecisionContext(personality: what == "facts" ? .direct : .warm)
        _ = try await thinking.decide(said, context: context, tools: [], now: .now)
        #expect(await asked.requests == ["Text Sam I am late", said])
    }

    @Test("An action is planned from the finished words, so a message keeps its question mark")
    func actionsWait() async throws {
        let asked = Asked()
        let thinking = thinking(asked)
        await thinking.start("Text Sam are you coming", context: .init(), tools: [], now: .now)
        _ = try await thinking.decide("Text Sam are you coming?", context: .init(), tools: [], now: .now)
        #expect(await asked.requests == ["Text Sam are you coming", "Text Sam are you coming?"])
    }

    @Test("A note that surely answers the question spares the reply")
    func noteFirst() async throws {
        let asked = Asked()
        let thinking = thinking(asked)
        await thinking.start("Where is the car", context: .init(), tools: [], now: .now)
        let found = await thinking.note(answering: "Where is the car?", asking: UUID())
        #expect(found?.note.id == note.id)
        #expect(await asked.requests.isEmpty)
    }
}
