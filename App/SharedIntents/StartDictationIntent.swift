import AppIntents
import PikoBridge
import PikoKit

/// "Talk to Piko" from Control Center, the Action Button, the Dynamic Island or Siri. Piko starts
/// listening without opening: an AudioRecordingIntent may start a recording and a LiveActivityIntent
/// may start a Live Activity while the app is off screen, and the system runs either one in the app
/// process. If the system refuses, the intent continues in the foreground so the user lands in Piko
/// listening. Compiled into both targets; only the app (`PIKO_APP`) performs it.
struct StartDictationIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Piko"
    static let description = IntentDescription(
        "Start listening without leaving what you are doing. Piko files what you say on this iPhone.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let allowedExecutionTargets: IntentExecutionTargets = [.main]

    @MainActor
    func perform() async throws -> some IntentResult {
        #if PIKO_APP
        let app = try AppComposition.shared.get()
        let mode = systemContext.currentMode
        if mode == .foreground || app.isOnScreen {
            try await app.talkOnScreen()
            return .result()
        }
        let attempt = await app.talkInBackground()
        switch TalkLaunch.nextStep(after: attempt, canContinueInForeground: mode.canContinueInForeground) {
        case .done:
            return .result()
        case .continueInForeground:
            // Queue first: if Piko comes on screen by any route, it starts listening.
            try app.queueTalkOnScreen()
            try await continueInForeground(alwaysConfirm: false)
            await app.handlePendingCaptureRequest()
            return .result()
        case .giveUp:
            throw StartDictationIntentError.openPiko
        }
        #else
        // Not expected: `allowedExecutionTargets` keeps this intent in the app. Leave the durable
        // request so Piko starts listening when it next comes on screen.
        guard let store = CaptureLaunchRequestStore(),
              let channel = DarwinChannel() else {
            throw StartDictationIntentError.openPiko
        }
        try store.write(CaptureLaunchRequest())
        channel.post(.captureRequested)
        return .result()
        #endif
    }
}

private enum StartDictationIntentError: Error, CustomLocalizedStringResourceConvertible {
    case openPiko

    var localizedStringResource: LocalizedStringResource {
        "Open Piko to start listening."
    }
}
