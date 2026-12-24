#if os(iOS)
import FoundationModels

@available(iOS 26.0, *)
@Generable
struct PickedNote {
    @Guide(description: "Number of the one note that answers the question. 0 if no note answers it.", .range(0...8))
    var note: Int
}

@available(iOS 26.0, *)
@Generable
struct CheckedNote {
    @Guide(description: "true only if the note itself states the answer to the question")
    var answers: Bool
}

@available(iOS 26.0, *)
enum FoundationModelsPicking {
    /// The chosen position, counted from 0. Nil when no note answers, or without Apple Intelligence.
    static func pick(instructions: String, prompt: String) async throws -> Int? {
        guard SystemLanguageModel.default.isAvailable else { return nil }
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: prompt, generating: PickedNote.self,
                                                 options: GenerationOptions(samplingMode: .greedy))
        return response.content.note > 0 ? response.content.note - 1 : nil
    }

    static func answers(instructions: String, prompt: String) async throws -> Bool {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt, generating: CheckedNote.self,
                                         options: GenerationOptions(samplingMode: .greedy)).content.answers
    }
}
#endif
