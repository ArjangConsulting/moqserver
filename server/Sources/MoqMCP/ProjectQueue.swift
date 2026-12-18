import Synchronization

/// Runs the project work of one `moq-mcp` request at a time, in the order the requests reach it.
///
/// Each process owns a single project session, and an import writes its endpoints one by one, so
/// a call that overlapped an import could read a half-merged project or write between its
/// endpoints. Callers wait instead of failing: a request that is cancelled while it waits leaves
/// the queue without running, and the work after it moves up.
///
/// The SDK starts a task per request, so two requests sent back to back may reach the queue in
/// either order. Clients that need one call to see another's result await its response first.
final class ProjectQueue: Sendable {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var running = false
        var lastID: UInt64 = 0
        var waiters: [Waiter] = []
    }

    private let state = Mutex(State())

    /// The number of requests waiting for their turn, for tests.
    var waitingCount: Int {
        state.withLock { $0.waiters.count }
    }

    /// Waits for every earlier request to finish, then runs `work`.
    ///
    /// - Throws: `CancellationError` when the calling task is cancelled before its turn, or any
    ///   error `work` throws.
    func run<Output>(_ work: () async throws -> Output) async throws -> Output {
        try await enter()
        defer { leave() }
        try Task.checkCancellation()
        return try await work()
    }

    private func enter() async throws {
        let ticket = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> Result<Void, any Error>? in
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if !state.running {
                        state.running = true
                        return .success(())
                    }
                    state.waiters.append(Waiter(id: ticket, continuation: continuation))
                    return nil
                }
                if let outcome {
                    continuation.resume(with: outcome)
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == ticket }) else { return nil }
                return state.waiters.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    private func leave() {
        let next = state.withLock { state -> Waiter? in
            guard !state.waiters.isEmpty else {
                state.running = false
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.continuation.resume()
    }
}
