import SwiftUI
import PikoKit

/// The character: a small soft penguin, one still picture per mood. One view for the app, the
/// Dynamic Island and the Lock Screen. The user's `PikoTint` picks the coat; the mood picks the
/// pose. Plain images, so it is cheap enough for a Live Activity. Rendered by
/// `scripts/render-piko.py`.
public struct PikoFace: View {
    /// How much of Piko to show. A Live Activity must not carry pictures larger than its space,
    /// so each framing is also its own size.
    public enum Framing: String, CaseIterable, Sendable {
        /// Head to feet, for the app.
        case full
        /// Head and shoulders, up to 60 points.
        case head
        /// The same, up to 32 points: the compact Dynamic Island.
        case tiny
    }

    public var mood: PikoMood
    public var tint: PikoTint
    public var framing: Framing

    public init(mood: PikoMood = .rest, tint: PikoTint = .white, framing: Framing = .full) {
        self.mood = mood
        self.tint = tint
        self.framing = framing
    }

    public var body: some View {
        Image(Self.picture(mood: mood, tint: tint, framing: framing), bundle: .module)
            .resizable()
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: mood == .listening ? Self.glowColor : .clear, radius: framing == .full ? 14 : 3)
            .accessibilityHidden(true)
    }

    nonisolated static func picture(mood: PikoMood, tint: PikoTint, framing: Framing) -> String {
        "piko-\(framing.rawValue)-\(tint.rawValue)-\(mood.rawValue)"
    }

    /// The cornflower light around Piko while listening (#5ab9fc).
    nonisolated static let glowColor = Color(red: 0x5A / 255.0, green: 0xB9 / 255.0, blue: 0xFC / 255.0)
}

extension PikoTint {
    /// Piko's coat colour: also the swatch where the user picks it.
    public var faceFill: Color {
        switch self {
        case .white:        Color(red: 0.53, green: 0.66, blue: 0.82)
        case .babyPink:     Color(red: 0.95, green: 0.69, blue: 0.75)
        case .butterYellow: Color(red: 0.96, green: 0.81, blue: 0.43)
        case .coolIndigo:   Color(red: 0.36, green: 0.41, blue: 0.74)
        }
    }
}

private struct PikoTintKey: EnvironmentKey {
    static let defaultValue = PikoTint.white
}

extension EnvironmentValues {
    /// The colour the user picked for Piko's face. Set once at the root of the app.
    public var pikoTint: PikoTint {
        get { self[PikoTintKey.self] }
        set { self[PikoTintKey.self] = newValue }
    }
}
