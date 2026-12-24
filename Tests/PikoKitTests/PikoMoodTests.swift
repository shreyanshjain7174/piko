import Foundation
import Testing
import PikoKit

@Suite("Piko's mood and colour")
struct PikoMoodTests {
    @Test("Waiting in the Island loops rest, rest, blink, rest", arguments: [SessionPhase.idle, .armed])
    func waitingLoops(phase: SessionPhase) {
        let moods = (0..<8).map { PikoMood.island(phase: phase, assistant: nil, beat: $0) }
        #expect(moods == [.rest, .rest, .blink, .rest, .rest, .rest, .blink, .rest])
        #expect(PikoMood.island(phase: phase, assistant: nil, beat: -2) == .blink)
        #expect(PikoMood.island(phase: phase, assistant: nil, beat: .max) == PikoMood.waitingLoop[Int.max % 4])
    }

    @Test("Reduce Motion holds the resting face in the Island: no blink on any beat",
          arguments: [SessionPhase.idle, .armed])
    func reduceMotionNeverBlinks(phase: SessionPhase) {
        for beat in -8..<16 {
            #expect(PikoMood.island(phase: phase, assistant: nil, beat: beat, reduceMotion: true) == .rest)
        }
        #expect(PikoMood.island(phase: phase, assistant: nil, beat: 2, reduceMotion: false) == .blink)
        #expect(PikoMood.island(phase: .capturing, assistant: nil, beat: 2, reduceMotion: true) == .listening)
        #expect(PikoMood.island(phase: phase, assistant: .done, beat: 2, reduceMotion: true) == .done)
    }

    @Test("Capturing listens and tidying thinks, on every beat")
    func sessionPhases() {
        for beat in 0..<6 {
            #expect(PikoMood.island(phase: .capturing, assistant: nil, beat: beat) == .listening)
            #expect(PikoMood.island(phase: .tidying, assistant: nil, beat: beat) == .thinking)
        }
    }

    @Test("An assistant turn's face wins over the session phase", arguments: SessionPhase.allCases)
    func assistantWins(phase: SessionPhase) {
        let expected: [AssistantIslandStatus.Kind: PikoMood] = [
            .thinking: .thinking, .done: .done, .needsConfirm: .listening, .failed: .thinking,
        ]
        for kind in AssistantIslandStatus.Kind.allCases {
            for beat in 0..<4 {
                #expect(PikoMood.island(phase: phase, assistant: kind, beat: beat) == expected[kind])
            }
        }
    }

    @Test("Home maps the pet's activity onto the face")
    func homeMapping() {
        #expect(PikoMood.home(.idle) == .rest)
        #expect(PikoMood.home(.idle, blinking: true) == .blink)
        #expect(PikoMood.home(.listening) == .listening)
        #expect(PikoMood.home(.thinking) == .thinking)
        #expect(PikoMood.home(.speaking) == .listening)
        #expect(PikoMood.home(.happy) == .done)
    }

    @Test("A pat shows done only while idle; busy states keep their face",
          arguments: [PikoPetActivity.listening, .thinking, .speaking, .happy])
    func patKeepsPriority(activity: PikoPetActivity) {
        #expect(PikoMood.home(.idle, patted: true) == .done)
        #expect(PikoMood.home(.idle, patted: true, blinking: true) == .done)
        #expect(PikoMood.home(activity, patted: true) == PikoMood.home(activity))
        #expect(PikoMood.home(activity, blinking: true) == PikoMood.home(activity))
    }

    @Test("Home blinks briefly every four seconds")
    func blinkRhythm() {
        #expect(PikoFaceRhythm.isBlinking(at: 0))
        #expect(PikoFaceRhythm.isBlinking(at: 4.1))
        #expect(!PikoFaceRhythm.isBlinking(at: 0.2))
        #expect(!PikoFaceRhythm.isBlinking(at: 3.9))
        let samples = stride(from: 0.0, to: 40, by: 0.05)
        let shut = samples.filter(PikoFaceRhythm.isBlinking).count
        #expect(shut > 0 && shut < samples.underestimatedCount / 10)
        #expect(!PikoFaceRhythm.isBlinking(at: .nan))
        #expect(!PikoFaceRhythm.isBlinking(at: .infinity))
    }

    @Test("Breathing stays within two percent")
    func breathRhythm() {
        let scales = stride(from: 0.0, to: 20, by: 0.1).map(PikoFaceRhythm.breathScale)
        #expect(scales.allSatisfy { $0 >= 0.98 - 1e-9 && $0 <= 1.02 + 1e-9 })
        #expect((scales.max() ?? 1) > 1.019)
        #expect((scales.min() ?? 1) < 0.981)
        #expect(PikoFaceRhythm.breathScale(at: .nan) == 1)
        #expect(PikoFaceRhythm.breathScale(at: 1e12) >= 0.98)
    }

    @Test("Tints have plain names and cloud blue comes first")
    func tintNames() {
        #expect(PikoTint.allCases == [.white, .babyPink, .butterYellow, .coolIndigo])
        #expect(PikoTint.allCases.map(\.displayName) == ["Cloud blue", "Baby pink", "Butter yellow", "Cool indigo"])
    }

    @Test("Shared state keeps the tint, and older state reads as white")
    func tintInSharedState() throws {
        let state = SessionState(phase: .armed, heartbeat: .now, skin: .hero, profile: .code, tint: .coolIndigo)
        let back = try JSONDecoder().decode(SessionState.self, from: JSONEncoder().encode(state))
        #expect(back == state)
        #expect(SessionState().tint == .white)

        let old = #"{"phase":"armed","heartbeat":0,"skin":"cool","profile":"note"}"#
        let decoded = try JSONDecoder().decode(SessionState.self, from: Data(old.utf8))
        #expect(decoded.tint == .white)
        #expect(decoded.skin == .cool)
        #expect(decoded.profile == .note)

        let unknown = #"{"phase":"armed","heartbeat":0,"skin":"cool","profile":"note","tint":"lime"}"#
        #expect(try JSONDecoder().decode(SessionState.self, from: Data(unknown.utf8)).tint == .white)
    }
}
