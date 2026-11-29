import Synchronization

/// Thrown when a model generation overruns its deadline.
struct GenerationTimeout: Error {}

/// Races one model generation against a deadline and the caller's cancellation.
///
/// A task group cannot return until every child finishes, so a generation that ignores
/// cancellation would hold the caller past its deadline. The generation instead runs in its own
/// task: the first of result, deadline or caller cancellation resumes the caller, and the other
/// tasks are cancelled but never awaited. A non-cooperative generation keeps running in the
/// background until it returns on its own; its result is then discarded.
enum GenerationDeadline {
    static func run<T: Sendable>(_ deadline: Duration,
                                 _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = Race<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.install(continuation)
                race.add(Task {
                    do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
                })
                race.add(Task {
                    // A cancelled sleep means the race already ended; only an elapsed one times out.
                    guard (try? await Task.sleep(for: deadline)) != nil else { return }
                    race.finish(.failure(GenerationTimeout()))
                })
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }
}

/// First outcome wins; later outcomes are dropped. Resumes the continuation exactly once.
private final class Race<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Error>?
        var outcome: Result<T, Error>?
        var tasks: [Task<Void, Never>] = []
    }

    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<T, Error>) {
        // The caller may have been cancelled before the continuation existed.
        let early: Result<T, Error>? = state.withLock { state in
            if let outcome = state.outcome { return outcome }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    func add(_ task: Task<Void, Never>) {
        let finished = state.withLock { state in
            if state.outcome != nil { return true }
            state.tasks.append(task)
            return false
        }
        if finished { task.cancel() }
    }

    func finish(_ outcome: Result<T, Error>) {
        let won: (CheckedContinuation<T, Error>?, [Task<Void, Never>])? = state.withLock { state in
            guard state.outcome == nil else { return nil }
            state.outcome = outcome
            defer { state.continuation = nil; state.tasks = [] }
            return (state.continuation, state.tasks)
        }
        guard let (continuation, tasks) = won else { return }
        tasks.forEach { $0.cancel() }
        continuation?.resume(with: outcome)
    }
}
