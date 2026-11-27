import Foundation

/// Which saved capture result Home may still decide on its own when it comes on screen.
/// A turn already decided off screen (a background Talk to Piko) is marked handled so Home never
/// runs it twice, and a result older than `maxAge` is left alone: a "10 minute timer" spoken hours
/// ago must not turn into a card now.
public struct ResultPickup: Sendable, Equatable {
    /// The queued-ask window: past it, a request is no longer something to act on.
    public static let maxAge: TimeInterval = CaptureLaunchRequest.askLifetime
    /// Only recent turns can come back, so older handled IDs fall out and the list stays small.
    public static let capacity = 16

    private var handled: [UUID] = []

    public init() {}

    public mutating func markHandled(_ id: UUID) {
        guard !handled.contains(id) else { return }
        handled.append(id)
        if handled.count > Self.capacity { handled.removeFirst(handled.count - Self.capacity) }
    }

    public func isHandled(_ id: UUID) -> Bool {
        handled.contains(id)
    }

    /// A result stamped after `now` (a clock change) still counts as fresh.
    public func shouldDecide(_ result: CaptureResult, now: Date = .now) -> Bool {
        !isHandled(result.id) && now.timeIntervalSince(result.createdAt) <= Self.maxAge
    }
}
