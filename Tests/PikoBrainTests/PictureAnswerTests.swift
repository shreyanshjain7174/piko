import CoreGraphics
import Foundation
import PikoKit
import Testing
@testable import PikoBrain

@Suite("Look at this")
struct PictureAnswerTests {
    private let ticket = "IndiGo\nPNR K7QX2M\nBLR 06:15 to GOI 07:30\nSat, 9 Jan 2027\nTotal paid Rs 4,218"

    private func picture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    private func calendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        return calendar
    }

    @Test("Knows when the user points at something", arguments: [
        ("Look at this", LookRequest(wish: .answer)), ("Hey Piko, what does this say?", LookRequest(wish: .answer)),
        ("What's this?", LookRequest(wish: .answer)), ("Can you translate this", LookRequest(wish: .answer)),
        ("what is this error", LookRequest(wish: .answer)),
        ("What does my screenshot say?", LookRequest(wish: .answer, namesScreen: true)),
        ("Hey Piko, can you look at my screen", LookRequest(wish: .answer, namesScreen: true)),
        ("Who is in this photo?", LookRequest(wish: .answer)), ("Summarise this email", LookRequest(wish: .answer)),
        ("Put this on my calendar", LookRequest(wish: .calendar)), ("Explain this to me", LookRequest(wish: .answer)),
        ("Read my last screenshot", LookRequest(wish: .answer, namesScreen: true)),
        ("What’s the total on my screen?", LookRequest(wish: .answer, namesScreen: true)),
        ("Add this to my calendar", LookRequest(wish: .calendar)), ("Remind me about this", LookRequest(wish: .reminder)),
    ])
    func pointing(text: String, expected: LookRequest) { #expect(LookRequest.parse(text) == expected) }

    @Test("Leaves everything else alone", arguments: [
        "What's this weekend looking like?", "Remind me to call Riya", "Find the screenshot of my ticket",
        "Show me the photo from Goa", "What did Riya say about this", "Add milk to my reminders", "Read more books",
        "What is this month's budget", "Is Riya in Goa", "Take a screenshot",
    ])
    func notPointing(text: String) { #expect(LookRequest.parse(text) == nil) }

    @Test("Uses the answer when its numbers are in the picture")
    func answers() async throws {
        let looking = PictureAnswer(read: { [ticket] _ in ticket },
                                    ask: { _, _, _ in .init(text: "It leaves at 6:15 and cost Rs 4218.", isShown: true) })
        #expect(await looking.reply(to: "when is it", about: try picture()).text == "It leaves at 6:15 and cost Rs 4218.")
    }

    @Test("Reads the text out instead of repeating a number that is not there")
    func rejectsInventedNumbers() async throws {
        let looking = PictureAnswer(read: { [ticket] _ in ticket },
                                    ask: { _, _, _ in .init(text: "It leaves from gate 27.", isShown: true) })
        let reply = await looking.reply(to: "which gate", about: try picture())
        #expect(reply.text.hasPrefix("It says: IndiGo. PNR K7QX2M"))
    }

    @Test("Says so when there is no text and no model")
    func nothingToGoOn() async throws {
        let looking = PictureAnswer(read: { _ in "" }, ask: { _, _, _ in nil })
        #expect(await looking.reply(to: "what is this", about: try picture()) == .init(text: "I can't make out what this is.", isShown: false))
    }

    @Test("Turns a ticket into an event to confirm")
    func ticketEvent() async throws {
        let calendar = try calendar()
        let looking = PictureAnswer(read: { [ticket] _ in ticket },
                                    findEvent: { _, _, _ in .init(title: "Flight to Goa", day: "2027-01-09", time: "06:15") })
        let call = try #require(await looking.draft(.calendar, from: try picture(), calendar: calendar))
        #expect(call.tool == ToolName.calendar && call.text == "Flight to Goa" && call.timeKnown)
        #expect(call.when == calendar.date(from: DateComponents(year: 2027, month: 1, day: 9, hour: 6, minute: 15)))
    }

    @Test("Drops a day or time the picture does not show", arguments: [
        ("2027-01-12", "06:15", false, false), ("2027-01-09", "11:40", true, false), ("", "06:15", false, false),
        ("2027-02-31", "06:15", false, false), ("2027-01-16", "06:15", false, false),
    ])
    func inventedDates(day: String, time: String, hasDay: Bool, hasTime: Bool) async throws {
        let looking = PictureAnswer(read: { [ticket] _ in ticket },
                                    findEvent: { _, _, _ in .init(title: "Flight", day: day, time: time) })
        let call = try #require(await looking.draft(.reminder, from: try picture(), calendar: try calendar()))
        #expect((call.when != nil) == hasDay)
        #expect((call.when != nil && call.timeKnown) == hasTime)
    }

    @Test("Understands evening times and weekdays")
    func spokenDates() async throws {
        let calendar = try calendar()
        let looking = PictureAnswer(read: { _ in "Dinner on Friday?\nYes! 8:30 at Toit" },
                                    findEvent: { _, _, _ in .init(title: "Dinner at Toit", day: "2027-01-08", time: "20:30") })
        let call = try #require(await looking.draft(.calendar, from: try picture(), calendar: calendar))
        #expect(call.when == calendar.date(from: DateComponents(year: 2027, month: 1, day: 8, hour: 20, minute: 30)))
    }

    @Test("An invitation without a year means the next such day")
    func missingYear() async throws {
        let calendar = try calendar()
        let looking = PictureAnswer(read: { _ in "Kabir turns 5!\nSaturday, 2 January\n4 PM onwards" },
                                    findEvent: { _, _, _ in .init(title: "Kabir turns 5!", day: "2026-01-02", time: "16:00") })
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))
        let call = try #require(await looking.draft(.calendar, from: try picture(), now: now, calendar: calendar))
        #expect(call.when == calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 16)))
    }

    @Test("Lists the coming week for the model")
    func week() throws {
        let calendar = try calendar()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 1)))
        let week = PictureAnswer.week(from: now, calendar: calendar)
        #expect(week.hasPrefix("Today is Thursday 2026-12-24. Friday is 2026-12-25."))
        #expect(week.hasSuffix("Wednesday is 2026-12-30."))
    }

    @Test("Reads 05/01 the way it is written here", arguments: [("en_IN", "5 January"), ("en_US", "May 1")])
    func dateOrder(locale: String, meaning: String) {
        #expect(PictureAnswer.dateOrder(Locale(identifier: locale)).contains(meaning))
    }
}
