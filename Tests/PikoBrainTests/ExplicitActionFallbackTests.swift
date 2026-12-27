import Foundation
import Testing
import PikoKit
@testable import PikoBrain

/// Deterministic parser fallback for explicit phone actions the on-device model misses, and the
/// pronoun-only guard for reminders and notes.
@Suite("Explicit action parser fallback")
struct ExplicitActionFallbackTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let tools = [
        ToolName.reminder, ToolName.calendar, ToolName.note, ToolName.journal, ToolName.checkIn,
        ToolName.shortcut, ToolName.message, ToolName.mail, ToolName.maps, ToolName.timer,
        ToolName.music, ToolName.contact,
    ].map { ToolDescriptor(name: $0, summary: $0, risk: .external) }

    private func decide(_ request: String, _ draft: ModelDecider.Draft,
                        tools: [ToolDescriptor]? = nil,
                        context: DecisionContext = .init()) async throws -> DecisionResult {
        try await ModelDecider(generate: { _, _, _ in draft }, fastPath: false)
            .decide(request, context: context, tools: tools ?? self.tools, now: now)
    }

    private func parserAct(_ result: DecisionResult, tool: String) throws -> ToolCall {
        guard case .act(let calls) = result.decision else {
            Issue.record("expected act \(tool), got \(result.decision)")
            throw CancellationError()
        }
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.tool == tool)
        #expect(result.source == .rules(reason: "Parser matched explicit \(tool) request"))
        return call
    }

    private func parsed(_ result: DecisionResult) -> Bool {
        guard case .rules(let reason) = result.source else { return false }
        return reason.hasPrefix("Parser matched")
    }

    // MARK: - The three failing iPhone prompts

    @Test func directionsBecomeMapsWhenModelReturnsUnknown() async throws {
        let result = try await decide("Directions to Bengaluru Airport",
                                      .init(kind: "unknown", reply: "I am not sure.", steps: []))
        let call = try parserAct(result, tool: ToolName.maps)
        #expect(call.text == "directions to Bengaluru Airport")
        let url = try #require(PhoneActionParser.mapsURL(from: call.text))
        #expect(url.absoluteString.contains("daddr=Bengaluru%20Airport"))
    }

    @Test func directionsQuestionStaysNotAnAction() async throws {
        let answer = try await decide("What are directions in Swift?",
                                      .init(kind: "answer", reply: "Swift has no directions.", steps: []))
        #expect(answer == .init(decision: .answer("Swift has no directions."), source: .model))
        let unknown = try await decide("Directions in Swift?", .init(kind: "unknown", reply: "No", steps: []))
        #expect(unknown == .init(decision: .unknown("I don't know that yet."), source: .model))
    }

    @Test func emailBecomesMailDraftWhenModelAsks() async throws {
        let result = try await decide("Email Alex about Friday lunch: Are we still on?",
                                      .init(kind: "ask", reply: "What should the email say?", steps: []))
        let call = try parserAct(result, tool: ToolName.mail)
        let draft = try #require(PhoneActionParser.mail(from: call.text))
        #expect(draft == .init(recipient: "Alex", subject: "Friday lunch", body: "Are we still on?"))
    }

    @Test func emailWithoutSubjectStillDrafts() async throws {
        let result = try await decide("Email Alex: running late",
                                      .init(kind: "answer", reply: "Okay.", steps: []))
        let call = try parserAct(result, tool: ToolName.mail)
        #expect(PhoneActionParser.mail(from: call.text) == .init(recipient: "Alex", subject: "", body: "running late"))
    }

    @Test func emailStatementIsNotAnEmailDraft() async throws {
        // "email " is also a legacy reminder lead, so the older rule route may still file a to-do;
        // the parser itself must never turn these into a mail draft.
        for request in ["Email is broken", "Email is broken: help me fix it", "email the report: today?"] {
            let result = try await decide(request,
                                          .init(kind: "answer", reply: "Try restarting Mail.", steps: []))
            #expect(!parsed(result), "\(request) became \(result)")
            if case .act(let calls) = result.decision {
                #expect(!calls.contains { $0.tool == ToolName.mail }, "\(request)")
            }
        }
    }

    @Test func pronounOnlyReminderAsksEvenWhenModelActs() async throws {
        for request in ["Remind me about it", "Remind me about that.", "Piko, remind me about the thing",
                        "remind me to this", "remind me about them", "Remind me about him", "remind me about her"] {
            let result = try await decide(request, .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.reminder, text: request, when: nil),
            ]))
            #expect(result.decision == .ask("What should I remind you about?"), "\(request)")
            guard case .rules = result.source else { Issue.record("pronoun ask labelled model"); continue }
        }
    }

    @Test func pronounOnlyReminderKeepsModelAskAndCoversGenerationFailure() async throws {
        let asked = try await decide("Remind me about it",
                                     .init(kind: "ask", reply: "What should I remind you about?", steps: []))
        #expect(asked == .init(decision: .ask("What should I remind you about?"), source: .model))

        let failed = try await ModelDecider(generate: { _, _, _ in
            throw PikoError.brainUnavailable("modelNotReady")
        }, fastPath: false).decide("Remind me about it", context: .init(), tools: tools, now: now)
        #expect(failed.decision == .ask("What should I remind you about?"))
    }

    @Test func pronounOnlyNoteAsks() async throws {
        for request in ["Make a note of it", "save a note about that", "Write it down", "jot down this"] {
            let result = try await decide(request, .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.note, text: "it", when: nil),
            ]))
            #expect(result.decision == .ask("What should I note down?"), "\(request)")
        }
    }

    @Test(arguments: ["Save a note Dr. Mehta said to cut down on salt", "Make a note lunch was Rs 4,218 at Toit",
                      "Save a note tea costs 4.50 now"])
    func aDotOrCommaInsideANoteDoesNotCutIt(request: String) async throws {
        let result = try await decide(request, .init(kind: "act", reply: "Saved", steps: []))
        guard case .act(let calls) = result.decision else { Issue.record("\(request) was not filed: \(result)"); return }
        #expect(calls.map(\.tool) == [ToolName.note])
        #expect(calls.map(\.text) == [request + "."])
    }

    @Test func realReminderStillActs() async throws {
        let result = try await decide("Remind me to call mum", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.reminder, text: "Call mum", when: nil),
        ]))
        guard case .act(let calls) = result.decision else { Issue.record("real reminder did not act"); return }
        #expect(calls.map(\.tool) == [ToolName.reminder])
        #expect(calls.map(\.text) == ["Call mum"])
        #expect(result.source == .model)
        let thing = try await decide("Remind me about the thing at work", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.reminder, text: "The thing at work", when: nil),
        ]))
        #expect(thing.source == .model)
    }

    // MARK: - The other strict patterns

    @Test func eachStrictPatternActsWhenModelAnswers() async throws {
        let cases: [(String, String, String)] = [
            ("Text Riya: I am running 10 minutes late", ToolName.message, "Riya: I am running 10 minutes late"),
            ("Message Sam: on my way", ToolName.message, "Sam: on my way"),
            ("Navigate to Cubbon Park", ToolName.maps, "directions to Cubbon Park"),
            ("Take me to MG Road", ToolName.maps, "directions to MG Road"),
            ("Set a 10 minute timer for pasta", ToolName.timer, "10 minute timer for pasta"),
            ("Set a 30 second timer", ToolName.timer, "30 second timer"),
            ("Play Deep Focus", ToolName.music, "Deep Focus"),
            ("Look up Riya in my contacts", ToolName.contact, "Riya"),
            ("Look up Riya in contacts", ToolName.contact, "Riya"),
            ("Run my Gym shortcut", ToolName.shortcut, "Gym"),
        ]
        for (request, tool, text) in cases {
            let result = try await decide(request, .init(kind: "answer", reply: "Done!", steps: []))
            let call = try parserAct(result, tool: tool)
            #expect(call.text == text, "\(request)")
        }
        let timer = try await decide("Set a 10 minute timer for pasta", .init(kind: "ask", reply: "How long?", steps: []))
        let timerCall = try parserAct(timer, tool: ToolName.timer)
        #expect(PhoneActionParser.timer(from: timerCall.text) == .init(durationSeconds: 600, label: "pasta"))
        let message = try await decide("Text Riya: I am running 10 minutes late",
                                       .init(kind: "unknown", reply: "No", steps: []))
        let messageCall = try parserAct(message, tool: ToolName.message)
        #expect(PhoneActionParser.message(from: messageCall.text)
                == .init(recipient: "Riya", body: "I am running 10 minutes late"))
    }

    @Test func looseOrQuestionPhrasingsAreNotParsed() async throws {
        for request in [
            "Text is hard to read", "Message me later?", "Play", "Play?", "Look up Riya",
            "Run my shortcut", "Set a timer", "How long is a 10 minute timer?",
            "Take me to", "Directions", "Email", "Is it fun to play chess?",
        ] {
            let result = try await decide(request, .init(kind: "answer", reply: "Sure.", steps: []))
            #expect(!parsed(result), "\(request) was parsed into an action: \(result.decision)")
        }
    }

    @Test func validModelActionIsKept() async throws {
        let result = try await decide("Directions to Bengaluru Airport", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.maps, text: "directions to Bengaluru Airport", when: nil),
        ]))
        #expect(result.source == .model)
    }

    // MARK: - Invalid model drafts (weaker on-device models)

    private static let invalidReason = "Invalid model decision"

    @Test func invalidDraftUsesTheUsersDestinationNeverTheInventedOne() async throws {
        let result = try await decide("Directions to Bengaluru Airport", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.maps, text: "directions to Paris", when: nil),
        ]))
        guard case .act(let calls) = result.decision else { Issue.record("expected parsed maps act"); return }
        #expect(calls.map(\.tool) == [ToolName.maps])
        #expect(calls.map(\.text) == ["directions to Bengaluru Airport"])
        #expect(!calls.contains { $0.text.contains("Paris") })
        #expect(result.source == .rules(reason: "Parser matched explicit maps.open request (\(Self.invalidReason))"))
    }

    @Test func invalidDraftPlusParseableRequestYieldsParserAct() async throws {
        let malformed: [ModelDecider.Draft] = [
            .init(kind: "act", reply: "Done.", steps: [.init(tool: ToolName.note, text: "x", when: nil)]),
            .init(kind: "mystery", reply: "", steps: []),
            .init(kind: "answer", reply: "  ", steps: []),
            .init(kind: "act", reply: "", steps: [.init(tool: "phone.wipe", text: "Riya", when: nil)]),
        ]
        let cases: [(String, String, String)] = [
            ("Text Riya: I am running 10 minutes late", ToolName.message, "Riya: I am running 10 minutes late"),
            ("Directions to Bengaluru Airport", ToolName.maps, "directions to Bengaluru Airport"),
            ("Play Deep Focus", ToolName.music, "Deep Focus"),
            ("Look up Riya in my contacts", ToolName.contact, "Riya"),
            ("Run my Gym shortcut", ToolName.shortcut, "Gym"),
            ("Email Alex about Friday lunch: Are we still on?", ToolName.mail,
             "Alex about Friday lunch: Are we still on?"),
            ("Set a 10 minute timer for pasta", ToolName.timer, "10 minute timer for pasta"),
        ]
        for draft in malformed {
            for (request, tool, text) in cases {
                let result = try await decide(request, draft)
                guard case .act(let calls) = result.decision else {
                    Issue.record("\(request) with \(draft.kind) stayed \(result.decision)"); continue
                }
                #expect(calls.map(\.tool) == [tool], "\(request)")
                #expect(calls.map(\.text) == [text], "\(request)")
                #expect(result.source == .rules(reason: "Parser matched explicit \(tool) request (\(Self.invalidReason))"))
            }
        }
    }

    @Test func invalidDraftPlusExplicitReminderYieldsRulesAct() async throws {
        let result = try await decide("Remind me to buy oat milk tomorrow at 9am",
                                      .init(kind: "act", reply: "", steps: [
                                          .init(tool: ToolName.reminder, text: "Buy oat milk at the Goa shop", when: nil),
                                      ]))
        guard case .act(let calls) = result.decision else { Issue.record("explicit reminder abandoned"); return }
        #expect(calls.map(\.tool) == [ToolName.reminder])
        #expect(calls.map(\.text) == ["Buy oat milk"])
        #expect(calls.first?.when != nil)
        guard case .rules(let reason) = result.source else { Issue.record("rule act labelled model"); return }
        #expect(reason.contains(Self.invalidReason))

        let note = try await decide("Save a note that the blue umbrella is in the car",
                                    .init(kind: "mystery", reply: "", steps: []))
        guard case .act(let noteCalls) = note.decision else { Issue.record("explicit note abandoned"); return }
        #expect(noteCalls.map(\.tool) == [ToolName.note])
    }

    @Test func invalidDraftPlusNonCommandStaysUnknown() async throws {
        for request in ["What is the capital of Australia?", "What are directions in Swift?", "tell me a joke"] {
            let result = try await decide(request, .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "Paris", when: nil),
            ]))
            guard case .unknown = result.decision else { Issue.record("\(request) acted"); continue }
            #expect(result.source == .rules(reason: Self.invalidReason), "\(request)")
        }
    }

    @Test func invalidDraftFallbackNeedsTheToolOffered() async throws {
        let notesOnly = [ToolDescriptor(name: ToolName.note, summary: "Save a note", risk: .local)]
        for request in ["Directions to Bengaluru Airport", "Remind me to buy oat milk"] {
            let result = try await decide(request, .init(kind: "mystery", reply: "", steps: []), tools: notesOnly)
            guard case .unknown = result.decision else { Issue.record("\(request) used an unoffered tool"); continue }
            #expect(result.source == .rules(reason: Self.invalidReason), "\(request)")
        }
    }

    @Test func invalidDraftWithPendingClarificationIsNotOverridden() async throws {
        let context = DecisionContext(pendingClarification: .init(
            originalRequest: "Play Deep Focus", question: "Which app should I use?"))
        let result = try await decide("Play Deep Focus", .init(kind: "mystery", reply: "", steps: []),
                                      context: context)
        #expect(result.source == .rules(reason: Self.invalidReason))
        guard case .unknown = result.decision else { Issue.record("pending clarification overridden"); return }
    }

    // MARK: - Review minors

    @Test func generationFailureWithPendingClarificationSkipsParserAndPronounGuard() async throws {
        let failing = ModelDecider(generate: { _, _, _ in throw PikoError.brainUnavailable("modelNotReady") })
        for request in ["Play Deep Focus", "Remind me about it"] {
            let context = DecisionContext(pendingClarification: .init(
                originalRequest: request, question: "Which one did you mean?"))
            let result = try await failing.decide(request, context: context, tools: tools, now: now)
            #expect(!parsed(result), "\(request)")
            #expect(result.decision != .ask("What should I remind you about?"), "\(request)")
        }
    }

    @Test func pronounWithDateOrFillerStillAsks() async throws {
        for request in ["Remind me about it tomorrow", "remind me about that later", "Remind me about it at 5pm please",
                        "Remind me about this on Friday", "Make a note of it tomorrow"] {
            let result = try await decide(request, .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.reminder, text: "It", when: "tomorrow"),
            ]))
            guard case .ask(let question) = result.decision else {
                Issue.record("\(request) did not ask: \(result.decision)"); continue
            }
            #expect(["What should I remind you about?", "What should I note down?"].contains(question), "\(request)")
        }
        let real = try await decide("Remind me about the dentist tomorrow", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.reminder, text: "The dentist", when: "tomorrow"),
        ]))
        #expect(real.source == .model)
    }

    @Test func pronounAskNeedsTheReminderOrNoteToolOffered() async throws {
        let calendarOnly = [ToolDescriptor(name: ToolName.calendar, summary: "Add an event", risk: .external)]
        let reminder = try await decide("Remind me about it", .init(kind: "answer", reply: "Sure.", steps: []),
                                        tools: calendarOnly)
        #expect(reminder.decision != .ask("What should I remind you about?"))
        let note = try await decide("Make a note of it", .init(kind: "answer", reply: "Sure.", steps: []),
                                    tools: calendarOnly)
        #expect(note.decision != .ask("What should I note down?"))
        let remindersOnly = [ToolDescriptor(name: ToolName.reminder, summary: "Create a reminder", risk: .external)]
        let offered = try await decide("Remind me about it", .init(kind: "answer", reply: "Sure.", steps: []),
                                       tools: remindersOnly)
        #expect(offered.decision == .ask("What should I remind you about?"))
    }

    @Test func onlyOfferedToolsAreUsed() async throws {
        let notesOnly = [ToolDescriptor(name: ToolName.note, summary: "Save a note", risk: .local)]
        let result = try await decide("Directions to Bengaluru Airport",
                                      .init(kind: "unknown", reply: "No", steps: []), tools: notesOnly)
        #expect(result == .init(decision: .unknown("I don't know that yet."), source: .model))
    }

    @Test func parserNeverProposesMemoryTools() async throws {
        let memoryOnly = [ToolDescriptor(name: "memory.fact.set", summary: "Remember", risk: .local)]
        let result = try await decide("Play Deep Focus", .init(kind: "answer", reply: "Okay.", steps: []),
                                      tools: memoryOnly)
        if case .act = result.decision { Issue.record("memory-only tool list produced an action") }
    }

    @Test func pendingClarificationIsNotOverridden() async throws {
        let context = DecisionContext(pendingClarification: .init(
            originalRequest: "Play Deep Focus", question: "Which app should I use?"))
        let result = try await decide("Play Deep Focus", .init(kind: "ask", reply: "Which album?", steps: []),
                                      context: context)
        #expect(result == .init(decision: .ask("Which album?"), source: .model))
    }

    // MARK: - Final review: conversational "play" and parser overrides

    @Test func conversationalPlayIsNotMusic() async throws {
        let failing = ModelDecider(generate: { _, _, _ in throw PikoError.brainUnavailable("modelNotReady") })
        for request in [
            "Play a game with me", "Play devil's advocate", "Play devil’s advocate", "Play outside",
            "play outside", "Play along", "Play pretend", "Play it cool", "Play nice", "Play fair",
            "Play dead", "Play hard to get", "Play a game", "Piko, play a game of chess with me",
            "Play nice with your sister", "Play along with me",
        ] {
            let answered = try await decide(request, .init(kind: "answer", reply: "Sure, let's play!", steps: []))
            #expect(!parsed(answered), "\(request) became \(answered.decision)")
            #expect(answered.decision == .answer("Sure, let's play!"), "\(request)")
            let failed = try await failing.decide(request, context: .init(), tools: tools, now: now)
            if case .act = failed.decision { Issue.record("\(request) acted after a generation failure") }
            let command = request.replacingOccurrences(of: "Piko, ", with: "")
            #expect(PhoneActionParser.music(from: command) == nil, "\(request)")
        }
        let focus = try await decide("Play Deep Focus", .init(kind: "answer", reply: "Okay.", steps: []))
        #expect(try parserAct(focus, tool: ToolName.music).text == "Deep Focus")
        #expect(PhoneActionParser.music(from: "Play Nice For What") == .play("Nice For What"))
    }

    @Test func parserOverrideOfModelReplyNeedsConfirmEvenWhenGranted() async throws {
        let granted = ToolGrants()
        #expect(granted.allows(ToolName.music) && granted.allows(ToolName.maps))
        let overrides: [(String, ModelDecider.Draft)] = [
            ("Play Deep Focus", .init(kind: "answer", reply: "Okay.", steps: [])),
            ("Play Deep Focus", .init(kind: "ask", reply: "Which album?", steps: [])),
            ("Directions to Bengaluru Airport", .init(kind: "answer", reply: "Head north.", steps: [])),
            ("Set a 10 minute timer for pasta", .init(kind: "ask", reply: "How long?", steps: [])),
        ]
        for (request, draft) in overrides {
            let result = try await decide(request, draft)
            guard case .act(let plan) = result.decision else { Issue.record("\(request) did not act"); continue }
            #expect(result.requiresExplicitConfirmation, "\(request) with \(draft.kind)")
            var talk = Conversation()
            let reply = await talk.begin(plan, context: nil, now: now,
                                         requiresExplicitConfirmation: result.requiresExplicitConfirmation,
                                         grants: granted)
            guard case .confirm = reply else { Issue.record("\(request) ran without asking: \(reply)"); continue }
            #expect(plan.allSatisfy { talk.requiresConfirmation($0) && !talk.isApproved($0) }, "\(request)")
        }
    }

    @Test func ruleRouteOverrideOfModelAnswerNeedsConfirm() async throws {
        let result = try await decide("I need to sleep", .init(kind: "answer", reply: "Get some rest!", steps: []))
        guard case .act(let plan) = result.decision else { Issue.record("rule route did not act"); return }
        #expect(result.requiresExplicitConfirmation)
        var talk = Conversation()
        let reply = await talk.begin(plan, context: nil, now: now,
                                     requiresExplicitConfirmation: result.requiresExplicitConfirmation,
                                     grants: ToolGrants())
        guard case .confirm = reply else { Issue.record("rule override ran without asking: \(reply)"); return }
    }

    @Test func overrideFilingOnlyALocalNoteStillSaves() async throws {
        let local = tools.map {
            ToolDescriptor(name: $0.name, summary: $0.summary,
                           risk: [ToolName.note, ToolName.journal].contains($0.name) ? .local : .external)
        }
        let result = try await decide("Make a note native fallback check",
                                      .init(kind: "answer", reply: "Noted!", steps: []), tools: local)
        guard case .act(let plan) = result.decision else { Issue.record("explicit note did not act"); return }
        #expect(plan.map(\.tool) == [ToolName.note])
        #expect(!result.requiresExplicitConfirmation)
        var talk = Conversation()
        #expect(await talk.begin(plan, context: nil, now: now, descriptors: local,
                                 requiresExplicitConfirmation: result.requiresExplicitConfirmation,
                                 grants: ToolGrants()) == .run("Saved."))
        let reminder = try await decide("I need to sleep", .init(kind: "answer", reply: "Rest!", steps: []),
                                        tools: local)
        #expect(reminder.requiresExplicitConfirmation)
    }

    @Test func parserAfterFailureOrInvalidDraftKeepsGrants() async throws {
        let timedOut = ModelDecider(generate: { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            return .init(kind: "answer", reply: "late", steps: [])
        }, deadline: .milliseconds(20), fastPath: false)
        let failing = ModelDecider(generate: { _, _, _ in
            throw PikoError.brainUnavailable("modelNotReady")
        }, fastPath: false)
        let invalid = ModelDecider(generate: { _, _, _ in .init(kind: "mystery", reply: "", steps: []) },
                                   fastPath: false)
        let unknown = ModelDecider(generate: { _, _, _ in .init(kind: "unknown", reply: "Not sure.", steps: []) },
                                   fastPath: false)
        for decider in [timedOut, failing, invalid, unknown] {
            let result = try await decider.decide("Play Deep Focus", context: .init(), tools: tools, now: now)
            guard case .act(let plan) = result.decision else { Issue.record("no parser act: \(result)"); continue }
            #expect(!result.requiresExplicitConfirmation)
            var talk = Conversation()
            let reply = await talk.begin(plan, context: nil, now: now,
                                         requiresExplicitConfirmation: result.requiresExplicitConfirmation,
                                         grants: ToolGrants())
            guard case .run = reply else { Issue.record("granted parser act asked: \(reply)"); continue }
        }
        let model = try await decide("Play Deep Focus", .init(kind: "act", reply: "", steps: [
            .init(tool: ToolName.music, text: "Deep Focus", when: nil),
        ]))
        #expect(model.source == .model && !model.requiresExplicitConfirmation)
    }

    @Test func generationFailureUsesParserForExplicitPhoneAction() async throws {
        let result = try await ModelDecider(generate: { _, _, _ in
            throw PikoError.brainUnavailable("modelNotReady")
        }, fastPath: false).decide("Directions to Bengaluru Airport", context: .init(), tools: tools, now: now)
        guard case .act(let calls) = result.decision else { Issue.record("expected maps act"); return }
        #expect(calls.map(\.tool) == [ToolName.maps])
        #expect(calls.map(\.text) == ["directions to Bengaluru Airport"])
        guard case .rules(let reason) = result.source else { Issue.record("fallback labelled model"); return }
        #expect(reason.hasPrefix("Parser matched explicit maps.open request"))
    }
}
