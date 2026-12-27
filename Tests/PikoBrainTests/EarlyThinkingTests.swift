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

    @Test("A closing full stop keeps the early plan; a question mark belongs in the message, so it is planned again",
          arguments: [(".", 1), ("?", 2)])
    func actions(closing: String, plans: Int) async throws {
        let asked = Asked()
        let thinking = thinking(asked)
        await thinking.start("Text Sam are you coming", context: .init(), tools: [], now: .now)
        _ = try await thinking.decide("Text Sam are you coming" + closing, context: .init(), tools: [], now: .now)
        #expect(await asked.requests.count == plans)
    }

    @Test("A wrong guess is stopped, so it does not slow the real reply", .timeLimit(.minutes(1)))
    func stopsAWrongGuess() async throws {
        struct Slow: AssistantDeciding {
            let started: AsyncStream<Void>.Continuation, stopped: AsyncStream<Void>.Continuation
            func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                        now: Date) async throws -> DecisionResult {
                if request == "Can you help me plan" {
                    started.yield()
                    do { try await Task.sleep(for: .seconds(600)) } catch { stopped.yield() }
                }
                return .init(decision: .answer("Sure"), source: .model)
            }
        }
        let started = AsyncStream<Void>.makeStream(), stopped = AsyncStream<Void>.makeStream()
        let thinking = EarlyThinking(decider: Slow(started: started.continuation, stopped: stopped.continuation),
                                     notes: NoteAnswer(closest: { _, _ in [] }, pick: { _, _ in nil }))
        await thinking.start("Can you help me plan", context: .init(), tools: [], now: .now)
        for await _ in started.stream { break }
        _ = try await thinking.decide("Can you help me plan my weekend?", context: .init(), tools: [], now: .now)
        for await _ in stopped.stream { break }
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
