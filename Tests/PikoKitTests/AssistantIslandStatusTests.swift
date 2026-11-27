import Foundation
import Testing
import PikoKit

@Suite("Assistant status in the Dynamic Island")
struct AssistantIslandStatusTests {
    @Test func shortLabelsAreKeptAsSaid() {
        let status = AssistantIslandStatus(kind: .done, label: "Note saved")
        #expect(status.label == "Note saved")
        #expect(status.kind == .done)
    }

    @Test func longLabelsAreCutToFortyCharactersWithAnEllipsis() {
        let long = String(repeating: "Canberra is the capital ", count: 10)
        let status = AssistantIslandStatus(kind: .done, label: long)
        #expect(status.label.count == AssistantIslandStatus.maxLabelLength)
        #expect(status.label.hasSuffix("…"))
        #expect(AssistantIslandStatus.clamp(String(repeating: "a", count: 40)) == String(repeating: "a", count: 40))
        #expect(AssistantIslandStatus.clamp(String(repeating: "a", count: 41)).count == 40)
    }

    @Test func whitespaceAndNewlinesCollapseToOneLine() {
        #expect(AssistantIslandStatus.clamp("  Set a\n10 minute\ttimer?  ") == "Set a 10 minute timer?")
    }

    @Test func decodingClampsAnOversizedLabel() throws {
        let json = #"{"kind":"failed","label":"\#(String(repeating: "x", count: 500))"}"#
        let status = try JSONDecoder().decode(AssistantIslandStatus.self, from: Data(json.utf8))
        #expect(status.kind == .failed)
        #expect(status.label.count == AssistantIslandStatus.maxLabelLength)
    }

    @Test func roundTripsThroughJSON() throws {
        for kind in AssistantIslandStatus.Kind.allCases {
            let status = AssistantIslandStatus(kind: kind, label: "Set a 10 minute timer for pasta?")
            let data = try JSONEncoder().encode(status)
            #expect(try JSONDecoder().decode(AssistantIslandStatus.self, from: data) == status)
            #expect(data.count < 200)
        }
    }

    @Test func everyKindHasTheAgreedGlyph() {
        #expect(AssistantIslandStatus.Kind.thinking.symbolName == "ellipsis")
        #expect(AssistantIslandStatus.Kind.needsConfirm.symbolName == "hand.tap")
        #expect(AssistantIslandStatus.Kind.done.symbolName == "checkmark")
        #expect(AssistantIslandStatus.Kind.failed.symbolName == "exclamationmark")
    }

    @Test func thinkingWearsTheThinkingFaceAndTheRestTheCalmOne() {
        #expect(AssistantIslandStatus.Kind.thinking.facePhase == .tidying)
        for kind: AssistantIslandStatus.Kind in [.needsConfirm, .done, .failed] {
            #expect(kind.facePhase == .armed)
        }
    }

    @Test func confirmLinkIsThePikoScheme() {
        #expect(AssistantIslandStatus.confirmURL?.absoluteString == "piko://confirm")
    }
}
