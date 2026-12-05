import Foundation

/// One moqserver session for one test, with the closing checks a test runs before releasing it.
///
/// Open it in setup and hand ``id`` to the app the way the app reads it. In teardown,
/// ``finish(beforeChecks:)`` stops the app (the hook you pass), runs the enabled ``Checks``, and then
/// always closes the session. It throws one ``MoqTestSessionError`` that lists every failure, so a
/// failed check never leaves the session open and never hides the checks after it.
///
/// ```swift
/// override func setUpWithError() throws {
///     session = try MoqTestSession(on: admin)
///     // Hand session.id to the app the way it reads it, then launch the app.
/// }
///
/// override func tearDownWithError() throws {
///     try session?.finish { app.terminate() }
/// }
/// ```
///
/// Stopping the app before the checks keeps its lifetime inside the session, so a late request
/// can't reach the server with a released session ID (see `docs/NON_GOALS.md`). A session that is
/// never finished stays open until the server's idle timeout.
public final class MoqTestSession: @unchecked Sendable {
    /// The closing checks ``MoqTestSession/finish(beforeChecks:)`` runs, in this order. All are on by
    /// default.
    public struct Checks: Equatable, Sendable {
        /// No request that carried this session went to a path the bundle doesn't mock.
        public var unmatchedRequests: Bool
        /// The server refused no request that carried this session.
        public var rejectedRequests: Bool
        /// No request reached the server without a valid session since this one opened. Without
        /// ``claims``, another worker's session-less traffic on a shared server counts too.
        public var requestsCarrySession: Bool
        /// Counts only session-less requests whose token carries these claims (e.g. `["sub": uid]`).
        public var claims: [String: String]
        /// With ``claims``, also counts session-less requests that carry no token.
        public var includeUnattributed: Bool

        public init(
            unmatchedRequests: Bool = true, rejectedRequests: Bool = true, requestsCarrySession: Bool = true,
            claims: [String: String] = [:], includeUnattributed: Bool = false
        ) {
            self.unmatchedRequests = unmatchedRequests
            self.rejectedRequests = rejectedRequests
            self.requestsCarrySession = requestsCarrySession
            self.claims = claims
            self.includeUnattributed = includeUnattributed
        }
    }

    /// The client scoped to this session, for the test's own requests and assertions.
    public let client: MoqClient
    /// The session ID the app must send as `X-Mock-Session`.
    public let id: String

    private let lock = NSLock()
    private var storedChecks: Checks
    private var finished = false

    /// The checks to run at finish. Change them during the test, e.g. to add `claims` once the test
    /// knows its user.
    public var checks: Checks {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedChecks
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedChecks = newValue
        }
    }

    /// Opens a new session on the server `admin` points at.
    public convenience init(on admin: MoqClient, checks: Checks = Checks()) throws {
        try self.init(client: admin.createSession(), checks: checks)
    }

    init(client: MoqClient, checks: Checks) throws {
        guard let id = client.sessionID else { throw MoqControlError.transport("Missing session ID") }
        self.client = client
        self.id = id
        self.storedChecks = checks
    }

    /// Runs `beforeChecks` (stop the app here), then the enabled checks, then closes the session even
    /// when an earlier step failed. Throws ``MoqTestSessionError`` listing every failure. Only the
    /// first call does anything.
    public func finish(beforeChecks: () throws -> Void = {}) throws {
        guard markFinished() else { return }
        var failures: [MoqTestSessionError.Failure] = []
        func run(_ step: MoqTestSessionError.Step, _ action: () throws -> Void) {
            do { try action() } catch { failures.append(.init(step: step, error: error)) }
        }
        run(.beforeChecks, beforeChecks)
        let checks = self.checks
        if checks.unmatchedRequests {
            run(.unmatchedRequests) { try client.assertNoUnmatchedRequests() }
        }
        if checks.rejectedRequests {
            run(.rejectedRequests) { try client.assertNoRejectedRequests() }
        }
        if checks.requestsCarrySession {
            run(.requestsCarrySession) {
                try client.assertAllRequestsCarrySession(
                    claims: checks.claims, includeUnattributed: checks.includeUnattributed)
            }
        }
        run(.closeSession) { try client.closeSession() }
        if !failures.isEmpty { throw MoqTestSessionError(sessionID: id, failures: failures) }
    }

    #if compiler(>=6.0)
    func finishAsync(
        isolation: isolated (any Actor)? = #isolation, beforeChecks: () async throws -> Void
    ) async throws {
        guard markFinished() else { return }
        var failures: [MoqTestSessionError.Failure] = []
        do { try await beforeChecks() } catch { failures.append(.init(step: .beforeChecks, error: error)) }
        let closing = Task.detached { [client, checks] in await Self.close(client.asyncClient, checks: checks) }
        failures += await closing.value
        if !failures.isEmpty { throw MoqTestSessionError(sessionID: id, failures: failures) }
    }

    /// Runs the checks and closes the session in a detached task, so a cancelled test still cleans up.
    private static func close(_ asyncClient: MoqAsyncClient, checks: Checks) async -> [MoqTestSessionError.Failure] {
        var failures: [MoqTestSessionError.Failure] = []
        if checks.unmatchedRequests {
            do { try await asyncClient.assertNoUnmatchedRequests() } catch {
                failures.append(.init(step: .unmatchedRequests, error: error))
            }
        }
        if checks.rejectedRequests {
            do { try await asyncClient.assertNoRejectedRequests() } catch {
                failures.append(.init(step: .rejectedRequests, error: error))
            }
        }
        if checks.requestsCarrySession {
            do {
                try await asyncClient.assertAllRequestsCarrySession(
                    claims: checks.claims, includeUnattributed: checks.includeUnattributed)
            } catch {
                failures.append(.init(step: .requestsCarrySession, error: error))
            }
        }
        do { try await asyncClient.closeSession() } catch {
            failures.append(.init(step: .closeSession, error: error))
        }
        return failures
    }
    #endif

    private func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }
}

