import CoreGraphics
import Foundation

/// Where photos come from. The app uses the photo library; tests use drawings.
public protocol PhotoSource: Sendable {
    func records() async throws -> [PhotoRecord]
    /// A photo gives one picture; a video gives a few, each with its time. Empty when nothing is
    /// stored on this device. Must never download.
    func pictures(for record: PhotoRecord) async -> [(second: Double, image: CGImage)]
}

/// Keeps the index matching the library. Safe to stop at any point and run again.
public actor PhotoIndexer {
    public struct Progress: Sendable, Equatable {
        public var done: Int
        public var total: Int
        /// No picture was on this device, or it could not be read. Tried again on later runs.
        public var skipped: Int
    }

    private let source: any PhotoSource
    private let encoder: any PictureEncoder
    private let store: PhotoIndexStore
    private let people: PhotoPeople?
    private let listener: (any VideoListener)?
    /// Grouping looks at every face again, so it runs now and then, not after each photo.
    private static let photosPerRegroup = 500
    private var isRunning = false

    public init(source: any PhotoSource, encoder: any PictureEncoder, store: PhotoIndexStore, people: PhotoPeople? = nil,
                listener: (any VideoListener)? = nil) {
        self.source = source
        self.encoder = encoder
        self.store = store
        self.people = people
        self.listener = listener
    }

    /// Newest first, so recent photos can be found within seconds of the first run starting.
    public func run(progress: @Sendable (Progress) async -> Void = { _ in }) async throws {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let records = try await source.records()
        let indexed = try await store.indexed()
        let gone = Set(indexed.keys).subtracting(records.map(\.id))
        try await store.remove(gone)
        let current = Dictionary(records.map { ($0.id, $0.modified) }) { first, _ in first }
        let outdated = indexed.keys.filter { current[$0] != indexed[$0] }
        // Without this, faces from the old version of an edited photo would stay.
        if !outdated.isEmpty { try? await people?.remove(Set(outdated)) }
        let missing = records.filter { indexed[$0.id] != .some($0.modified) }
            .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
        var state = Progress(done: records.count - missing.count, total: records.count, skipped: 0)
        await progress(state)
        for record in missing {
            if try await !index(record) { state.skipped += 1 }
            state.done += 1
            await progress(state)
            if state.done.isMultiple(of: Self.photosPerRegroup) { try? await people?.regroup() }
        }
        // iCloud may have brought these onto the device since. Not progress anyone is waiting for.
        let tried = Set(missing.map(\.id))
        let empty = try await store.withoutPicture().subtracting(tried)
        for record in records where empty.contains(record.id) { _ = try await index(record) }
        try Task.checkCancellation()
        // Photos stay searchable by what they show even when faces cannot be grouped.
        try? await people?.regroup()
        try await listen(to: records)
    }

    /// Last, because it is slowest and only helps when someone remembers what was said or sung.
    private func listen(to records: [PhotoRecord]) async throws {
        guard let listener else { return }
        let listened = try await store.listened()
        let videos = records.filter { $0.isVideo && !listened.contains($0.id) }
            .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
        for video in videos {
            try Task.checkCancellation()
            if let words = await listener.words(in: video) { try await store.saveWords(words, for: video.id) }
        }
    }

    /// False when there was no picture to look at.
    private func index(_ record: PhotoRecord) async throws -> Bool {
        try Task.checkCancellation()
        var frames: [(second: Double, vector: [Float])] = []
        for picture in await source.pictures(for: record) {
            if let vector = try? await encoder.vector(for: picture.image) {
                frames.append((picture.second, vector))
            }
            if !record.isScreenshot { try? await people?.add(picture.image, photo: record.id, second: picture.second) }
        }
        try await store.save(record, frames: frames)
        return !frames.isEmpty
    }
}
