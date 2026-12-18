import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqRuntime

struct RequireSessionTests {
    private func store() async -> InMemoryMockStore {
        let store = InMemoryMockStore()
        await store.register(makeTestEndpoint(method: .get, path: "/users"))
        return store
    }

    @Test("--require-session rejects mock requests without X-Mock-Session and records them globally")
    func rejectsMissingSession() async throws {
        let store = await store()
        let app = try await buildApp(store: store, requireSession: true)
        defer { await app.shutdownAfterTest() }
        for path in ["/users", "/unknown"] {
            try await app.test(.get, path) { res async in
                #expect(res.status == .preconditionRequired)
                #expect(res.body.string.contains("session_required"))
            }
        }
        let history = await store.recentRequests()
        #expect(history.map(\.reason) == ["missing session", "missing session"])
        #expect(await store.currentCallCount(for: "GET /users") == 0)
    }

    @Test("--require-session serves session requests and leaves admin and health routes open")
    func allowsSessionAndAdmin() async throws {
        let store = await store()
        let app = try await buildApp(store: store, requireSession: true)
        defer { await app.shutdownAfterTest() }
        let id = try await store.createRuntimeSession()
        try await app.test(.get, "/users", headers: ["X-Mock-Session": id]) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.get, "/health") { res async in #expect(res.status == .ok) }
        try await app.test(.get, "/_admin/requests") { res async in #expect(res.status == .ok) }
    }

    @Test("Without the flag, requests without a session still use global state")
    func defaultUnchanged() async throws {
        let app = try await buildApp(store: await store())
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/users") { res async in #expect(res.status == .ok) }
    }
}

@Suite("Response bodies do not depend on the request's authority")
struct RequestAuthorityTests {
    @Test("Over a real socket a body is the same whatever Host and X-Forwarded-* say, streamed or not")
    func bodyIgnoresAuthority() async throws {
        let body = #"{"self":"http://api.example.test/profile","literal":"{{baseURL}}"}"#
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/profile", variants: [ResponseVariant(name: "default", body: Data(body.utf8))]))
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/stream",
                variants: [
                    ResponseVariant(
                        name: "default", body: Data(body.utf8), stream: ResponseStream(chunkBytes: 7))
                ]))
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }

        let headerSets: [TestHeaders] = [
            [:],
            ["Host": "10.0.2.2:8080"],
            ["X-Forwarded-Host": "mocks.example.test", "X-Forwarded-Proto": "https"],
            ["Host": "internal:8080", "X-Forwarded-Host": "mocks.example.test:443", "X-Forwarded-Proto": "https"],
        ]
        // One running server for every request: each liveTest starts and stops its own.
        try await app.testing(.running) { client in
            for path in ["/profile", "/stream"] {
                for headers in headerSets {
                    let response = try await client.send(
                        ClientRequest(method: .get, url: URI(path: path), headers: headers.fields, body: .empty))
                    var responseBody = response.body
                    let data = try await responseBody.collect() ?? Data()
                    #expect(response.status == .ok)
                    #expect(String(decoding: data, as: UTF8.self) == body)
                }
            }
        }
    }
}
