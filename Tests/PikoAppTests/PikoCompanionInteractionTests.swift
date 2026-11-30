import Foundation
import PikoBrain
import PikoKit
import Testing
@testable import Piko

#if targetEnvironment(simulator)
private struct NoteDecider: AssistantDeciding {
    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                now: Date) async throws -> DecisionResult {
        .init(decision: .act([ToolCall(tool: ToolName.note, text: request)]),
              source: .rules(reason: "Companion fixture"))
    }
}
#endif

/// Hands out a pat's wait and ends it only when the test releases it.
@MainActor
private final class PatGate {
    private var waiters: [CheckedContinuation<Void, Never>?] = []
    private var closed = false

    nonisolated func wait() async {
        await enqueue()
    }

    private func enqueue() async {
        guard !closed else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitForWaiters(_ count: Int) async throws {
        for _ in 0..<1_000 where waiters.count < count {
            await Task.yield()
        }
        if waiters.count < count {
            releaseAll()
        }
        try #require(waiters.count >= count)
    }

    func release(_ index: Int) {
        waiters[index]?.resume()
        waiters[index] = nil
    }

    func releaseAll() {
        closed = true
        for index in waiters.indices {
            waiters[index]?.resume()
            waiters[index] = nil
        }
    }
}

@Suite("Native companion interactions", .serialized)
@MainActor
struct PikoCompanionInteractionTests {
    private func makePat(reduceMotion: Bool = false, onPat: @escaping @MainActor () -> Void = {}) -> PikoPatState {
        let pat = PikoPatState()
        pat.configure(activity: .idle, isActive: true, reduceMotion: reduceMotion, onPat: onPat)
        return pat
    }

