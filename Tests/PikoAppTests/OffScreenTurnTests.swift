import Foundation
import PikoBrain
import PikoKit
import Testing
@testable import Piko

#if DEBUG && targetEnvironment(simulator)
@Suite("Turns decided off screen and queued asks", .serialized)
@MainActor
struct OffScreenTurnTests {
    @Test func aBackgroundTurnIsDecidedInProcessAndMarkedSoHomeNeverRunsItAgain() async throws {
        let (path, app, _) = try makeTestApp(ScriptedDecider(answer: "Here is a fun fact."))
        defer { removeDatabase(path) }
        let result = CaptureResult(raw: "tell me a fun fact", shipped: "Tell me a fun fact.")
        await app.memory.record(result)
        #expect(app.resultPickup.shouldDecide(result))

        let reply = await app.decideOffScreen(result)

        #expect(reply == "Here is a fun fact.")
        #expect(app.resultPickup.isHandled(result.id))
        #expect(!app.resultPickup.shouldDecide(result))
    }

    @Test func homeAcceptsAQueuedAskOnlyWhenItCanTakeIt() async throws {
        let gate = Gate()
        let (path, _, model) = try makeTestApp(ScriptedDecider(heldBy: gate))
        defer { removeDatabase(path) }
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
