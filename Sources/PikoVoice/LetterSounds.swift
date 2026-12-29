// Ported from FluidAudio 0.18.8 (G2PModel), Apache 2.0, docs/licenses/Apache-2.0.txt. Changed for Piko.
import CoreML

/// Sounds out a word no list knows, such as a name, with a small model that reads its letters.
struct LetterSounds: @unchecked Sendable {
    private struct Numbers: Decodable {
        let grapheme_to_id: [String: Int32]
        let id_to_phoneme: [String: String]
    }
    private static let begin: Int32 = 1, end: Int32 = 2, unknown: Int32 = 3
    private let numbers: Numbers
    // MLModel predictions are safe to make from any thread.
    private let reader: MLModel, speaker: MLModel

    init(directory: URL) throws {
        numbers = try JSONDecoder().decode(Numbers.self, from: Data(contentsOf: directory.appending(path: "letters.json")))
        let settings = MLModelConfiguration()
        settings.computeUnits = .cpuOnly
        reader = try MLModel(contentsOf: directory.appending(path: "LettersIn.mlmodelc"), configuration: settings)
        speaker = try MLModel(contentsOf: directory.appending(path: "SoundsOut.mlmodelc"), configuration: settings)
    }

    func sounds(for word: String) throws -> String {
        let letters = [Self.begin] + word.map { numbers.grapheme_to_id[String($0)] ?? Self.unknown } + [Self.end]
        let read = try reader.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "input_ids": PaddedArrays.whole([1, letters.count], letters),
        ]))
        let meaning = try PaddedArrays.copy(read.array("encoder_hidden_states"), as: .float32)
        var said = [Self.begin]
        while said.count < 64 {
            let count = said.count
            let mask = (0..<count * count).map { $0 % count > $0 / count ? Float(-1e4) : 0 }
            let output = try speaker.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "decoder_input_ids": PaddedArrays.whole([1, count], said),
                "encoder_hidden_states": meaning,
                "position_ids": PaddedArrays.whole([1, count], (0..<count).map { Int32($0 + 2) }),
                "causal_mask": PaddedArrays.decimal([1, count, count], mask, as: .float32),
            ]))
            let scores = try PaddedArrays.floats(output.array("logits"))
            let last = scores.suffix(scores.count / count)
            guard let best = last.indices.max(by: { last[$0] < last[$1] }) else { break }
            let sound = Int32(best - last.startIndex)
            if sound == Self.end { break }
            said.append(sound)
        }
        return said.filter { $0 > Self.unknown }.compactMap { numbers.id_to_phoneme[String($0)] }.joined()
    }
}

extension MLFeatureProvider {
    func array(_ name: String) throws -> MLMultiArray {
        guard let array = featureValue(for: name)?.multiArrayValue else { throw CocoaError(.coderValueNotFound) }
        return array
    }
}