/// Every failure from closing a ``MoqTestSession``, in the order the steps ran.
public struct MoqTestSessionError: Error, Sendable, CustomStringConvertible {
    public enum Step: String, Sendable {
        case body = "test body"
        case beforeChecks = "before checks"
        case unmatchedRequests = "unmatched requests"
        case rejectedRequests = "rejected requests"
        case requestsCarrySession = "requests carry session"
        case closeSession = "close session"
    }

    public struct Failure: Sendable {
        public let step: Step
        public let error: any Error

        public init(step: Step, error: any Error) {
            self.step = step
            self.error = error
        }
    }

    public let sessionID: String
    public let failures: [Failure]

    public init(sessionID: String, failures: [Failure]) {
        self.sessionID = sessionID
        self.failures = failures
    }

    public var description: String {
        let entries = failures.map { failure in
            let text = String(describing: failure.error).split(separator: "\n", omittingEmptySubsequences: false)
                .joined(separator: "\n  ")
            return "[\(failure.step.rawValue)] \(text)"
        }
        return (["moqserver session \(sessionID): \(failures.count) failure(s)"] + entries).joined(separator: "\n")
    }
}

extension MoqClient {
    /// Opens a session, runs `body` with it, then finishes it as ``MoqTestSession/finish(beforeChecks:)``
    /// does. A failure in `body` is rethrown unchanged when closing succeeds; when closing also fails,
    /// it comes first in the ``MoqTestSessionError``.
    public func withTestSession<T>(
        checks: MoqTestSession.Checks = .init(), beforeChecks: () throws -> Void = {},
        _ body: (MoqTestSession) throws -> T
    ) throws -> T {
        let session = try MoqTestSession(on: self, checks: checks)
        let result = Result<T, Error> { try body(session) }
        do {
            try session.finish(beforeChecks: beforeChecks)
        } catch let closing as MoqTestSessionError {
            throw closing.prepending(bodyFailureOf: result)
        }
        return try result.get()
    }
}

#if compiler(>=6.0)
extension MoqAsyncClient {
    /// Opens a session, runs `body` with it, then runs `beforeChecks` (stop the app here), the
    /// enabled checks, and closes the session, as ``MoqTestSession/finish(beforeChecks:)`` does.
    /// For Swift Testing, which has no throwing teardown. The closures run in the caller's
    /// isolation, so a `@MainActor` test can pass main-actor state.
    public func withTestSession<T>(
        isolation: isolated (any Actor)? = #isolation, checks: MoqTestSession.Checks = .init(),
        beforeChecks: () async throws -> Void = {}, _ body: (MoqTestSession) async throws -> T
    ) async throws -> T {
        let session = try MoqTestSession(client: await createSession(), checks: checks)
        let result: Result<T, Error>
        do { result = .success(try await body(session)) } catch { result = .failure(error) }
        do {
            try await session.finishAsync(isolation: isolation, beforeChecks: beforeChecks)
        } catch let closing as MoqTestSessionError {
            throw closing.prepending(bodyFailureOf: result)
        }
        return try result.get()
    }
}
#endif

extension MoqTestSessionError {
    fileprivate func prepending<T>(bodyFailureOf result: Result<T, Error>) -> MoqTestSessionError {
        guard case .failure(let error) = result else { return self }
        return MoqTestSessionError(sessionID: sessionID, failures: [Failure(step: .body, error: error)] + failures)
    }
}
