import Foundation

/// Pure parsers and URL builders for phone action `ToolCall.text` payloads.
/// Kept in `PikoBrain` so every action contract is unit-tested on macOS without UIKit.
public enum PhoneActionParser {
    public struct MessageDraft: Sendable, Equatable {
        public let recipient: String?
        public let body: String

        public init(recipient: String?, body: String) {
            self.recipient = recipient
            self.body = body
        }
    }

    public struct MailDraft: Sendable, Equatable {
        public let recipient: String?
        public let subject: String
        public let body: String

        public init(recipient: String?, subject: String, body: String) {
            self.recipient = recipient
            self.subject = subject
            self.body = body
        }
    }

    public struct MapsRequest: Sendable, Equatable {
        public let query: String
        public let isDirections: Bool

        public init(query: String, isDirections: Bool) {
            self.query = query
            self.isDirections = isDirections
        }
    }

    public struct TimerRequest: Sendable, Equatable {
        public let durationSeconds: TimeInterval
        public let label: String?

        public init(durationSeconds: TimeInterval, label: String?) {
            self.durationSeconds = durationSeconds
            self.label = label
        }
    }

    public enum MusicCommand: Sendable, Equatable {
        case play(String)
        case pause
        case resume
        case next
        case previous
    }

    public struct ShortcutRequest: Sendable, Equatable {
        public let name: String
        public let input: String?

        public init(name: String, input: String?) {
            self.name = name
            self.input = input
        }
    }

    // MARK: - Message

    public static func message(from raw: String) -> MessageDraft? {
        let cleaned = stripLeads(raw.trimmingCharacters(in: .whitespacesAndNewlines), leads: [
            "draft a text to ", "draft text to ", "draft a message to ", "draft message to ",
            "send a text to ", "send text to ", "send a message to ", "send message to ",
            "text ", "message ", "sms ", "to ",
        ])
        guard !cleaned.isEmpty else { return nil }

        for separator in [":", " — ", " - "] {
            if let range = cleaned.range(of: separator) {
                let left = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = cleaned[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidRecipient(left), !right.isEmpty {
                    return MessageDraft(recipient: left, body: right)
                }
            }
        }

        for connector in [" saying ", " that "] {
            if let range = cleaned.range(of: connector, options: .caseInsensitive) {
                let left = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = cleaned[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidRecipient(left), !right.isEmpty {
                    return MessageDraft(recipient: left, body: right)
                }
            }
        }

        return MessageDraft(recipient: nil, body: cleaned)
    }

    public static func isPhoneNumber(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let allowed = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "+-() ."))
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        let digits = trimmed.unicodeScalars.filter(CharacterSet.decimalDigits.contains).count
        return (7...15).contains(digits)
    }

    // MARK: - Mail

