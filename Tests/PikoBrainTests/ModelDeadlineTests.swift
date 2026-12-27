import Foundation
import Testing
import PikoKit
@testable import PikoBrain

/// A model generation that overruns its deadline takes the generation-failure route.
@Suite("Model generation deadline")
struct ModelDeadlineTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let tools = [
        ToolName.reminder, ToolName.calendar, ToolName.note, ToolName.journal, ToolName.checkIn,
        ToolName.shortcut, ToolName.message, ToolName.mail, ToolName.maps, ToolName.timer,
        ToolName.music, ToolName.contact,
    ].map { ToolDescriptor(name: $0, summary: $0, risk: .external) }

    private static let short: Duration = .milliseconds(50)
    private static let timedOut = "Model timed out"

    /// Sleeps cooperatively well past any test deadline.
    private static let slow: ModelDecider.Generate = { _, _, _ in
        try await Task.sleep(for: .seconds(10))
        return .init(kind: "answer", reply: "Too late.", steps: [])
    }

    /// Ignores cancellation: awaiting an unstructured task's value does not stop when cancelled.
    private static let stubborn: ModelDecider.Generate = { _, _, _ in
        await Task.detached { try? await Task.sleep(for: .seconds(2)) }.value
        return .init(kind: "answer", reply: "Too late.", steps: [])
    }

    private func decide(_ request: String, generate: @escaping ModelDecider.Generate = slow,
                        deadline: Duration = short,
                        context: DecisionContext = .init()) async throws -> DecisionResult {
        try await ModelDecider(generate: generate, deadline: deadline, fastPath: false)
            .decide(request, context: context, tools: tools, now: now)
    }

    @Test func explicitCommandTimesOutToParserAct() async throws {
        let result = try await decide("Directions to Bengaluru Airport")
        guard case .act(let calls) = result.decision else {
            Issue.record("expected parser act, got \(result.decision)")
            return
        }
        #expect(calls.map(\.tool) == [ToolName.maps])
        #expect(calls.first?.text == "directions to Bengaluru Airport")
        #expect(result.source == .rules(reason: "Parser matched explicit \(ToolName.maps) request (\(Self.timedOut))"))
    }

    @Test func explicitReminderTimesOutToRuleAct() async throws {
        let result = try await decide("Remind me to call mom tomorrow at 9am")
        guard case .act(let calls) = result.decision else {
            Issue.record("expected rule act, got \(result.decision)")
            return
        }
        #expect(calls.map(\.tool) == [ToolName.reminder])
        #expect(result.source == .rules(reason: Self.timedOut))
    }

    @Test func plainQuestionTimesOutToUnknown() async throws {
        let result = try await decide("What is the capital of France?")
        #expect(result == .init(decision: .unknown("I can't think that through right now. Please try again in a moment."),
                                source: .rules(reason: Self.timedOut)))
    }

    @Test func pendingClarificationTimesOutToRulesOnly() async throws {
        let context = DecisionContext(pendingClarification: .init(originalRequest: "Plan my trip",
                                                                  question: "Which airport?"))
        let result = try await decide("Directions to Bengaluru Airport", context: context)
        #expect(result == .init(decision: .unknown("I can't think that through right now. Please try again in a moment."),
                                source: .rules(reason: Self.timedOut)))
    }

    @Test func generationWithinDeadlineKeepsTheModelResult() async throws {
        let result = try await decide("What is the capital of France?",
                                      generate: { _, _, _ in .init(kind: "answer", reply: "Paris.", steps: []) },
                                      deadline: .seconds(5))
        #expect(result == .init(decision: .answer("Paris."), source: .model))
    }

    @Test func nonCooperativeGenerationDoesNotHoldTheDecision() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await decide("What is the capital of France?", generate: Self.stubborn)
        #expect(clock.now - start < .seconds(1))
        #expect(result.source == .rules(reason: Self.timedOut))
    }

    @Test func callerCancellationThrowsInsteadOfTimingOut() async throws {
        let task = Task { try await decide("Directions to Bengaluru Airport", deadline: .seconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func callerCancellationOfNonCooperativeGenerationThrowsPromptly() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task {
            try await decide("Directions to Bengaluru Airport", generate: Self.stubborn, deadline: .seconds(10))
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(1))
    }

    @Test func alreadyCancelledCallerThrows() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await decide("What is the capital of France?")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func defaultDeadlineIsTwentySeconds() {
        #expect(ModelDecider.defaultDeadline == .seconds(20))
    }
}
