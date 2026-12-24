import Foundation

/// Turns words into the ids the picture model's text half reads.
///
/// SigLIP 2 uses Gemma's byte-pair tokenizer. `scripts/prepare-picture-model.py` writes only what
/// encoding needs (characters, byte fallbacks and merges) as sorted rows, so the file is memory
/// mapped and searched in place instead of parsing a 34 MB JSON file at launch.
public struct PictureTokenizer: Sendable {
    public enum Failure: Error { case unreadable }

    /// The model's fixed input length.
    public static let length = 64
    static let endOfText: UInt32 = 1
    static let padding: UInt32 = 0

    private static let magic = Data("PKTK0001".utf8)
    private let data: Data
    private let characterCount: Int
    private let mergeCount: Int
    private let charactersAt = 16
    private let fallbacksAt: Int
    private let mergesAt: Int

    public init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count > 16, data.prefix(8) == Self.magic else { throw Failure.unreadable }
        self.data = data
        characterCount = Int(Self.word(data, 8))
        mergeCount = Int(Self.word(data, 12))
        fallbacksAt = charactersAt + characterCount * 8
        mergesAt = fallbacksAt + 256 * 4
        guard data.count == mergesAt + mergeCount * 16 else { throw Failure.unreadable }
    }

    /// Always `length` ids: the text, an end marker, then padding. Longer text is cut.
    public func encode(_ text: String) -> [Int32] {
        var ids = merged(text)
        if ids.count > Self.length - 1 { ids.removeSubrange((Self.length - 1)...) }
        ids.append(Self.endOfText)
        ids.append(contentsOf: repeatElement(Self.padding, count: Self.length - ids.count))
        return ids.map(Int32.init(bitPattern:))
    }

    private func merged(_ text: String) -> [UInt32] {
        // The model was trained on lowercase text.
        let text = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: "\u{2581}")
        var ids: [UInt32] = []
        for scalar in text.unicodeScalars {
            if let id = character(scalar.value) {
                ids.append(id)
            } else {
                ids.append(contentsOf: String(scalar).utf8.map { Self.word(data, fallbacksAt + Int($0) * 4) })
            }
        }
        // Spoken requests are short, so rescanning after each merge stays cheap.
        while ids.count > 1 {
            var best: (rank: UInt32, index: Int, id: UInt32)?
            for index in 0..<(ids.count - 1) {
                guard let merge = merge(ids[index], ids[index + 1]) else { continue }
                if best.map({ merge.rank < $0.rank }) ?? true { best = (merge.rank, index, merge.id) }
            }
            guard let best else { break }
            ids[best.index] = best.id
            ids.remove(at: best.index + 1)
        }
        return ids
    }

    private func character(_ scalar: UInt32) -> UInt32? {
        var low = 0, high = characterCount
        while low < high {
            let middle = (low + high) / 2
            let offset = charactersAt + middle * 8
            let value = Self.word(data, offset)
            if value == scalar { return Self.word(data, offset + 4) }
            if value < scalar { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    private func merge(_ left: UInt32, _ right: UInt32) -> (rank: UInt32, id: UInt32)? {
        var low = 0, high = mergeCount
        while low < high {
            let middle = (low + high) / 2
            let offset = mergesAt + middle * 16
            let pair = (Self.word(data, offset), Self.word(data, offset + 4))
            if pair == (left, right) { return (Self.word(data, offset + 8), Self.word(data, offset + 12)) }
            if pair < (left, right) { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    private static func word(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
