// Runs only through `make measure`: on this Mac, with Piko's own iOS code built for Mac Catalyst.
#if targetEnvironment(macCatalyst)
import AVFAudio
import Foundation
@testable import PikoAudio
@testable import PikoBrain
import PikoKit
import PikoTranscribe
import PikoVoice
import Speech
import Testing

@Suite(.serialized)
@MainActor
struct MeasureTests {
    private let tools = DecisionBenchmark.descriptors

    /// Plays each clip at the speed it was spoken. Times count from the end of speech.
    @Test func turn() async throws {
        let locale = Locale(identifier: "en_IN")
        // The Mac already has the speech model; this lets the test process use it.
        try await AssetInventory.reserve(locale: locale)
        // The first run also loads the model, so it is not counted.
        _ = try await reply(to: clips[0], locale: locale)
        for clip in clips {
            let heard = try await reply(to: clip, locale: locale)
            #expect(!heard.cutOff, "\(clip.name): stopped listening before the end")
            print("MEASURE", clip.name, heard.turnEnd.seconds, heard.replied.seconds, "|", heard.text, "|", heard.reply)
        }
    }

    /// Everyday requests, said the way people say them. Scored on what Piko decides, not on its words.
    @Test func answers() async throws {
        var right: [String: Int] = [:]
        for (group, prompt) in Everyday.requests.map({ ("known", $0) }) + Everyday.fresh.map({ ("fresh", $0) }) {
            _ = await DecisionModelWarmer.shared.prewarm(personality: .warm, tools: tools)
            try await Task.sleep(for: .milliseconds(500))
            let asked = ContinuousClock.now
            let result = try await ModelDecider().decide(prompt.text, tools: tools, now: .now)
            let took = asked.duration(to: .now).seconds
            let score = DecisionBenchmark.score(prompt, result: result)
            let kept = Everyday.kept[prompt.text].map(describe(result.decision).lowercased().contains) ?? true
            let good = score.productPass && kept
            if good { right[group, default: 0] += 1 }
            print("MEASURE", prompt.text.replacing(" ", with: "_"), good ? "ok" : "WRONG", took,
                  "|", prompt.text, "|", describe(result.decision))
            if !good, let input = DecisionPrompt.make(prompt.text, context: .init(), tools: tools) {
                let draft = try await FoundationModelsDeciding.generate(
                    instructions: input.instructions, prompt: input.prompt, offered: input.offered)
                print("DRAFT", prompt.text, "=>", draft, result.source)
            }
        }
        print("MEASURED \(right["known"] ?? 0) of \(Everyday.requests.count) right, and \(right["fresh"] ?? 0) of",
              "\(Everyday.fresh.count) it was never tuned on")
    }

