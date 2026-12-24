import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import PikoPhotos

/// Pictures are flat colours; "red" and "blue" point the same way as their colour.
private struct ColourEncoder: PictureEncoder {
    func vector(for image: CGImage) async throws -> [Float] {
        guard let data = image.dataProvider?.data as Data? else { throw PictureEncoderError.badImage }
        return Self.unit([Float(data[0]), Float(data[1]), Float(data[2])])
    }

    func vector(for text: String) async throws -> [Float] {
        Self.unit([text.contains("red") ? 1 : 0.05, text.contains("green") ? 1 : 0.05, text.contains("blue") ? 1 : 0.05])
    }

    static func unit(_ values: [Float]) -> [Float] {
        let length = max(values.reduce(0) { $0 + $1 * $1 }.squareRoot(), 0.0001)
        return values.map { $0 / length }
    }
}

private final class DrawnLibrary: PhotoSource {
    struct Entry { var record: PhotoRecord; var colours: [(Double, [UInt8])] }
    let entries = Mutex<[Entry]>([])
    let asked = Mutex<[String]>([])

    init(_ list: [Entry]) { entries.withLock { $0 = list } }

    func records() async throws -> [PhotoRecord] { entries.withLock { $0.map(\.record) } }

    func pictures(for record: PhotoRecord) async -> [(second: Double, image: CGImage)] {
        asked.withLock { $0.append(record.id) }
        let colours = entries.withLock { $0.first { $0.record.id == record.id }?.colours ?? [] }
        return colours.compactMap { second, colour in
            guard let provider = CGDataProvider(data: Data(colour + [255]) as CFData),
                  let image = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else { return nil }
            return (second, image)
        }
    }
}

private struct WrittenWords: VideoListener {
    let words: [String: [(second: Double, text: String)]]
    func words(in record: PhotoRecord) async -> [(second: Double, text: String)]? { words[record.id] }
}

struct PhotoIndexTests {
    private let red: [UInt8] = [255, 0, 0], green: [UInt8] = [0, 255, 0], blue: [UInt8] = [0, 0, 255]
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("photo-index-\(UUID().uuidString)/photos.sqlite")

