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

struct BaseURLTemplatingTests {
    private func app(body: String, stream: ResponseStream? = nil) async throws -> Application {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/profile",
                variants: [ResponseVariant(name: "default", body: Data(body.utf8), stream: stream)]))
        return try await buildApp(store: store)
    }

    @Test("{{baseURL}} resolves to the scheme and host the client used")
    func substitutesHost() async throws {
        let app = try await app(body: #"{"avatar":"{{baseURL}}/img/a.png","next":"{{baseURL}}/p/2"}"#)
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/profile", headers: ["Host": "10.0.2.2:8080"]) { res async in
            #expect(
                res.body.string == #"{"avatar":"http://10.0.2.2:8080/img/a.png","next":"http://10.0.2.2:8080/p/2"}"#)
        }
        try await app.test(
            .get, "/profile",
            headers: ["Host": "internal:8080", "X-Forwarded-Proto": "https", "X-Forwarded-Host": "mocks.example.test"]
        ) { res async in
            #expect(res.body.string.hasPrefix(#"{"avatar":"https://mocks.example.test/img"#))
        }
    }

    @Test("{{baseURL}} over a real socket uses the Host the client sent")
    func substitutesHostOverSocket() async throws {
        let app = try await app(body: #"{"self":"{{baseURL}}/profile"}"#)
        defer { await app.shutdownAfterTest() }
        try await app.testing(.running) { client in
            let port = try #require(client.port)
            let response = try await client.get(URI(scheme: "http", host: "localhost", port: port, path: "/profile"))
            let text = try await response.body.string(max: .unlimited) ?? ""
            // Vapor 5.0.0-beta.4 builds its Request from the header fields alone, and the HTTP
            // server has already moved `Host` out of them into the request authority, so the
            // handler falls back to the address the connection reached. The in-memory test above
            // cannot see this: it hands the fields over untouched. When Vapor exposes the
            // authority this stops being an issue and the test says so.
            withKnownIssue("Vapor 5 does not expose the Host header to handlers") {
                #expect(text == #"{"self":"http://localhost:\#(port)/profile"}"#)
            }
            #expect(text == #"{"self":"http://127.0.0.1:\#(port)/profile"}"#)
        }
    }

    @Test("Bodies without the token are returned byte for byte")
    func untouchedWithoutToken() {
        let data = Data([0xFF, 0x00, 0x7B, 0x7B])
        #expect(MockHandler.substituteBaseURL(in: data, baseURL: "http://x") == data)
        #expect(
            MockHandler.substituteBaseURL(in: Data("{{baseURL}}{{baseURL}}".utf8), baseURL: "h")
                == Data("hh".utf8))
    }
}
