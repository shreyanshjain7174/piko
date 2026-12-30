import AVFAudio
import EventKit
import Foundation
import PikoBrain
import PikoKit
import PikoVoice
import Synchronization
import UIKit

/// Resolve the token inside the SDK callback; only a UUID crosses to the main actor.
private final class SpeechCallbackTokens: Sendable {
    private let pending = Mutex<[ObjectIdentifier: UUID]>([:])

    func begin(_ sound: AnyObject) -> UUID {
        let identifier = ObjectIdentifier(sound)
        let token = UUID()
        pending.withLock { $0[identifier] = token }
        return token
    }

    func take(_ sound: AnyObject) -> UUID? {
        let identifier = ObjectIdentifier(sound)
        return pending.withLock { $0.removeValue(forKey: identifier) }
    }

    func cancel() { pending.withLock { $0.removeAll(keepingCapacity: true) } }
}

/// Bella, loaded once for Home and the Island. Until she is ready, Apple's voice speaks.
@MainActor
private enum Bella {
    /// Missing in a build made without scripts/prepare-voice-model.py. The simulator has no Neural Engine.
    private static let voice: BellaVoice? = {
        #if targetEnvironment(simulator)
        nil
        #else
        Bundle.main.url(forResource: "voice", withExtension: nil).map(BellaVoice.init)
        #endif
    }()
    private(set) static var ready: BellaVoice?
    private static var isLoading = false
    private static var memoryWarnings: (any NSObjectProtocol)?

    static func warmUp() {
        guard let voice, ready == nil, !isLoading else { return }
        isLoading = true
        if memoryWarnings == nil {
            memoryWarnings = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { rest() } }
        }
        Task(priority: .utility) {
            do {
                try await voice.prepare()
                ready = voice
            } catch {
                print("Piko voice: load failed: \(error)")
            }
            isLoading = false
        }
    }

    static func rest() {
        guard let voice, ready != nil else { return }
        ready = nil
        Task { await voice.unload() }
    }
}

/// Piko's spoken replies, made on this iPhone: Bella's voice, or Apple's when she is not ready or fails.
@MainActor
final class Speaker: NSObject, ReplyVoice, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let enabledKey = "PikoSpokenReplies"
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    /// The reply being said. A reply that is no longer this one stays quiet.
    private var reply: UUID?
    private var finished: CheckedContinuation<Void, Never>?
    private var playback = PikoSpeechLifecycle()
    nonisolated private let callbacks = SpeechCallbackTokens()
    var onSpeakingChange: (@MainActor (Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
        if isEnabled { Bella.warmUp() }
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Returns when speech has finished, so listening never overlaps Piko's own voice.
    func say(_ text: String, personality: PikoPersonality = .warm) async {
        guard isEnabled, !text.isEmpty else { return }
        stop()
        let id = UUID()
        reply = id
        onSpeakingChange?(true)
        var unsaid: String? = text
        if let bella = Bella.ready {
            let speed: Float = switch personality {
            case .warm: 1.05
            case .calm: 0.94
            case .direct: 1
            }
            unsaid = await Narration.speak(text, with: bella, speed: speed) { await play($0, in: id) }
        } else {
            Bella.warmUp()
        }
        if let unsaid, reply == id { await saySystem(unsaid, personality: personality) }
        guard reply == id else { return }
        reply = nil
        onSpeakingChange?(false)
    }

    func stop() {
        reply = nil
        playback.cancel()
        callbacks.cancel()
        player?.stop()
        player = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        finished?.resume()
        finished = nil
        onSpeakingChange?(false)
    }

    /// False once this reply was stopped.
    private func play(_ samples: [Float], in id: UUID) async -> Bool {
        guard reply == id else { return false }
        do {
            let player = try AVAudioPlayer(data: Self.wave(samples))
            player.delegate = self
            self.player = player
            let clip = callbacks.begin(player)
            await withCheckedContinuation { continuation in
                finished = continuation
                playback.begin(clip)
                player.play()
                // A phone call can end the sound without a word from iOS.
                let longest = Duration.seconds(player.duration + 2)
                Task {
                    try? await Task.sleep(for: longest)
                    finishCurrent(clip)
                }
            }
        } catch {
            print("Piko voice: play failed: \(error)")
        }
        return reply == id
    }

    /// A sound file in memory: 44 bytes that describe it, then the samples as they are.
    private static func wave(_ samples: [Float]) -> Data {
        var file = Data()
        func number(_ value: Int, bytes: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { file.append(contentsOf: $0.prefix(bytes)) } }
        let size = samples.count * 4
        file.append(contentsOf: "RIFF".utf8); number(36 + size, bytes: 4)
        file.append(contentsOf: "WAVEfmt ".utf8); number(16, bytes: 4)
        number(3, bytes: 2); number(1, bytes: 2) // Decimal numbers, one channel.
        number(BellaVoice.sampleRate, bytes: 4); number(BellaVoice.sampleRate * 4, bytes: 4)
        number(4, bytes: 2); number(32, bytes: 2)
        file.append(contentsOf: "data".utf8); number(size, bytes: 4)
        samples.withUnsafeBytes { file.append(contentsOf: $0) }
        return file
    }

    private func saySystem(_ text: String, personality: PikoPersonality) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-IN") ?? AVSpeechSynthesisVoice(language: "en-US")
        switch personality {
        case .warm:
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
            utterance.pitchMultiplier = 1.08
        case .calm:
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
            utterance.pitchMultiplier = 0.98
        case .direct:
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            utterance.pitchMultiplier = 1
        }
        await withCheckedContinuation { continuation in
            finished = continuation
            playback.begin(callbacks.begin(utterance))
            synthesizer.speak(utterance)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finish(player)
    }

    nonisolated private func finish(_ sound: AnyObject) {
        guard let id = callbacks.take(sound) else { return }
        Task { @MainActor in self.finishCurrent(id) }
    }

    private func finishCurrent(_ id: UUID) {
        guard playback.finish(id) else { return }
        finished?.resume()
        finished = nil
    }
}

/// Clash checks against the user's calendar. Only with full access already granted: this never
/// prompts, so a check off screen or before the first event cannot raise a permission sheet.
struct EventKitCalendar: CalendarContext {
    func busy(from start: Date, to end: Date) async -> [String] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate < end && $0.endDate > start }
            .map { $0.title ?? "something" }
    }
}