    @Test("An idle pat gives brief accessibility feedback, including with Reduce Motion",
          arguments: [false, true])
    func patFeedback(reduceMotion: Bool) async throws {
        var pats = 0
        let pat = makePat(reduceMotion: reduceMotion) { pats += 1 }
        defer { pat.shutdown() }
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(pat.mood(blinking: false) == .rest)
        #expect(pat.pat())
        #expect(pats == 1)
        #expect(pat.accessibilityValue == "Enjoying a pat")
        #expect(pat.mood(blinking: true) == .done)
        let clock = ContinuousClock()
        let start = clock.now
        // Generous: only the lower bound below is about timing; a slow simulator just waits longer.
        for _ in 0..<100 where pat.accessibilityValue != "Quietly here" {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(pat.mood(blinking: false) == .rest)
        #expect(clock.now - start >= .milliseconds(1_300))
    }

    @Test("Reduce Motion holds Piko still; otherwise Piko breathes and blinks while active")
    func reduceMotionIsStatic() {
        let moving = makePat()
        defer { moving.shutdown() }
        #expect(moving.isAnimating)
        #expect(moving.mood(blinking: true) == .blink)
        let still = makePat(reduceMotion: true)
        defer { still.shutdown() }
        #expect(!still.isAnimating)
        #expect(still.mood(blinking: true) == .rest)
    }

    @Test("Listening, thinking, speech and completion retain priority over a pat",
          arguments: [PikoPetActivity.listening, .thinking, .speaking, .happy])
    func busyStatesKeepPriority(_ activity: PikoPetActivity) async throws {
        let pat = makePat()
        defer { pat.shutdown() }
        pat.configure(activity: activity, isActive: true, reduceMotion: false, onPat: {})
        let status = pat.accessibilityValue
        let mood = pat.mood(blinking: false)
        #expect(pat.pat())
        #expect(pat.accessibilityValue == status)
        #expect(pat.mood(blinking: false) == mood)
        #expect(mood == PikoMood.home(activity))
    }

    @Test("Going off screen pauses Piko, clears a pat and ignores pats until Home is back")
    func visibilityAndTeardown() async throws {
        var pats = 0
        let pat = makePat { pats += 1 }
        #expect(pat.isAnimating)
        #expect(pat.pat())
        #expect(pat.accessibilityValue == "Enjoying a pat")
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: { pats += 1 })
        #expect(pat.accessibilityValue == "Enjoying a pat")
        pat.configure(activity: .idle, isActive: false, reduceMotion: false, onPat: { pats += 1 })
        #expect(!pat.isAnimating, "the timeline pauses while inactive")
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(!pat.pat(), "VoiceOver's default action fails while inactive")
        #expect(pats == 1)
        #expect(pat.accessibilityValue == "Quietly here")
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: { pats += 1 })
        #expect(pat.isAnimating)
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(pat.pat())
        #expect(pats == 2)
        pat.shutdown()
        #expect(!pat.isAnimating)
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(!pat.pat())
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: { pats += 1 })
        #expect(!pat.pat(), "a shut-down face stays shut down")
        #expect(pats == 2)
    }

    @Test("A pat cleared by leaving Home cannot end a later pat early")
    func clearedPatTimerIsCancelled() async throws {
        // Each pat's wait ends only when the test says so: no wall-clock margins.
        let gate = PatGate()
        let pat = PikoPatState(sleep: { _ in await gate.wait() })
        defer {
            gate.releaseAll()
            pat.shutdown()
        }
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.pat())
        let first = try #require(pat.resetTask)
        try await gate.waitForWaiters(1)
        pat.configure(activity: .idle, isActive: false, reduceMotion: false, onPat: {})
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(pat.pat())
        let second = try #require(pat.resetTask)
        try await gate.waitForWaiters(2)

        gate.release(0)
        await first.value
        #expect(pat.accessibilityValue == "Enjoying a pat", "the cleared pat's wait ending changes nothing")

        gate.release(1)
        await second.value
        #expect(pat.accessibilityValue == "Quietly here")
    }

    @Test("A newer pat restarts the wait; the older wait ending changes nothing")
    func repeatPatRestartsTheWait() async throws {
        let gate = PatGate()
        let pat = PikoPatState(sleep: { _ in await gate.wait() })
        defer {
            gate.releaseAll()
            pat.shutdown()
        }
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.pat())
        let first = try #require(pat.resetTask)
        try await gate.waitForWaiters(1)
        #expect(pat.pat())
        let second = try #require(pat.resetTask)
        try await gate.waitForWaiters(2)
        gate.release(0)
        await first.value
        #expect(pat.accessibilityValue == "Enjoying a pat")
        gate.release(1)
        await second.value
        #expect(pat.accessibilityValue == "Quietly here")
    }

    @Test("While inactive Piko's button is disabled, so VoiceOver's double-tap fails")
    func inactiveFaceIsNotPattable() async throws {
        let pat = makePat()
        defer { pat.shutdown() }
        #expect(pat.canPat)
        pat.configure(activity: .idle, isActive: false, reduceMotion: false, onPat: {})
        #expect(!pat.canPat)
        #expect(!pat.pat())
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.canPat)
        pat.shutdown()
        #expect(!pat.canPat)
    }

    #if targetEnvironment(simulator)
    @Test("Enabling Quiet stops an active celebration without hiding the real outcome")
    func quietStopsCelebration() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let app = try AppComposition.isolatedForTests(historyPath: path, decider: NoteDecider())
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path.path + suffix)
            }
            try? FileManager.default.removeItem(at: path.appendingPathExtension("suggestions"))
        }
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: PikoCompanionStore.preferencesKey)
        let model = HomeViewModel(app: app)
        model.celebrationDuration = nil // Keep the flag until Quiet explicitly cancels it.
        defer {
            model.setCompanionActive(false)
            if let stored {
                defaults.set(stored, forKey: PikoCompanionStore.preferencesKey)
            } else {
                defaults.removeObject(forKey: PikoCompanionStore.preferencesKey)
            }
        }
        model.setQuietMode(false)
        model.resetCompanionLearning()
        model.setCompanionActive(true)
        let marker = "companion interaction \(UUID().uuidString)"
        #expect(await model.submitTypedRequest("Make a note \(marker)"))
        #expect(model.isCelebrating)
        let outcome = model.assistant
        #expect(!model.isExecutingTools)
        #expect(model.phase != .capturing)
        try await Task.sleep(for: .milliseconds(150))
        model.refresh()
        #expect(model.assistant == outcome)
        #expect(model.phase != .capturing) // A typed success must not schedule delayed voice capture.
        model.setQuietMode(true)
        #expect(!model.isCelebrating)
        #expect(model.assistant == outcome)
        #expect(model.phase != .capturing)
        #expect(await app.memory.search(marker, limit: 5).contains { $0.raw == "Make a note \(marker)" })
    }
    #endif
}
