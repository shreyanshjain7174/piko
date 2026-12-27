import AlarmKit
import AppIntents
import Contacts
import EventKit
import Foundation
import MediaPlayer
import PikoBrain
import PikoKit
import PikoPhotos

enum PikoIntentError: Error, CustomLocalizedStringResourceConvertible {
    case emptyInput

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyInput:
            "Tell Piko what you want to save or ask."
        }
    }
}

/// The live state of each permission a granted tool may prompt for. Reading a status never prompts.
@MainActor
enum OffScreenAuthorization {
    static func current() -> [ToolPermission: ToolAuthorization] {
        [
            .alarms: alarms(AlarmManager.shared.authorizationState),
            .mediaLibrary: mediaLibrary(MPMediaLibrary.authorizationStatus()),
            .contacts: contacts(CNContactStore.authorizationStatus(for: .contacts)),
            .reminders: eventKit(EKEventStore.authorizationStatus(for: .reminder)),
            .calendar: eventKit(EKEventStore.authorizationStatus(for: .event)),
        ]
    }

    static func alarms(_ state: AlarmManager.AuthorizationState) -> ToolAuthorization {
        switch state {
        case .authorized: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    static func mediaLibrary(_ status: MPMediaLibraryAuthorizationStatus) -> ToolAuthorization {
        switch status {
        case .authorized: .authorized
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    static func contacts(_ status: CNAuthorizationStatus) -> ToolAuthorization {
        switch status {
        case .authorized, .limited: .authorized
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    /// The reminder and calendar tools ask for full access, so write-only would prompt again.
    static func eventKit(_ status: EKAuthorizationStatus) -> ToolAuthorization {
        switch status {
        case .fullAccess: .authorized
        case .denied, .restricted: .denied
        case .notDetermined, .writeOnly: .notDetermined
        @unknown default: .notDetermined
        }
    }
}

/// Core execution logic for Siri and Shortcuts App Intents. Kept injectable so `PikoAppTests`
/// can verify every path against an isolated temporary SQLite store without touching owner data.
@MainActor
enum PikoIntentRunner {
    static func saveNote(_ text: String, items: any ItemStore) async throws -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw PikoIntentError.emptyInput }
        await items.save([DumpItem(kind: .note, text: cleaned)])
        return "Saved note: \(cleaned)"
    }

    static func searchMemory(_ query: String, memory: any Memory,
                             notes: (any NoteAnswering)? = nil) async throws -> String {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw PikoIntentError.emptyInput }

        if let intent = PersonalIntent.parse(cleaned) {
            switch intent {
            case .ask(let key, let subject):
                let fact = try await memory.fact(forKey: key)
                return PersonalAnswer.reply(subject: subject, fact: fact)
            case .remember, .forget:
                return "Open Piko to confirm changes to personal memory."
            }
        }

        if ContextAnswer.recognizes(cleaned) {
            switch try await ContextAnswer(memory: memory).answer(cleaned) {
            case .grounded(let value, let quote, _, _):
                return "\(value) (from your note: \"\(quote)\")"
            case .unknown:
                return "I don't know that yet."
            }
        }

        if let said = await notes?.note(answering: cleaned, asking: nil) { return said.reply }

        let keywords = Array(RecallQuery.keywords(from: cleaned).prefix(4))
        var captures: [CaptureResult] = []
        var facts: [MemoryFact] = []
        for keyword in keywords {
            for match in await memory.search(keyword, limit: 3)
                where !captures.contains(where: { $0.id == match.id })
            {
                captures.append(match)
            }
            if let matchedFacts = try? await memory.facts(matching: keyword, limit: 3) {
                for fact in matchedFacts where !facts.contains(where: { $0.key == fact.key }) {
                    facts.append(fact)
                }
            }
        }

        if !captures.isEmpty {
            return try await RuleOrganizer().answer(cleaned, from: captures)
        }
        if !facts.isEmpty {
            let summary = facts.prefix(3).map { "\($0.key): \($0.value)" }.joined(separator: "; ")
            return "From your saved facts: \(summary)"
        }
        return "I don't have anything saved about that yet."
    }

    /// `island` receives the turn's Live Activity status (thinking, then one outcome). The caller
    /// decides where it goes; labels are generic so nothing the user said reaches the Island.
    /// `queueForHome` receives the request when the turn ends waiting on the user, so Home can
    /// re-run it to its card. Only the steps `grants` covers run here; a granted step that needs the
    /// screen (Maps, a draft sheet, a shortcut) or a first-time permission prompt (`authorization`) is
    /// queued for Home with "Open to finish". `calendar` checks clashes once calendar access is granted;
    /// a clash is a question, which also waits for Home.
    static func ask(
        _ request: String,
        memory: any Memory,
        notes: (any NoteAnswering)? = nil,
        asking: UUID? = nil,
        decider: any AssistantDeciding,
        harness: ToolHarness,
        grants: ToolGrants = .none,
        calendar: (any CalendarContext)? = nil,
        authorization: [ToolPermission: ToolAuthorization] = OffScreenAuthorization.current(),
        now: Date = .now,
        look: (@MainActor (String, LookRequest) async -> String)? = nil,
        island: @MainActor (AssistantIslandStatus) -> Void = { _ in },
        queueForHome: @MainActor (String) -> Void = { _ in }
    ) async throws -> String {
        let cleaned = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw PikoIntentError.emptyInput }
        island(LiveActivityContent.thinkingStatus)
        do {
            let (reply, status) = try await respond(to: cleaned, memory: memory, notes: notes, asking: asking,
                                                    decider: decider,
                                                    harness: harness, grants: grants, calendar: calendar,
                                                    authorization: authorization, now: now, look: look)
            if LiveActivityContent.queuesForHome(status) { queueForHome(cleaned) }
            island(status)
            return reply
        } catch {
            island(LiveActivityContent.failureStatus)
            throw error
        }
    }

    private static func respond(
        to cleaned: String,
        memory: any Memory,
        notes: (any NoteAnswering)?,
        asking: UUID?,
        decider: any AssistantDeciding,
        harness: ToolHarness,
        grants: ToolGrants,
        calendar: (any CalendarContext)?,
        authorization: [ToolPermission: ToolAuthorization],
        now: Date,
        look: (@MainActor (String, LookRequest) async -> String)?
    ) async throws -> (String, AssistantIslandStatus) {
        if let look, let request = LookRequest.parse(cleaned) {
            // Adding something needs a yes, which only Home can ask for.
            guard request.wish == .answer else { return ("Open Piko to add it.", LiveActivityContent.confirmStatus) }
            return (await look(cleaned, request), LiveActivityContent.answerStatus)
        }

        // A photo has to be seen, so Home looks for it once Piko is open.
        if MomentQuery.parse(cleaned) != nil {
            return ("Open Piko and I'll show you.", LiveActivityContent.finishStatus)
        }

        if let intent = PersonalIntent.parse(cleaned) {
            switch intent {
            case .ask(let key, let subject):
                let fact = try await memory.fact(forKey: key)
                return (PersonalAnswer.reply(subject: subject, fact: fact), LiveActivityContent.answerStatus)
            case .remember, .forget:
                return ("Open Piko to confirm changes to personal memory.", LiveActivityContent.confirmStatus)
            }
        }

        if ContextAnswer.recognizes(cleaned) {
            switch try await ContextAnswer(memory: memory).answer(cleaned) {
            case .grounded(let value, let quote, _, _):
                return ("\(value) (from your note: \"\(quote)\")", LiveActivityContent.answerStatus)
            case .unknown:
                return ("I don't know that yet.", LiveActivityContent.answerStatus)
            }
        }

        // Any question may be about something they said before, however it is worded.
        let said = NoteAnswer.isQuestion(cleaned) ? await notes?.note(answering: cleaned, asking: asking) : nil
        if let said, said.isSure { return (said.reply, LiveActivityContent.answerStatus) }

        let context = await boundedContext(for: cleaned, memory: memory, asking: asking)
        let tools = harness.actionDescriptors
        let decision = try await decider.decide(cleaned, context: context, tools: tools, now: now)

        if case .unknown = decision.decision, let said { return (said.reply, LiveActivityContent.answerStatus) }
        switch decision.decision {
        case .answer(let reply), .ask(let reply), .unknown(let reply):
            return (reply, LiveActivityContent.islandStatus(for: decision.decision) ?? LiveActivityContent.answerStatus)
        case .act(let plan):
            guard !plan.isEmpty, plan.count <= harness.maxSteps,
                  plan.allSatisfy({ call in
                      tools.contains(where: { $0.name == call.tool })
                          && !call.tool.lowercased().hasPrefix("memory.")
                  }) else {
                return ("I couldn't safely run that action. Please open Piko and try again.",
                        LiveActivityContent.failureStatus)
            }

            var conversation = Conversation()
            // Without calendar access the clash check would prompt off screen; skip it then. A granted
            // event then waits for Home on its permission, and an ungranted one waits on its confirm.
            let reply = await conversation.begin(
                plan,
                context: authorization[.calendar] == .authorized ? calendar : nil,
                now: now,
                descriptors: harness.descriptors,
                // A parser act that overrode a model reply never runs unasked from Siri.
                requiresExplicitConfirmation: decision.requiresExplicitConfirmation,
                grants: grants
            )
            switch reply {
            case .run:
                // Off screen nothing can open another app or a sheet, or ask for a permission: the
                // whole request waits for Home.
                if ToolGrants.backgroundRoute(for: plan, authorization: authorization) == .queueForHome {
                    return ("Open Piko to finish this.", LiveActivityContent.finishStatus)
                }
                // Nobody confirmed anything here: only the plan's granted steps are approved.
                let decided = conversation
                let outcomes = await harness.run(plan, approve: { decided.isApproved($0) })
                let summary = outcomes.map { outcome -> String in
                    switch outcome.status {
                    case .done(let text): text
                    case .skipped(let reason), .failed(let reason): "\(outcome.call.text): \(reason)"
                    }
                }.joined(separator: ". ")
                return (summary.isEmpty ? "Done." : summary,
                        LiveActivityContent.islandStatus(for: reply, plan: plan, outcomes: outcomes))
            case .confirm(let prompt):
                return ("Open Piko to confirm: \(prompt)", LiveActivityContent.islandStatus(for: reply, plan: plan))
            case .ask(let question):
                return ("Open Piko to finish this: \(question)", LiveActivityContent.islandStatus(for: reply, plan: plan))
            case .cancelled(let message):
                return (message, LiveActivityContent.islandStatus(for: reply, plan: plan))
            }
        }
    }

    /// `asking` is the request's own entry in the history. It says nothing the request does not.
    static func boundedContext(for request: String, memory: any Memory, asking: UUID? = nil) async -> DecisionContext {
        let keywords = Array(RecallQuery.keywords(from: request).prefix(4))
        var facts: [MemoryFact] = []
        var history: [CaptureResult] = []
        for keyword in keywords {
            if let matches = try? await memory.facts(matching: keyword, limit: 5) {
                for fact in matches where !facts.contains(where: { $0.key == fact.key }) {
                    facts.append(fact)
                    if facts.count >= 5 { break }
                }
            }
            for match in await memory.search(keyword, limit: 6).filter({ $0.id != asking }).prefix(5)
                where !history.contains(where: { $0.id == match.id })
            {
                history.append(match)
                if history.count >= 5 { break }
            }
        }
        return DecisionContext(facts: Array(facts.prefix(5)), history: Array(history.prefix(5)))
    }
}

/// Saves a private note directly into Piko on this iPhone without opening the app.
struct SavePikoNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Note in Piko"
    static let description = IntentDescription("Save a private note directly to Piko on this iPhone.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Note", requestValueDialog: IntentDialog("What should Piko save?"))
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let app = try AppComposition.shared.get()
        let result = try await PikoIntentRunner.saveNote(text, items: app.items)
        return .result(value: result, dialog: IntentDialog(stringLiteral: result))
    }
}

