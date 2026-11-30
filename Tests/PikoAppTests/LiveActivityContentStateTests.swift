import Foundation
import PikoKit
import Testing

@Suite("Live Activity content state")
struct LiveActivityContentStateTests {
    @Test("A payload from before the assistant status decodes with none")
    func oldPayloadDecodes() throws {
        let json = #"{"phase":"armed","words":3,"levels":[0,0,0,0,0,0,0,0],"beat":2}"#
        let state = try JSONDecoder().decode(PikoAttributes.ContentState.self, from: Data(json.utf8))
        #expect(state.phase == .armed)
        #expect(state.words == 3)
        #expect(state.beat == 2)
        #expect(state.assistant == nil)
    }

    @Test("A payload from before beat still decodes")
    func oldestPayloadDecodes() throws {
        let json = #"{"phase":"capturing","words":0,"levels":[0,0,0,0,0,0,0,0]}"#
        let state = try JSONDecoder().decode(PikoAttributes.ContentState.self, from: Data(json.utf8))
        #expect(state.beat == 0)
        #expect(state.assistant == nil)
    }

    @Test("An assistant kind this build doesn't know reads as none, not a failure")
    func unknownKindIsIgnored() throws {
        let json = #"{"phase":"armed","words":0,"levels":[],"beat":0,"assistant":{"kind":"dancing","label":"Hi"}}"#
        let state = try JSONDecoder().decode(PikoAttributes.ContentState.self, from: Data(json.utf8))
        #expect(state.assistant == nil)
    }

    @Test("An activity started before the face colour existed reads as white")
    func oldAttributesDecodeWhite() throws {
        let old = try JSONDecoder().decode(PikoAttributes.self, from: Data(#"{"skin":"hero"}"#.utf8))
        #expect(old.skin == .hero)
        #expect(old.tint == .white)
        let picked = PikoAttributes(skin: .cool, tint: .babyPink)
        let back = try JSONDecoder().decode(PikoAttributes.self, from: JSONEncoder().encode(picked))
        #expect(back.skin == .cool)
        #expect(back.tint == .babyPink)
    }

    @Test("Assistant status round-trips and the payload stays far under 4 KB")
    func roundTripStaysSmall() throws {
        let state = PikoAttributes.ContentState(
            phase: .armed, words: 120, levels: Array(repeating: 10, count: 8), beat: 7,
            assistant: AssistantIslandStatus(kind: .needsConfirm, label: String(repeating: "long ", count: 200))
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PikoAttributes.ContentState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.assistant?.label.count == AssistantIslandStatus.maxLabelLength)
        #expect(data.count < 512)
    }
}
