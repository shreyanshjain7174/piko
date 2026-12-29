import Testing
@testable import PikoKit

struct TalkOverTests {
    private let reply = "Tokyo is 3 and a half hours ahead, so it is 7:30 there. Priya scatters flowers."

    @Test(arguments: ["Stop", "tokyo is no", "Tokyo is what about London", "yes", "Hey Piko", "remind me"])
    func someoneElse(heard: String) { #expect(TalkOver.isHeard(in: heard, while: reply)) }

    @Test(arguments: ["", "Tokyo is 3.5 hours", "it is seven thirty there", "there Prea sc", "mhm", "uh hmm"])
    func pikoItselfOrSomeoneListening(heard: String) { #expect(!TalkOver.isHeard(in: heard, while: reply)) }
}
