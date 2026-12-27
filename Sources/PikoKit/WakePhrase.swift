import Foundation

/// Finds "Hey Piko" in what the phone heard while it was only waiting to be called.
public enum WakePhrase {
    /// What was said after the last "Hey Piko": empty when nothing followed yet, nil when Piko was not called.
    /// Speech recognition does not know the name, so the spellings it writes instead count too.
    public static func request(in heard: String) -> String? {
        let call = /\b(?:hey|hi|ok|okay)[\s,.!]+(?:piko|pico|picko|pikko|peeko|peko|biko)\b[\s,.!?]*/.ignoresCase()
        guard let last = heard.matches(of: call).last else { return nil }
        return heard[last.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Hey Piko, set a timer" said after tapping Talk: the request without the call. A bare call stays,
    /// so Piko can greet back, and a name later in the sentence is part of what was said.
    public static func droppingLeadingCall(_ said: String) -> String {
        let call = /^\s*(?:hey|hi|ok|okay)[\s,.!]+(?:piko|pico|picko|pikko|peeko|peko|biko)\b[\s,.!?]*/.ignoresCase()
        guard let found = said.firstMatch(of: call), found.range.upperBound < said.endIndex else { return said }
        return String(said[found.range.upperBound...])
    }
}
