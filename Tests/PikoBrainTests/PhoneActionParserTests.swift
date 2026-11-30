import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private struct FailingActionTool: PikoTool {
    let descriptor: ToolDescriptor
    let error: ToolActionError

    func run(_ call: ToolCall) async throws -> String {
        throw error
    }
}

@Suite("Phone action parsers, confirmation and decider")
struct PhoneActionTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)

    @Test func messageDraftParsesRecipientBodyAndPhoneNumbers() throws {
        let colon = try #require(PhoneActionParser.message(from: "text Riya: I'm running 10 minutes late"))
        #expect(colon == .init(recipient: "Riya", body: "I'm running 10 minutes late"))

        let saying = try #require(PhoneActionParser.message(from: "send a message to Sam saying see you at 5"))
        #expect(saying == .init(recipient: "Sam", body: "see you at 5"))

        let phone = try #require(PhoneActionParser.message(from: "+1 (555) 123-4567: On my way"))
        #expect(phone == .init(recipient: "+1 (555) 123-4567", body: "On my way"))
        #expect(PhoneActionParser.isPhoneNumber("+1 (555) 123-4567"))
        #expect(!PhoneActionParser.isPhoneNumber("Riya"))
        #expect(!PhoneActionParser.isPhoneNumber("123"))

        let bodyOnly = try #require(PhoneActionParser.message(from: "On my way home"))
        #expect(bodyOnly == .init(recipient: nil, body: "On my way home"))
        #expect(PhoneActionParser.message(from: "   ") == nil)
    }

    @Test func mailDraftParsesAndBuildsSafeMailtoURLs() throws {
        let piped = try #require(PhoneActionParser.mail(from: "alex@example.com | Project update | Notes attached"))
        #expect(piped == .init(recipient: "alex@example.com", subject: "Project update", body: "Notes attached"))
        #expect(PhoneActionParser.isEmailAddress("alex@example.com"))
        #expect(!PhoneActionParser.isEmailAddress("Alex"))
        #expect(!PhoneActionParser.isEmailAddress("alex@example.com\nBcc: evil@example.com"))

        let about = try #require(PhoneActionParser.mail(from: "email Riya about Friday lunch: Are we still on?"))
        #expect(about == .init(recipient: "Riya", subject: "Friday lunch", body: "Are we still on?"))

        let url = try #require(PhoneActionParser.mailtoURL(from: about, resolvedEmail: "riya@example.com"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "mailto")
        #expect(components.path == "riya@example.com")
        #expect(components.queryItems?.first(where: { $0.name == "subject" })?.value == "Friday lunch")
        #expect(components.queryItems?.first(where: { $0.name == "body" })?.value == "Are we still on?")

        // Reject header/newline injection in subject or email
        let injected = PhoneActionParser.MailDraft(recipient: "a@b.com", subject: "Hi\r\nBcc: x@y.com", body: "ok")
        #expect(PhoneActionParser.mailtoURL(from: injected) == nil)
    }

    @Test func mapsBuildsDirectionsAndSearchURLs() throws {
        let dir = try #require(PhoneActionParser.maps(from: "directions to Bengaluru Airport"))
        #expect(dir == .init(query: "Bengaluru Airport", isDirections: true))
        let dirURL = try #require(PhoneActionParser.mapsURL(from: "navigate to Bengaluru Airport"))
        #expect(dirURL.scheme == "maps")
        #expect(URLComponents(url: dirURL, resolvingAgainstBaseURL: false)?.queryItems?.first
                == URLQueryItem(name: "daddr", value: "Bengaluru Airport"))

        let search = try #require(PhoneActionParser.maps(from: "open maps find Blue Tokai Coffee"))
        #expect(search == .init(query: "Blue Tokai Coffee", isDirections: false))
        let searchURL = try #require(PhoneActionParser.mapsURL(from: "Blue Tokai Coffee"))
        #expect(URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems?.first
                == URLQueryItem(name: "q", value: "Blue Tokai Coffee"))

        #expect(PhoneActionParser.mapsURL(from: "directions to   ") == nil)
    }

    @Test func timerParsesCompoundDurationsAndRejectsBounds() throws {
        let pasta = try #require(PhoneActionParser.timer(from: "set a 10 minute timer for pasta"))
        #expect(pasta.durationSeconds == 600)
        #expect(pasta.label == "pasta")
        #expect(PhoneActionParser.formattedDuration(pasta.durationSeconds) == "10 minutes")

        let compound = try #require(PhoneActionParser.timer(from: "1 hour 30 minutes laundry"))
        #expect(compound.durationSeconds == 5_400)
        #expect(compound.label == "laundry")
        #expect(PhoneActionParser.formattedDuration(compound.durationSeconds) == "1 hour 30 minutes")

        let half = try #require(PhoneActionParser.timer(from: "half an hour"))
        #expect(half.durationSeconds == 1_800)
        #expect(half.label == nil)

        let secs = try #require(PhoneActionParser.timer(from: "45 seconds"))
        #expect(secs.durationSeconds == 45)
        #expect(PhoneActionParser.formattedDuration(secs.durationSeconds) == "45 seconds")

        #expect(PhoneActionParser.timer(from: "0 minutes") == nil)
        #expect(PhoneActionParser.timer(from: "30 hours") == nil)
        #expect(PhoneActionParser.timer(from: "boil water") == nil)
    }

    @Test func musicParsesPlaybackControlsAndLibraryQueries() {
        #expect(PhoneActionParser.music(from: "pause music") == .pause)
        #expect(PhoneActionParser.music(from: "resume") == .resume)
        #expect(PhoneActionParser.music(from: "skip song") == .next)
        #expect(PhoneActionParser.music(from: "previous track") == .previous)
        #expect(PhoneActionParser.music(from: "play the playlist Deep Focus") == .play("Deep Focus"))
        #expect(PhoneActionParser.music(from: "put on Miles Davis") == .play("Miles Davis"))
        #expect(PhoneActionParser.music(from: "   ") == nil)
    }

    @Test func contactStripsQueryWrappers() {
        #expect(PhoneActionParser.contact(from: "look up Riya in my contacts") == "Riya")
        #expect(PhoneActionParser.contact(from: "phone number for Dr. Patel") == "Dr. Patel")
        #expect(PhoneActionParser.contact(from: "Riya's email") == "Riya")
        #expect(PhoneActionParser.contact(from: "   ") == nil)
    }

    @Test func shortcutSupportsPlainNameAndTextInput() throws {
        let plainURL = try #require(PhoneActionParser.shortcutURL(from: "run my Gym shortcut"))
        let plainItems = try #require(URLComponents(url: plainURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(plainItems == [URLQueryItem(name: "name", value: "Gym")])

        let withInputURL = try #require(PhoneActionParser.shortcutURL(from: "WhatsApp Mom: On my way"))
        let withInputItems = try #require(URLComponents(url: withInputURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(withInputItems == [
            URLQueryItem(name: "name", value: "WhatsApp Mom"),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: "On my way"),
        ])
    }

    @Test func conversationRequiresConfirmationAndUsesHonestDraftReadbacks() async {
        let cases: [(ToolCall, String)] = [
            (ToolCall(tool: ToolName.message, text: "Riya: I'm late"), "open a message draft to Riya"),
            (ToolCall(tool: ToolName.mail, text: "Alex about Friday: Still on?"), "open an email draft to Alex"),
            (ToolCall(tool: ToolName.maps, text: "directions to Airport"), "open Maps with directions to Airport"),
            (ToolCall(tool: ToolName.timer, text: "10 minutes pasta"), "set a 10 minutes timer for pasta"),
            (ToolCall(tool: ToolName.music, text: "play Deep Focus"), "play Deep Focus"),
            (ToolCall(tool: ToolName.contact, text: "look up Riya"), "look up Riya in your contacts"),
        ]
        for (call, expectedPhrase) in cases {
            var talk = Conversation()
            let reply = await talk.begin([call], context: nil, now: now)
            guard case .confirm(let prompt) = reply else {
                Issue.record("Expected confirmation for \(call.tool)"); continue
            }
            #expect(prompt.contains(expectedPhrase))
            #expect(!prompt.contains("send a message"))
            #expect(!prompt.contains("send an email"))
        }
    }

    @Test func harnessSurfacesToolActionErrorMessage() async {
        let tool = FailingActionTool(
            descriptor: .init(name: ToolName.message, summary: "Draft a message", risk: .external),
            error: .unavailable("Messages isn't set up on this iPhone.")
        )
        let harness = ToolHarness(tools: [tool])
        let call = ToolCall(tool: ToolName.message, text: "Riya: hi")
        let denied = await harness.run([call], approve: { _ in false })
        #expect(denied.first?.status == .skipped("Not approved"))
        let approved = await harness.run([call], approve: { $0 == call })
        #expect(approved.first?.status == .failed("Messages isn't set up on this iPhone."))
    }

    @Test func deciderAcceptsNewPhoneActionsAndPreservesMessageDates() async throws {
        let tools = [
            ToolDescriptor(name: ToolName.reminder, summary: "Add a to-do to Apple Reminders", risk: .external),
            ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
            ToolDescriptor(name: ToolName.note, summary: "Save an idea or fact as a private note", risk: .local),
            ToolDescriptor(name: ToolName.journal, summary: "Save a feeling or reflection to the private journal", risk: .local),
            ToolDescriptor(name: ToolName.checkIn, summary: "Schedule a gentle nudge from Piko at a time", risk: .local),
            ToolDescriptor(name: ToolName.shortcut, summary: "Run one of the user's Shortcuts by its name", risk: .external),
            ToolDescriptor(name: ToolName.message, summary: "Draft a text message for the user to send", risk: .external),
            ToolDescriptor(name: ToolName.mail, summary: "Draft an email for the user to send", risk: .external),
            ToolDescriptor(name: ToolName.maps, summary: "Open Apple Maps for directions or a place", risk: .external),
            ToolDescriptor(name: ToolName.timer, summary: "Set a countdown timer", risk: .external),
            ToolDescriptor(name: ToolName.music, summary: "Play music from the local library or control playback", risk: .external),
            ToolDescriptor(name: ToolName.contact, summary: "Look up a contact's phone number or email", risk: .external),
        ]

        // All 12 action tools fit comfortably inside the 8,000-character decision prompt budget.
        let built = try #require(DecisionPrompt.make("text Riya see you Friday at 5", context: .init(), tools: tools))
        #expect(built.offered.count == 12)

        // Message body keeps "Friday at 5" intact (not stripped as a reminder date).
        let messageResult = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.message, text: "Riya: see you Friday at 5", when: nil),
            ])
        }).decide("text Riya see you Friday at 5", context: .init(), tools: tools, now: now)
        guard case .act(let msgCalls) = messageResult.decision else {
            Issue.record("Expected message.compose action"); return
        }
        #expect(msgCalls.first?.tool == ToolName.message)
        #expect(msgCalls.first?.text == "Riya: see you Friday at 5")

        // Timer keeps "10 minutes" intact.
        let timerResult = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.timer, text: "10 minutes pasta", when: nil),
            ])
        }, fastPath: false).decide("start a 10 minutes timer for pasta", context: .init(), tools: tools, now: now)
        guard case .act(let timerCalls) = timerResult.decision else {
            Issue.record("Expected timer.set action"); return
        }
        #expect(timerCalls.first?.tool == ToolName.timer)
        #expect(timerCalls.first?.text == "10 minutes pasta")

        // Ordinary question is still not allowed to produce an action.
        let questionResult = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "Paris", when: nil),
            ])
        }).decide("what is the capital of France?", context: .init(), tools: tools, now: now)
        guard case .unknown = questionResult.decision else {
            Issue.record("Question must not trigger an action"); return
        }
    }

    @Test func deciderStripsBenignToolBoilerplateWithoutAllowingInventedContent() async throws {
        let tools = [
            ToolDescriptor(name: ToolName.reminder, summary: "Add a to-do to Apple Reminders", risk: .external),
            ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar", risk: .external),
            ToolDescriptor(name: ToolName.maps, summary: "Open Apple Maps for directions or a place search", risk: .external),
            ToolDescriptor(name: ToolName.timer, summary: "Start a countdown timer on this iPhone", risk: .external),
            ToolDescriptor(name: ToolName.shortcut, summary: "Run one of the user's Shortcuts by its name", risk: .external),
        ]

        // Real 3B on-device model outputs observed on iPhone 17:
        let reminder = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.reminder, text: "Reminder: buy oat milk tomorrow at 9am", when: "tomorrow at 9am"),
            ])
        }).decide("Remind me to buy oat milk tomorrow at 9am", context: .init(), tools: tools, now: now)
        guard case .act(let remCalls) = reminder.decision else {
            Issue.record("Expected reminder.create to pass after stripping 'Reminder:' prefix"); return
        }
        #expect(remCalls.first?.text == "Buy oat milk")
        #expect(remCalls.first?.when != nil)

        let maps = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "Open Apple Maps for directions to Bengaluru Airport", when: nil),
            ])
        }, fastPath: false).decide("Directions to Bengaluru Airport", context: .init(), tools: tools, now: now)
        guard case .act(let mapCalls) = maps.decision else {
            Issue.record("Expected maps.open to pass after stripping 'Open Apple Maps for'"); return
        }
        #expect(mapCalls.first?.text == "directions to Bengaluru Airport")
        #expect(PhoneActionParser.mapsURL(from: mapCalls[0].text)?.scheme == "maps")

        let timer = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.timer, text: "10 minutes pasta", when: nil),
            ])
        }, fastPath: false).decide("Set a 10 minute timer for pasta", context: .init(), tools: tools, now: now)
        guard case .act(let timerCalls) = timer.decision else {
            Issue.record("Expected timer.set singular/plural minute grounding to pass"); return
        }
        #expect(PhoneActionParser.timer(from: timerCalls[0].text)?.durationSeconds == 600)

        let shortcut = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.shortcut, text: "Run your Gym shortcut", when: nil),
            ])
        }, fastPath: false).decide("Run my Gym shortcut", context: .init(), tools: tools, now: now)
        guard case .act(let scCalls) = shortcut.decision else {
            Issue.record("Expected shortcut.run 'Run your' prefix to pass"); return
        }
        #expect(scCalls.first?.text == "Gym")

        // Invented noun after a boilerplate prefix MUST still be rejected: only the user's place survives.
        let invented = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.maps, text: "Open Apple Maps for directions to Paris", when: nil),
            ])
        }, fastPath: false).decide("Directions to Bengaluru Airport", context: .init(), tools: tools, now: now)
        guard case .act(let inventedCalls) = invented.decision else {
            Issue.record("Explicit directions should fall back to the parsed destination"); return
        }
        #expect(inventedCalls.map(\.text) == ["directions to Bengaluru Airport"])
        #expect(invented.source == .rules(reason: "Parser matched explicit maps.open request (Invalid model decision)"))
    }

    @Test func mapsParsesVerblessDirectionPhrasings() throws {
        for (spoken, place) in [
            ("Directions to Bengaluru Airport", "Bengaluru Airport"),
            ("Take me to Cubbon Park", "Cubbon Park"),
            ("Navigate to Indiranagar", "Indiranagar"),
            ("Route to MG Road", "MG Road"),
            ("How do I get to Cubbon Park?", "Cubbon Park"),
        ] {
            #expect(PhoneActionParser.maps(from: spoken) == .init(query: place, isDirections: true))
            let url = try #require(PhoneActionParser.mapsURL(from: spoken))
            #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                    == [URLQueryItem(name: "daddr", value: place)])
        }
        #expect(PhoneActionParser.maps(from: "take me to") == nil)
        #expect(PhoneActionParser.maps(from: "how do I get to ?") == nil)
    }

    @Test func deciderAcceptsVerblessDirectionsAndRejectsDirectionQuestions() async throws {
        let tools = [
            ToolDescriptor(name: ToolName.note, summary: "Save an idea or fact as a private note", risk: .local),
            ToolDescriptor(name: ToolName.maps, summary: "Open Apple Maps for directions or a place search", risk: .external),
        ]
        for (request, stepText, expectedText) in [
            ("Directions to Bengaluru Airport", "Bengaluru Airport", "Bengaluru Airport"),
            ("Take me to Cubbon Park", "Take me to Cubbon Park", "directions to Cubbon Park"),
            // The model paraphrases the verb; only the grounded destination matters.
            ("Navigate to Cubbon Park", "Open Apple Maps for directions to Cubbon Park", "directions to Cubbon Park"),
            ("Route to Bengaluru Airport", "route to Bengaluru Airport", "directions to Bengaluru Airport"),
            ("How do I get to Cubbon Park?", "Cubbon Park", "Cubbon Park"),
        ] {
            let result = try await ModelDecider(generate: { _, _, _ in
                .init(kind: "act", reply: "", steps: [.init(tool: ToolName.maps, text: stepText, when: nil)])
            }, fastPath: false).decide(request, context: .init(), tools: tools, now: now)
            guard case .act(let calls) = result.decision else {
                Issue.record("Expected maps.open for \(request), got \(result.decision)"); continue
            }
            #expect(calls.count == 1)
            #expect(calls.first?.tool == ToolName.maps)
            #expect(calls.first?.text == expectedText)
            #expect(PhoneActionParser.mapsURL(from: calls[0].text)?.scheme == "maps")
        }

        // Invented destination is still rejected for a verb-less direction request; the parser
        // keeps the user's own destination instead.
        let invented = try await ModelDecider(generate: { _, _, _ in
            .init(kind: "act", reply: "", steps: [.init(tool: ToolName.maps, text: "Take me to Lalbagh", when: nil)])
        }, fastPath: false).decide("Take me to Cubbon Park", context: .init(), tools: tools, now: now)
        guard case .act(let inventedCalls) = invented.decision else {
            Issue.record("Explicit directions should fall back to the parsed destination"); return
        }
        #expect(inventedCalls.map(\.text) == ["directions to Cubbon Park"])
        #expect(!inventedCalls.contains { $0.text.contains("Lalbagh") })
        guard case .rules = invented.source else { Issue.record("parser act labelled model"); return }

        // "directions" alone is not a maps command.
        for question in ["What are directions in Swift?", "Directions in Swift?"] {
            let result = try await ModelDecider(generate: { _, _, _ in
                .init(kind: "act", reply: "", steps: [.init(tool: ToolName.maps, text: "Swift", when: nil)])
            }).decide(question, context: .init(), tools: tools, now: now)
            guard case .unknown = result.decision else {
                Issue.record("\(question) must not become a maps action, got \(result.decision)"); continue
            }
        }
    }
}
