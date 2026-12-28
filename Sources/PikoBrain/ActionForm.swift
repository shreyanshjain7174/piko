import Foundation
import PikoKit

/// The blanks the model fills in for one action. Named blanks keep it to the user's words;
/// one free "text" blank made it copy the action's description instead.
struct ActionForm {
    struct Blank {
        let name: String
        let hint: String
        /// What Piko asks when they left it out. Without one, the action works without it.
        var question: String?
    }

    let blanks: [Blank]
    private let text: @Sendable ([String: String]) -> String?

    /// The step to check, or the question to ask when something it needs was not said.
    func draft(tool: String, said: [String: String]) -> ModelDecider.Draft {
        let said = said.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
        if let missing = blanks.first(where: { $0.question != nil && said[$0.name] == nil }), let question = missing.question {
            return .init(kind: "ask", reply: question, steps: [])
        }
        return .init(kind: "act", reply: "", steps: [.init(tool: tool, text: text(said) ?? "", when: said["when"])])
    }

    private static let when = Blank(name: "when", hint: "The date and time words they said")

    private static func one(_ name: String, _ hint: String, _ question: String, timed: Bool = false) -> ActionForm {
        .init(blanks: [.init(name: name, hint: hint, question: question)] + (timed ? [when] : [])) { $0[name] }
    }

    static func form(for tool: String) -> ActionForm {
        switch tool {
        case ToolName.reminder:
            one("todo", "What to do", "What should I remind you about?", timed: true)
        case ToolName.calendar:
            one("event", "What is happening", "What should I put on your calendar?", timed: true)
        case ToolName.checkIn:
            one("about", "What to nudge them about", "What should I check in about?", timed: true)
        case ToolName.note:
            one("note", "What to keep", "What should I note down?")
        case ToolName.journal:
            one("entry", "What to write in the journal", "What should I write in your journal?")
        case ToolName.music:
            one("music", "What to play, or pause, resume, next or previous", "What should I play?")
        case ToolName.contact:
            one("name", "Whose details they want", "Whose details do you need?")
        case ToolName.shortcut:
            .init(blanks: [.init(name: "name", hint: "The shortcut's name", question: "Which shortcut?"),
                           .init(name: "input", hint: "What to give the shortcut")]) { said in
                [said["name"], said["input"]].compactMap(\.self).joined(separator: ": ")
            }
        case ToolName.timer:
            .init(blanks: [.init(name: "length", hint: "How long", question: "How long should the timer be?"),
                           .init(name: "label", hint: "What it is for")]) { said in
                guard let length = said["length"] else { return nil }
                // It sometimes fills the label with the whole command, length and all.
                guard var label = said["label"], !label.localizedCaseInsensitiveContains(length) else { return length }
                if label.lowercased().hasPrefix("for ") { label.removeFirst(4) }
                return "\(length) for \(label)"
            }
        case ToolName.maps:
            .init(blanks: [.init(name: "destination", hint: "Where they want to go"),
                           .init(name: "search", hint: "What kind of place they want to find")]) { said in
                said["destination"].map { "directions to \($0)" } ?? said["search"]
            }
        case ToolName.message:
            .init(blanks: [.init(name: "to", hint: "Who it is for", question: "Who is it for?"),
                           .init(name: "message", hint: "What to tell them", question: "What should it say?")]) { said in
                "\(said["to"] ?? ""): \(said["message"] ?? "")"
            }
        case ToolName.mail:
            .init(blanks: [.init(name: "to", hint: "Who it is for", question: "Who is it for?"),
                           .init(name: "subject", hint: "What it is about"),
                           .init(name: "message", hint: "What to tell them", question: "What should it say?")]) { said in
                "\(said["to"] ?? "")\(said["subject"].map { " about \($0)" } ?? ""): \(said["message"] ?? "")"
            }
        default:
            one("text", "Their words for it", "What exactly should I do?")
        }
    }
}
