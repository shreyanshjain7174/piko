import Foundation

/// Writes numbers, times, money and signs the way they are said: Bella only knows words.
enum SpokenText {
    static func words(for text: String) -> String {
        var text = text
        // From the most telling shape to the least: a time holds two plain numbers.
        for (pattern, spoken) in rules { text = replace(pattern, in: text, with: spoken) }
        return text
    }

    private typealias Rule = (NSRegularExpression, ([String]) -> String?)

    private static let start = #"(?<![A-Za-z0-9.,:])"#
    private static let end = #"(?![A-Za-z0-9])(?![.,:][0-9])"#
    private static let amount = #"([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?)"#

    nonisolated(unsafe) private static let rules: [Rule] = [
        // 6:30, 7:05 pm, 19:00
        rule(start + #"([01]?[0-9]|2[0-3]):([0-5][0-9])(?:\s*([AaPp])\.?[Mm]\b)?"# + end) { groups in
            guard let hour = Int(groups[1]), let minute = Int(groups[2]) else { return nil }
            let half = halfOfDay(groups[3])
            let minutes = switch minute {
            case 0: half.isEmpty ? " o'clock" : ""
            case 1..<10: " oh " + number(minute)
            default: " " + number(minute)
            }
            return number(hour) + minutes + half
        },
        // 6 pm
        rule(start + #"(1[0-2]|[1-9])\s*([AaPp])\.?[Mm]\b"#) { groups in
            Int(groups[1]).map { number($0) + halfOfDay(groups[2]) }
        },
        // +91 98765 43210
        rule(#"(?<![A-Za-z0-9.,])\+?[0-9][0-9 -]{6,}[0-9]"# + end) { groups in
            let digits = groups[0].filter(\.isNumber)
            return digits.count >= 10 ? one(byOne: digits) : nil
        },
        // $5.50, ₹3 lakh
        rule(#"([$€£₹])\s?"# + amount + #"(\s(?:thousand|lakh|crore|million|billion)\b)?"#) { groups in
            guard let (one, many, cent) = money[groups[1]] else { return nil }
            let parts = groups[2].split(separator: ".")
            if groups[3].isEmpty, parts.count == 2, parts[1].count == 2, let cents = Int(parts[1]) {
                let whole = quantity(String(parts[0]))
                return "\(whole) \(whole == "one" ? one : many)" + (cents > 0 ? " and \(number(cents)) \(cent)" : "")
            }
            let value = quantity(groups[2])
            return value + groups[3] + " " + (value == "one" && groups[3].isEmpty ? one : many)
        },
        rule(#"(?<=[0-9])\s?(km/h|°C|°F|km|kg|cm|mm|m|%|°)(?![A-Za-z0-9])"#) { groups in units[groups[1]].map { " " + $0 } },
        // 3 to 5
        rule(#"(?<=[0-9])\s?[-–]\s?(?=[0-9])"#) { _ in " to " },
        rule(start + #"([0-9]+)(?:st|nd|rd|th)\b"#) { groups in Int(groups[1]).map(ordinal) },
        // A year. 1,950 and 1950.5 are amounts.
        rule(start + #"(19|20)([0-9]{2})"# + end) { groups in
            guard let century = Int(groups[1]), let year = Int(groups[2]) else { return nil }
            if century == 20, year < 10 { return number(2000 + year) }
            return number(century) + (year == 0 ? " hundred" : year < 10 ? " oh " + number(year) : " " + number(year))
        },
        rule(start + amount + end) { groups in quantity(groups[1]) },
        rule(#"\s?&\s?"#) { _ in " and " },
    ]

    private static let money: [String: (String, String, String)] = [
        "$": ("dollar", "dollars", "cents"), "€": ("euro", "euros", "cents"),
        "£": ("pound", "pounds", "pence"), "₹": ("rupee", "rupees", "paise"),
    ]
    private static let units = [
        "%": "percent", "km": "kilometers", "km/h": "kilometers an hour", "kg": "kilos", "cm": "centimeters",
        "mm": "millimeters", "m": "meters", "°": "degrees", "°C": "degrees Celsius", "°F": "degrees Fahrenheit",
    ]
    private static let ordinals = [
        "one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth",
        "twelve": "twelfth",
    ]

    private static func halfOfDay(_ letter: String) -> String {
        letter.isEmpty ? "" : " \(letter.uppercased())-M"
    }

    private static func number(_ value: Int) -> String {
        let speller = NumberFormatter()
        speller.locale = Locale(identifier: "en_US")
        speller.numberStyle = .spellOut
        return (speller.string(from: value as NSNumber) ?? "\(value)").replacingOccurrences(of: "-", with: " ")
    }

    private static func quantity(_ written: String) -> String {
        let parts = written.replacingOccurrences(of: ",", with: "").split(separator: ".").map(String.init)
        guard let whole = parts.first.flatMap(Int.init) else { return one(byOne: written) }
        if parts.count == 2 { return number(whole) + " point " + one(byOne: parts[1]) }
        // 007
        return written.count > 1 && written.hasPrefix("0") ? one(byOne: written) : number(whole)
    }

    private static func one(byOne digits: String) -> String {
        digits.compactMap { $0.wholeNumberValue.map(number) }.joined(separator: " ")
    }

    private static func ordinal(_ value: Int) -> String {
        var words = number(value).split(separator: " ").map(String.init)
        guard let last = words.popLast() else { return "" }
        let ending = ordinals[last] ?? (last.hasSuffix("y") ? last.dropLast() + "ieth" : last + "th")
        return (words + [ending]).joined(separator: " ")
    }

    private static func rule(_ pattern: String, _ spoken: @escaping ([String]) -> String?) -> Rule {
        // The patterns are fixed. One that does not compile fails every test here.
        ((try? NSRegularExpression(pattern: pattern)) ?? NSRegularExpression(), spoken)
    }

    private static func replace(_ pattern: NSRegularExpression, in text: String, with spoken: ([String]) -> String?) -> String {
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let groups = (0..<match.numberOfRanges).map { group in
                Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
            }
            if let words = spoken(groups) { result.replaceCharacters(in: match.range, with: words) }
        }
        return result as String
    }
}
