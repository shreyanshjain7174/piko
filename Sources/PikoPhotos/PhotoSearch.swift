import Foundation

/// Finds the moment someone described.
public struct PhotoSearch: Sendable {
    public struct Result: Sendable, Equatable {
        /// Best first, near-identical shots folded into one.
        public var matches: [PhotoIndexStore.Match]
        /// False when even the best match is weak, so Piko says it is guessing.
        public var isConfident: Bool
    }

    /// Below this, SigLIP 2 scores mostly mean "nothing like it".
    static let confident: Float = 0.10
    /// Shots taken this close together count as one moment.
    static let burst: TimeInterval = 20

    private let encoder: any PictureEncoder
    private let store: PhotoIndexStore

    public init(encoder: any PictureEncoder, store: PhotoIndexStore) {
        self.encoder = encoder
        self.store = store
    }

    public func find(_ query: MomentQuery, excluding: Set<String> = [], limit: Int = 12) async throws -> Result {
        let scene = query.scene.isEmpty ? "a photo" : query.scene
        let vector = try await encoder.vector(for: "this is a photo of \(scene)")
        let ranked = try await store.nearest(to: vector, matching: query, excluding: excluding, limit: limit * 5)
        var kept: [PhotoIndexStore.Match] = []
        for match in ranked where kept.count < limit {
            let repeats = kept.contains { other in
                guard let mine = match.record.created, let theirs = other.record.created else { return false }
                return abs(mine.timeIntervalSince(theirs)) < Self.burst && match.record.isVideo == other.record.isVideo
            }
            if !repeats { kept.append(match) }
        }
        return Result(matches: kept, isConfident: (kept.first?.closeness ?? 0) >= Self.confident)
    }
}
