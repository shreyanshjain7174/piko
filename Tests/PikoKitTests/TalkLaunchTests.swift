import Foundation
import Testing
@testable import PikoKit

@Suite("Talk to Piko launch")
struct TalkLaunchTests {
    @Test("Listening off screen needs nothing more", arguments: [true, false])
    func listeningIsDone(canContinue: Bool) {
        #expect(TalkLaunch.nextStep(after: .listening, canContinueInForeground: canContinue) == .done)
    }

    @Test("A turn already running or a Stop is left alone", arguments: [true, false])
    func busyOrStoppedIsDone(canContinue: Bool) {
        #expect(TalkLaunch.nextStep(after: .busy, canContinueInForeground: canContinue) == .done)
        #expect(TalkLaunch.nextStep(after: .stopped, canContinueInForeground: canContinue) == .done)
    }

    @Test("A system refusal opens Piko when it can")
    func refusedContinuesInForeground() {
        #expect(TalkLaunch.nextStep(after: .refused, canContinueInForeground: true) == .continueInForeground)
    }

    @Test("A refusal that cannot open Piko tells the user instead of doing nothing")
    func refusedWithoutForegroundGivesUp() {
        #expect(TalkLaunch.nextStep(after: .refused, canContinueInForeground: false) == .giveUp)
    }
}

@Suite("End of an unattended turn")
struct EndOfTurnTests {
    @Test("Speech followed by a short pause keeps listening")
    func shortPauseKeepsListening() {
        #expect(!EndOfTurn.shouldStop(heard: true, quietFor: 1.0, waited: 4))
    }

    @Test("Speech followed by the pause ends the turn")
    func pauseEndsTurn() {
        #expect(EndOfTurn.shouldStop(heard: true, quietFor: EndOfTurn.pause, waited: 4))
    }

    @Test("Silence waits for the timeout, not the pause")
    func silenceWaitsForTimeout() {
        #expect(!EndOfTurn.shouldStop(heard: false, quietFor: 5, waited: 5))
        #expect(EndOfTurn.shouldStop(heard: false, quietFor: 10, waited: EndOfTurn.silenceTimeout))
    }

    @Test("Constant chatter cannot hold the microphone past the cap")
    func capEndsTurn() {
        #expect(EndOfTurn.shouldStop(heard: true, quietFor: 0, waited: EndOfTurn.maximumTurn))
        #expect(!EndOfTurn.shouldStop(heard: true, quietFor: 0, waited: EndOfTurn.maximumTurn - 1))
    }
}
