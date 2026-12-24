import Foundation
import Testing
@testable import PikoPhotos

struct MomentQueryTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    /// 24 December 2026
    let now = Date(timeIntervalSince1970: 1_798_113_600)

    private func parse(_ text: String) -> MomentQuery? { MomentQuery.parse(text, now: now, calendar: calendar) }
    private func day(_ year: Int, _ month: Int, _ day: Int = 1) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    @Test(arguments: [
        ("Hey Piko, find the photo of me sitting under a tree in a park", "me sitting under a tree in a park"),
        ("show me that dinner selfie", "dinner selfie"),
        ("I'm looking for a video where she is dancing in a black dress", "she is dancing in a black dress"),
        ("that picture of the red bike", "the red bike"),
        ("where is the screenshot of my boarding pass", "my boarding pass"),
    ])
    func keepsWhatThePictureShows(_ request: String, _ scene: String) {
        #expect(parse(request)?.scene == scene)
    }

    @Test(arguments: [
        "take a photo", "remind me to send the photos to mum", "text Riya that picture is lovely",
        "what's my sister's name", "send the video to Arjun", "note that the photo frame broke",
        "find my keys", "play the video",
    ])
    func leavesOtherRequestsAlone(_ request: String) {
        #expect(parse(request) == nil)
    }

    @Test func readsKindAndSelfie() {
        #expect(parse("find the dance video")?.kind == .video)
        #expect(parse("find the beach photo")?.kind == .photo)
        #expect(parse("find photos or videos of the wedding")?.kind == .any)
        #expect(parse("show my gym selfies")?.isSelfie == true)
        #expect(parse("find the screenshot of the map")?.wantsScreenshot == true)
    }

    @Test func readsPeriods() throws {
        let cases: [(String, Date?, Date?)] = [
            ("find the beach photo from last year", day(2025, 1), day(2026, 1)),
            ("find the beach photo in march", day(2026, 3), day(2026, 4)),
            ("find the beach photo from march 2024", day(2024, 3), day(2024, 4)),
            ("find the beach photo in 2023", day(2023, 1), day(2024, 1)),
            ("find the beach photo from yesterday", day(2026, 12, 23), day(2026, 12, 24)),
            ("find the beach photo from last summer", day(2026, 4), day(2026, 9)),
            ("find the beach photo from two months ago", day(2026, 9), day(2026, 12)),
        ]
        for (request, start, end) in cases {
            let query = try #require(parse(request))
            #expect(query.dates?.start == start, "\(request)")
            #expect(query.dates?.end == end, "\(request)")
            #expect(query.scene == "beach", "\(request)")
        }
        #expect(parse("find the photo where it may rain")?.dates == nil)
    }

    @Test func tellsACorrectionFromANewRequest() {
        #expect(MomentQuery.isCorrection("No, she was wearing red"))
        #expect(MomentQuery.isCorrection("not that one"))
        #expect(!MomentQuery.isCorrection("note that I parked on level 3"))
        #expect(!MomentQuery.isCorrection("what's the weather"))
    }

    @Test(arguments: [
        ("find the dinner photo with Riya", "dinner someone", ["Riya"]),
        ("show me the video of the beach with Riya and Arjun at night", "the beach with someone and someone at night", ["Riya", "Arjun"]),
        ("find the photo of the tree with Christmas lights", "the tree with christmas lights", []),
        ("find the photo of the red bike", "the red bike", []),
    ])
    func hearsNames(_ request: String, _ scene: String, _ people: [String]) {
        #expect(parse(request)?.people == people)
        #expect(parse(request)?.scene == scene)
    }

    @Test(arguments: [
        ("find the video where she is singing dancing queen", "", "dancing queen"),
        ("find the video of the party where he says happy birthday grandma", "the party", "happy birthday grandma"),
        ("find the dance video with the song that goes hold me closer", "dance", "hold me closer"),
    ])
    func hearsRememberedWords(_ request: String, _ scene: String, _ heard: String) {
        #expect(parse(request)?.scene == scene)
        #expect(parse(request)?.heard == heard)
        #expect(parse("find the photo of the choir")?.heard == nil)
    }

    @Test func knowsAKnownNameInLowerCaseAndTheOwner() throws {
        let query = try #require(parse("find riya's birthday photo")).naming(["Riya"])
        #expect(query.people == ["Riya"])
        #expect(query.scene == "someone's birthday")
        #expect(parse("find the photo of me under a tree")?.showsOwner == true)
        #expect(parse("show me the beach photo")?.showsOwner == false)
        #expect(MomentQuery.refine(query, with: "no, with Arjun").people == ["Arjun"])
    }

    @Test func addsDetailToAnEarlierDescription() throws {
        let query = MomentQuery.refine(try #require(parse("find the beach photo")), with: "no, it was at night last year",
                                       now: now, calendar: calendar)
        #expect(query.scene == "at night")
        #expect(query.earlier == "beach")
        #expect(query.kind == .photo)
        #expect(query.dates?.start == day(2025, 1))
    }
}
