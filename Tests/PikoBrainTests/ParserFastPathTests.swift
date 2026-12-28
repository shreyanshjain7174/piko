import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private actor GenerateCounter {
    private(set) var requests: [String] = []

    func record(_ prompt: String) {
        requests.append(prompt)
    }

    var count: Int { requests.count }
}

@Suite("Parser fast path")
struct ParserFastPathTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let tools = [
        ToolDescriptor(name: ToolName.reminder, summary: "Add a to-do to Apple Reminders", risk: .external),
        ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
        ToolDescriptor(name: ToolName.note, summary: "Save an idea or fact as a private note", risk: .local),
        ToolDescriptor(name: ToolName.journal, summary: "Save a feeling or reflection to the private journal",
                       risk: .local),
        ToolDescriptor(name: ToolName.checkIn, summary: "Schedule a gentle nudge from Piko at a time", risk: .local),
        ToolDescriptor(name: ToolName.shortcut, summary: "Run one of the user's Shortcuts by its name",
                       risk: .external),
        ToolDescriptor(name: ToolName.message, summary: "Open a prefilled text message draft for the user to send",
                       risk: .external),
        ToolDescriptor(name: ToolName.mail, summary: "Open a prefilled email draft for the user to send",
                       risk: .external),
        ToolDescriptor(name: ToolName.maps, summary: "Open Apple Maps for directions or a place search",
                       risk: .external),
        ToolDescriptor(name: ToolName.timer, summary: "Start a countdown timer on this iPhone", risk: .external),
        ToolDescriptor(name: ToolName.music, summary: "Play music from your library or control playback",
                       risk: .external),
        ToolDescriptor(name: ToolName.contact, summary: "Look up a contact's phone number or email on this iPhone",
                       risk: .external),
    ]

    @Test func clearPhoneCommandsActWithoutCallingModel() async throws {
        let cases: [(String, String, String)] = [
            ("Set a 10 minute timer for pasta", ToolName.timer, "10 minute timer for pasta"),
            ("Set a 5 minute timer for piano", ToolName.timer, "5 minute timer for piano"),
            ("Set a timer for 10 minutes", ToolName.timer, "timer for 10 minutes"),
            ("Start a timer for one hour called laundry.", ToolName.timer, "timer for one hour called laundry"),
            ("Directions to Bengaluru Airport", ToolName.maps, "directions to Bengaluru Airport"),
            ("Directions to Athens", ToolName.maps, "directions to Athens"),
            ("Directions to North Station", ToolName.maps, "directions to North Station"),
            ("Text Riya: running late", ToolName.message, "Riya: running late"),
            ("Text Riya: I'll be late and sorry", ToolName.message, "Riya: I'll be late and sorry"),
            ("Email Alex about Friday lunch: Are we still on?", ToolName.mail,
             "Alex about Friday lunch: Are we still on?"),
            ("Look up Riya in my contacts", ToolName.contact, "Riya"),
            ("Run my Gym shortcut", ToolName.shortcut, "Gym"),
        ]
        for (request, expectedTool, expectedText) in cases {
            let counter = GenerateCounter()
            let decider = ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                Issue.record("Fast path should not have called generate for \(request)")
                return .init(kind: "unknown", reply: "unexpected", steps: [])
            })
            let result = try await decider.decide(request, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 0, "\(request) called generate")
            guard case .act(let calls) = result.decision else {
                Issue.record("Expected act for \(request), got \(result.decision)")
                continue
            }
            #expect(calls.count == 1, "\(request)")
            #expect(calls.first?.tool == expectedTool, "\(request)")
            #expect(calls.first?.text == expectedText, "\(request)")
            #expect(result.source == .rules(reason: "Parser fast path"), "\(request)")
            #expect(!result.requiresExplicitConfirmation, "\(request) should not force confirmation")
        }
    }

    @Test func fastPathActIsNotAnOverrideSoGrantsApply() async throws {
        let grants = ToolGrants()
        #expect(grants.allows(ToolName.timer) && grants.allows(ToolName.maps))
        let decider = ModelDecider(generate: { _, _, _ in
            Issue.record("Fast path should not have called generate")
            return .init(kind: "unknown", reply: "unexpected", steps: [])
        })
        for request in ["Directions to Bengaluru Airport", "Set a 10 minute timer for pasta"] {
            let result = try await decider.decide(request, context: .init(), tools: tools, now: now)
            guard case .act(let plan) = result.decision else {
                Issue.record("Expected fast-path act for \(request)")
                continue
            }
            #expect(!result.requiresExplicitConfirmation, "\(request)")
            var conversation = Conversation()
            let reply = await conversation.begin(
                plan,
                context: nil,
                now: now,
                requiresExplicitConfirmation: result.requiresExplicitConfirmation,
                grants: grants
            )
            guard case .run = reply else {
                Issue.record("Granted fast-path act asked for confirmation: \(reply)")
                continue
            }
        }
    }

    @Test func multiClauseRequestsSkipFastPathAndCallModel() async throws {
        let airportAndReminder = "Directions to the airport and remind me to call Riya at 5"
        let airportCounter = GenerateCounter()
        let airportResult = try await ModelDecider(generate: { _, prompt, _ in
            await airportCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "directions to the airport", when: nil),
                .init(tool: ToolName.reminder, text: "Call Riya", when: "at 5"),
            ])
        }).decide(airportAndReminder, context: .init(), tools: tools, now: now)
        #expect(await airportCounter.count == 1)
        #expect(airportResult.source == .model)
        if case .act(let calls) = airportResult.decision {
            #expect(calls.map(\.tool) == [ToolName.maps, ToolName.reminder])
        } else {
            Issue.record("Expected multi-step act for \(airportAndReminder), got \(airportResult.decision)")
        }

        let timerAndMusic = "Set a 10 minute timer for pasta and play Deep Focus"
        let timerCounter = GenerateCounter()
        let timerResult = try await ModelDecider(generate: { _, prompt, _ in
            await timerCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.timer, text: "10 minute timer for pasta", when: nil),
                .init(tool: ToolName.music, text: "Deep Focus", when: nil),
            ])
        }).decide(timerAndMusic, context: .init(), tools: tools, now: now)
        #expect(await timerCounter.count == 1)
        #expect(timerResult.source == .model)
        if case .act(let calls) = timerResult.decision {
            #expect(calls.map(\.tool) == [ToolName.timer, ToolName.music])
        } else {
            Issue.record("Expected multi-step act for \(timerAndMusic), got \(timerResult.decision)")
        }
    }

    @Test func chainedJoinWordsAndColonsInTimerOrMapsSkipFastPath() async throws {
        let cases: [(String, [ModelPlanner.Draft])] = [
            (
                "Set a 5 minute timer for tea then text Sam: hi",
                [
                    .init(tool: ToolName.timer, text: "5 minute timer for tea", when: nil),
                    .init(tool: ToolName.message, text: "Sam: hi", when: nil),
                ]
            ),
            (
                "Directions to the airport then text mom",
                [
                    .init(tool: ToolName.maps, text: "directions to the airport", when: nil),
                    .init(tool: ToolName.message, text: "mom", when: nil),
                ]
            ),
            (
                "Set a 5 minute timer for tea also play Deep Focus",
                [
                    .init(tool: ToolName.timer, text: "5 minute timer for tea", when: nil),
                    .init(tool: ToolName.music, text: "Deep Focus", when: nil),
                ]
            ),
            (
                "Directions to the airport plus remind me to pack",
                [
                    .init(tool: ToolName.maps, text: "directions to the airport", when: nil),
                    .init(tool: ToolName.reminder, text: "pack", when: nil),
                ]
            ),
            (
                "Set a 5 minute timer for tea: green",
                [.init(tool: ToolName.timer, text: "5 minute timer for tea", when: nil)]
            ),
            (
                "Directions to the airport: terminal 2",
                [.init(tool: ToolName.maps, text: "directions to the airport", when: nil)]
            ),
        ]
        for (request, steps) in cases {
            let counter = GenerateCounter()
            let result = try await ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return .init(kind: "act", reply: "", steps: steps)
            }).decide(request, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(request) should call model")
            #expect(result.source == .model, "\(request) should not take fast path")
        }
    }

    @Test func selfCorrectedRequestsSkipFastPathAndCallModel() async throws {
        let timerFix = "Set a 10 minute timer for pasta, no actually 15"
        let timerCounter = GenerateCounter()
        let timerResult = try await ModelDecider(generate: { _, prompt, _ in
            await timerCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.timer, text: "15 minute timer for pasta", when: nil),
            ])
        }).decide(timerFix, context: .init(), tools: tools, now: now)
        #expect(await timerCounter.count == 1)
        #expect(timerResult.source == .model)

        for (timerCase, expectedStep) in [
            ("Set a 10 minute timer for pasta no 15 minutes", "15 minute timer for pasta"),
            ("Set a 10 minute timer for pasta no 15", "15 minute timer for pasta"),
            ("Set a 10 minute timer for pasta 15 minutes", "15 minute timer for pasta"),
            ("Set a 10 minute timer for pasta half an hour", "half an hour timer for pasta"),
        ] {
            let counter = GenerateCounter()
            let result = try await ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.timer, text: expectedStep, when: nil),
                ])
            }).decide(timerCase, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(timerCase) should call model")
            #expect(result.source == .model, "\(timerCase) should not take fast path")
        }

        let mapsFix = "Directions to the airport, I mean the station"
        let mapsCounter = GenerateCounter()
        let mapsResult = try await ModelDecider(generate: { _, prompt, _ in
            await mapsCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "directions to the station", when: nil),
            ])
        }).decide(mapsFix, context: .init(), tools: tools, now: now)
        #expect(await mapsCounter.count == 1)
        #expect(mapsResult.source == .model)
    }

    @Test func takeMeToAndNavigateToSkipFastPathAndCallModel() async throws {
        for phrase in ["Take me to church", "Navigate to settings"] {
            let counter = GenerateCounter()
            let result = try await ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return .init(kind: "answer", reply: "Not a maps request.", steps: [])
            }).decide(phrase, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(phrase) should call model")
            #expect(result.source != .rules(reason: "Parser fast path"), "\(phrase) must not take fast path")
            if case .act = result.decision {
                #expect(result.requiresExplicitConfirmation, "\(phrase) post-model override must require confirmation")
            }
        }

        let songCounter = GenerateCounter()
        let songResult = try await ModelDecider(generate: { _, prompt, _ in
            await songCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.music, text: "Take me to church", when: nil),
            ])
        }).decide("Take me to church", context: .init(), tools: tools, now: now)
        #expect(await songCounter.count == 1)
        #expect(songResult.source == .model)
        if case .act(let calls) = songResult.decision {
            #expect(calls.map(\.tool) == [ToolName.music])
        } else {
            Issue.record("Expected music act for Take me to church, got \(songResult.decision)")
        }
    }

    @Test func looseMapsLeadsConfirmFirstWhenModelIsUnsureOrFails() async throws {
        struct Boom: Error {}
        let unsure = ModelDecider(generate: { _, _, _ in
            .init(kind: "unknown", reply: "Not sure.", steps: [])
        })
        let failing = ModelDecider(generate: { _, _, _ in throw Boom() })
        for decider in [unsure, failing] {
            for phrase in ["Take me to church", "Navigate to settings"] {
                let result = try await decider.decide(phrase, context: .init(), tools: tools, now: now)
                guard case .act(let calls) = result.decision else {
                    Issue.record("Expected a maps act for \(phrase), got \(result.decision)")
                    continue
                }
                #expect(calls.map(\.tool) == [ToolName.maps])
                #expect(result.requiresExplicitConfirmation, "\(phrase) must be read back before Maps opens")
            }
        }
        // A clear "directions to" command keeps grants when the model fails.
        let clear = try await failing.decide("Directions to Bengaluru Airport", context: .init(),
                                             tools: tools, now: now)
        #expect(!clear.requiresExplicitConfirmation)
    }

    @Test func musicCommandsAlwaysCallModel() async throws {
        let focusCounter = GenerateCounter()
        let focus = try await ModelDecider(generate: { _, prompt, _ in
            await focusCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.music, text: "Deep Focus", when: nil),
            ])
        }).decide("Play Deep Focus", context: .init(), tools: tools, now: now)
        #expect(await focusCounter.count == 1)
        #expect(focus.source == .model)
        guard case .act(let calls) = focus.decision else {
            Issue.record("Expected music act from model, got \(focus.decision)")
            return
        }
        #expect(calls.map(\.tool) == [ToolName.music])

        for phrase in ["Play it by ear", "Play catch with Riya", "Play the long game", "Play hooky"] {
            let counter = GenerateCounter()
            let result = try await ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return .init(kind: "answer", reply: "Sounds good.", steps: [])
            }).decide(phrase, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(phrase) should call model")
            #expect(result.source != .rules(reason: "Parser fast path"), "\(phrase) must not take fast path")
            if case .act = result.decision {
                #expect(result.requiresExplicitConfirmation, "\(phrase) override must require confirmation")
            }
        }
    }

    @Test func filingAndMemoryToolsStillCallModel() async throws {
        let reminderCounter = GenerateCounter()
        let reminder = try await ModelDecider(generate: { _, prompt, _ in
            await reminderCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.reminder, text: "Buy milk", when: "tomorrow"),
            ])
        }).decide("Remind me to buy milk tomorrow", context: .init(), tools: tools, now: now)
        #expect(await reminderCounter.count == 1)
        #expect(reminder.source == .model)

        let calendarCounter = GenerateCounter()
        let calendar = try await ModelDecider(generate: { _, prompt, _ in
            await calendarCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.calendar, text: "Lunch with Riya", when: "Friday at 1pm"),
            ])
        }).decide("Add lunch with Riya to my calendar on Friday at 1pm", context: .init(), tools: tools, now: now)
        #expect(await calendarCounter.count == 1)
        #expect(calendar.source == .model)

        let noteCounter = GenerateCounter()
        let note = try await ModelDecider(generate: { _, prompt, _ in
            await noteCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.note, text: "Blue umbrella is in the car", when: nil),
            ])
        }).decide("Save a note that the blue umbrella is in the car", context: .init(), tools: tools, now: now)
        #expect(await noteCounter.count == 1)
        #expect(note.source == .model)

        let journalCounter = GenerateCounter()
        let journal = try await ModelDecider(generate: { _, prompt, _ in
            await journalCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.journal, text: "Today felt calm", when: nil),
            ])
        }).decide("Add a journal entry that today felt calm", context: .init(), tools: tools, now: now)
        #expect(await journalCounter.count == 1)
        #expect(journal.source == .model)

        let checkInCounter = GenerateCounter()
        let checkIn = try await ModelDecider(generate: { _, prompt, _ in
            await checkInCounter.record(prompt)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.checkIn, text: "Stretching", when: "tomorrow at 9am"),
            ])
        }).decide("Check in with me about stretching tomorrow at 9am", context: .init(), tools: tools, now: now)
        #expect(await checkInCounter.count == 1)
        #expect(checkIn.source == .model)

        let memoryOnly = [ToolDescriptor(name: "memory.fact.set", summary: "Remember", risk: .local)]
        let memoryCounter = GenerateCounter()
        let memoryResult = try await ModelDecider(generate: { _, prompt, _ in
            await memoryCounter.record(prompt)
            return .init(kind: "answer", reply: "No maps tool.", steps: [])
        }).decide("Directions to Bengaluru Airport", context: .init(), tools: memoryOnly, now: now)
        #expect(await memoryCounter.count == 1)
        #expect(memoryResult.source == .model)
    }

    @Test func conversationalPlayAndDirectionQuestionsStillCallModel() async throws {
        for (request, reply) in [
            ("Play a game with me", "Sure, let's play 20 questions!"),
            ("What are directions in Swift?", "Swift has no built-in directions type."),
        ] {
            let counter = GenerateCounter()
            let result = try await ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return .init(kind: "answer", reply: reply, steps: [])
            }).decide(request, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(request) should call model")
            #expect(result == .init(decision: .answer(reply), source: .model), "\(request)")
        }
    }

    @Test func unofferedToolOrPendingClarificationCallsModel() async throws {
        let notesOnly = [ToolDescriptor(name: ToolName.note, summary: "Save a note", risk: .local)]
        let unofferedCounter = GenerateCounter()
        let unoffered = try await ModelDecider(generate: { _, prompt, _ in
            await unofferedCounter.record(prompt)
            return .init(kind: "unknown", reply: "No maps tool.", steps: [])
        }).decide("Directions to Bengaluru Airport", context: .init(), tools: notesOnly, now: now)
        #expect(await unofferedCounter.count == 1)
        #expect(unoffered == .init(decision: .unknown("I don't know that yet."), source: .model))

        let pendingCounter = GenerateCounter()
        let pendingContext = DecisionContext(pendingClarification: .init(
            originalRequest: "Directions to Bengaluru Airport",
            question: "Which terminal did you mean?"
        ))
        let pending = try await ModelDecider(generate: { _, prompt, _ in
            await pendingCounter.record(prompt)
            return .init(kind: "ask", reply: "Terminal 1 or 2?", steps: [])
        }).decide("Directions to Bengaluru Airport", context: pendingContext, tools: tools, now: now)
        #expect(await pendingCounter.count == 1)
        #expect(pending == .init(decision: .ask("Terminal 1 or 2?"), source: .model))
    }

    @Test func pronounGuardStillRunsFirst() async throws {
        let counter = GenerateCounter()
        let decider = ModelDecider(generate: { _, prompt, _ in
            await counter.record(prompt)
            Issue.record("Pronoun guard should return before calling generate")
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.reminder, text: "it", when: nil),
            ])
        })
        let reminder = try await decider.decide("Remind me about it", context: .init(), tools: tools, now: now)
        #expect(reminder == .init(decision: .ask("What should I remind you about?"),
                                  source: .rules(reason: "Reminder content is only a pronoun")))
        let note = try await decider.decide("Make a note of it", context: .init(), tools: tools, now: now)
        #expect(note == .init(decision: .ask("What should I note down?"),
                              source: .rules(reason: "Note content is only a pronoun")))
        #expect(await counter.count == 0)
    }

    @Test func fastPathFalseAlwaysCallsModel() async throws {
        let cases: [(String, ModelDecider.Draft)] = [
            ("Set a 10 minute timer for pasta", .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.timer, text: "10 minute timer for pasta", when: nil),
            ])),
            ("Play Deep Focus", .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.music, text: "Deep Focus", when: nil),
            ])),
            ("Directions to Bengaluru Airport", .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "directions to Bengaluru Airport", when: nil),
            ])),
            ("Text Riya: running late", .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.message, text: "Riya: running late", when: nil),
            ])),
            ("Remind me about it", .init(kind: "ask", reply: "What should I remind you about?", steps: [])),
        ]
        for (request, draft) in cases {
            let counter = GenerateCounter()
            let decider = ModelDecider(generate: { _, prompt, _ in
                await counter.record(prompt)
                return draft
            }, fastPath: false)
            let result = try await decider.decide(request, context: .init(), tools: tools, now: now)
            #expect(await counter.count == 1, "\(request) should call model when fastPath is false")
            #expect(result.source == .model, "\(request) should keep model provenance")
        }
    }

    #if DEBUG
    @Test func decisionBenchmarkStillCallsModelForFastPathCommands() async throws {
        let prompts = [
            ("Set a 10 minute timer for pasta", ToolName.timer, "10 minute timer for pasta"),
            ("Play Deep Focus", ToolName.music, "Deep Focus"),
            ("Directions to Bengaluru Airport", ToolName.maps, "directions to Bengaluru Airport"),
            ("Text Riya: I am running 10 minutes late", ToolName.message, "Riya: I am running 10 minutes late"),
        ]
        for (text, tool, stepText) in prompts {
            let prompt = try #require(DecisionBenchmark.prompts.first { $0.text == text })
            let counter = GenerateCounter()
            let record = try await DecisionBenchmark.evaluate(prompt, now: now) { _, userPrompt, _ in
                await counter.record(userPrompt)
                return .init(kind: "act", reply: "", steps: [
                    .init(tool: tool, text: stepText, when: nil),
                ])
            }
            #expect(await counter.count == 1, "\(text) benchmark should call model")
            #expect(record.pass, "\(text) failed benchmark: \(record.reason)")
        }
    }
    #endif
}
