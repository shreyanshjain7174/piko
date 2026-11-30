#if os(iOS)
import Foundation
import FoundationModels
import PikoKit

@available(iOS 26.0, *)
@Generable
struct DecisionStep {
    @Guide(description: "Exact name of an offered action tool. Never use a memory tool.")
    var tool: String
    @Guide(description: "Only the user's words for this action. Never add prefixes like Reminder: or tool descriptions. Keep recipient and body together for messages/emails.")
    var text: String
    @Guide(description: "Exact spoken date/time words from the current request ONLY for reminder.create, calendar.create, checkin.schedule; empty string otherwise.")
    var when: String
}

@available(iOS 26.0, *)
@Generable
struct GeneratedDecision {
    @Guide(description: "One of answer, ask, act or unknown", .anyOf(["answer", "ask", "act", "unknown"]))
    var kind: String
    @Guide(description: "For act only, 1 to 5 steps using the offered tools. Empty array otherwise.")
    var steps: [DecisionStep]
    @Guide(description: "Empty string when kind is act. Otherwise a concise answer, one question ending in ?, or honest unknown.")
    var reply: String
}

@available(iOS 26.0, *)
enum FoundationModelsDeciding {
    static func generate(instructions: String, prompt: String) async throws -> ModelDecider.Draft {
        switch SystemLanguageModel.default.availability {
        case .available:
            break
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: throw PikoError.brainUnavailable("deviceNotEligible")
            case .appleIntelligenceNotEnabled: throw PikoError.brainUnavailable("appleIntelligenceNotEnabled")
            case .modelNotReady: throw PikoError.brainUnavailable("modelNotReady")
            @unknown default: throw PikoError.brainUnavailable("unavailable")
            }
        }
        // Reuse a matching prewarmed session once (dropped before respond), or create a fresh
        // session so no model transcript is ever retained across requests.
        let acquired = await DecisionModelWarmer.shared.takeOrCreateSession(instructions: instructions)
        #if DEBUG
        FileHandle.standardOutput.write(Data("PIKO_PREWARM reused=\(acquired.reused)\n".utf8))
        #endif
        let response = try await acquired.session.respond(to: prompt, generating: GeneratedDecision.self,
                                                          options: GenerationOptions(samplingMode: .greedy))
        let steps = response.content.steps.map {
            ModelPlanner.Draft(tool: $0.tool, text: $0.text, when: $0.when.isEmpty ? nil : $0.when)
        }
        // On-device 3B models often emit a polite confirmation line even on `act`; Piko's
        // Conversation owns action read-backs, so only empty-step `act` stays malformed.
        let reply = (response.content.kind == "act" && !steps.isEmpty) ? "" : response.content.reply
        return ModelDecider.Draft(kind: response.content.kind, reply: reply, steps: steps)
    }

    #if DEBUG
    @available(iOS 27.0, *)
    static func generate<Model: LanguageModel>(
        model: Model,
        instructions: String,
        prompt: String
    ) async throws -> ModelDecider.Draft {
        // One clean request, with no tools or retained transcript.
        let session = LanguageModelSession(model: model, instructions: instructions)
        let response = try await session.respond(to: prompt, generating: GeneratedDecision.self,
                                                 options: GenerationOptions(samplingMode: .greedy))
        let steps = response.content.steps.map {
            ModelPlanner.Draft(tool: $0.tool, text: $0.text, when: $0.when.isEmpty ? nil : $0.when)
        }
        let reply = (response.content.kind == "act" && !steps.isEmpty) ? "" : response.content.reply
        return ModelDecider.Draft(kind: response.content.kind, reply: reply, steps: steps)
    }
    #endif
}

#if DEBUG
@available(iOS 27.0, *)
public enum DevelopmentFoundationModelsDeciding {
    public static func generate<Model: LanguageModel>(
        model: Model,
        instructions: String,
        prompt: String
    ) async throws -> ModelDecider.Draft {
        try await FoundationModelsDeciding.generate(
            model: model,
            instructions: instructions,
            prompt: prompt
        )
    }
}
#endif
#endif
