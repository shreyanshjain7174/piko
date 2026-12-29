#if os(iOS)
import Foundation
import FoundationModels
import PikoKit

@available(iOS 26.0, *)
enum FoundationModelsDeciding {
    private typealias Schema = DynamicGenerationSchema

    /// Two short questions in one session: what they need, then only the blanks for that.
    /// One form for everything took several times as long, and let the model act without saying what to do.
    private static func draft(in session: LanguageModelSession, prompt: String,
                              offered: [ToolDescriptor]) async throws -> ModelDecider.Draft {
        let options = GenerationOptions(samplingMode: .greedy)
        // Plain names come about 0.3 s sooner than a form does, and with fewer actions nobody asked for.
        var needs = DecisionPrompt.needs(in: try await session.respond(to: prompt, options: options).content,
                                         offered: offered)
        if needs.isEmpty {
            let need = Schema(name: "Need", anyOf: DecisionPrompt.needNames(offered))
            needs = try await session.respond(
                to: "Say it with the names from the list.",
                schema: GenerationSchema(root: Schema(name: "Needs", properties: [
                    .init(name: "needs", schema: Schema(arrayOf: need, minimumElements: 1, maximumElements: 5)),
                ]), dependencies: []),
                options: options).content.value([String].self, forProperty: "needs")
        }
        // Talk or recall next to an action means it was not sure they asked for one.
        if needs.contains("talk") { return .init(kind: "talk", reply: "", steps: []) }
        if needs.contains("recall") {
            let blanks = Schema(name: "Recall", properties: [
                .init(name: "answer", description: "The answer, only if the quoted evidence gives it.",
                      schema: Schema(type: String.self), isOptional: true),
            ])
            let answer = try await session.respond(
                to: "Answer from the quoted evidence. Leave the answer out if it is not there.",
                schema: GenerationSchema(root: blanks, dependencies: []), options: options)
                .content.value(String?.self, forProperty: "answer")
            return answer.map { .init(kind: "recall", reply: $0, steps: []) }
                ?? .init(kind: "unknown", reply: "Unknown.", steps: [])
        }
        let forms = needs.enumerated().map { (name: "step\($0.offset + 1)", tool: $0.element, form: ActionForm.form(for: $0.element)) }
        let blanks = Schema(name: "Blanks", properties: forms.map { step in
            .init(name: step.name, schema: Schema(name: step.name, properties: step.form.blanks.map {
                .init(name: $0.name, description: $0.question == nil ? $0.hint : "\($0.hint), or empty if they did not say",
                      schema: Schema(type: String.self), isOptional: $0.question == nil)
            }))
        })
        let filled = try await session.respond(
            to: """
                Fill in the blanks for \(needs.joined(separator: ", then ")) in their own words, copied from the \
                current request. Leave out what they did not say.
                """,
            schema: GenerationSchema(root: blanks, dependencies: []), options: options).content
        var steps: [ModelPlanner.Draft] = []
        for step in forms {
            let content = try filled.value(GeneratedContent.self, forProperty: step.name)
            var said: [String: String] = [:]
            for blank in step.form.blanks { said[blank.name] = try content.value(String?.self, forProperty: blank.name) }
            let draft = step.form.draft(tool: step.tool, said: said)
            guard draft.kind == "act" else { return draft }
            steps += draft.steps
        }
        return .init(kind: "act", reply: "", steps: steps)
    }

    static func generate(instructions: String, prompt: String,
                         offered: [ToolDescriptor]) async throws -> ModelDecider.Draft {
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
        return try await draft(in: acquired.session, prompt: prompt, offered: offered)
    }

    #if DEBUG
    @available(iOS 27.0, *)
    static func generate<Model: LanguageModel>(
        model: Model,
        instructions: String,
        prompt: String,
        offered: [ToolDescriptor]
    ) async throws -> ModelDecider.Draft {
        // One clean request, with no tools or retained transcript.
        let session = LanguageModelSession(model: model, instructions: instructions)
        return try await draft(in: session, prompt: prompt, offered: offered)
    }
    #endif
}

#if DEBUG
@available(iOS 27.0, *)
public enum DevelopmentFoundationModelsDeciding {
    public static func generate<Model: LanguageModel>(
        model: Model,
        instructions: String,
        prompt: String,
        offered: [ToolDescriptor]
    ) async throws -> ModelDecider.Draft {
        try await FoundationModelsDeciding.generate(
            model: model,
            instructions: instructions,
            prompt: prompt,
            offered: offered
        )
    }
}
#endif
#endif
