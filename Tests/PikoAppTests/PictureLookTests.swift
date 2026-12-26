import CoreGraphics
import Foundation
import ImageIO
import PikoBrain
import PikoKit
import Testing
import UniformTypeIdentifiers
@testable import Piko

private actor Heard: AssistantDeciding {
    private(set) var requests: [String] = []
    func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor], now: Date) async throws -> DecisionResult {
        requests.append(request)
        return .init(decision: .answer("From the model"), source: .model)
    }
}

@Suite("Look at a picture", .serialized)
@MainActor
struct PictureLookTests {
    private func home(_ heard: Heard, _ answer: PictureAnswer) throws -> (URL, AppComposition, HomeViewModel) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let app = try AppComposition.isolatedForTests(historyPath: path, decider: heard, pictureAnswer: answer)
        return (path, app, HomeViewModel(app: app))
    }

    /// A picture file where iOS puts what another app hands over.
    private func pictureFile() throws -> URL {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appendingPathComponent("ticket.png")
        let context = try #require(CGContext(data: nil, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(file))
        return url
    }

    @Test func aPictureFromAnotherAppAnswersQuestionsAndLeavesNoCopy() async throws {
        let heard = Heard()
        let (path, app, model) = try home(heard, PictureAnswer(read: { _ in "Seat 14C" }, ask: { question, _, _ in
            question.contains("seat") ? .init(text: "Your seat is 14C.", isShown: true) : .init(text: "Not shown.", isShown: false)
        }))
        defer { try? FileManager.default.removeItem(at: path) }
        let file = try pictureFile()
        app.openPicture(at: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        model.showOpenedPicture()
        guard case .picture = model.assistant else { Issue.record("Expected the picture"); return }

        #expect(await model.submitTypedRequest("Which seat is mine?"))
        guard case .picture(let picture) = model.assistant else { Issue.record("Expected an answer"); return }
        #expect(picture.line == "Your seat is 14C.")
        #expect(await heard.requests.isEmpty)

        // Not in the picture, so it is an ordinary question again.
        #expect(await model.submitTypedRequest("Why is the sky blue?"))
        #expect(model.assistant == .answer("From the model"))
    }

    @Test func addingFromAPictureAlwaysAsksFirst() async throws {
        let (path, app, _) = try home(Heard(), PictureAnswer(
            read: { _ in "Team lunch\nSat 9 Jan 2027 13:15" },
            findEvent: { _, _, _ in .init(title: "Team lunch", day: "2027-01-09", time: "13:15") }))
        defer { try? FileManager.default.removeItem(at: path) }
        // Even when reminders are allowed without asking.
        let model = HomeViewModel(app: app, toolGrants: ToolGrants(granted: [ToolName.reminder]))
        app.openPicture(at: try pictureFile())
        model.showOpenedPicture()
        #expect(await model.submitTypedRequest("Remind me about this"))
        guard case .proposed(let plan, _, let canConfirm) = model.assistant else { Issue.record("Expected a question"); return }
        #expect(plan.map(\.text) == ["Team lunch"])
        #expect(plan.first?.timeKnown == true && canConfirm)
    }

    @Test func offScreenLooksAtTheScreenshotButNeverAdds() async throws {
        let heard = Heard()
        let (path, app, _) = try home(heard, PictureAnswer())
        defer { try? FileManager.default.removeItem(at: path) }
        var queued: [String] = []
        func ask(_ text: String) async throws -> String {
            try await PikoIntentRunner.ask(text, memory: app.memory, decider: heard, harness: app.harness,
                                           look: { question, _ in "Saw: \(question)" }, queueForHome: { queued.append($0) })
        }
        #expect(try await ask("What does this say?") == "Saw: What does this say?")
        #expect(queued.isEmpty)
        #expect(try await ask("Add this to my calendar") == "Open Piko to add it.")
        #expect(queued == ["Add this to my calendar"])
        #expect(await heard.requests.isEmpty)
    }
}