/// Searches Piko's on-device memory and returns grounded text that Shortcuts can pipe to other apps.
struct SearchPikoMemoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Piko Memory"
    static let description = IntentDescription(
        "Look up saved facts and past captures in Piko on this iPhone."
    )
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Query", requestValueDialog: IntentDialog("What do you want to look up in Piko?"))
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let app = try AppComposition.shared.get()
        let result = try await PikoIntentRunner.searchMemory(query, memory: app.memory, notes: app.noteAnswer)
        return .result(value: result, dialog: IntentDialog(stringLiteral: result))
    }
}

/// Asks Piko a question or saves a local note/journal entry from Siri or Shortcuts.
/// External phone actions the user has not let Piko do without asking still open Piko to confirm.
struct AskPikoIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Piko"
    static let description = IntentDescription(
        "Ask Piko a question or file a local note on this iPhone. Actions you have not allowed still ask in Piko."
    )
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Request", requestValueDialog: IntentDialog("What would you like to ask Piko?"))
    var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let app = try AppComposition.shared.get()
        let result = try await PikoIntentRunner.ask(
            request,
            memory: app.memory,
            notes: app.noteAnswer,
            decider: app.decider,
            harness: app.harness,
            grants: ToolGrantsStore().load(),
            calendar: EventKitCalendar(),
            look: { await app.answerFromScreenshot($0, $1) },
            island: { app.showOffScreenTurn($0) },
            queueForHome: { app.queueAskForHome($0) }
        )
        return .result(value: result, dialog: IntentDialog(stringLiteral: result))
    }
}
