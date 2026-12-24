import Foundation
import NaturalLanguage

/// What someone said about a photo or video they half remember.
public struct MomentQuery: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case any, photo, video }

    /// What the picture would look like, in the words the picture model compares against.
    public var scene: String
    /// What was said before a correction. Still counts, but less than `scene`.
    public var earlier: String?
    public var kind: Kind
    public var isSelfie: Bool
    public var wantsScreenshot: Bool
    public var dates: DateInterval?
    /// Names said, as said. Not all of them are known.
    public var people: [String] = []
    /// "Me under a tree".
    public var showsOwner = false
    /// What was said or sung in the video.
    public var heard: String?

    public init(scene: String, kind: Kind = .any, isSelfie: Bool = false,
                wantsScreenshot: Bool = false, dates: DateInterval? = nil) {
        self.scene = scene
        self.kind = kind
        self.isSelfie = isSelfie
        self.wantsScreenshot = wantsScreenshot
        self.dates = dates
    }
}

extension MomentQuery {
    private static let media = #"(?:photos?|pictures?|pics?|selfies?|videos?|clips?|images?|snaps?|screenshots?)"#

    /// Nil unless the request clearly asks to find a photo or video already taken. Taking, sending
    /// or being reminded about one belongs to other abilities.
    public static func parse(_ request: String, now: Date = .now, calendar: Calendar = .current) -> MomentQuery? {
        let text = opened(request)
        guard matches(#"\b\#(media)\b"#, text) else { return nil }
        let asks = #"^(?:can you |could you |please |i want to |i need to |help me )*(?:find|show|search|look for|get me|pull up|bring up|open|where(?:'s| is| are)|which|see|do i have|i(?:'m| am) looking for|there (?:was|is)|remember|the|that|those|my|our)\b"#
        guard matches(asks, text) else { return nil }
        return described(text, now: now, calendar: calendar).naming(likelyNames(in: request))
    }

    /// Adds a detail to an earlier description: "no, it was at night".
    public static func refine(_ query: MomentQuery, with said: String, now: Date = .now,
                              calendar: Calendar = .current) -> MomentQuery {
        let detail = replacing(#"^(?:no|nope|not (?:it|that|this|those)(?: one)?|it was|it's|it is|actually)\b[\s,.]*"#,
                               in: opened(said), with: "", repeating: true)
        var query = query
        let correction = described(detail, now: now, calendar: calendar).naming(likelyNames(in: said))
        if !correction.scene.isEmpty {
            query.earlier = query.scene
            query.scene = correction.scene
        }
        if correction.kind != .any { query.kind = correction.kind }
        query.isSelfie = query.isSelfie || correction.isSelfie
        query.wantsScreenshot = query.wantsScreenshot || correction.wantsScreenshot
        query.dates = correction.dates ?? query.dates
        query.showsOwner = query.showsOwner || correction.showsOwner
        query.heard = correction.heard ?? query.heard
        if !correction.people.isEmpty { query.people = correction.people }
        return query
    }

    /// Takes these names out of the description: the picture model has never met them.
    public func naming(_ names: [String]) -> MomentQuery {
        var query = self
        for name in names {
            let pattern = #"\b\#(NSRegularExpression.escapedPattern(for: name.lowercased()))\b"#
            guard Self.matches(pattern, query.scene) else { continue }
            query.scene = Self.replacing(pattern, in: query.scene, with: "someone")
            if !query.people.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { query.people.append(name) }
        }
        return query
    }

    /// Names in the request, known or not: "with Riya", or anything the system reads as a person.
    private static func likelyNames(in request: String) -> [String] {
        var names: [String] = []
        let after = #"\b(?:with|and) (\p{Lu}\p{L}+)(?=$|[,.?!]| (?:and|at|in|on|by|near|from|last|when|where|while|wearing|during|under)\b)"#
        if let regex = try? NSRegularExpression(pattern: after) {
            for match in regex.matches(in: request, range: NSRange(request.startIndex..., in: request)) {
                if let range = Range(match.range(at: 1), in: request) { names.append(String(request[range])) }
            }
        }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = request
        tagger.enumerateTags(in: request.startIndex..<request.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            let word = String(request[range])
            if tag == .personalName, !matches(#"^pi[ck]o$"#, word.lowercased()) { names.append(word) }
            return true
        }
        return names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// "No, she was wearing red": about the photo just shown, not a new request.
    public static func isCorrection(_ text: String) -> Bool {
        matches(#"^(?:no|nope|not (?:it|that|this|those)|it was|it's in|he was|she was|they were|we were|i was)\b"#, opened(text))
    }

    private static func described(_ text: String, now: Date, calendar: Calendar) -> MomentQuery {
        var scene = text
        var dates: DateInterval?
        if let found = SpokenPeriod.find(in: text, now: now, calendar: calendar) {
            dates = found.interval
            scene = scene.replacingOccurrences(of: found.phrase, with: " ")
        }
        var heard: String?
        let sound = #"\b(?:where |when |and )?(?:(?:he|she|they|we|i|someone|people)(?:'s|'re| is| are| was| were)? )?(?:says?|said|saying|sings?|sang|singing|shouts?|shouting|(?:to |with )?(?:the |that |a )?(?:song|lyrics?)(?: that)? (?:goes|called|says))\s+["\x{201C}']?(.+?)["\x{201D}']?$"#
        scene = scene.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if let regex = try? NSRegularExpression(pattern: sound),
           let match = regex.firstMatch(in: scene, range: NSRange(scene.startIndex..., in: scene)),
           let whole = Range(match.range, in: scene), let words = Range(match.range(at: 1), in: scene) {
            heard = String(scene[words])
            scene = String(scene[..<whole.lowerBound])
        }
        let video = matches(#"\b(?:videos?|clips?)\b"#, text)
        let photo = matches(#"\b(?:photos?|pictures?|pics?|selfies?|images?|snaps?|screenshots?)\b"#, text)
        scene = replacing(#"^(?:can you |could you |please |i want to |i need to |help me )*(?:find|show|search(?: for)?|look for|get me|pull up|bring up|open|where(?:'s| is| are)|which|see|do i have|i(?:'m| am) looking for|there (?:was|is)|remember)\b\s*(?:me\b\s*)?"#, in: scene, with: "")
        scene = replacing(#"^(?:the|that|those|a|an|my|our|any|some|one)\b\s*"#, in: scene, with: "", repeating: true)
        scene = replacing(#"\b(?:photos?|pictures?|pics?|videos?|clips?|images?|snaps?|screenshots?)\b\s*(?:of|where|when|with|from|in which|that|i took|we took)?\b"#, in: scene, with: " ")
        scene = replacing(#"\s+"#, in: scene, with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        var query = MomentQuery(scene: scene, kind: video == photo ? .any : (video ? .video : .photo),
                                isSelfie: matches(#"\bselfies?\b"#, text),
                                wantsScreenshot: matches(#"\bscreenshots?\b"#, text), dates: dates)
        query.heard = heard
        query.showsOwner = matches(#"\b(?:me|myself|us)\b"#, scene)
        return query
    }

    private static func opened(_ request: String) -> String {
        replacing(#"^(?:(?:hey|hi|ok|okay)\s+)?pi[ck]o\b[\s,.!]*"#,
                  in: request.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
                      .trimmingCharacters(in: .whitespacesAndNewlines), with: "")
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func replacing(_ pattern: String, in text: String, with other: String, repeating: Bool = false) -> String {
        let next = text.replacingOccurrences(of: pattern, with: other, options: .regularExpression)
        return repeating && next != text ? replacing(pattern, in: next, with: other, repeating: true) : next
    }
}

/// Past periods people use for photos: "last summer", "in March 2024", "two years ago".
enum SpokenPeriod {
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                                 "september", "october", "november", "december"]
    private static let counts = ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6]

    static func find(in text: String, now: Date, calendar: Calendar) -> (phrase: String, interval: DateInterval)? {
        func group(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
        func span(_ unit: Calendar.Component, back: Int) -> DateInterval? {
            calendar.date(byAdding: unit, value: -back, to: now).flatMap { calendar.dateInterval(of: unit, for: $0) }
        }
        let thisYear = calendar.component(.year, from: now)
        func month(_ number: Int, year: Int) -> DateInterval? {
            calendar.date(from: DateComponents(year: year, month: number)).flatMap { calendar.dateInterval(of: .month, for: $0) }
        }

        if let found = group(#"\b(?:from |on )?(today|yesterday|last night)\b"#),
           let day = span(.day, back: found[1] == "today" ? 0 : 1) { return (found[0], day) }
        if let found = group(#"\b(?:from |in |during )?(last|this) (week|month|year)\b"#) {
            let unit: Calendar.Component = found[2] == "week" ? .weekOfYear : found[2] == "month" ? .month : .year
            if let interval = span(unit, back: found[1] == "last" ? 1 : 0) { return (found[0], interval) }
        }
        if let found = group(#"\b(?:about |around )?(\d|a|one|two|three|four|five|six) (week|month|year)s? ago\b"#),
           let count = Int(found[1]) ?? counts[found[1]] {
            // Memory is rough: "two months ago" also covers the unit on either side.
            let unit: Calendar.Component = found[2] == "week" ? .weekOfYear : found[2] == "month" ? .month : .year
            let slack = unit == .year ? 0 : 1
            if let first = span(unit, back: count + slack), let last = span(unit, back: max(0, count - slack)) {
                return (found[0], DateInterval(start: first.start, end: last.end))
            }
        }
        if let found = group(#"\b(?:from |in |during )?(?:last |this )?(\#(months.joined(separator: "|")))(?: (20\d\d))?\b"#),
           let number = months.firstIndex(of: found[1]).map({ $0 + 1 }),
           // "may" is usually a verb unless something marks it as the month.
           found[1] != "may" || found[0] != "may" {
            let year = Int(found[2]) ?? (number > calendar.component(.month, from: now) ? thisYear - 1 : thisYear)
            if let interval = month(number, year: year) { return (found[0], interval) }
        }
        if let found = group(#"\b(?:from |in |during )?(last|this) (summer|winter|spring|autumn|fall)\b"#) {
            // Northern seasons, one month wider on each side: people place seasons loosely.
            let start = ["spring": 2, "summer": 4, "autumn": 8, "fall": 8, "winter": 11][found[2]] ?? 4
            var year = thisYear
            while let first = month(start, year: year),
                  let end = calendar.date(byAdding: .month, value: 5, to: first.start) {
                // A season that has not ended is "this" one, not "last".
                if first.start <= now, found[1] == "this" || end <= now {
                    return (found[0], DateInterval(start: first.start, end: end))
                }
                year -= 1
            }
        }
        if let found = group(#"\b(?:from |in |during )(20\d\d)\b"#), let year = Int(found[1]),
           let interval = calendar.date(from: DateComponents(year: year, month: 6)).flatMap({ calendar.dateInterval(of: .year, for: $0) }) {
            return (found[0], interval)
        }
        return nil
    }
}
