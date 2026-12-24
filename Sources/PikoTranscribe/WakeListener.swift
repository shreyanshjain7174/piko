import AVFAudio

/// Waits to be called. What it hears stays in memory only until the next phrase replaces it.
public protocol WakeListener: Sendable {
    /// Returns true once "Hey Piko" is heard, false when the audio ends first or cannot be understood.
    func waitForCall(in buffers: AsyncStream<AVAudioPCMBuffer>) async -> Bool
}

#if os(iOS)
import PikoKit
import Speech

/// Apple's on-device recogniser behind a voice detector, so silence costs almost nothing.
public struct SpeechWakeListener: WakeListener {
    private let locale: Locale

    public init(locale: Locale) { self.locale = locale }

    public func waitForCall(in buffers: AsyncStream<AVAudioPCMBuffer>) async -> Bool {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
        let transcriber = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { return false }
        let modules: [any SpeechModule] = [SpeechDetector(), transcriber]
        let analyzer = SpeechAnalyzer(modules: modules)
        do {
            let context = AnalysisContext()
            context.contextualStrings[.general] = ["Hey Piko", "Piko"]
            try await analyzer.setContext(context)
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
            try await analyzer.start(inputSequence: SpeechTranscriberEngine.analyzerInput(buffers, format: format))
            // Ends the results below once the audio ends.
            let finishing = Task { try await analyzer.finalizeAndFinishThroughEndOfInput() }
            defer { finishing.cancel() }
            var before = ""   // "Hey" and "Piko" can land in two phrases.
            for try await result in transcriber.results {
                let phrase = String(result.text.characters)
                if WakePhrase.request(in: before + " " + phrase) != nil {
                    await analyzer.cancelAndFinishNow()
                    return true
                }
                if result.isFinal { before = phrase }
            }
        } catch {
            print("WakeListener: stopped (\(type(of: error)))")
        }
        await analyzer.cancelAndFinishNow()
        return false
    }
}
#endif
