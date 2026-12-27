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

    @Test("Words that stall after a thinking pause do not cut the user off")
    func stalledWordsKeepListening() {
        #expect(!EndOfTurn.shouldStop(heard: true, quietFor: 2, waited: 4))
    }

    @Test("Silence waits for the timeout, not the pause")
    func silenceWaitsForTimeout() {
        #expect(!EndOfTurn.shouldStop(heard: false, quietFor: 5, waited: 5))
        #expect(EndOfTurn.shouldStop(heard: false, quietFor: 10, waited: EndOfTurn.silenceTimeout))
    }

    @Test("A whole sentence ends soon after the microphone goes quiet",
          arguments: ["What can you do for me?", "Set a timer for 10 minutes", "Hey, Biko", "Thank you."])
    func wholeSentenceEndsSoon(said: String) {
        #expect(!EndOfTurn.isFinished(said, micQuietFor: 1.0))
        #expect(EndOfTurn.isFinished(said, micQuietFor: 1.1))
    }

    @Test("A sentence left hanging gets time to think",
          arguments: ["Remind me to", "Set a timer for", "Save a note that.", "Call my", "I want, um"])
    func hangingSentenceWaits(said: String) {
        #expect(!EndOfTurn.isFinished(said, micQuietFor: 1.9))
        #expect(EndOfTurn.isFinished(said, micQuietFor: 2))
    }

    @Test("No words, or a microphone that never went loud, is left to the slower rule")
    func unknownIsNotFinished() {
        #expect(!EndOfTurn.isFinished("", micQuietFor: 5))
        #expect(!EndOfTurn.isFinished("Hello", micQuietFor: nil))
    }

    @Test("A reply is started at the first pause, once, and given up when they say more")
    func earlyStart() {
        var early = EarlyStart()
        // The last words are still on their way.
        #expect(early.next("What can you do", micQuietFor: 0.5, wordsQuietFor: 0.8) == nil)
        #expect(early.next("Remind me to", micQuietFor: 0.5, wordsQuietFor: 0) == nil)
        #expect(early.next("Tell me a joke", micQuietFor: 0.5, wordsQuietFor: 0) == .think)
        #expect(early.next("Tell me a joke.", micQuietFor: 0.6, wordsQuietFor: 0) == nil)
        #expect(early.next("Tell me a joke about cats", micQuietFor: 0, wordsQuietFor: 0) == .sayingMore)
        #expect(early.next("Tell me a joke about cats", micQuietFor: 0.5, wordsQuietFor: 0.1) == .think)
    }

    @Test("Only fillers and spoken corrections are tidied", arguments: [
        ("What can you do for me?", false), ("um call mom", true),
        ("Remind me at 5, no wait, 6", true), ("Text Sam I'm on my way", false), ("Summer umbrella", false),
    ])
    func tidying(said: String, needed: Bool) {
        #expect(SpokenRequest.needsTidying(said) == needed)
    }

    @Test("Constant chatter cannot hold the microphone past the cap")
    func capEndsTurn() {
        #expect(EndOfTurn.shouldStop(heard: true, quietFor: 0, waited: EndOfTurn.maximumTurn))
        #expect(!EndOfTurn.shouldStop(heard: true, quietFor: 0, waited: EndOfTurn.maximumTurn - 1))
    }
}
