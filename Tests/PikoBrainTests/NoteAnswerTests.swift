import Foundation
import PikoKit
import Testing
@testable import PikoBrain

@Suite("Answering from notes")
struct NoteAnswerTests {
    private let notes = [
        CaptureResult(raw: "", shipped: "The car needs tyres"),
        CaptureResult(raw: "", shipped: "I parked the car on level 3"),
        CaptureResult(raw: "", shipped: "Where did I park the car?"),
    ]
    private func answer(from notes: [CaptureResult], pick: @escaping NoteAnswer.Pick) -> NoteAnswer {
        NoteAnswer(closest: { _, limit in Array(notes.prefix(limit)) }, pick: pick)
    }

    @Test("The chosen note is quoted word for word")
    func quotes() async throws {
        let answer = self.answer(from: notes) { _, texts in 
            texts.firstIndex(of: "I parked the car on level 3").map { .init(position: $0, isSure: true) }
        }
        let found = try #require(await answer.note(answering: "Where is the car"))
        #expect(found.note.id == notes[1].id)
        #expect(found.reply.hasPrefix("On "))
        #expect(found.reply.hasSuffix("you said: I parked the car on level 3"))
        #expect(NoteAnswer.Found(note: notes[1], isSure: false).reply.hasPrefix("I'm not sure, but on "))
    }

    @Test("No answer when none fits, the choice is out of range, or choosing fails", arguments: [nil, 7, -1, 99])
    func staysSilent(choice: Int?) async {
        let answer = self.answer(from: notes) { _, _ in
            if choice == 99 { throw GenerationTimeout() }
            return choice.map { .init(position: $0, isSure: true) }
        }
        #expect(await answer.note(answering: "Where is the car") == nil)
    }

    @Test("The question itself and earlier questions are never offered")
    func leavesOutQuestions() async {
        let answer = self.answer(from: [notes[1], notes[2]]) { _, _ in
            Issue.record("Nothing should be offered")
            return .init(position: 0, isSure: true)
        }
        #expect(await answer.note(answering: "Where is the car", asking: notes[1].id) == nil)
    }

    @Test("A question about nothing in particular is not matched", arguments: ["What now?", "What should I do next?"])
    func staysSilentWhenVague(question: String) async {
        let answer = self.answer(from: notes) { _, _ in .init(position: 0, isSure: true) }
        #expect(await answer.note(answering: question) == nil)
    }

    @Test("Tells questions from requests", arguments: [
        ("Where did I park", true), ("Hey Piko, what’s the wifi password?", true), ("Who’s got my drill", true),
        ("Can you remind me to call mom?", false), ("Remind me what to buy", false), ("Set a timer", false), ("How are you feeling?", false),
        ("Do you remember where I parked", true), ("What did I tell you about Riya", true), ("", false),
    ])
    func questions(text: String, expected: Bool) {
        #expect(NoteAnswer.isQuestion(text) == expected)
    }
}
