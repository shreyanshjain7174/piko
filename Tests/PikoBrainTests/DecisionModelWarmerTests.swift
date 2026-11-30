import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private struct FakeSession: Equatable {
    let id: Int
    let instructions: String
}

private final class SessionRecorder {
    private(set) var created: [FakeSession] = []
    private(set) var prewarmed: [(sessionID: Int, promptPrefix: String)] = []

    func make(instructions: String) -> FakeSession {
        let session = FakeSession(id: created.count + 1, instructions: instructions)
        created.append(session)
        return session
    }

    func prewarm(session: FakeSession, promptPrefix: String) {
        prewarmed.append((session.id, promptPrefix))
    }
}

@Suite("Decision model warmer")
struct DecisionModelWarmerTests {
    private let tools = [
        ToolDescriptor(name: ToolName.reminder, summary: "Add a to-do to Apple Reminders", risk: .external),
        ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
        ToolDescriptor(name: ToolName.note, summary: "Save an idea or fact as a private note", risk: .local),
        ToolDescriptor(name: ToolName.search, summary: "Search past captures", risk: .read),
        ToolDescriptor(name: ToolName.remember, summary: "Save a personal fact", risk: .local),
        ToolDescriptor(name: "memory.fact.set", summary: "Internal memory write", risk: .local),
    ]

    @Test func prewarmInstructionsAndPromptPrefixMatchDecisionPromptMake() throws {
        let context = DecisionContext(
            facts: [MemoryFact(key: "city", value: "Bengaluru", lsn: 1, sourceTurn: nil,
                               confidence: 1.0, lastUsed: Date(timeIntervalSince1970: 1_792_587_600),
                               entityID: nil)],
            history: [CaptureResult(raw: "buy milk", shipped: "Buy milk", route: .command)],
            recent: [AssistantExchange(user: "Hi", reply: "Hello!")],
            pendingClarification: PendingClarification(originalRequest: "Remind me", question: "About what?")
        )

        for personality in PikoPersonality.allCases {
            let fullContext = DecisionContext(
                facts: context.facts,
                history: context.history,
                recent: context.recent,
                personality: personality,
                pendingClarification: context.pendingClarification
            )
            let built = try #require(DecisionPrompt.make("Remind me to call Riya", context: fullContext, tools: tools))
            #expect(DecisionPrompt.instructions(for: personality) == built.instructions)

            let prefix = DecisionPrompt.promptPrefix(tools: tools)
            #expect(!prefix.isEmpty)
            #expect(built.prompt.hasPrefix(prefix))
            #expect(prefix.contains(ToolName.reminder))
            #expect(prefix.contains(ToolName.note))
            #expect(!prefix.contains(ToolName.search))
            #expect(!prefix.contains(ToolName.remember))
            #expect(!prefix.contains("memory.fact.set"))
        }
    }

    @Test func matchingInstructionsReusePreparedSessionOnceThenDropIt() throws {
        let recorder = SessionRecorder()
        let start = ContinuousClock.now
        var cache = DecisionSessionCache<FakeSession>(
            now: { start },
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let warmed = cache.prewarm(personality: .calm, tools: tools)
        #expect(warmed)
        #expect(recorder.created.count == 1)
        #expect(recorder.prewarmed.count == 1)
        #expect(recorder.prewarmed[0].promptPrefix == DecisionPrompt.promptPrefix(tools: tools))

        let built = try #require(
            DecisionPrompt.make("What is the capital of Japan?", context: .init(personality: .calm), tools: tools)
        )
        let first = cache.takeOrCreate(instructions: built.instructions)
        #expect(first == recorder.created[0])
        #expect(recorder.created.count == 1)

        // Second request with identical instructions must never reuse the consumed session.
        let second = cache.takeOrCreate(instructions: built.instructions)
        #expect(second != first)
        #expect(second.instructions == built.instructions)
        #expect(recorder.created.count == 2)
    }

