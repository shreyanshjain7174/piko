import Foundation

/// Turns one sentence into sound: 24,000 samples a second, one channel.
public protocol SentenceVoice: Sendable {
    /// Empty when there is nothing to say, such as a lone emoji.
    func samples(for sentence: String, speed: Float) async throws -> [Float]
}

/// Speaks a reply one sentence at a time, so the first words do not wait for the last ones.
public enum Narration {
    /// Longer sentences are cut at a comma or a space: Bella's openings turn robotic from about 16 seconds.
    static let longest = 200

    public static func sentences(in text: String) -> [String] {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, _, _, _ in
            guard var rest = part?.trimmingCharacters(in: .whitespacesAndNewlines)[...] else { return }
            while rest.count > longest {
                let head = rest.prefix(longest)
                let cut = head.lastIndex(of: ",") ?? head.lastIndex(of: " ") ?? head.index(before: head.endIndex)
                sentences.append(String(rest[...cut]).trimmingCharacters(in: .whitespaces))
                rest = rest[rest.index(after: cut)...]
            }
            let last = rest.trimmingCharacters(in: .whitespaces)
            if !last.isEmpty { sentences.append(last) }
        }
        return sentences
    }

    /// The next sentence is made while one plays. `play` returns false once Piko was told to stop.
    /// Returns what the voice failed to make, for another voice to say.
    public nonisolated(nonsending) static func speak(_ text: String, with voice: any SentenceVoice, speed: Float,
                                                     play: ([Float]) async -> Bool) async -> String? {
        let sentences = sentences(in: text)
        func make(_ index: Int) -> Task<[Float], any Error>? {
            guard sentences.indices.contains(index) else { return nil }
            return Task { try await voice.samples(for: sentences[index], speed: speed) }
        }
        var next = make(0)
        for index in sentences.indices {
            guard let sound = try? await next?.value else { return sentences[index...].joined(separator: " ") }
            next = make(index + 1)
            if sound.isEmpty { continue }
            guard await play(sound) else {
                next?.cancel()
                return nil
            }
        }
        return nil
    }
}
