import Foundation
import PikoBrain
import PikoKit
import Testing
@testable import Piko

#if DEBUG && targetEnvironment(simulator)
private struct AnswerDecider: AssistantDeciding {
    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        .init(decision: .answer("Here is a fun fact."), source: .model)
    }
}

private actor HandoffGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var hasArrived = false
    func pause() async {
        hasArrived = true
        observer?.resume()
        observer = nil
        await withCheckedContinuation { waiting = $0 }
    }
    func arrived() async {
        if hasArrived { return }
        await withCheckedContinuation { observer = $0 }
    }
    func release() { waiting?.resume(); waiting = nil }
}

private struct HeldDecider: AssistantDeciding {
    let gate: HandoffGate
    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        await gate.pause()
        return .init(decision: .answer("Late reply"), source: .model)
    }
}

@Suite("Turns decided off screen and queued asks", .serialized)
@MainActor
struct OffScreenTurnTests {
    private func fixturePath() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    }

    private func clean(_ path: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path.path + suffix)
        }
    }

    @Test func aBackgroundTurnIsDecidedInProcessAndMarkedSoHomeNeverRunsItAgain() async throws {
        let path = fixturePath()
        defer { clean(path) }
        let app = try AppComposition.isolatedForTests(historyPath: path, decider: AnswerDecider())
        let result = CaptureResult(raw: "tell me a fun fact", shipped: "Tell me a fun fact.")
        await app.memory.record(result)
        #expect(app.resultPickup.shouldDecide(result))

        let reply = await app.decideOffScreen(result)

        #expect(reply == "Here is a fun fact.")
        #expect(app.resultPickup.isHandled(result.id))
        #expect(!app.resultPickup.shouldDecide(result))
    }

    @Test func homeAcceptsAQueuedAskOnlyWhenItCanTakeIt() async throws {
        let gate = HandoffGate()
        let path = fixturePath()
        defer { clean(path) }
        let app = try AppComposition.isolatedForTests(historyPath: path, decider: HeldDecider(gate: gate))
        let model = HomeViewModel(app: app)
        model.setQuietMode(false)
        model.setCompanionActive(true)
        defer { model.setCompanionActive(false) }

        var firstAccepted = false
        let first = Task { await model.submitTypedRequest("Tell me something", accepted: { firstAccepted = true }) }
        await gate.arrived()
        #expect(firstAccepted, "accepted runs before the turn's work, not after it")

        // Home is thinking: a queued ask is refused, and must not be told it was taken.
        var secondAccepted = false
        let taken = await model.submitTypedRequest("Set a ten minute timer", accepted: { secondAccepted = true })
        #expect(!taken)
        #expect(!secondAccepted)

        await gate.release()
        _ = await first.value
        #expect(model.canSubmitRequest, "Home is free again, so the queued ask can be retried")
    }
}
#endif
