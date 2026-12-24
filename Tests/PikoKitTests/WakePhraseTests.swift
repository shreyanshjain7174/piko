import Testing
@testable import PikoKit

struct WakePhraseTests {
    @Test(arguments: ["Hey Piko", "hey, piko.", "Hey Pico!", "okay Peeko", "so I said hey Piko"])
    func calledWithNothingAfter(heard: String) {
        #expect(WakePhrase.request(in: heard) == "")
    }

    @Test func keepsTheRequestSaidInTheSameBreath() {
        #expect(WakePhrase.request(in: "Hey Pico, find the photo of a beach") == "find the photo of a beach")
    }

    @Test func theLastCallCounts() {
        #expect(WakePhrase.request(in: "Hey Piko never mind. Hey Piko set a timer") == "set a timer")
    }

    @Test(arguments: ["", "Piko is a nice name", "they picked it", "hey Pikolo", "they Piko", "hey, pick one"])
    func notCalled(heard: String) {
        #expect(WakePhrase.request(in: heard) == nil)
    }
}
