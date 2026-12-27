import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private actor TalkProbe {
    var prompts: [(instructions: String, prompt: String)] = []
    func record(_ instructions: String, _ prompt: String) { prompts.append((instructions, prompt)) }
}

/// Talking to Piko is not a task, so it never goes through the form built for tasks.
@Suite struct TalkTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let tools = [
        ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
        ToolDescriptor(name: ToolName.timer, summary: "Start a countdown timer", risk: .external),
    ]
    private let scheduling: ModelDecider.Generate = { _, _, _ in
        .init(kind: "ask", reply: "What time would you like me to schedule?", steps: [])
    }

    @Test(arguments: ["Hey, Biko", "Okay, I will try.", "I didn't say anything.", "What can you do for me?",
                      "Can you help me plan my weekend?", "How are you?", "I had a rough day"])
    func talkIsAnsweredAsTalk(said: String) async throws {
        let result = try await ModelDecider(generate: scheduling, talk: { _, _ in " Hi! I'm here. " })
            .decide(said, tools: tools, now: now)
        #expect(result == .init(decision: .answer("Hi! I'm here."), source: .model))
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
        _ = try await ModelDecider(generate: scheduling, talk: {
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
        let result = try await ModelDecider(generate: scheduling, talk: { _, _ in long })
            .decide("Tell me a story", tools: tools, now: now)
        guard case .answer(let reply) = result.decision else { Issue.record("expected an answer"); return }
        #expect(reply.count <= 300)
        #expect(reply.hasSuffix("sentence."))
    }

    @Test func failuresNeverMentionTheEngine() async throws {
        let failing = ModelDecider(generate: { _, _, _ in .init(kind: "mystery", reply: "", steps: []) },
                                   talk: { _, _ in throw PikoError.brainUnavailable("modelNotReady") })
        for said in ["How are you?", "Where did I go?"] {
            let result = try await failing.decide(said, tools: tools, now: now)
            guard case .unknown(let reply) = result.decision else { Issue.record("expected unknown"); continue }
            #expect(!reply.lowercased().contains("model"))
            #expect(!reply.lowercased().contains("device"))
        }
    }
}