    private func at(_ hours: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + hours * 3600) }

    private func library() -> DrawnLibrary {
        DrawnLibrary([
            .init(record: PhotoRecord(id: "red", created: at(1), modified: at(1)), colours: [(0, red)]),
            .init(record: PhotoRecord(id: "red-burst", created: at(1).addingTimeInterval(2), modified: at(1)), colours: [(0, red)]),
            .init(record: PhotoRecord(id: "blue-selfie", created: at(5), modified: at(5), isSelfie: true), colours: [(0, blue)]),
            .init(record: PhotoRecord(id: "clip", created: at(9), modified: at(9), isVideo: true),
                  colours: [(0, green), (4, red), (8, blue)]),
            .init(record: PhotoRecord(id: "red-screen", created: at(10), modified: at(10), isScreenshot: true), colours: [(0, red)]),
            .init(record: PhotoRecord(id: "cloud-only", created: at(11), modified: at(11)), colours: []),
        ])
    }

    @Test func findsTheDescribedMoment() async throws {
        let store = try PhotoIndexStore(url: file, encoderName: "colour")
        try await PhotoIndexer(source: library(), encoder: ColourEncoder(), store: store).run()
        let search = PhotoSearch(encoder: ColourEncoder(), store: store)

        let photo = try await search.find(MomentQuery(scene: "red", kind: .photo))
        #expect(photo.matches.first?.record.id.hasPrefix("red") == true)
        #expect(photo.matches.filter { $0.record.id.hasPrefix("red") }.count == 1, "a burst is one moment")
        #expect(photo.isConfident)

        let video = try await search.find(MomentQuery(scene: "red", kind: .video))
        #expect(video.matches.map(\.record.id) == ["clip"])
        #expect(video.matches.first?.second == 4, "opens the video where it matches")

        #expect(try await search.find(MomentQuery(scene: "red", isSelfie: true)).matches.map(\.record.id) == ["blue-selfie"])
        #expect(try await search.find(MomentQuery(scene: "red", wantsScreenshot: true)).matches.map(\.record.id) == ["red-screen"])
        let dated = MomentQuery(scene: "red", dates: DateInterval(start: at(4), end: at(6)))
        #expect(try await search.find(dated).matches.map(\.record.id) == ["blue-selfie"])
        let next = try await search.find(MomentQuery(scene: "red", kind: .photo), excluding: ["red", "red-burst"])
        #expect(next.matches.map(\.record.id) == ["blue-selfie"])
        #expect(!next.isConfident)
    }

    @Test func secondRunOnlyTouchesWhatChanged() async throws {
        let source = library()
        let store = try PhotoIndexStore(url: file, encoderName: "colour")
        let indexer = PhotoIndexer(source: source, encoder: ColourEncoder(), store: store)
        let last = Mutex<PhotoIndexer.Progress?>(nil)
        try await indexer.run { value in last.withLock { $0 = value } }
        #expect(last.withLock { $0 } == .init(done: 6, total: 6, skipped: 1))
        #expect(source.asked.withLock { $0.first } == "cloud-only", "newest first")

        source.asked.withLock { $0 = [] }
        source.entries.withLock { list in
            list.removeAll { $0.record.id == "red-screen" }
            for index in list.indices where list[index].record.id == "red" { list[index].record.modified = at(20) }
        }
        try await indexer.run()
        #expect(source.asked.withLock { Set($0) } == ["red", "cloud-only"])
        #expect(try await store.indexed()["red-screen"] == nil)
    }

    @Test func aCorrectionOutweighsWhatWasSaidBefore() async throws {
        let store = try PhotoIndexStore(url: file, encoderName: "colour")
        try await PhotoIndexer(source: library(), encoder: ColourEncoder(), store: store).run()
        let query = MomentQuery.refine(MomentQuery(scene: "red", kind: .photo), with: "no, it was blue")
        let found = try await PhotoSearch(encoder: ColourEncoder(), store: store).find(query, excluding: ["red"])
        #expect(found.matches.first?.record.id == "blue-selfie")
    }

    @Test func rememberedWordsPickTheVideo() async throws {
        let source = library()
        source.entries.withLock {
            $0.append(.init(record: PhotoRecord(id: "party", created: at(30), modified: at(30), isVideo: true), colours: [(0, blue)]))
        }
        let store = try PhotoIndexStore(url: file, encoderName: "colour")
        let listener = WrittenWords(words: ["party": [(2, "Everyone ready?"), (7.5, "Happy birthday, dear Grandma")]])
        try await PhotoIndexer(source: source, encoder: ColourEncoder(), store: store, listener: listener).run()
        #expect(try await store.listened() == ["party"], "clip could not be heard, so it is tried again")

        var query = MomentQuery(scene: "red", kind: .video)
        query.heard = "happy birthday grandma"
        let search = PhotoSearch(encoder: ColourEncoder(), store: store)
        let found = try await search.find(query)
        #expect(found.matches.map(\.record.id) == ["party"])
        #expect(found.matches.first?.second == 7.5)
        #expect(found.isConfident)
        query.heard = "something nobody said"
        let guess = try await search.find(query)
        #expect(guess.matches.first?.record.id == "clip")
        #expect(!guess.isConfident)
    }

    @Test func unchangedPhotosAreNotReadAgain() async throws {
        // Fractions of a second that do not survive a change of reference date.
        let dates = (0..<200).map { Date(timeIntervalSinceReferenceDate: 366_000_000.123456 + Double($0) * 7_919.7654321) }
        let source = DrawnLibrary(dates.enumerated().map { index, date in
            .init(record: PhotoRecord(id: "\(index)", created: date, modified: date), colours: [(0, red)])
        })
        let store = try PhotoIndexStore(url: file, encoderName: "colour")
        let indexer = PhotoIndexer(source: source, encoder: ColourEncoder(), store: store)
        try await indexer.run()
        source.asked.withLock { $0 = [] }
        try await indexer.run()
        #expect(source.asked.withLock { $0 } == [])
    }

    @Test func reopensAndStartsOverForAnotherModel() async throws {
        do {
            let store = try PhotoIndexStore(url: file, encoderName: "colour")
            try await PhotoIndexer(source: library(), encoder: ColourEncoder(), store: store).run()
        }
        #expect(try await PhotoIndexStore(url: file, encoderName: "colour").indexed().count == 6)
        #expect(try await PhotoIndexStore(url: file, encoderName: "other").indexed().isEmpty)
    }
}
