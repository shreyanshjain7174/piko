import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private actor TalkProbe {
    var prompts: [(instructions: String, prompt: String)] = []
    func record(_ instructions: String, _ prompt: String) { prompts.append((instructions, prompt)) }
}

/// The model, not a list of words, says whether someone wants something done or is talking.
@Suite struct TalkTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let tools = [
        ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
        ToolDescriptor(name: ToolName.timer, summary: "Start a countdown timer", risk: .external),
    ]
    private let talking: ModelDecider.Generate = { _, _, _ in .init(kind: "talk", reply: "", steps: []) }
    private let scheduling: ModelDecider.Generate = { _, _, _ in
        .init(kind: "ask", reply: "What time would you like me to schedule?", steps: [])
    }

    @Test(arguments: ["Hey, Biko", "Okay, I will try.", "I didn't say anything.", "What can you do for me?",
                      "Can you help me plan my weekend?", "How are you?", "I had a rough day"])
    func talkIsAnsweredAsTalk(said: String) async throws {
        let result = try await ModelDecider(generate: talking, talk: { _, _ in " Hi! I'm here. " })
            .decide(said, tools: tools, now: now)
        #expect(result == .init(decision: .answer("Hi! I'm here."), source: .model))
    }

    /// No command word starts these, so Piko reads them back first, even the ones that stay inside Piko.
    @Test(arguments: [
        ("Let Priya know I'm running late", ToolName.message, "Priya: I'm running late"),
        ("I need ten minutes on the clock for the pasta", ToolName.timer, "ten minutes for the pasta"),
        ("What's Riya's phone number?", ToolName.contact, "Riya"),
        ("The wifi password is on the fridge, keep that for later", ToolName.note, "The wifi password is on the fridge"),
    ])
    func aRequestInAnyWordsIsActedOnAfterAReadBack(said: String, tool: String, text: String) async throws {
        let decider = ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [.init(tool: tool, text: text, when: nil)])
        }, talk: { _, _ in "Say: do that." })
        let result = try await decider.decide(said, tools: DecisionBenchmark.descriptors, now: now)
        guard case .act(let calls) = result.decision else { Issue.record("not acted on: \(result)"); return }
        #expect(calls.map(\.tool) == [tool])
        #expect(calls.map(\.text) == [text])
        #expect(result.requiresExplicitConfirmation)
    }

    @Test(arguments: [("Ugh, what a week", false), ("You parked my car.", false), ("On level 3 of the mall.", true)])
    func whatPikoSaysAboutThemComesFromWhatItWasTold(reply: String, isKnown: Bool) async throws {
        let result = try await ModelDecider(generate: { _, _, _ in .init(kind: "recall", reply: reply, steps: []) },
                                            talk: { _, _ in "Hi." })
            .decide("Where did I park my car?",
                    context: .init(recent: [.init(user: "I left the car on level 3 at the mall", reply: "Got it.")]),
                    tools: tools, now: now)
        #expect(result.decision == (isKnown ? .answer(reply) : .unknown("I don't know that yet.")))
    }

    @Test(arguments: [
        (ToolName.timer, ["length": "ten minutes", "label": "for the pasta"], "ten minutes for the pasta"),
        (ToolName.timer, ["length": "five minutes", "label": "Count down five minutes"], "five minutes"),
        (ToolName.message, ["to": "Sam", "message": "are you coming?"], "Sam: are you coming?"),
        (ToolName.message, ["to": "Sam", "message": " "], "What should it say?"),
        (ToolName.mail, ["to": "Alex", "subject": "lunch", "message": "Still on?"], "Alex about lunch: Still on?"),
        (ToolName.maps, ["destination": "the airport"], "directions to the airport"),
        (ToolName.maps, ["search": "coffee"], "coffee"),
    ])
    func blanksBecomeAStepOrAQuestion(tool: String, said: [String: String], expected: String) {
        let draft = ActionForm.form(for: tool).draft(tool: tool, said: said)
        #expect((draft.steps.first?.text ?? draft.reply) == expected)
    }

    @Test(arguments: [("Don't let me forget to pay the rent on Friday", [ToolName.reminder]),
                      ("Put pay the rent on my calendar on Friday and remind me to pay the rent", [ToolName.reminder, ToolName.calendar])])
    func oneThingSaidOnceIsNotFiledTwice(said: String, tools: [String]) async throws {
        let result = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [ToolName.reminder, ToolName.calendar].map {
                .init(tool: $0, text: "pay the rent", when: "Friday")
            })
        }).decide(said, tools: DecisionBenchmark.descriptors, now: now)
        guard case .act(let calls) = result.decision else { Issue.record("not acted on: \(result)"); return }
        #expect(calls.map(\.tool) == tools)
    }

    @Test func aTimeSaidAsInHalfAnHourIsKept() async throws {
        let result = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [.init(tool: ToolName.checkIn, text: "Check the oven", when: "in half an hour")])
        }).decide("Give me a shout in half an hour so I can check the oven", tools: DecisionBenchmark.descriptors, now: now)
        guard case .act(let calls) = result.decision else { Issue.record("not acted on: \(result)"); return }
        #expect(calls.first?.when == now.addingTimeInterval(1_800))
    }

    @Test func wordsTheyDidNotSayNeverReachAMessage() async throws {
        let result = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [.init(tool: ToolName.message, text: "Priya: I'm sorry, traffic", when: nil)])
        }, talk: { _, _ in "Hi." }).decide("Let Priya know I'm running late", tools: DecisionBenchmark.descriptors, now: now)
        if case .act = result.decision { Issue.record("invented message: \(result)") }
    }

    @Test(arguments: ["schedule lunch with Sam", "Hey Piko, schedule lunch with Sam",
                      "Where did I go?", "What's on my calendar today?"])
    func tasksAndQuestionsAboutTheUserKeepTheCheckedPath(said: String) async throws {
        let result = try await ModelDecider(generate: scheduling, talk: { _, _ in "Made up." })
            .decide(said, tools: tools, now: now)
        #expect(result.decision == .ask("What time would you like me to schedule?"))
    }

    @Test func anAnswerToPikosQuestionIsNotTalk() async throws {
        let pending = PendingClarification(originalRequest: "schedule lunch with Sam", question: "What time?")
        let result = try await ModelDecider(generate: scheduling, talk: { _, _ in "Made up." })
            .decide("schedule lunch with Sam\nwhenever", context: .init(pendingClarification: pending),
                    tools: tools, now: now)
        #expect(result.decision == .ask("What time would you like me to schedule?"))
    }

    @Test func talkKnowsWhatPikoCanDoAndWhatWasJustSaid() async throws {
        let probe = TalkProbe()
        _ = try await ModelDecider(generate: talking, talk: {
            await probe.record($0, $1)
            return "Lots."
        }).decide("What can you do for me?",
                  context: .init(recent: [.init(user: "Hi there", reply: "Hello!")]), tools: tools, now: now)
        let sent = try #require(await probe.prompts.first)
        #expect(sent.instructions.contains("Start a countdown timer"))
        #expect(sent.prompt.contains("Hi there"))
        #expect(sent.prompt.contains(now.formatted(date: .complete, time: .shortened)))
        #expect(sent.prompt.contains("What can you do for me?"))
    }

    @Test func aLongReplyEndsAtASentence() async throws {
        let long = String(repeating: "This is one sentence. ", count: 30)
        let result = try await ModelDecider(generate: talking, talk: { _, _ in long })
            .decide("Tell me a story", tools: tools, now: now)
        guard case .answer(let reply) = result.decision else { Issue.record("expected an answer"); return }
        #expect(reply.count <= 300)
        #expect(reply.hasSuffix("sentence."))
    }

    @Test func anActionThatCannotBeMadeOfTheirWordsBecomesTalk() async throws {
        let result = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [.init(tool: ToolName.calendar, text: "Hiking trip", when: nil)])
        }, talk: { _, _ in "What do you feel like doing?" })
            .decide("Can you help me plan my weekend?", tools: tools, now: now)
        #expect(result == .init(decision: .answer("What do you feel like doing?"), source: .model))
    }

    /// The model answers in plain words, so only names Piko knows may come through.
    @Test(arguments: [
        ("timer.set", [ToolName.timer]), ("talk.", ["talk"]), ("\"calendar.create\", timer.set\n", [ToolName.calendar, ToolName.timer]),
        ("timer.set, Sam", [ToolName.timer]), ("message.compose", []), ("I can't help with that.", []), ("", []),
    ])
    func onlyKnownNamesCount(answer: String, needs: [String]) {
        #expect(DecisionPrompt.needs(in: answer, offered: tools) == needs)
    }

    @Test func failuresNeverMentionTheEngine() async throws {
        let failing = ModelDecider(generate: talking,
                                   talk: { _, _ in throw PikoError.brainUnavailable("modelNotReady") })
        for said in ["How are you?", "Where did I go?"] {
            let result = try await failing.decide(said, tools: tools, now: now)
            guard case .unknown(let reply) = result.decision else { Issue.record("expected unknown"); continue }
            #expect(!reply.lowercased().contains("model"))
            #expect(!reply.lowercased().contains("device"))
        }
    }
}
