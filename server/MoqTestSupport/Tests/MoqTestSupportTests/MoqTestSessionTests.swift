#if compiler(>=6.1) && canImport(Testing)
import Foundation
import Testing

@testable import MoqTestSupport

@Suite(.serialized)
struct MoqTestSessionTests {
    private struct HookFailure: Error, CustomStringConvertible {
        var description: String { "app did not stop" }
    }

    private struct BodyFailure: Error, Equatable {}

    private let admin: MoqClient

    init() {
        SessionStub.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SessionStub.self]
        admin = MoqClient(
            baseURL: URL(string: "http://localhost:9999")!, session: URLSession(configuration: config), timeout: 1)
    }

    @Test func openCreatesASessionAndScopesTheClient() throws {
        let session = try MoqTestSession(on: admin)
        #expect(session.id == "s1")
        #expect(session.client.sessionID == "s1")
        #expect(SessionStub.calls.map(\.route) == ["POST /_admin/sessions"])
        #expect(SessionStub.calls.first?.session == nil)
    }

    @Test func finishRunsTheHookThenEveryCheckThenCloses() throws {
        let session = try MoqTestSession(on: admin)
        SessionStub.clearCalls()
        try session.finish { SessionStub.note("hook") }

        #expect(
            SessionStub.calls.map(\.route) == [
                "hook", "POST /_admin/requests/query", "POST /_admin/requests/query",
                "POST /_admin/requests/query", "DELETE /_admin/sessions/s1",
            ])
        let bodies = SessionStub.calls.compactMap(\.body)
        #expect(bodies.count == 3)
        #expect(bodies[0] == ["unmatched": true as NSNumber])
        #expect(bodies[1] == ["rejected": true as NSNumber, "times": 0 as NSNumber])
        #expect(bodies[2] == ["times": 0 as NSNumber, "scope": "sessionless" as NSString])
        #expect(SessionStub.calls.dropFirst().allSatisfy { $0.session == "s1" })
    }

    @Test func claimsSetAfterOpenReachTheSessionCheck() throws {
        let session = try MoqTestSession(on: admin)
        session.checks.claims = ["sub": "u1"]
        session.checks.includeUnattributed = true
        try session.finish()

        let carriesSession = try #require(SessionStub.calls.compactMap(\.body).last)
        #expect(carriesSession["claims"] as? [String: String] == ["sub": "u1"])
        #expect(carriesSession["includeUnattributed"] as? Bool == true)
    }

    @Test func disabledChecksSendNoQuery() throws {
        let session = try MoqTestSession(
            on: admin,
            checks: .init(unmatchedRequests: false, rejectedRequests: false, requestsCarrySession: false))
        SessionStub.clearCalls()
        try session.finish()
        #expect(SessionStub.calls.map(\.route) == ["DELETE /_admin/sessions/s1"])
    }

    @Test func onlyEnabledChecksRun() throws {
        let session = try MoqTestSession(on: admin, checks: .init(unmatchedRequests: false))
        SessionStub.clearCalls()
        try session.finish()
        let bodies = SessionStub.calls.compactMap(\.body)
        #expect(bodies.count == 2)
        #expect(bodies[0]["rejected"] as? Bool == true)
        #expect(bodies[1]["scope"] as? String == "sessionless")
    }

    @Test func everyFailingCheckIsReportedAndTheSessionStillCloses() throws {
        SessionStub.failChecks = ["unmatched", "rejected", "sessionless"]
        let session = try MoqTestSession(on: admin)
        let error = try #require(throws: MoqTestSessionError.self) { try session.finish() }

        #expect(error.failures.map(\.step) == [.unmatchedRequests, .rejectedRequests, .requestsCarrySession])
        #expect(error.failures[0].error is MoqUnmatchedRequestsError)
        #expect(error.failures[1].error is MoqRequestAssertionError)
        #expect(error.description.contains("GET /v1/unknown"))
        #expect(error.description.contains("missing_required_header"))
        #expect(error.description.contains("session_required"))
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }

    @Test func aFailingHookIsReportedFirstAndTheChecksStillRun() throws {
        let session = try MoqTestSession(on: admin)
        SessionStub.clearCalls()
        let error = try #require(throws: MoqTestSessionError.self) {
            try session.finish { throw HookFailure() }
        }
        #expect(error.failures.map(\.step) == [.beforeChecks])
        #expect(SessionStub.calls.count == 4)
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }

    @Test func aFailedCloseIsReportedWithTheCheckFailures() throws {
        SessionStub.failChecks = ["rejected"]
        SessionStub.failClose = true
        let session = try MoqTestSession(on: admin)
        let error = try #require(throws: MoqTestSessionError.self) { try session.finish() }
        #expect(error.failures.map(\.step) == [.rejectedRequests, .closeSession])
        #expect(
            error.failures.last?.error as? MoqControlError == .rejected(status: 500, body: "close failed"))
    }

    @Test func aFailedQueryIsRecordedAndLaterStepsStillRun() throws {
        SessionStub.erroringChecks = ["unmatched"]
        let session = try MoqTestSession(on: admin)
        SessionStub.clearCalls()
        let error = try #require(throws: MoqTestSessionError.self) { try session.finish() }
        #expect(error.failures.map(\.step) == [.unmatchedRequests])
        #expect(error.failures.first?.error is MoqControlError)
        #expect(SessionStub.calls.count == 4)
    }

    @Test func finishingTwiceDoesNothingTheSecondTime() throws {
        let clean = try MoqTestSession(on: admin)
        try clean.finish()
        SessionStub.failChecks = ["unmatched"]
        let failed = try MoqTestSession(on: admin)
        #expect(throws: MoqTestSessionError.self) { try failed.finish() }
        SessionStub.clearCalls()

        try clean.finish()
        try failed.finish { SessionStub.note("hook") }
        #expect(SessionStub.calls.isEmpty)
    }

    @Test func descriptionListsEachFailureUnderItsStep() {
        let error = MoqTestSessionError(
            sessionID: "s1",
            failures: [
                .init(step: .beforeChecks, error: HookFailure()),
                .init(
                    step: .unmatchedRequests,
                    error: MoqUnmatchedRequestsError(requests: [SessionStub.unknownRequest])),
            ])
        #expect(
            error.description == """
                moqserver session s1: 2 failure(s)
                [before checks] app did not stop
                [unmatched requests] App made 1 request(s) with no matching mock endpoint:
                    GET /v1/unknown
                """)
    }

    @Test func scopedFormReturnsTheBodyValueAndClosesAfterwards() throws {
        let id = try admin.withTestSession(beforeChecks: { SessionStub.note("hook") }) { session in
            SessionStub.note("body")
            return session.id
        }
        #expect(id == "s1")
        let routes = SessionStub.calls.map(\.route)
        #expect(routes.firstIndex(of: "body") ?? 0 < routes.firstIndex(of: "hook") ?? 0)
        #expect(routes.last == "DELETE /_admin/sessions/s1")
    }

    @Test func scopedFormRethrowsTheBodyFailureWhenClosingIsClean() {
        #expect(throws: BodyFailure()) {
            try admin.withTestSession { _ in throw BodyFailure() }
        }
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }

    @Test func scopedFormPutsTheBodyFailureFirstWhenClosingFails() throws {
        SessionStub.failChecks = ["rejected"]
        let error = try #require(throws: MoqTestSessionError.self) {
            try admin.withTestSession { _ in throw BodyFailure() }
        }
        #expect(error.failures.map(\.step) == [.body, .rejectedRequests])
        #expect(error.failures.first?.error as? BodyFailure == BodyFailure())
    }

    @Test func scopedFormDoesNotRunTheBodyWhenOpeningFails() {
        SessionStub.failOpen = true
        var ran = false
        #expect(throws: MoqControlError.self) {
            try admin.withTestSession { _ in ran = true }
        }
        #expect(!ran)
        #expect(SessionStub.calls.map(\.route) == ["POST /_admin/sessions"])
    }

    @MainActor
    @Test func asyncScopedFormRunsInTheCallersIsolation() async throws {
        let app = FakeApp()
        let id = try await admin.asyncClient.withTestSession(beforeChecks: { app.stop() }) { session in
            app.launch(with: session.id)
            return session.id
        }
        #expect(id == "s1")
        #expect(app.events == ["launch s1", "stop"])
        #expect(SessionStub.calls.compactMap(\.body).count == 3)
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }

    @MainActor
    @Test func asyncScopedFormReportsEveryFailureAndCloses() async throws {
        SessionStub.failChecks = ["unmatched", "sessionless"]
        let app = FakeApp()
        let failure = try await #require(throws: MoqTestSessionError.self) {
            try await admin.asyncClient.withTestSession(beforeChecks: { app.stop() }) { _ in }
        }
        #expect(failure.failures.map(\.step) == [.unmatchedRequests, .requestsCarrySession])
        #expect(app.events == ["stop"])
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }

    @Test func asyncScopedFormPutsTheBodyFailureFirstWhenClosingFails() async throws {
        SessionStub.failChecks = ["rejected"]
        let failure = try await #require(throws: MoqTestSessionError.self) {
            try await admin.asyncClient.withTestSession { _ in throw BodyFailure() }
        }
        #expect(failure.failures.map(\.step) == [.body, .rejectedRequests])
    }

    @Test func asyncScopedFormStillClosesWhenTheTaskIsCancelled() async throws {
        let admin = self.admin
        let task = Task {
            try await admin.asyncClient.withTestSession { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(SessionStub.calls.compactMap(\.body).count == 3)
        #expect(SessionStub.calls.last?.route == "DELETE /_admin/sessions/s1")
    }
}

@MainActor
private final class FakeApp {
    var events: [String] = []

    func launch(with sessionID: String) { events.append("launch \(sessionID)") }

    func stop() { events.append("stop") }
}

private final class SessionStub: URLProtocol {
    struct Call {
        let route: String
        let session: String?
        let body: [String: AnyHashable]?
    }

    nonisolated(unsafe) private static var recorded: [Call] = []
    nonisolated(unsafe) static var failChecks: Set<String> = []
    nonisolated(unsafe) static var erroringChecks: Set<String> = []
    nonisolated(unsafe) static var failOpen = false
    nonisolated(unsafe) static var failClose = false
    private static let lock = NSLock()

    static var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        recorded = []
        failChecks = []
        erroringChecks = []
        failOpen = false
        failClose = false
    }

    static func clearCalls() {
        lock.lock()
        defer { lock.unlock() }
        recorded = []
    }

    static func note(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(Call(route: event, session: nil, body: nil))
    }

    static let unknownRequest = MoqRequestRecord(
        id: "7", timestamp: 7, method: "GET", path: "/v1/unknown", endpoint: nil, status: 404, variant: nil,
        reason: "no endpoint", callNumber: nil)

    private static let unknownRow =
        #"{"id":"7","timestamp":7,"method":"GET","path":"/v1/unknown","status":404,"reason":"no endpoint"}"#
    private static let rejectedRow = #"""
        {"id":"8","timestamp":8,"method":"GET","path":"/v1/me","endpoint":"GET /v1/me","status":400,
         "reason":"missing_required_header",
         "rejection":{"kind":"request_rule","code":"missing_required_header","message":"Header 'Authorization' is required"}}
        """#
    private static let sessionlessRow = #"""
        {"id":"9","timestamp":9,"method":"GET","path":"/v1/anon","status":428,"reason":"missing session",
         "rejection":{"kind":"session","code":"session_required","message":"Missing X-Mock-Session header"}}
        """#

    private static func result(ok: Bool, message: String, matched: [String]) -> String {
        #"{"ok":\#(ok),"count":\#(matched.count),"expected":0,"message":"\#(message)","#
            + #""nearMisses":[],"unattributed":[],"matched":[\#(matched.joined(separator: ","))]}"#
    }

    private static func check(named body: [String: Any]) -> String {
        if body["unmatched"] != nil { return "unmatched" }
        if body["rejected"] != nil { return "rejected" }
        return "sessionless"
    }

    private static func respond(method: String, path: String, body: [String: Any]?) -> (Int, String) {
        switch (method, path) {
        case ("POST", "/_admin/sessions"):
            return failOpen ? (503, "unavailable") : (200, #"{"id":"s1"}"#)
        case ("DELETE", _):
            return failClose ? (500, "close failed") : (204, "")
        default:
            let name = check(named: body ?? [:])
            if erroringChecks.contains(name) { return (500, "query failed") }
            guard failChecks.contains(name) else { return (200, result(ok: true, message: "ok", matched: [])) }
            switch name {
            case "unmatched":
                return (200, result(ok: true, message: "1 unmatched", matched: [unknownRow]))
            case "rejected":
                return (
                    200,
                    result(
                        ok: false, message: "Expected 0 rejected, found 1: missing_required_header",
                        matched: [rejectedRow])
                )
            default:
                return (
                    200,
                    result(
                        ok: false, message: "Expected 0 session-less, found 1: session_required",
                        matched: [sessionlessRow])
                )
            }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let method = request.httpMethod else { return }
        let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: AnyHashable]
        Self.lock.lock()
        Self.recorded.append(
            Call(
                route: "\(method) \(url.path)", session: request.value(forHTTPHeaderField: "X-Mock-Session"),
                body: body))
        let (status, text) = Self.respond(method: method, path: url.path, body: body)
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
#endif
