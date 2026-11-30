import AppIntents

/// Registers Piko's intents with Siri/Spotlight/Shortcuts — the mechanism Settings ->
/// Action Button, Back Tap and Control Center read from.
struct PikoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: ["Talk to \(.applicationName)", "Tell \(.applicationName)"],
            shortTitle: "Talk to Piko",
            systemImageName: "bubble.left.and.text.bubble.right.fill"
        )
        AppShortcut(
            intent: ArmSessionIntent(),
            phrases: ["Arm \(.applicationName)", "Start \(.applicationName)"],
            shortTitle: "Arm Piko keyboard",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: AskPikoIntent(),
            phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) something"],
            shortTitle: "Ask Piko",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: SavePikoNoteIntent(),
            phrases: ["Save a note in \(.applicationName)", "Note in \(.applicationName)"],
            shortTitle: "Save Piko note",
            systemImageName: "note.text"
        )
        AppShortcut(
            intent: SearchPikoMemoryIntent(),
            phrases: ["Search \(.applicationName) memory", "Look up in \(.applicationName)"],
            shortTitle: "Search Piko memory",
            systemImageName: "magnifyingglass"
        )
    }
}
