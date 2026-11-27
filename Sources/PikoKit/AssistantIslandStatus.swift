import Foundation

/// What Piko is doing with the current request, as shown in the Dynamic Island.
///
/// Lives in the Live Activity `ContentState`, so it stays tiny: one kind and one short line.
/// The label is clamped on every way in (init and decode) so a long model reply can never
/// push the ActivityKit payload toward its 4 KB ceiling.
public struct AssistantIslandStatus: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case thinking, needsConfirm, done, failed

        /// The SF Symbol for the compact trailing glyph.
        public var symbolName: String {
            switch self {
            case .thinking:     "ellipsis"
            case .needsConfirm: "hand.tap"
            case .done:         "checkmark"
            case .failed:       "exclamationmark"
            }
        }

        /// What VoiceOver says for this state.
        public var spokenStatus: String {
            switch self {
            case .thinking:     "thinking"
            case .needsConfirm: "needs you to confirm"
            case .done:         "done"
            case .failed:       "couldn't do that"
            }
        }

        /// Which of Piko's existing faces to wear: the thinking face while deciding, otherwise
        /// the calm waiting face.
        public var facePhase: SessionPhase {
            self == .thinking ? .tidying : .armed
        }
    }

    public static let maxLabelLength = 40

    /// Opens Piko so the user can confirm. Handled in the app by foregrounding only.
    public static let confirmURL = URL(string: "piko://confirm")

    public let kind: Kind
    public let label: String

    public init(kind: Kind, label: String) {
        self.kind = kind
        self.label = Self.clamp(label)
    }

    /// Collapses whitespace and cuts to `maxLabelLength` characters, ending in "…" when cut.
    public static func clamp(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        let flat = words.joined(separator: " ")
        guard flat.count > maxLabelLength else { return flat }
        let kept = flat.prefix(maxLabelLength - 1).trimmingCharacters(in: .whitespaces)
        return kept + "…"
    }

    private enum CodingKeys: String, CodingKey { case kind, label }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(Kind.self, forKey: .kind),
            label: try container.decode(String.self, forKey: .label)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(label, forKey: .label)
    }
}
