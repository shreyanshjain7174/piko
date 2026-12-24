#if os(iOS)
import FoundationModels

/// Asks Apple's on-device model to choose, never to write. The notes are the user's own words, which
/// the default filter refuses when they touch on health or other everyday private things. Apple offers
/// a setting for work on the user's own text; it needs plain text replies, so these are one word long.
@available(iOS 26.0, *)
enum FoundationModelsPicking {
    /// The chosen position, counted from 0. Nil when no note answers, or without Apple Intelligence.
    static func pick(instructions: String, prompt: String) async throws -> Int? {
        guard let reply = try await reply(instructions + " Reply with only the number.", prompt),
              let digits = reply.firstMatch(of: /\d+/), let number = Int(digits.output), number > 0 else { return nil }
        return number - 1
    }

    static func answers(instructions: String, prompt: String) async throws -> Bool {
        try await reply(instructions + " Reply with only yes or no.", prompt)?.lowercased().contains("yes") ?? false
    }

    private static func reply(_ instructions: String, _ prompt: String) async throws -> String? {
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return nil }
        let session = LanguageModelSession(model: model, instructions: instructions)
        return try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy)).content
    }
}
#endif
