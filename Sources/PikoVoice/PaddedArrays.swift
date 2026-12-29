// Ported from FluidAudio 0.18.8 (KokoroAneArrays), Apache 2.0, docs/licenses/Apache-2.0.txt. Changed for Piko.
import CoreML

/// Inputs for Core ML with room to spare after the last number. On iOS 27 the CPU code reads a few bytes
/// past the end of an input, and crashes when that memory belongs to nobody (FluidAudio issue 889).
enum PaddedArrays {
    private static let spareBytes = 16_384

    static func zeros(_ shape: [Int], _ type: MLMultiArrayDataType) throws -> MLMultiArray {
        let bytes = shape.reduce(1, *) * (type == .float16 ? 2 : 4) + spareBytes
        let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        var strides = Array(repeating: 1, count: shape.count)
        for i in shape.indices.dropLast().reversed() { strides[i] = strides[i + 1] * shape[i + 1] }
        return try MLMultiArray(dataPointer: memory, shape: shape as [NSNumber], dataType: type,
                                strides: strides as [NSNumber], deallocator: { $0.deallocate() })
    }

    static func whole(_ shape: [Int], _ values: [Int32]) throws -> MLMultiArray {
        let array = try zeros(shape, .int32)
        array.dataPointer.assumingMemoryBound(to: Int32.self).update(from: values, count: values.count)
        return array
    }

    static func decimal(_ shape: [Int], _ values: [Float], as type: MLMultiArrayDataType) throws -> MLMultiArray {
        let array = try zeros(shape, .float32)
        array.dataPointer.assumingMemoryBound(to: Float.self).update(from: values, count: values.count)
        return type == .float32 ? array : try copy(array, as: type)
    }

    /// Also for handing one model's output to the next: an output has no spare room.
    static func copy(_ source: MLMultiArray, as type: MLMultiArrayDataType) throws -> MLMultiArray {
        let array = try zeros(source.shape.map(\.intValue), type)
        source.transfer(to: array)
        return array
    }

    static func floats(_ source: MLMultiArray) throws -> [Float] {
        let array = try copy(source, as: .float32)
        return Array(UnsafeBufferPointer(start: array.dataPointer.assumingMemoryBound(to: Float.self), count: array.count))
    }
}
