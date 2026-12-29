// Ported from FluidAudio 0.18.8 (KokoroAneEnglishPhonemizer, EnglishInitialisms), Apache 2.0,
// docs/licenses/Apache-2.0.txt. Changed for Piko.
import Foundation

/// How each word sounds, in the alphabet Bella was trained on. Known words come from the word lists,
/// the rest are sounded out letter by letter.
struct WordSounds: Sendable {
    let words: WordList
    /// Minds capitals: "NASA", "OK", and single letters.
    let names: WordList
    /// The marks Bella pauses at.
    let marks: Set<Character>
    let soundOut: @Sendable (String) throws -> String

    func sounds(for text: String) throws -> String {
        let tokens = Self.tokens(in: text)
        var parts: [String] = []
        for (index, token) in tokens.enumerated() {
            if token.count == 1, let mark = token.first, !mark.isLetter, !mark.isNumber {
                guard marks.contains(mark) else { continue }
                if parts.isEmpty { parts.append(token) } else { parts[parts.count - 1] += token }
            } else if let weak = try littleWord(token, before: tokens.dropFirst(index + 1).first, opens: parts.isEmpty) {
                parts.append(weak)
            } else {
                let sounds = try resolve(token)
                if !sounds.isEmpty { parts.append(sounds) }
            }
        }
        return parts.contains { $0.contains(where: \.isLetter) } ? parts.joined(separator: " ") : ""
    }

    /// "a", "the" and "to" are said lightly, and lean on the word after them.
    private func littleWord(_ token: String, before next: String?, opens: Bool) throws -> String? {
        guard let next, next.first?.isLetter == true else { return nil }
        if token == "a" || (token == "A" && opens) { return "ɐ" }
        let lowered = token.lowercased()
        guard lowered == "the" || lowered == "to" else { return nil }
        let vowel = try resolve(next).first { !"ˈˌ".contains($0) }.map("AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ".contains) ?? false
        return lowered == "the" ? (vowel ? "ði" : "ðə") : (vowel ? "tʊ" : "tə")
    }

    private func resolve(_ word: String) throws -> String {
        if let known = known(word) { return known }
        if word.contains("-") {
            let parts = try word.split(separator: "-").map { try resolve(String($0)) }
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        return try soundOut(word.lowercased())
    }

    private func known(_ word: String) -> String? {
        if word.lowercased() == "piko" { return "pˈikO" }
        // Their entries are not read as letters.
        if word == "AI" || word == "US" { return spell(word) }
        if let sounds = names[word] ?? words[word.lowercased()] { return sounds }
        if (2...5).contains(word.count), word.allSatisfy({ $0.isASCII && $0.isUppercase }) { return spell(word) }
        // Riya is unknown, mom's is mom and an s.
        guard word.lowercased().hasSuffix("'s"), let stem = known(String(word.dropLast(2))), let last = stem.last else { return nil }
        return stem + ("ptkfθ".contains(last) ? "s" : "szʃʒʧʤ".contains(last) ? "ᵻz" : "z")
    }

    private func spell(_ word: String) -> String? {
        let letters = word.compactMap { names[String($0)] }
        return letters.count == word.count ? letters.joined(separator: " ") : nil
    }

    /// Words keep their inner apostrophes and hyphens. Every mark stands alone.
    static func tokens(in text: String) -> [String] {
        let characters = text.map { "’‘ʼ".contains($0) ? "'" : $0 }
        var tokens: [String] = [], word = ""
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if character.isLetter || character.isNumber || ((character == "'" || character == "-") && !word.isEmpty && next.isLetter) {
                word.append(character)
                continue
            }
            if !word.isEmpty { tokens.append(word); word = "" }
            if !character.isWhitespace { tokens.append(String(character)) }
        }
        return word.isEmpty ? tokens : tokens + [word]
    }
}

/// "word<tab>sounds" lines sorted by their bytes, looked up by halving straight from the file, so 188,000
/// words cost almost no memory and no loading time.
struct WordList: Sendable {
    private let file: Data

    init(_ url: URL) throws { file = try Data(contentsOf: url, options: .alwaysMapped) }

    subscript(word: String) -> String? {
        let key = Array(word.utf8) + [0x09]
        return file.withUnsafeBytes { bytes in
            var low = 0, high = bytes.count
            while low < high {
                var start = (low + high) / 2
                while start > low, bytes[start - 1] != 0x0A { start -= 1 }
                var end = start
                while end < bytes.count, bytes[end] != 0x0A { end += 1 }
                let line = bytes[start..<end]
                if line.starts(with: key) { return String(decoding: line.dropFirst(key.count), as: UTF8.self) }
                if line.lexicographicallyPrecedes(key) { low = end + 1 } else { high = start }
            }
            return nil
        }
    }
}
