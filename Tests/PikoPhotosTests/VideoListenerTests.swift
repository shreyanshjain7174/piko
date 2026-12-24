import AVFoundation
import Foundation
import Speech
import Testing
@testable import PikoPhotos

struct VideoListenerTests {
    /// Runs only where an English speech model is already installed; it must never fetch one.
    @Test func writesDownWhatIsSaid() async throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let path = ProcessInfo.processInfo.environment["PIKO_SPOKEN_CLIP"]
        guard let path, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current),
              await SpeechTranscriber.installedLocales.contains(locale) else { return }
        // The model is on this Mac already; this only lets the test process use it.
        _ = try await AssetInventory.reserve(locale: locale)
        let words = try #require(try await SpeechVideoListener.words(in: AVURLAsset(url: URL(fileURLWithPath: path))))
        #expect(words.map(\.text).joined(separator: " ").lowercased().contains("birthday"), "\(words)")
        #expect(words.map(\.second) == words.map(\.second).sorted())
    }
}
