import CoreML
import Foundation
import PikoKit

public enum MeaningEncoderError: Error {
    /// The app was built without `scripts/prepare-meaning-model.py` having been run.
    case modelMissing
    case badOutput
}

/// bge-small on the Neural Engine. Loads on first use.
public actor CoreMLMeaningEncoder: MeaningEncoder {
    public static let dimensions = 384
    public nonisolated let name = "bge-small-en-v1.5-int8"
    /// The model was trained with this in front of questions, and nothing in front of notes.
    private static let questionLead = "Represent this sentence for searching relevant passages: "

    private let directory: URL
    private var loaded: (model: MLModel, pieces: WordPieces)?

    /// `directory` holds the files `scripts/prepare-meaning-model.py` writes.
    public init(directory: URL) throws {
        for name in ["Meaning.mlmodelc", "MeaningWords.txt"] {
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) else {
                throw MeaningEncoderError.modelMissing
            }
        }
        self.directory = directory
    }

    public func vector(for text: String, isQuestion: Bool) async throws -> [Float] {
        let (model, pieces) = try await load()
        let ids = pieces.encode(isQuestion ? Self.questionLead + text : text)
        let padding = [Int32](repeating: 0, count: WordPieces.length - ids.count)
        let mask = [Int32](repeating: 1, count: ids.count) + padding
        let shape = [1, WordPieces.length]
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "tokens": MLMultiArray(MLShapedArray<Int32>(scalars: ids + padding, shape: shape)),
            "mask": MLMultiArray(MLShapedArray<Int32>(scalars: mask, shape: shape)),
        ])
        return try Self.run(model, input)
    }

    private func load() async throws -> (model: MLModel, pieces: WordPieces) {
        if let loaded { return loaded }
        let words = try String(contentsOf: directory.appendingPathComponent("MeaningWords.txt"), encoding: .utf8)
        guard let pieces = WordPieces(words: words) else { throw MeaningEncoderError.modelMissing }
        let configuration = MLModelConfiguration()
        // Never the GPU: a note can be saved in the background, where GPU work is refused.
        configuration.computeUnits = .cpuAndNeuralEngine
        let model = try await MLModel.load(contentsOf: directory.appendingPathComponent("Meaning.mlmodelc"),
                                           configuration: configuration)
        loaded = (model, pieces)
        return (model, pieces)
    }

    /// Synchronous on purpose: a call takes milliseconds, and the model never leaves this actor.
    private static func run(_ model: MLModel, _ input: any MLFeatureProvider) throws -> [Float] {
        let output = try model.prediction(from: input)
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue, array.count == dimensions else {
            throw MeaningEncoderError.badOutput
        }
        return MLShapedArray<Float>(converting: array).scalars
    }
}
