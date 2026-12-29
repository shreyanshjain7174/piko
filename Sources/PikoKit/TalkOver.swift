import Foundation

/// Someone talking while Piko speaks. The microphone may still hear a little of Piko itself, so only
/// words that Piko is not saying count.
public enum TalkOver {
    /// Enough on their own. Any other single word may be Piko misheard, such as a name.
    private static let clear: Set<String> = ["stop", "wait", "enough", "no", "yes", "yeah", "ok", "okay", "hey"]
    /// Sounds people make while listening. They mean "go on".
    private static let listening: Set<String> = ["um", "umm", "uh", "uhh", "hm", "hmm", "mm", "mmm", "mhm", "ah", "oh"]

    public static func isHeard(in heard: String, while piko: String) -> Bool {
        let own = words(piko)
        // The last word can still be half heard: "sc" while Piko says "scatters".
        // Digits do not count: "3 and a half" can be heard as "3.5".
        let theirs = Set(words(heard, spellingNumbers: false)).filter { word in
            !listening.contains(word) && Int(word) == nil && !own.contains { $0.hasPrefix(word) }
        }
        return theirs.count > 1 || !theirs.isDisjoint(with: clear)
    }

    /// Numbers are spelled out, because "7:30" can be heard as "seven thirty".
    private static func words(_ text: String, spellingNumbers: Bool = true) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.flatMap { word -> [String] in
            guard spellingNumbers, let number = Int(word) else { return [String(word)] }
            return words(NumberFormatter.localizedString(from: number as NSNumber, number: .spellOut), spellingNumbers: false)
        }
    }
}
