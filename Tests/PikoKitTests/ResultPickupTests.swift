import Foundation
import Testing
import PikoKit

@Suite("Which saved result Home may still decide")
struct ResultPickupTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func result(ageSeconds: TimeInterval) -> CaptureResult {
        CaptureResult(raw: "set a ten minute timer", shipped: "Set a ten minute timer.",
                      createdAt: now.addingTimeInterval(-ageSeconds))
    }

    @Test func aFreshUnhandledResultIsDecidedByHome() {
        #expect(ResultPickup().shouldDecide(result(ageSeconds: 5), now: now))
    }

    @Test func aTurnDecidedOffScreenIsNeverRunTwice() {
        var pickup = ResultPickup()
        let saved = result(ageSeconds: 5)
        pickup.markHandled(saved.id)
        #expect(pickup.isHandled(saved.id))
        #expect(!pickup.shouldDecide(saved, now: now))
        #expect(pickup.shouldDecide(result(ageSeconds: 5), now: now), "another turn is unaffected")
    }

    @Test func theWindowIsTheQueuedAskLifetime() {
        #expect(ResultPickup.maxAge == CaptureLaunchRequest.askLifetime)
    }

    @Test func aResultOlderThanTheWindowIsLeftAlone() {
        let pickup = ResultPickup()
        #expect(pickup.shouldDecide(result(ageSeconds: CaptureLaunchRequest.askLifetime), now: now))
        #expect(!pickup.shouldDecide(result(ageSeconds: CaptureLaunchRequest.askLifetime + 1), now: now))
        #expect(!pickup.shouldDecide(result(ageSeconds: 3 * 60 * 60), now: now), "hours later")
    }

    @Test func aResultStampedAfterNowStillCounts() {
        // A clock change must not hide a turn the user just spoke.
        #expect(ResultPickup().shouldDecide(result(ageSeconds: -30), now: now))
    }

    @Test func onlyRecentHandledTurnsAreKept() {
        var pickup = ResultPickup()
        let ids = (0..<(ResultPickup.capacity + 1)).map { _ in UUID() }
        for id in ids { pickup.markHandled(id) }
        pickup.markHandled(ids[ids.count - 1])   // marking again does not push anything out
        #expect(!pickup.isHandled(ids[0]))
        for id in ids.dropFirst() { #expect(pickup.isHandled(id)) }
    }
}