    @Test func mismatchedInstructionsDropPreparedSessionAndCreateFreshOne() {
        let recorder = SessionRecorder()
        let start = ContinuousClock.now
        var cache = DecisionSessionCache<FakeSession>(
            now: { start },
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let warmInstructions = DecisionPrompt.instructions(for: .warm)
        let directInstructions = DecisionPrompt.instructions(for: .direct)

        let warmed = cache.prewarm(personality: .warm, tools: tools)
        #expect(warmed)
        let prepared = recorder.created[0]

        let mismatched = cache.takeOrCreate(instructions: directInstructions)
        #expect(mismatched != prepared)
        #expect(mismatched.instructions == directInstructions)
        #expect(recorder.created.count == 2)

        // The stale prepared session was dropped on mismatch, so a later warm request also gets a fresh one.
        let laterWarm = cache.takeOrCreate(instructions: warmInstructions)
        #expect(laterWarm != prepared)
        #expect(laterWarm.instructions == warmInstructions)
        #expect(recorder.created.count == 3)
    }

    @Test func coldTakeCreatesFreshSessionWhenNothingWasPrewarmed() {
        let recorder = SessionRecorder()
        var cache = DecisionSessionCache<FakeSession>(
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let instructions = DecisionPrompt.instructions(for: .warm)
        let session = cache.takeOrCreate(instructions: instructions)
        #expect(session.id == 1)
        #expect(session.instructions == instructions)
        #expect(recorder.prewarmed.isEmpty)
    }

    @Test func prewarmIsThrottledToAtMostOncePerTwentySeconds() {
        let recorder = SessionRecorder()
        let origin = ContinuousClock.now
        var current = origin
        var cache = DecisionSessionCache<FakeSession>(
            now: { current },
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let initialWarmed = cache.prewarm(personality: .warm, tools: tools)
        #expect(initialWarmed)
        #expect(recorder.prewarmed.count == 1)

        // Immediate repeat and repeats inside the 20 s window are throttled.
        let repeatImmediate = cache.prewarm(personality: .warm, tools: tools)
        #expect(!repeatImmediate)
        current = origin.advanced(by: .seconds(10))
        let repeatAtTen = cache.prewarm(personality: .calm, tools: tools)
        #expect(!repeatAtTen)
        current = origin.advanced(by: .milliseconds(19_999))
        let repeatBeforeBoundary = cache.prewarm(personality: .warm, tools: tools)
        #expect(!repeatBeforeBoundary)
        #expect(recorder.prewarmed.count == 1)
        #expect(recorder.created.count == 1)

        // Consuming the prepared session does not bypass the 20 s prewarm throttle.
        let consumed = cache.takeOrCreate(instructions: DecisionPrompt.instructions(for: .warm))
        #expect(consumed.id == 1)
        let repeatAfterConsume = cache.prewarm(personality: .warm, tools: tools)
        #expect(!repeatAfterConsume)
        #expect(recorder.prewarmed.count == 1)

        // At exactly 20 s, prewarm runs again and refreshes the prepared session.
        current = origin.advanced(by: .seconds(20))
        let warmedAtTwenty = cache.prewarm(personality: .direct, tools: tools)
        #expect(warmedAtTwenty)
        #expect(recorder.prewarmed.count == 2)
        #expect(recorder.created.count == 2)

        let next = cache.takeOrCreate(instructions: DecisionPrompt.instructions(for: .direct))
        #expect(next.id == 2)
    }

    @Test func unavailableModelSkipsPrewarmWithoutConsumingThrottleWindow() {
        let recorder = SessionRecorder()
        let origin = ContinuousClock.now
        var current = origin
        var available = false
        var cache = DecisionSessionCache<FakeSession>(
            now: { current },
            isAvailable: { available },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let unavailableAttempt = cache.prewarm(personality: .warm, tools: tools)
        #expect(!unavailableAttempt)
        #expect(recorder.created.isEmpty)
        #expect(recorder.prewarmed.isEmpty)

        // Becoming available 1 s later should prewarm immediately (not throttled by the skipped attempt).
        current = origin.advanced(by: .seconds(1))
        available = true
        let availableAttempt = cache.prewarm(personality: .warm, tools: tools)
        #expect(availableAttempt)
        #expect(recorder.created.count == 1)
        #expect(recorder.prewarmed.count == 1)

        // Becoming unavailable clears any prepared session without creating a new one.
        current = origin.advanced(by: .seconds(25))
        available = false
        let unavailableLater = cache.prewarm(personality: .warm, tools: tools)
        #expect(!unavailableLater)
        #expect(recorder.created.count == 1)
        #expect(recorder.prewarmed.count == 1)

        let afterUnavailable = cache.takeOrCreate(instructions: DecisionPrompt.instructions(for: .warm))
        #expect(afterUnavailable.id == 2)
    }
}
