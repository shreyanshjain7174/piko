import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// Puts pictures and words in one space, where a photo of a tree sits near "under a tree".
/// Every vector is unit length, so closeness is a dot product.
public protocol PictureEncoder: Sendable {
    func vector(for image: CGImage) async throws -> [Float]
    func vector(for text: String) async throws -> [Float]
}

public enum PictureEncoderError: Error {
    /// The app was built without `scripts/prepare-picture-model.py` having been run.
    case modelMissing
    case badImage
    case badOutput
}

/// SigLIP 2 on the Neural Engine. Each half loads on first use and can be let go separately:
/// indexing needs only the picture half, a question only the text half.
public actor CoreMLPictureEncoder: PictureEncoder {
    public static let dimensions = 768
    /// Stored with every vector, so a new model re-indexes instead of mixing two spaces.
    public static let name = "siglip2-b16-256-int8"
    private static let side = 256

    private let directory: URL
    private var vision: MLModel?
    private var text: MLModel?
    private var tokenizer: PictureTokenizer?

    /// `directory` holds the files `scripts/prepare-picture-model.py` writes.
    public init(directory: URL) throws {
        for name in ["PictureVision.mlmodelc", "PictureText.mlmodelc", "PictureTokens.bin"] {
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) else {
                throw PictureEncoderError.modelMissing
            }
        }
        self.directory = directory
    }

    public func vector(for image: CGImage) async throws -> [Float] {
        let model = try await loadVision()
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: Self.pixels(image))])
        return try Self.run(model, input)
    }

    public func vector(for text: String) async throws -> [Float] {
        let model = try await loadText()
        let tokenizer = try loadTokenizer()
        let tokens = MLShapedArray<Int32>(scalars: tokenizer.encode(text), shape: [1, PictureTokenizer.length])
        let input = try MLDictionaryFeatureProvider(dictionary: ["tokens": MLMultiArray(tokens)])
        return try Self.run(model, input)
    }

    /// Lets both halves go under memory pressure; they load again when needed.
    public func unload() {
        vision = nil
        text = nil
        tokenizer = nil
    }

    private func loadVision() async throws -> MLModel {
        if let vision { return vision }
        let loaded = try await Self.load(directory.appendingPathComponent("PictureVision.mlmodelc"))
        vision = loaded
        return loaded
    }

    private func loadText() async throws -> MLModel {
        if let text { return text }
        let loaded = try await Self.load(directory.appendingPathComponent("PictureText.mlmodelc"))
        text = loaded
        return loaded
    }

    private func loadTokenizer() throws -> PictureTokenizer {
        if let tokenizer { return tokenizer }
        let loaded = try PictureTokenizer(contentsOf: directory.appendingPathComponent("PictureTokens.bin"))
        tokenizer = loaded
        return loaded
    }

    private static func load(_ url: URL) async throws -> MLModel {
        let configuration = MLModelConfiguration()
        // Never the GPU: indexing continues in the background, where GPU work is refused.
        configuration.computeUnits = .cpuAndNeuralEngine
        return try await MLModel.load(contentsOf: url, configuration: configuration)
    }

    /// Synchronous on purpose: a call takes milliseconds, and the model never leaves this actor.
    private static func run(_ model: MLModel, _ input: any MLFeatureProvider) throws -> [Float] {
        let output = try model.prediction(from: input)
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue, array.count == dimensions else {
            throw PictureEncoderError.badOutput
        }
        return MLShapedArray<Float>(converting: array).scalars
    }

    /// Squashed to a square like the model's own training images; cropping would lose people at the edges.
    static func pixels(_ image: CGImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let buffer else { throw PictureEncoderError.badImage }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw PictureEncoderError.badImage }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return buffer
    }
}
