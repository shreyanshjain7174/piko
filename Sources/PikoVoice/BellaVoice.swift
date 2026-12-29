// Ported from FluidAudio 0.18.8 (KokoroAneSynthesizer, KokoroAneV3Alignment), Apache 2.0,
// docs/licenses/Apache-2.0.txt. Changed for Piko: no downloads, English only, one voice.
import CoreML

/// Piko's own voice: Kokoro-82M's "Bella", made on this device from files inside the app.
public actor BellaVoice: SentenceVoice {
    public static let sampleRate = 24_000

    private enum Step: String, CaseIterable {
        case albert = "Albert", durations = "Durations", prosody = "Prosody", noise = "Noise", vocoder = "Vocoder", tail = "Tail"

        /// Never the graphics chip: iOS denies it in the background, and its Core ML path crashes on iOS 27.
        var units: MLComputeUnits {
            switch self {
            case .albert, .prosody, .vocoder: .cpuAndNeuralEngine
            case .durations, .noise, .tail: .cpuOnly
            }
        }
    }

    private struct Loaded {
        let steps: [Step: MLModel]
        let sounds: [Character: Int32]
        let style: [Float]
        let words: WordSounds
    }

    private let directory: URL
    private var loaded: Loaded?

    /// The folder written by scripts/prepare-voice-model.py.
    public init(directory: URL) { self.directory = directory }

    /// Takes seconds the first time after an install, a fraction of one later.
    public func prepare() throws {
        guard loaded == nil else { return }
        var steps: [Step: MLModel] = [:]
        for step in Step.allCases {
            let settings = MLModelConfiguration()
            settings.computeUnits = step.units
            steps[step] = try MLModel(contentsOf: directory.appending(path: "\(step.rawValue).mlmodelc"), configuration: settings)
        }
        let numbers = try JSONDecoder().decode([String: Int32].self, from: Data(contentsOf: directory.appending(path: "sounds.json")))
        let sounds = Dictionary(uniqueKeysWithValues: numbers.map { (Character($0.key), $0.value) })
        let style = try Data(contentsOf: directory.appending(path: "bella.bin")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard style.count == 510 * 256 else { throw CocoaError(.fileReadCorruptFile) }
        let letters = try LetterSounds(directory: directory)
        loaded = Loaded(steps: steps, sounds: sounds, style: style, words: WordSounds(
            words: try WordList(directory.appending(path: "words.txt")),
            names: try WordList(directory.appending(path: "names.txt")),
            marks: Set(sounds.keys.filter { !$0.isLetter && !$0.isWhitespace }),
            soundOut: letters.sounds
        ))
    }

    /// Gives back about 150 MB when iOS runs short.
    public func unload() { loaded = nil }

    public func samples(for sentence: String, speed: Float) throws -> [Float] {
        guard let loaded else { throw CocoaError(.fileNoSuchFile) }
        let spoken = try loaded.words.sounds(for: SpokenText.words(for: sentence)).replacingOccurrences(of: "ɾ", with: "T")
        guard !spoken.isEmpty else { return [] }
        // Bella comes out about 3 times quieter than Apple's voices. The curve keeps loud moments from clipping.
        return try audio(for: spoken, speed: speed, with: loaded).map { tanh($0 * 2.4) }
    }

    /// Six models in a row: what the sounds mean, how long each lasts, their melody, breath, voice, and sound wave.
    private func audio(for spoken: String, speed: Float, with loaded: Loaded) throws -> [Float] {
        let scalars = spoken.unicodeScalars.prefix(510)
        let sounds = [0] + scalars.compactMap { loaded.sounds[Character($0)] } + [0]
        // The voice has a row for every length of sentence.
        let row = loaded.style[(max(scalars.count - 1, 0) * 256)...].prefix(256)
        let timbre = Array(row.prefix(128)), manner = Array(row.suffix(128))

        func run(_ step: Step, _ inputs: [String: MLMultiArray]) throws -> any MLFeatureProvider {
            try Task.checkCancellation()
            guard let model = loaded.steps[step] else { throw CocoaError(.fileNoSuchFile) }
            return try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
        }

        let ids = try PaddedArrays.whole([1, sounds.count], sounds)
        let all = try PaddedArrays.whole([1, sounds.count], Array(repeating: 1, count: sounds.count))
        let mannerInput = try PaddedArrays.decimal([1, 128], manner, as: .float16)
        let meaning = try run(.albert, ["input_ids": ids, "attention_mask": all])
        let timing = try run(.durations, [
            "bert_dur": PaddedArrays.copy(meaning.array("bert_dur"), as: .float16),
            "input_ids": ids, "attention_mask": all, "style_s": mannerInput,
            "speed": PaddedArrays.decimal([1], [speed], as: .float16),
        ])
        let lengths = try PaddedArrays.floats(timing.array("duration"))
        guard lengths.allSatisfy(\.isFinite) else { throw CocoaError(.featureUnsupported) }
        // The sound each 25 ms belongs to.
        let owners = lengths.enumerated().flatMap { Array(repeating: $0.offset, count: Int(min(max($0.element.rounded(), 1), 2000))) }
        guard owners.count <= 2000 else { throw CocoaError(.featureUnsupported) }

        let melody = try run(.prosody, [
            "en": stretch(timing.array("d"), over: owners, soundsFirst: true), "style_s": mannerInput,
        ])
        let pitch = try melody.array("F0")
        let breath = try run(.noise, [
            "F0_curve": PaddedArrays.copy(pitch, as: .float32),
            "style_timbre": PaddedArrays.decimal([1, 128], timbre, as: .float32),
        ])
        let voiced = try run(.vocoder, [
            "asr": stretch(timing.array("t_en"), over: owners, soundsFirst: false),
            "F0_curve": PaddedArrays.copy(pitch, as: .float16),
            "N_pred": PaddedArrays.copy(melody.array("N"), as: .float16),
            "x_source_0": PaddedArrays.copy(breath.array("x_source_0"), as: .float16),
            "x_source_1": PaddedArrays.copy(breath.array("x_source_1"), as: .float16),
            "style_timbre": PaddedArrays.decimal([1, 128], timbre, as: .float16),
        ])
        let wave = try run(.tail, ["x_pre": PaddedArrays.copy(voiced.array("x_pre"), as: .float32)])
        return try PaddedArrays.floats(wave.array("audio"))
    }

    /// Repeats what each sound carries for as long as it lasts: `[1, features, time]`.
    private func stretch(_ source: MLMultiArray, over owners: [Int], soundsFirst: Bool) throws -> MLMultiArray {
        let compact = try PaddedArrays.copy(source, as: .float16)
        let (sounds, features) = soundsFirst
            ? (compact.shape[1].intValue, compact.shape[2].intValue)
            : (compact.shape[2].intValue, compact.shape[1].intValue)
        guard let last = owners.last, last < sounds else { throw CocoaError(.featureUnsupported) }
        let result = try PaddedArrays.zeros([1, features, owners.count], .float16)
        let from = compact.dataPointer.assumingMemoryBound(to: UInt16.self)
        let to = result.dataPointer.assumingMemoryBound(to: UInt16.self)
        for feature in 0..<features {
            for (time, sound) in owners.enumerated() {
                to[feature * owners.count + time] = from[soundsFirst ? sound * features + feature : feature * sounds + sound]
            }
        }
        return result
    }
}
