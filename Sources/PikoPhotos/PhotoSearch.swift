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

    static let earlierWeight: Float = 0.4

    /// The wording SigLIP 2 was trained to score.
    private static func caption(_ scene: String) -> String {
        "this is a photo of \(scene.isEmpty ? "something" : scene)"
    }

    private let encoder: any PictureEncoder
    private let store: PhotoIndexStore

    public init(encoder: any PictureEncoder, store: PhotoIndexStore) {
        self.encoder = encoder
        self.store = store
    }

    public func find(_ query: MomentQuery, among: Set<String>? = nil, excluding: Set<String> = [], limit: Int = 12) async throws -> Result {
        var vector = try await encoder.vector(for: Self.caption(query.scene))
        if let earlier = query.earlier, !earlier.isEmpty {
            let before = try await encoder.vector(for: Self.caption(earlier))
            vector = zip(vector, before).map { $0 + $1 * Self.earlierWeight }
            let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
            vector = vector.map { $0 / max(length, .leastNormalMagnitude) }
        }
        // Remembered words pick the video; what it looks like only settles ties.
        var hearing: [String: (share: Double, second: Double)] = [:]
        if let words = query.heard { hearing = try await store.hearing(words) }
        let heard = Set(hearing.keys)
        let allowed = heard.isEmpty ? among : (among?.intersection(heard) ?? heard)
        var ranked = try await store.nearest(to: vector, matching: query, among: allowed, excluding: excluding, limit: limit * 5)
        if !heard.isEmpty {
            for index in ranked.indices {
                if let second = hearing[ranked[index].record.id]?.second { ranked[index].second = second }
            }
            ranked.sort { first, other in
                let share = hearing[first.record.id]?.share ?? 0, otherShare = hearing[other.record.id]?.share ?? 0
                return share == otherShare ? first.closeness > other.closeness : share > otherShare
            }
        }
        var kept: [PhotoIndexStore.Match] = []
        for match in ranked where kept.count < limit {
            let repeats = kept.contains { other in
                guard let mine = match.record.created, let theirs = other.record.created else { return false }
                return abs(mine.timeIntervalSince(theirs)) < Self.burst && match.record.isVideo == other.record.isVideo
            }
            if !repeats { kept.append(match) }
        }
        let isConfident = query.heard == nil ? (kept.first?.closeness ?? 0) >= Self.confident : !heard.isEmpty
        return Result(matches: kept, isConfident: isConfident)
    }
}
