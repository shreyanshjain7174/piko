import Foundation

/// Splits text the way the sentence model was trained: lower case, no accents, punctuation apart,
/// then each word cut into the longest pieces the model knows.
struct WordPieces: Sendable {
    /// Every input is padded or cut to this length. Roughly 200 spoken words.
    static let length = 256

    private let ids: [String: Int32]
    private let start: Int32
    private let end: Int32
    private let unknown: Int32

    init?(words: String) {
        var ids: [String: Int32] = [:]
        for (index, word) in words.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where !word.isEmpty {
            ids[String(word)] = Int32(index)
        }
        guard let start = ids["[CLS]"], let end = ids["[SEP]"], let unknown = ids["[UNK]"] else { return nil }
        self.ids = ids
        self.start = start
        self.end = end
        self.unknown = unknown
    }

    /// Token ids without padding: `[CLS] ... [SEP]`, at most `length` of them.
    func encode(_ text: String) -> [Int32] {
        var tokens = [start]
        for word in Self.words(in: text) {
            tokens += pieces(of: word)
            if tokens.count >= Self.length { break }
        }
        return Array(tokens.prefix(Self.length - 1)) + [end]
    }

    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = String.UnicodeScalarView()
        func finish() {
            if !current.isEmpty { words.append(String(current)) }
            current = String.UnicodeScalarView()
        }
        for scalar in text.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .format, .privateUse, .unassigned: continue
            case .control where !scalar.properties.isWhitespace: continue
            default: break
            }
            if scalar.properties.isWhitespace {
                finish()
            } else if standsAlone(scalar) {
                finish()
                words.append(String(scalar))
            } else {
                current.append(scalar)
            }
        }
        finish()
        return words
    }

    /// Punctuation, ASCII symbols and Chinese characters are words of their own.
    private static func standsAlone(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 33...47, 58...64, 91...96, 123...126: return true
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2CEAF, 0x2F800...0x2FA1F: return true
        default: break
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }

    private func pieces(of word: String) -> [Int32] {
        let letters = Array(word.unicodeScalars)
        guard letters.count <= 100 else { return [unknown] }
        var found: [Int32] = []
        var from = 0
        while from < letters.count {
            var to = letters.count
            var match: Int32?
            while to > from {
                var piece = String.UnicodeScalarView(letters[from..<to])
                if from > 0 { piece.insert(contentsOf: "##".unicodeScalars, at: piece.startIndex) }
                if let id = ids[String(piece)] { match = id; break }
                to -= 1
            }
            guard let match else { return [unknown] }
            found.append(match)
            from = to
        }
        return found
    }
}
