import ActivityKit
import WidgetKit
import SwiftUI
import PikoKit
import PikoUI

/// Piko lives in the Dynamic Island for the whole session: the character is the activity.
/// Every presentation leads with Piko's face; words are kept to one short line Piko says.
///
/// A Live Activity ignores SwiftUI animation modifiers. Piko blinks because the app steps
/// `ContentState.beat` and the system cross-fades between faces. The face's colour is the
/// user's `PikoTint`, fixed when the activity starts.
struct PikoLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PikoAttributes.self) { context in
            // Required by ActivityKit on every device; kept to Piko and one line.
            LockScreenView(state: context.state, skin: context.attributes.skin, tint: context.attributes.tint)
                .activityBackgroundTint(context.attributes.skin.theme(for: .dark).ground)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.state.confirmURL)
        } dynamicIsland: { context in
            let state = context.state
            let skin = context.attributes.skin
            let tint = context.attributes.tint

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TalkablePiko(state: state, tint: tint)
                        .frame(width: 58, height: 58)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StopButton()
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.pikoLine)
                            .font(.title3.weight(.semibold))
                            .fontDesign(.rounded)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentTransition(.opacity)
                        if let url = state.confirmURL {
                            ConfirmLink(url: url, skin: skin)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                }
            } compactLeading: {
                IslandPiko(state: state, tint: tint, framing: .tiny)
                    .frame(width: 26, height: 26)
                    .accessibilityLabel("Piko, \(state.spokenStatus)")
            } compactTrailing: {
                if let assistant = state.assistant {
                    TurnMark(kind: assistant.kind, skin: skin)
                } else {
                    PhaseMark(phase: state.phase, skin: skin)
                }
            } minimal: {
                if let assistant = state.assistant {
                    TurnDot(kind: assistant.kind, skin: skin)
                        .accessibilityLabel("Piko, \(state.spokenStatus)")
                } else {
                    IslandPiko(state: state, tint: tint, framing: .tiny)
                        .frame(width: 22, height: 22)
                        .accessibilityLabel("Piko, \(state.spokenStatus)")
                }
            }
            .widgetURL(state.confirmURL)
            .keylineTint(skin.theme(for: .dark).accent)
        }
    }
}

/// Piko's face for the current beat. A new identity per mood lets the system cross-fade a blink.
/// Reduce Motion holds the resting face: no blink.
private struct IslandPiko: View {
    let state: PikoAttributes.ContentState
    let tint: PikoTint
    var framing = PikoFace.Framing.head
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mood = PikoMood.island(phase: state.phase, assistant: state.assistant?.kind,
                                   beat: state.beat, reduceMotion: reduceMotion)
        ZStack {
            PikoFace(mood: mood, tint: tint, framing: framing)
                .id(mood)
                .transition(.opacity)
        }
    }
}

/// While Piko waits, tapping the character starts listening.
private struct TalkablePiko: View {
    let state: PikoAttributes.ContentState
    let tint: PikoTint

    var body: some View {
        if state.phase == .armed, state.assistant == nil {
            Button(intent: StartDictationIntent()) {
                IslandPiko(state: state, tint: tint)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Talk to Piko")
            .accessibilityHint("Opens Piko and starts listening.")
        } else {
            IslandPiko(state: state, tint: tint)
                .accessibilityHidden(true)
        }
    }
}

/// The trailing half of the pill: a small sign of what Piko is doing, in Piko's colour.
private struct PhaseMark: View {
    let phase: SessionPhase
    let skin: Skin

    var body: some View {
        Image(systemName: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(skin.theme(for: .dark).accent)
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: phase == .capturing)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch phase {
        case .capturing: "waveform"
        case .tidying:   "ellipsis"
        case .armed, .idle: "sparkle"
        }
    }
}

/// The trailing half of the pill during an assistant turn: one calm glyph for the turn's state.
private struct TurnMark: View {
    let kind: AssistantIslandStatus.Kind
    let skin: Skin

    var body: some View {
        Image(systemName: kind.symbolName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(kind.tint(skin: skin))
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: kind == .thinking)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// The minimal presentation during an assistant turn: a small dot in the turn's tint.
private struct TurnDot: View {
    let kind: AssistantIslandStatus.Kind
    let skin: Skin

    var body: some View {
        Circle()
            .fill(kind.tint(skin: skin))
            .frame(width: 8, height: 8)
    }
}

/// "Open to confirm": opens Piko, where the read-back waits for a yes.
private struct ConfirmLink: View {
    let url: URL
    let skin: Skin

    var body: some View {
        Link(destination: url) {
            Label("Open to confirm", systemImage: "hand.tap")
                .font(.footnote.weight(.semibold))
                .fontDesign(.rounded)
                .foregroundStyle(skin.theme(for: .dark).accent)
        }
        .accessibilityHint("Opens Piko to confirm.")
    }
}

private extension AssistantIslandStatus.Kind {
    /// Piko's own accent while things go well; a quiet secondary when they didn't.
    func tint(skin: Skin) -> Color {
        self == .failed ? .secondary : skin.theme(for: .dark).accent
    }
}

private struct LockScreenView: View {
    let state: PikoAttributes.ContentState
    let skin: Skin
    let tint: PikoTint

    var body: some View {
        HStack(spacing: 14) {
            IslandPiko(state: state, tint: tint)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.pikoLine)
                    .font(.headline)
                    .fontDesign(.rounded)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                if let url = state.confirmURL {
                    ConfirmLink(url: url, skin: skin)
                }
            }
            Spacer(minLength: 8)
            StopButton()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Piko")
        .accessibilityValue(state.spokenStatus)
    }
}

private struct StopButton: View {
    var body: some View {
        Button(intent: StopSessionIntent()) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop the Piko session")
    }
}

private extension PikoAttributes.ContentState {
    /// The assistant turn's short line when there is one, else what the session phase says.
    var pikoLine: String { assistant?.label ?? phase.pikoLine }

    var spokenStatus: String { assistant?.kind.spokenStatus ?? phase.spokenStatus }

    /// Set only while Piko waits for a yes, so a tap anywhere opens Piko to confirm.
    var confirmURL: URL? {
        assistant?.kind == .needsConfirm ? AssistantIslandStatus.confirmURL : nil
    }
}

private extension SessionPhase {
    /// What Piko says in the island: a few words, never the user's own text.
    var pikoLine: String {
        switch self {
        case .armed, .idle: "Ready when you are"
        case .capturing:    "I’m listening"
        case .tidying:      "Writing it down"
        }
    }
}
