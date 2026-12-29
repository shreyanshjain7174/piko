import Foundation
import Testing
@testable import PikoVoice

struct NarrationTests {
    /// Says each sentence as one sample per letter, and fails from the sentence holding `failure`.
    private struct StubVoice: SentenceVoice {
        var failure: String?
        func samples(for sentence: String, speed: Float) async throws -> [Float] {
            if let failure, sentence.contains(failure) { throw CancellationError() }
            return Array(repeating: speed, count: sentence.filter(\.isLetter).count)
        }
    }

    @Test("Every sentence is said once, in order, and what one voice cannot say is handed on", arguments: [
        ("Done. I'll call mom.", nil, 9, [4, 10], nil),
        ("👍 Done.", nil, 9, [4], nil),
        ("Sure! That broke. It goes on.", "broke", 9, [4], "That broke. It goes on."),
        ("One. Three. Four.", nil, 2, [3, 5], nil),
    ] as [(String, String?, Int, [Int], String?)])
    func speaks(text: String, failure: String?, stopAfter: Int, played: [Int], unsaid: String?) async {
        var heard: [Int] = []
        let left = await Narration.speak(text, with: StubVoice(failure: failure), speed: 1) { sound in
            heard.append(sound.count)
            return heard.count < stopAfter
        }
        #expect(heard == played)
        #expect(left == unsaid)
    }

    @Test("A very long sentence is cut into pieces and loses no words")
    func longSentence() {
        let text = Array(repeating: "one two three four five,", count: 30).joined(separator: " ") + " done."
        let pieces = Narration.sentences(in: text)
        #expect(pieces.count > 3)
        #expect(pieces.allSatisfy { $0.count <= Narration.longest })
        #expect(pieces.joined(separator: " ") == text)
    }

    @Test("Numbers, times and money are said as words", arguments: [
        ("Your alarm is at 6:30.", "Your alarm is at six thirty."),
        ("It's 7:05\u{202F}PM.", "It's seven oh five P-M."),
        ("Lunch at 1:00 or 6 pm?", "Lunch at one o'clock or six P-M?"),
        ("On 12 March 2026", "On twelve March twenty twenty six"),
        ("The 3rd, 12th and 20th", "The third, twelfth and twentieth"),
        ("It costs $5, or $5.50, or ₹1,250.", "It costs five dollars, or five dollars and fifty cents, or one thousand two hundred fifty rupees."),
        ("About ₹3 lakh", "About three lakh rupees"),
        ("35% full", "thirty five percent full"),
        ("3.5 km away", "three point five kilometers away"),
        ("5-6 minutes", "five to six minutes"),
        ("1,00,000 people", "one hundred thousand people"),
        ("Call 98765 43210", "Call nine eight seven six five four three two one zero"),
        ("Riya & Sam", "Riya and Sam"),
        ("iPhone 17, room B12", "iPhone seventeen, room B12"),
    ])
    func numbers(written: String, said: String) {
        #expect(SpokenText.words(for: written) == said)
    }
}