    public static func mail(from raw: String) -> MailDraft? {
        let cleaned = stripLeads(raw.trimmingCharacters(in: .whitespacesAndNewlines), leads: [
            "draft an email to ", "draft email to ", "draft a mail to ", "draft mail to ",
            "send an email to ", "send email to ", "send a mail to ", "send mail to ",
            "email ", "mail ", "to ",
        ])
        guard !cleaned.isEmpty else { return nil }

        let pipeParts = cleaned.components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if pipeParts.count >= 2, isValidRecipient(pipeParts[0]) {
            let subject = pipeParts[1]
            let body = pipeParts.count >= 3 ? pipeParts.dropFirst(2).joined(separator: " | ") : ""
            return MailDraft(recipient: pipeParts[0], subject: subject, body: body)
        }

        if let aboutRange = cleaned.range(of: " about ", options: .caseInsensitive) {
            let left = cleaned[..<aboutRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = cleaned[aboutRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidRecipient(left), !right.isEmpty {
                if let colon = right.range(of: ":") {
                    let subject = right[..<colon.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                    let body = right[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                    return MailDraft(recipient: left, subject: subject, body: body)
                }
                return MailDraft(recipient: left, subject: right, body: "")
            }
        }

        if let colon = cleaned.range(of: ":") {
            let left = cleaned[..<colon.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = cleaned[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidRecipient(left), !right.isEmpty {
                return MailDraft(recipient: left, subject: "", body: right)
            }
        }

        return MailDraft(recipient: nil, subject: "", body: cleaned)
    }

    public static func isEmailAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              !hasLineBreakOrNull(trimmed) else {
            return false
        }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return false
        }
        return true
    }

    public static func mailtoURL(from draft: MailDraft, resolvedEmail: String? = nil) -> URL? {
        let rawAddress = resolvedEmail ?? (draft.recipient.flatMap { isEmailAddress($0) ? $0 : nil }) ?? ""
        let address = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty, !isEmailAddress(address) { return nil }
        guard !hasLineBreakOrNull(draft.subject) else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        var items: [URLQueryItem] = []
        if !draft.subject.isEmpty { items.append(URLQueryItem(name: "subject", value: draft.subject)) }
        if !draft.body.isEmpty { items.append(URLQueryItem(name: "body", value: draft.body)) }
        if !items.isEmpty { components.queryItems = items }
        return components.url
    }

    // MARK: - Maps

    public static func maps(from raw: String) -> MapsRequest? {
        let cleaned = stripLeads(raw.trimmingCharacters(in: .whitespacesAndNewlines), leads: [
            "open maps for ", "open maps to ", "open maps ", "open in maps ", "in maps ", "maps ",
        ])
        guard !cleaned.isEmpty else { return nil }

        let directionLeads = [
            "get me directions to", "get directions to", "directions to", "navigate to", "route to",
            "how do i get to", "take me to", "drive to", "walk to", "go to",
        ]
        let lowered = cleaned.lowercased()
        for lead in directionLeads {
            if lowered == lead { return nil }
            if lowered.hasPrefix(lead + " ") {
                // Spoken questions ("How do I get to Cubbon Park?") must not leak "?" into daddr.
                let destination = String(cleaned.dropFirst(lead.count + 1))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "?.!")))
                guard !destination.isEmpty else { return nil }
                return MapsRequest(query: destination, isDirections: true)
            }
        }

        let bareSearchLeads: Set<String> = ["find", "search", "search for", "show", "show me", "where is", "locate"]
        guard !bareSearchLeads.contains(lowered) else { return nil }
        let searchQuery = stripLeads(cleaned, leads: [
            "find ", "search for ", "search ", "show me ", "show ", "where is ", "locate ",
        ])
        guard !searchQuery.isEmpty else { return nil }
        return MapsRequest(query: searchQuery, isDirections: false)
    }

    public static func mapsURL(from raw: String) -> URL? {
        guard let request = maps(from: raw), !hasLineBreakOrNull(request.query) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "maps"
        components.host = ""
        components.queryItems = [
            URLQueryItem(name: request.isDirections ? "daddr" : "q", value: request.query),
        ]
        return components.url
    }

    // MARK: - Timer

    private static let maxTimerSeconds: TimeInterval = 24 * 3_600
    private static let timerNumberWords: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "forty-five": 45, "sixty": 60,
    ]
    private static let timerUnitPattern = try! NSRegularExpression(
        pattern: #"\b(\d+(?:\.\d+)?|a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty-five|forty|sixty)\s*-?\s*(hours?|hrs?|hr|h|minutes?|mins?|min|m|seconds?|secs?|sec|s)\b"#,
        options: .caseInsensitive
    )
    private static let halfHourPattern = try! NSRegularExpression(
        pattern: #"\bhalf\s+(?:an\s+)?hour\b"#,
        options: .caseInsensitive
    )

    static func timerDurationCount(in raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return timerDurations(in: trimmed).ranges.count
    }

    private static func timerDurations(in trimmed: String) -> (totalSeconds: TimeInterval, ranges: [Range<String.Index>]) {
        var totalSeconds: TimeInterval = 0
        var consumedRanges: [Range<String.Index>] = []
        let nsRange = NSRange(trimmed.startIndex..., in: trimmed)

        for match in halfHourPattern.matches(in: trimmed, range: nsRange) {
            if let range = Range(match.range, in: trimmed) {
                totalSeconds += 1_800
                consumedRanges.append(range)
            }
        }

        for match in timerUnitPattern.matches(in: trimmed, range: nsRange) {
            guard let fullRange = Range(match.range, in: trimmed),
                  !consumedRanges.contains(where: { $0.overlaps(fullRange) }),
                  let numberRange = Range(match.range(at: 1), in: trimmed),
                  let unitRange = Range(match.range(at: 2), in: trimmed) else { continue }
            let numberToken = trimmed[numberRange].lowercased()
            guard let count = Double(numberToken) ?? timerNumberWords[numberToken], count > 0 else { continue }
            let unit = trimmed[unitRange].lowercased()
            let multiplier: TimeInterval
            if unit.hasPrefix("h") {
                multiplier = 3_600
            } else if unit.hasPrefix("m") {
                multiplier = 60
            } else {
                multiplier = 1
            }
            totalSeconds += count * multiplier
            consumedRanges.append(fullRange)
        }

        return (totalSeconds, consumedRanges)
    }

    public static func timer(from raw: String) -> TimerRequest? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let (totalSeconds, consumedRanges) = timerDurations(in: trimmed)

        let rounded = totalSeconds.rounded()
        guard rounded >= 1, rounded <= maxTimerSeconds else { return nil }

