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
    private var isRunning = false

    public init(source: any PhotoSource, encoder: any PictureEncoder, store: PhotoIndexStore) {
        self.source = source
        self.encoder = encoder
        self.store = store
    }

    /// Newest first, so recent photos can be found within seconds of the first run starting.
    public func run(progress: @Sendable (Progress) async -> Void = { _ in }) async throws {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let records = try await source.records()
        let indexed = try await store.indexed()
        try await store.remove(Set(indexed.keys).subtracting(records.map(\.id)))
        let missing = records.filter { indexed[$0.id] != .some($0.modified) }
            .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
        var state = Progress(done: records.count - missing.count, total: records.count, skipped: 0)
        await progress(state)
        for record in missing {
            if try await !index(record) { state.skipped += 1 }
            state.done += 1
            await progress(state)
        }
        // iCloud may have brought these onto the device since. Not progress anyone is waiting for.
        let tried = Set(missing.map(\.id))
        let empty = try await store.withoutPicture().subtracting(tried)
        for record in records where empty.contains(record.id) { _ = try await index(record) }
    }

    /// False when there was no picture to look at.
    private func index(_ record: PhotoRecord) async throws -> Bool {
        try Task.checkCancellation()
        var frames: [(second: Double, vector: [Float])] = []
        for picture in await source.pictures(for: record) {
            if let vector = try? await encoder.vector(for: picture.image) {
                frames.append((picture.second, vector))
            }
        }
        try await store.save(record, frames: frames)
        return !frames.isEmpty
    }
}
