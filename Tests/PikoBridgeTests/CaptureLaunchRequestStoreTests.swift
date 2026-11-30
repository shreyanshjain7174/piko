import Foundation
import PikoBridge
import PikoKit
import Testing

@Suite("Capture launch request store")
struct CaptureLaunchRequestStoreTests {
    @Test func roundTripAndMatchingClear() throws {
        let container = try temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let store = CaptureLaunchRequestStore(containerURL: container)
        let request = CaptureLaunchRequest(createdAt: Date(timeIntervalSince1970: 100))
        try store.write(request)

        #expect(store.pending(now: Date(timeIntervalSince1970: 110)) == request)
        store.clear(id: UUID())
        #expect(store.pending(now: Date(timeIntervalSince1970: 110)) == request)
        store.clear(id: request.id)
        #expect(store.pending(now: Date(timeIntervalSince1970: 110)) == nil)
    }

    @Test func newerRequestSurvivesOlderClear() throws {
        let container = try temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let store = CaptureLaunchRequestStore(containerURL: container)
        let older = CaptureLaunchRequest(createdAt: Date(timeIntervalSince1970: 100))
        let newer = CaptureLaunchRequest(createdAt: Date(timeIntervalSince1970: 101))
        try store.write(older)
        try store.write(newer)

        store.clear(id: older.id)
        #expect(store.pending(now: Date(timeIntervalSince1970: 110)) == newer)
    }

    @Test func staleRequestIsRejectedAndRemoved() throws {
        let container = try temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let store = CaptureLaunchRequestStore(containerURL: container)
        let request = CaptureLaunchRequest(createdAt: Date(timeIntervalSince1970: 100))
        try store.write(request)

        #expect(store.pending(now: Date(timeIntervalSince1970: 131)) == nil)
        #expect(store.pending(now: Date(timeIntervalSince1970: 110)) == nil)
    }

    @Test func aQueuedSiriAskOutlivesTheTalkWindowButStillExpires() throws {
        let container = try temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let store = CaptureLaunchRequestStore(containerURL: container)
        let ask = CaptureLaunchRequest.ask("Text Riya I'm late", now: Date(timeIntervalSince1970: 100))
        #expect(ask.lifetime == 600)
        try store.write(ask)

        #expect(store.pending(now: Date(timeIntervalSince1970: 400)) == ask)
        #expect(store.pending(now: Date(timeIntervalSince1970: 400))?.ask == "Text Riya I'm late")
        #expect(store.pending(now: Date(timeIntervalSince1970: 701)) == nil)
        #expect(store.pending(now: Date(timeIntervalSince1970: 400)) == nil)
    }

    @Test func aTalkRequestFromAnOlderBuildStillDecodesWithTheThirtySecondRule() throws {
        let container = try temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let request = CaptureLaunchRequest(createdAt: Date(timeIntervalSince1970: 100))
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        )
        json.removeValue(forKey: "ask")
        json.removeValue(forKey: "lifetime")
        try JSONSerialization.data(withJSONObject: json)
            .write(to: container.appendingPathComponent(AppGroup.captureRequestFile))

        let store = CaptureLaunchRequestStore(containerURL: container)
        #expect(store.pending(now: Date(timeIntervalSince1970: 120)) == request)
        #expect(store.pending(now: Date(timeIntervalSince1970: 131)) == nil)
    }

    private func temporaryContainer() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
