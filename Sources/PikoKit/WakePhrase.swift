import Foundation

/// Finds "Hey Piko" in what the phone heard while it was only waiting to be called.
public enum WakePhrase {
    /// What was said after the last "Hey Piko": empty when nothing followed yet, nil when Piko was not called.
    /// Speech recognition does not know the name, so the spellings it writes instead count too.
    public static func request(in heard: String) -> String? {
        let call = /\b(?:hey|hi|ok|okay)[\s,.!]+(?:piko|pico|picko|pikko|peeko|peko)\b[\s,.!?]*/.ignoresCase()
        guard let last = heard.matches(of: call).last else { return nil }
        return heard[last.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
