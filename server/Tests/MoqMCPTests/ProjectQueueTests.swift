import Testing

@testable import MoqMCP

struct ProjectQueueTests {
    private actor Log {
        var entries: [String] = []
        var running = 0
        var overlapped = false

        func begin(_ name: String) {
            running += 1
            overlapped = overlapped || running > 1
            entries.append(name)
        }

        func end() {
            running -= 1
        }
    }

    private actor Latch {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !opened else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<10_000 {
            if await condition() { return }
            await Task.yield()
        }
        Issue.record("Condition was not reached")
    }

    @Test("runs work one at a time in arrival order")
    func runsInOrder() async throws {
        let queue = ProjectQueue()
        let log = Log()
        let started = Latch()
        let release = Latch()

        let first = Task {
            try await queue.run {
                await log.begin("first")
                await started.open()
                await release.wait()
                await log.end()
            }
        }
        await started.wait()
        let second = Task {
            try await queue.run {
                await log.begin("second")
                await log.end()
            }
        }
        try await waitUntil { queue.waitingCount == 1 }
        let third = Task {
            try await queue.run {
                await log.begin("third")
                await log.end()
            }
        }
        try await waitUntil { queue.waitingCount == 2 }

        await release.open()
        try await first.value
        try await second.value
        try await third.value

        #expect(await log.entries == ["first", "second", "third"])
        #expect(await log.overlapped == false)
    }

    @Test("a request cancelled while it waits leaves without running")
    func cancelledWaiterLeaves() async throws {
        let queue = ProjectQueue()
        let log = Log()
        let started = Latch()
        let release = Latch()

        let first = Task {
            try await queue.run {
                await started.open()
                await release.wait()
            }
        }
        await started.wait()
        let cancelled = Task {
            try await queue.run {
                await log.begin("cancelled")
                await log.end()
            }
        }
        try await waitUntil { queue.waitingCount == 1 }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }
        #expect(queue.waitingCount == 0)

        await release.open()
        try await first.value
        try await queue.run {
            await log.begin("after")
            await log.end()
        }
        #expect(await log.entries == ["after"])
    }

    @Test("a request that is already cancelled does not run")
    func alreadyCancelled() async throws {
        let queue = ProjectQueue()
        let ran = Log()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await queue.run {
                await ran.begin("work")
                await ran.end()
            }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(await ran.entries.isEmpty)
        #expect(queue.waitingCount == 0)
        try await queue.run {}
    }

    @Test("an error from the work frees the queue")
    func errorFreesQueue() async throws {
        struct Failure: Error {}
        let queue = ProjectQueue()
        await #expect(throws: Failure.self) {
            try await queue.run { throw Failure() }
        }
        let value = try await queue.run { 42 }
        #expect(value == 42)
    }
}
