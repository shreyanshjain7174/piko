import AppIntents
import SwiftUI
import WidgetKit

/// One press from Control Center or the Lock Screen starts Piko listening in the Dynamic Island.
/// `StartDictationIntent` runs in the app process without opening the app; it opens Piko only
/// when the system refuses to start listening off screen.
struct PikoArmControl: ControlWidget {
    static let kind = "dev.shreyansh.Piko.arm"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartDictationIntent()) {
                Label("Talk to Piko", systemImage: "bubble.left.and.text.bubble.right.fill")
            }
        }
        .displayName("Talk to Piko")
        .description("Piko listens in the Dynamic Island while your music keeps playing. It files what you say on this iPhone.")
    }
}
