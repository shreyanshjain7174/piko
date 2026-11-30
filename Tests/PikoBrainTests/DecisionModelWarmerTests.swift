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
        let first = cache.takeOrCreateWithStatus(instructions: built.instructions)
        #expect(first.reused)
        #expect(first.session == recorder.created[0])
        #expect(recorder.created.count == 1)

        // Second request with identical instructions must never reuse the consumed session.
        let second = cache.takeOrCreateWithStatus(instructions: built.instructions)
        #expect(!second.reused)
        #expect(second.session != first.session)
        #expect(second.session.instructions == built.instructions)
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

        let mismatched = cache.takeOrCreateWithStatus(instructions: directInstructions)
        #expect(!mismatched.reused)
        #expect(mismatched.session != prepared)
        #expect(mismatched.session.instructions == directInstructions)
        #expect(recorder.created.count == 2)

        // The stale prepared session was dropped on mismatch, so a later warm request also gets a fresh one.
        let laterWarm = cache.takeOrCreateWithStatus(instructions: warmInstructions)
        #expect(!laterWarm.reused)
        #expect(laterWarm.session != prepared)
        #expect(laterWarm.session.instructions == warmInstructions)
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
        let acquired = cache.takeOrCreateWithStatus(instructions: instructions)
        #expect(!acquired.reused)
        #expect(acquired.session.id == 1)
        #expect(acquired.session.instructions == instructions)
        #expect(recorder.prewarmed.isEmpty)
    }

    @Test func prewarmIsThrottledToAtMostOncePerTwentySecondsForSameInstructions() {
        let recorder = SessionRecorder()
        let origin = ContinuousClock.now
        var current = origin
        var cache = DecisionSessionCache<FakeSession>(
            now: { current },
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let initialWarmed = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(initialWarmed == .fired)
        #expect(recorder.prewarmed.count == 1)

        // Immediate repeat and repeats inside the 20 s window for the same instructions are throttled.
        let repeatImmediate = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(repeatImmediate == .skippedThrottled)
        current = origin.advanced(by: .seconds(10))
        let repeatAtTen = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(repeatAtTen == .skippedThrottled)
        current = origin.advanced(by: .milliseconds(19_999))
        let repeatBeforeBoundary = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(repeatBeforeBoundary == .skippedThrottled)
        #expect(recorder.prewarmed.count == 1)
        #expect(recorder.created.count == 1)

        // Consuming the prepared session clears the waiting entry, so the next prewarm fires right away
        // for back-to-back turns even inside the 20 s interval.
        let consumed = cache.takeOrCreateWithStatus(instructions: DecisionPrompt.instructions(for: .warm))
        #expect(consumed.reused)
        #expect(consumed.session.id == 1)
        let repeatAfterConsume = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(repeatAfterConsume == .fired)
        #expect(recorder.prewarmed.count == 2)
        #expect(recorder.created.count == 2)

        // While the freshly prepared session is still waiting, repeats inside 20 s are throttled again.
        let repeatWhileFreshWaiting = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(repeatWhileFreshWaiting == .skippedThrottled)
        #expect(recorder.prewarmed.count == 2)

        // At 20 s after the second prewarm (t = 39.999 s), prewarm refreshes the waiting prepared session.
        current = origin.advanced(by: .milliseconds(39_999))
        let warmedAtTwenty = cache.prewarmWithOutcome(personality: .warm, tools: tools)
        #expect(warmedAtTwenty == .fired)
        #expect(recorder.prewarmed.count == 3)
        #expect(recorder.created.count == 3)

        let next = cache.takeOrCreateWithStatus(instructions: DecisionPrompt.instructions(for: .warm))
        #expect(next.reused)
        #expect(next.session.id == 3)
    }

    @Test func changingInstructionsWithinThrottleWindowRewarmsImmediatelyAndReplacesPreparedSession() {
        let recorder = SessionRecorder()
        let origin = ContinuousClock.now
        var current = origin
        var cache = DecisionSessionCache<FakeSession>(
            now: { current },
            isAvailable: { true },
            makeSession: recorder.make,
            prewarmSession: recorder.prewarm
        )

        let warmInstructions = DecisionPrompt.instructions(for: .warm)
        let directInstructions = DecisionPrompt.instructions(for: .direct)

        #expect(cache.prewarmWithOutcome(personality: .warm, tools: tools) == .fired)
        #expect(recorder.created.count == 1)
        #expect(recorder.prewarmed.count == 1)

        // Same instructions inside 20 s stay throttled.
        current = origin.advanced(by: .seconds(5))
        #expect(cache.prewarmWithOutcome(personality: .warm, tools: tools) == .skippedThrottled)
        #expect(recorder.created.count == 1)

        // Different instructions inside 20 s re-warm immediately and replace the stale prepared session.
        #expect(cache.prewarmWithOutcome(personality: .direct, tools: tools) == .fired)
        #expect(recorder.created.count == 2)
        #expect(recorder.prewarmed.count == 2)
        #expect(recorder.created[1].instructions == directInstructions)

        // Repeating the new instructions within 20 s of the re-warm is throttled.
        current = origin.advanced(by: .seconds(15))
        #expect(cache.prewarmWithOutcome(personality: .direct, tools: tools) == .skippedThrottled)
        #expect(recorder.created.count == 2)

        // The new prepared session is reused for the new personality.
        let acquiredDirect = cache.takeOrCreateWithStatus(instructions: directInstructions)
        #expect(acquiredDirect.reused)
        #expect(acquiredDirect.session.id == 2)

        // Verify the old prepared session is truly replaced (never reused for the previous personality).
        current = origin.advanced(by: .seconds(16))
        #expect(cache.prewarmWithOutcome(personality: .warm, tools: tools) == .fired)
        current = origin.advanced(by: .seconds(17))
        #expect(cache.prewarmWithOutcome(personality: .calm, tools: tools) == .fired)
        let staleWarm = cache.takeOrCreateWithStatus(instructions: warmInstructions)
        #expect(!staleWarm.reused)
        #expect(staleWarm.session.instructions == warmInstructions)

        // 20 s after the `.calm` re-warm (at t = 37 s), repeating `.calm` fires again.
        current = origin.advanced(by: .seconds(37))
        #expect(cache.prewarmWithOutcome(personality: .calm, tools: tools) == .fired)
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

        let afterUnavailable = cache.takeOrCreateWithStatus(instructions: DecisionPrompt.instructions(for: .warm))
        #expect(!afterUnavailable.reused)
        #expect(afterUnavailable.session.id == 2)
    }

    @Test func assistantDecidingReportsOnDeviceModelUsageViaProtocol() {
        struct StubDecider: AssistantDeciding {
            func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                        now: Date) async throws -> DecisionResult {
                .init(decision: .unknown("stub"), source: .rules(reason: "stub"))
            }
        }
        let stub: any AssistantDeciding = StubDecider()
        let model: any AssistantDeciding = ModelDecider(generate: { _, _, _ in
            .init(kind: "unknown", reply: "stub", steps: [])
        })
        #expect(!stub.usesOnDeviceModel)
        #expect(model.usesOnDeviceModel)
    }
}
