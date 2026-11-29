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
        for _ in 0..<30 where pat.accessibilityValue != "Quietly here" {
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
        let pat = PikoPatState(patLength: .milliseconds(600))
        defer { pat.shutdown() }
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.pat())
        try await Task.sleep(for: .milliseconds(300))
        pat.configure(activity: .idle, isActive: false, reduceMotion: false, onPat: {})
        pat.configure(activity: .idle, isActive: true, reduceMotion: false, onPat: {})
        #expect(pat.accessibilityValue == "Quietly here")
        #expect(pat.pat())
        // The first pat's timer would have fired at 600 ms; the second pat runs to about 900 ms.
        try await Task.sleep(for: .milliseconds(450))
        #expect(pat.accessibilityValue == "Enjoying a pat")
        for _ in 0..<20 where pat.accessibilityValue != "Quietly here" {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(pat.accessibilityValue == "Quietly here")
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