    /// Bella saying what Piko says. Counts from the finished reply to the first sound, and to the last.
    @Test func voice() async throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../models/voice")
        let bella = BellaVoice(directory: folder)
        let began = ContinuousClock.now
        try await bella.prepare()
        print("MEASURED \(began.duration(to: .now).seconds) s to load, longer the first time")
        for (name, reply) in Everyday.replies {
            let asked = ContinuousClock.now
            var first: Duration?
            var spoken = 0
            let unsaid = await Narration.speak(reply, with: bella, speed: 1.05) { sound in
                first = first ?? asked.duration(to: .now)
                spoken += sound.count
                #expect(sound.allSatisfy { $0.isFinite } && sound.contains { abs($0) > 0.1 }, "\(name): silent or broken")
                return true
            }
            #expect(unsaid == nil, "\(name): \(unsaid ?? "")")
            // English is spoken at about 15 letters a second. Missing words make a reply too short.
            #expect(spoken > reply.count * BellaVoice.sampleRate / 30, "\(name): words are missing")
            print("MEASURE", name, first?.seconds ?? "-", asked.duration(to: .now).seconds, "|", reply, "|")
        }
    }

    /// Someone talks over Bella, 1.5 s into her reply: from their first sound to Piko noticing. Then Bella
    /// alone, which Piko must ignore. `echo` is how much of her the microphone still hears.
    @Test func over() async throws {
        let locale = Locale(identifier: "en_IN")
        try await AssetInventory.reserve(locale: locale)
        let bella = BellaVoice(directory: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../models/voice"))
        try await bella.prepare()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(BellaVoice.sampleRate), channels: 1))
        let listener = SpeechWakeListener(locale: locale)
        let replies = [
            "The sky looks blue because the air scatters blue light from the sun much more than it scatters red light.",
            "Remind you to call the dentist tomorrow at 9 AM. Shall I?",
            "I can set reminders and timers, find your photos, keep notes and answer questions, all on this iPhone.",
            "You parked on level 3, near the blue pillar, and you told Priya about it on Tuesday.",
            "Tokyo is 3 and a half hours ahead of Mumbai, so it is 7:30 there now.",
            "I couldn't find anything about that. Do you want me to look through your photos instead?",
        ]
        for echo in [Float(0), 0.03] {
            for name in ["greeting", "pause-dentist", "capital"] {
                var mix = try await bella.samples(for: replies[0], speed: 1.05).map { $0 * echo }
                let clip = try #require(clips.first { $0.name == name })
                let words = Array(try resampled(clip.url, to: format).drop { abs($0) < 0.02 })
                let start = BellaVoice.sampleRate * 3 / 2
                mix += Array(repeating: 0, count: max(0, start + words.count - mix.count))
                for i in words.indices { mix[start + i - words.startIndex] += words[i] }
                let began = ContinuousClock.now
                let noticed = await listener.waitForSomeone(in: buffers(mix, format, live: true), while: replies[0])
                let after = began.duration(to: .now) - .milliseconds(1500)
                print("MEASURE", "over-\(name)-\(echo)", noticed ? 1 : 0, after.seconds, "|", name, "|")
                #expect(noticed, "\(name) at echo \(echo)")
            }
        }
        var ignored = 0
        for echo in [Float(0.03), 0.3, 1] {
            for reply in replies {
                let own = try await bella.samples(for: reply, speed: 1.05).map { $0 * echo }
                let noticed = await listener.waitForSomeone(in: buffers(own, format, live: false), while: reply)
                ignored += noticed ? 0 : 1
                #expect(!noticed, "Piko heard itself: \(reply) at echo \(echo)")
            }
        }
        print("MEASURED Piko ignored its own voice in \(ignored) of \(replies.count * 3) tries.")
    }

    /// `live` hands the sound over at the speed it was spoken.
    private func buffers(_ samples: [Float], _ format: AVAudioFormat, live: Bool) -> AsyncStream<AVAudioPCMBuffer> {
        let (stream, feed) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let began = ContinuousClock.now
        let feeding = Task {
            for start in stride(from: 0, to: samples.count, by: 1024) {
                let part = samples[start..<min(start + 1024, samples.count)]
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else { break }
                buffer.frameLength = AVAudioFrameCount(part.count)
                for (i, sample) in part.enumerated() { buffer.floatChannelData?[0][i] = sample }
                feed.yield(buffer)
                guard live else { continue }
                try? await Task.sleep(until: began + .seconds(Double(start + 1024) / format.sampleRate), clock: .continuous)
                if Task.isCancelled { break }
            }
            feed.finish()
        }
        feed.onTermination = { _ in feeding.cancel() }
        return stream
    }

    private func resampled(_ url: URL, to format: AVAudioFormat) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let sound = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: sound)
        let source = try #require(sound.floatChannelData?[0]), step = file.processingFormat.sampleRate / format.sampleRate
        return (0..<Int(Double(sound.frameLength) / step)).map { source[Int(Double($0) * step)] }
    }

    private struct Heard {
        var text = "", reply = ""
        var turnEnd = Duration.zero, replied = Duration.zero
        var cutOff = false
    }

    private var clips: [(name: String, url: URL)] {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../.build/measure/clips")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "wav" }
            .map { ($0.deletingPathExtension().lastPathComponent, $0) }.sorted { $0.0 < $1.0 }
    }

    /// The same steps as Home's `watchForPause`, fed from a file instead of the microphone.
    private func reply(to clip: (name: String, url: URL), locale: Locale) async throws -> Heard {
        let file = try AVAudioFile(forReading: clip.url)
        let format = file.processingFormat
        let sound = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: sound)
        let samples = try #require(sound.floatChannelData?[0])
        let spoken = Double(lastLoudFrame(samples, count: Int(sound.frameLength))) / format.sampleRate

        let engine = SpeechTranscriberEngine()
        try await engine.prepare(locale: locale, allowDownload: false)
        let (microphone, feed) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        await engine.configure(buffers: microphone, sessionEpoch: 1)
        let level = AudioLevelMonitor()
        let readings = level.start()
        defer { level.stop() }
        _ = await DecisionModelWarmer.shared.prewarm(personality: .warm, tools: tools)
        let thinking = EarlyThinking(decider: ModelDecider(), notes: NoteAnswer(closest: { _, _ in [] }, pick: { _, _ in nil }))

        var text = "", changed = ContinuousClock.now
        let started = ContinuousClock.now
        let listening = Task {
            for await draft in engine.hypotheses() where draft.text != text {
                text = draft.text
                changed = .now
            }
        }
        var early = EarlyStart(), frame = 0
        while true {
            let step = Int(format.sampleRate / 10)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(step)))
            buffer.frameLength = AVAudioFrameCount(step)
            let output = try #require(buffer.floatChannelData?[0])
            for i in 0..<step { output[i] = frame + i < Int(sound.frameLength) ? samples[frame + i] : 0 }
            frame += step
            try await Task.sleep(until: started + .seconds(Double(frame) / format.sampleRate), clock: .continuous)
            readings.yield(AudioLevelMonitor.measure(buffer))
            feed.yield(buffer)

            let micQuiet = level.lastSoundAt.map { Date.now.timeIntervalSince($0) }
            let wordsQuiet = changed.duration(to: .now) / .seconds(1)
            switch early.next(text, micQuietFor: micQuiet, wordsQuietFor: wordsQuiet) {
            case .think: await thinking.start(text, context: .init(), tools: tools, now: .now)
            case .sayingMore: _ = await DecisionModelWarmer.shared.prewarm(personality: .warm, tools: tools)
            case nil: break
            }
            if EndOfTurn.isFinished(text, micQuietFor: micQuiet) || (!text.isEmpty && wordsQuiet >= EndOfTurn.pause) { break }
            try #require(frame < Int(sound.frameLength) + 10 * Int(format.sampleRate), "\(clip.name): the turn never ended")
        }
        var heard = Heard()
        let end = started + .seconds(spoken)
        heard.cutOff = .now < end
        feed.finish()
        await listening.value
        heard.text = await engine.finish()
        heard.turnEnd = end.duration(to: .now)
        heard.reply = describe(try await thinking.decide(heard.text, context: .init(), tools: tools, now: .now).decision)
        heard.replied = end.duration(to: .now)
        return heard
    }

    private func lastLoudFrame(_ samples: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let window = 320
        return Array(stride(from: 0, to: count - window, by: window)).last { start in
            let power = (start..<start + window).reduce(Float(0)) { $0 + samples[$1] * samples[$1] }
            return (power / Float(window)).squareRoot() > 0.008
        }.map { $0 + window } ?? 0
    }

    private func describe(_ decision: Decision) -> String {
        switch decision {
        case .answer(let text), .ask(let text), .unknown(let text): text.replacing("\n", with: " ")
        case .act(let calls): calls.map { "[\($0.tool)] \($0.text)" }.joined(separator: ", ")
        }
    }
}

private extension Duration {
    var seconds: String { String(format: "%.2f", self / .seconds(1)) }
}
#endif