        var remainder = trimmed
        for range in consumedRanges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            remainder.removeSubrange(range)
        }
        remainder = stripLeads(
            remainder
                .replacingOccurrences(of: #"[\s,:-]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            leads: [
                "set a timer for ", "start a timer for ", "set timer for ", "start timer for ",
                "set a timer ", "start a timer ", "set timer ", "start timer ",
                "set a ", "start a ", "set ", "start ",
                "timer for ", "timer called ", "timer named ", "timer ",
                "and ", "for ", "called ", "named ",
            ]
        )
        let trailingNoise = [" timer", " and", " for"]
        for suffix in trailingNoise where remainder.lowercased().hasSuffix(suffix) {
            remainder = String(remainder.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let label = remainder.isEmpty ? nil : remainder
        return TimerRequest(durationSeconds: rounded, label: label)
    }

    public static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded()))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if minutes > 0 { parts.append(minutes == 1 ? "1 minute" : "\(minutes) minutes") }
        if secs > 0 { parts.append(secs == 1 ? "1 second" : "\(secs) seconds") }
        return parts.joined(separator: " ")
    }

    // MARK: - Music

    public static func music(from raw: String) -> MusicCommand? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        switch lowered {
        case "pause", "pause music", "pause the music", "stop", "stop music", "stop the music":
            return .pause
        case "resume", "resume music", "resume the music", "continue music", "unpause", "unpause music":
            return .resume
        case "next", "next song", "next track", "skip", "skip song", "skip track":
            return .next
        case "previous", "previous song", "previous track", "last song", "go back":
            return .previous
        default:
            break
        }

        let query = stripLeads(trimmed, leads: [
            "start playing ", "play the playlist ", "play playlist ", "play the song ", "play song ",
            "play the album ", "play album ", "play music by ", "play ", "put on ", "listen to ",
        ])
        guard !query.isEmpty, !isConversationalPlay(query) else { return nil }
        return .play(query)
    }

    /// "Play a game with me", "play devil's advocate", "play outside": a turn of phrase, not music.
    /// Phrases block anything that starts with them; single words only alone or before "with"
    /// so titles such as "Nice For What" still play.
    private static func isConversationalPlay(_ query: String) -> Bool {
        let text = query.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
        let phrases = ["a game", "with me", "devil's advocate", "hard to get", "it cool", "it safe", "pretend"]
        if phrases.contains(where: { text == $0 || text.hasPrefix($0 + " ") }) { return true }
        let words = ["outside", "along", "nice", "fair", "dead", "games"]
        return words.contains(where: { text == $0 || text.hasPrefix($0 + " with ") })
    }

    // MARK: - Contact

    public static func contact(from raw: String) -> String? {
        var cleaned = stripLeads(raw.trimmingCharacters(in: .whitespacesAndNewlines), leads: [
            "look up contact for ", "look up contact ", "lookup contact for ", "lookup contact ",
            "look up ", "lookup ", "find contact for ", "find contact ",
            "get contact for ", "get contact ", "search contacts for ", "contact info for ",
            "contact for ", "contact ", "phone number for ", "number for ", "email address for ",
            "email for ",
        ])
        for suffix in [
            " in my contacts", " in contacts", "'s phone number", "’s phone number",
            "'s number", "’s number", "'s email", "’s email", "'s contact", "’s contact",
        ] where cleaned.lowercased().hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - Shortcut

    public static func shortcut(from raw: String) -> ShortcutRequest? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var rawName = trimmed
        var input: String?
        if let colon = trimmed.range(of: ":") {
            let left = trimmed[..<colon.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = trimmed[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty {
                rawName = left
                input = right
            }
        } else if let withRange = trimmed.range(of: " with ", options: .caseInsensitive) {
            let left = trimmed[..<withRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = trimmed[withRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty {
                rawName = left
                input = right
            }
        }

        var name = stripLeads(rawName, leads: ["run my ", "run the ", "run ", "my ", "the "])
        if name.lowercased().hasSuffix(" shortcut") {
            name = String(name.dropLast(" shortcut".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !name.isEmpty, !hasLineBreakOrNull(name) else { return nil }
        return ShortcutRequest(name: name, input: input)
    }

    public static func shortcutURL(from raw: String) -> URL? {
        guard let request = shortcut(from: raw) else { return nil }
        var components = URLComponents(string: "shortcuts://run-shortcut")
        var items = [URLQueryItem(name: "name", value: request.name)]
        if let input = request.input, !input.isEmpty {
            items.append(URLQueryItem(name: "input", value: "text"))
            items.append(URLQueryItem(name: "text", value: input))
        }
        components?.queryItems = items
        return components?.url
    }

    // MARK: - Helpers

    private static func hasLineBreakOrNull(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" })
    }

    private static func isValidRecipient(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.count <= 80 && !hasLineBreakOrNull(text)
    }

    private static func stripLeads(_ text: String, leads: [String]) -> String {
        var current = text
        for _ in 0..<3 {
            let lowered = current.lowercased()
            guard let lead = leads.first(where: lowered.hasPrefix) else { break }
            current = String(current.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return current
    }
}
