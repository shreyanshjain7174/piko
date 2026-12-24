#if os(iOS)
import CoreGraphics
import Foundation
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct SeenAnswer {
    @Guide(description: "true only if the picture shows the answer")
    var shown: Bool
    @Guide(description: "The answer in one or two short sentences, using only what the picture shows")
    var answer: String
}

@available(iOS 27.0, macOS 27.0, *)
@Generable
struct SeenEvent {
    @Guide(description: "A short name for the event, such as 'Flight 6E 21 to Goa' or 'Dinner with Riya'. Empty if there is no event")
    var title: String
    @Guide(description: "The day it starts, as yyyy-MM-dd. Empty if the picture does not say")
    var day: String
    @Guide(description: "The time it starts, as HH:mm on a 24 hour clock. Empty if the picture does not say")
    var time: String
}

@available(iOS 27.0, macOS 27.0, *)
enum FoundationModelsLooking {
    static func answer(_ question: String, image: CGImage, text: String) async throws -> PictureAnswer.Reply? {
        guard SystemLanguageModel.default.isAvailable else { return nil }
        let session = LanguageModelSession(instructions: PictureAnswer.instructions)
        let seen = try await session.respond(generating: SeenAnswer.self,
                                             options: GenerationOptions(samplingMode: .greedy)) {
            Attachment(image)
            "\(PictureAnswer.quoted(text))\nQuestion: \"\(question)\""
        }.content
        return PictureAnswer.Reply(text: seen.answer, isShown: seen.shown)
    }

    static func event(in image: CGImage, text: String, now: Date) async throws -> PictureAnswer.Event? {
        guard SystemLanguageModel.default.isAvailable else { return nil }
        let session = LanguageModelSession(instructions: PictureAnswer.eventInstructions)
        let seen = try await session.respond(generating: SeenEvent.self,
                                             options: GenerationOptions(samplingMode: .greedy)) {
            Attachment(image)
            "\(PictureAnswer.quoted(text))\n\(PictureAnswer.week(from: now)) \(PictureAnswer.dateOrder())"
        }.content
        return PictureAnswer.Event(title: seen.title, day: seen.day, time: seen.time)
    }
}
#endif
