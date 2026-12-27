import Foundation

/// Holds one step of the code under test until the test lets it go.
public actor Gate {
    private let releasesOnCancel: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    /// By default a cancelled step stays held, so a test can check what a late reply does.
    public init(releasesOnCancel: Bool = false) { self.releasesOnCancel = releasesOnCancel }

    public func pause() async {
        hasArrived = true
        observer?.resume()
        observer = nil
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting = $0 }
        } onCancel: {
            if releasesOnCancel { Task { await self.release() } }
        }
    }

    public var isHeld: Bool { waiting != nil }

    /// Returns once the step has reached `pause()`.
    public func arrived() async {
        if hasArrived { return }
        await withCheckedContinuation { observer = $0 }
    }

    public func release() {
        waiting?.resume()
        waiting = nil
    }
}

/// `Gate` for code that cannot suspend, such as a database transaction. It blocks the thread.
public final class BlockingGate: @unchecked Sendable {
    public struct NeverArrived: Error {}

    private let condition = NSCondition()
    private var armed: Bool
    private var didArrive = false
    private var isReleased = false

    public init(armed: Bool = true) { self.armed = armed }

    public func arm() { condition.withLock { armed = true } }

    public func pause() {
        condition.withLock {
            guard armed else { return }
            didArrive = true
            while !isReleased { condition.wait() }
        }
    }

    public func arrived() async throws {
        for _ in 0..<5_000 {
            if condition.withLock({ didArrive }) { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw NeverArrived()
    }

    public func release() {
        condition.withLock {
            isReleased = true
            condition.broadcast()
        }
    }
}

/// Serializes tests that touch the process-wide `AVAudioSession` / `AVAudioEngine`.
/// Swift Testing runs suites in parallel; two coordinators starting I/O at once
/// starves the tap and times out buffer reads.
///
/// FIFO mutex: `busy` stays true while `body` runs. A naive `actor` method that
/// only `await`s `body()` hops off isolation and lets a second test enter.
public actor AudioSessionTestGate {
    public static let shared = AudioSessionTestGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        do {
            let value = try await body()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
