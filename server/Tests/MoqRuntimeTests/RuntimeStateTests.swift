import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqRuntime

private func graphQLEndpoint(operation: EndpointOperation, variants: [ResponseVariant]) -> Endpoint {
    Endpoint(
        key: EndpointKey(method: .post, path: "/graphql"), authRequirement: .none, variants: variants,
        operation: operation)
}

private func graphQLBody(_ operationName: String) -> Data {
    Data(string: #"{"query":"query \#(operationName) { x }","operationName":"\#(operationName)"}"#)
}

@Suite("GraphQL per-operation runtime state")
struct GraphQLOperationStateTests {
    private func store() async -> InMemoryMockStore {
        let store = InMemoryMockStore()
        await store.register(
            graphQLEndpoint(
                operation: EndpointOperation(type: .query, name: "GetUser"),
                variants: [
                    ResponseVariant(name: "first", statusCode: .ok, body: Data("user-1".utf8), callCount: 1),
                    ResponseVariant(name: "later", statusCode: .ok, body: Data("user-n".utf8)),
                    ResponseVariant(name: "error", statusCode: .internalServerError, body: Data("boom".utf8)),
                ]))
        await store.register(
            graphQLEndpoint(
                operation: EndpointOperation(type: .query, name: "GetCart"),
                variants: [
                    ResponseVariant(name: "first", statusCode: .ok, body: Data("cart-1".utf8), callCount: 1),
                    ResponseVariant(name: "later", statusCode: .ok, body: Data("cart-n".utf8)),
                ]))
        return store
    }

    @Test("Each operation keeps its own call count")
    func separateCallCounts() async throws {
        let store = await store()
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        let json: TestHeaders = ["Content-Type": "application/json"]
        try await app.test(.post, "/graphql", headers: json, body: graphQLBody("GetUser")) { res async in
            #expect(res.body.string == "user-1")
        }
        try await app.test(.post, "/graphql", headers: json, body: graphQLBody("GetCart")) { res async in
            #expect(res.body.string == "cart-1")
        }
        #expect(await store.currentCallCount(for: "POST /graphql#GetUser") == 1)
        #expect(await store.currentCallCount(for: "POST /graphql#GetCart") == 1)
        #expect(await store.currentCallCount(for: "POST /graphql") == 0)
    }

    @Test("An admin override addressed with ?operation= affects only that operation")
    func perOperationOverride() async throws {
        let store = await store()
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        let json: TestHeaders = ["Content-Type": "application/json"]
        try await app.test(
            .put, "/_admin/endpoints/POST/graphql/variant?operation=GetUser", headers: json,
            body: Data(string: #"{"variant":"error"}"#)
        ) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.post, "/graphql", headers: json, body: graphQLBody("GetUser")) { res async in
            #expect(res.status == .internalServerError)
        }
        try await app.test(.post, "/graphql", headers: json, body: graphQLBody("GetCart")) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.get, "/_admin/endpoints") { res async in
            let items = try? JSONDecoder().decode([EndpointListItem].self, from: res.body.data)
            #expect(items?.map(\.key) == ["POST /graphql#GetCart", "POST /graphql#GetUser"])
            #expect(items?.first { $0.operation == "GetUser" }?.activeVariant == "error")
        }
        try await app.test(.get, "/_admin/endpoints/POST/graphql") { res async in
            #expect(res.status == .notFound)
            #expect(res.body.string.contains("?operation="))
        }
    }

    @Test("Runtime scenarios accept GraphQL operation keys")
    func scenarioWithOperationKey() async throws {
        let store = await store()
        try await store.defineScenario(
            RuntimeScenario(name: "user-down", overrides: ["POST /graphql#GetUser": "error"]))
        try await store.activateScenario("user-down")
        #expect(await store.activeVariantOverride(for: "POST /graphql#GetUser") == "error")
    }

    @Test("Anonymous operations get a stable document-hash selector")
    func anonymousSelector() {
        let operation = EndpointOperation(type: .query, document: "query {  me { id } }")
        let same = EndpointOperation(type: .query, document: "query { me { id } }")
        #expect(operation.stateSelector == same.stateSelector)
        #expect(operation.stateSelector.hasPrefix("query:"))
        #expect(operation.stateSelector.count == "query:".count + 16)
    }
}

@Suite("API-key auth nested in allOf/anyOf over HTTP")
struct NestedAPIKeyAuthTests {
    let config = ServerConfig(auth: .init(bearerTokens: ["valid-bearer"], apiKeys: ["X-API-Key": "valid-key"]))

    @Test("allOf(bearer, apiKey) needs both headers")
    func allOfBearerAndKey() async throws {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/secure", auth: .allOf([.bearer, .apiKey(headerName: "X-API-Key")])))
        let app = try await buildApp(store: store, config: config)
        defer { await app.shutdownAfterTest() }
        try await app.test(
            .get, "/secure", headers: ["Authorization": "Bearer valid-bearer", "X-API-Key": "valid-key"]
        ) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.get, "/secure", headers: ["Authorization": "Bearer valid-bearer"]) { res async in
            #expect(res.status == .unauthorized)
        }
    }

    @Test("anyOf(bearer, apiKey) accepts the key alone")
    func anyOfKeyAlone() async throws {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/secure", auth: .anyOf([.bearer, .apiKey(headerName: "X-API-Key")])))
        let app = try await buildApp(store: store, config: config)
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/secure", headers: ["X-API-Key": "valid-key"]) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.get, "/secure", headers: ["X-API-Key": "wrong"]) { res async in
            #expect(res.status == .unauthorized)
        }
    }
}

@Suite("Accept negotiation with variants that have nothing to negotiate")
struct AcceptFallbackTests {
    @Test("A bodyless 204 answers Accept: text/html instead of 406")
    func bodylessVariantIsAcceptable() async throws {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .delete, path: "/items/{id}",
                variants: [ResponseVariant(name: "deleted", isDefault: true, statusCode: HTTPStatusCode(code: 204))]))
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        try await app.test(.delete, "/items/1", headers: ["Accept": "text/html"]) { res async in
            #expect(res.status == .noContent)
        }
    }

    @Test("A variant without Content-Type is acceptable, but q=0 still excludes it")
    func untypedVariant() async throws {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/blob",
                variants: [ResponseVariant(name: "raw", headers: [], body: Data("bytes".utf8))]))
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/blob", headers: ["Accept": "application/xml"]) { res async in
            #expect(res.status == .ok)
        }
        try await app.test(.get, "/blob", headers: ["Accept": "*/*;q=0"]) { res async in
            #expect(res.status == .notAcceptable)
        }
    }
}

@Suite("Runtime session expiry and listing")
struct RuntimeSessionExpiryTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000)
        func now() -> Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    @Test("Idle sessions expire and free capacity; used sessions stay alive")
    func idleExpiry() async throws {
        let clock = Clock()
        let store = InMemoryMockStore()
        await store.setClock { clock.now() }
        await store.configureSessionExpiry(idleTimeout: 60)
        let idle = try await store.createRuntimeSession()
        let active = try await store.createRuntimeSession()

        clock.advance(45)
        #expect(await store.runtimeSession(active) != nil)
        clock.advance(30)
        #expect(await store.runtimeSession(idle) == nil)
        #expect(await store.listRuntimeSessions().map(\.id) == [active])
        #expect(await store.listRuntimeSessions().first?.expiresAt == 1_000 + 45 + 60)
    }

    @Test("Capacity errors clear once stale sessions expire")
    func capacityRecovers() async throws {
        let clock = Clock()
        let store = InMemoryMockStore()
        await store.setClock { clock.now() }
        await store.configureSessionExpiry(idleTimeout: 60)
        for _ in 0..<InMemoryMockStore.maxRuntimeSessions { _ = try await store.createRuntimeSession() }
        await #expect(throws: RuntimeScenarioError.self) { try await store.createRuntimeSession() }
        clock.advance(61)
        _ = try await store.createRuntimeSession()
    }

    @Test("GET /_admin/sessions lists live sessions; a capacity 409 reports code conflict")
    func listSessionsRoute() async throws {
        let store = InMemoryMockStore()
        await store.configureSessionExpiry(idleTimeout: nil)
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        let id = try await store.createRuntimeSession()
        try await app.test(.get, "/_admin/sessions") { res async in
            let sessions = try? JSONDecoder().decode([RuntimeSessionInfo].self, from: res.body.data)
            #expect(sessions?.map(\.id) == [id])
            #expect(sessions?.first?.expiresAt == nil)
        }
        for _ in 1..<InMemoryMockStore.maxRuntimeSessions { _ = try await store.createRuntimeSession() }
        try await app.test(.post, "/_admin/sessions") { res async in
            #expect(res.status == .conflict)
            let body = try? JSONDecoder().decode(ErrorResponse.self, from: res.body.data)
            #expect(body?.code == "conflict")
        }
    }
}

@Suite("POST /_admin/reload")
struct ProjectReloadTests {
    final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshot: RuntimeProjectSnapshot
        private var failure: (any Error)?
        init(_ snapshot: RuntimeProjectSnapshot) { self.snapshot = snapshot }
        func set(_ snapshot: RuntimeProjectSnapshot) { lock.withLock { self.snapshot = snapshot } }
        func fail(_ error: any Error) { lock.withLock { failure = error } }
        func load() throws -> RuntimeProjectSnapshot {
            try lock.withLock {
                if let failure { throw failure }
                return snapshot
            }
        }
    }

    struct Broken: Error {}

    private func endpoint(_ path: String, variants: [String] = ["default"]) -> Endpoint {
        makeTestEndpoint(
            method: .get, path: path,
            variants: variants.map { ResponseVariant(name: $0, isDefault: $0 == variants.first, body: Data($0.utf8)) })
    }

    @Test("Reload serves new routes, keeps valid state and reports dropped state")
    func reloadSwapsProject() async throws {
        let store = InMemoryMockStore()
        let original = [
            endpoint("/users", variants: ["default", "empty"]), endpoint("/legacy", variants: ["a", "b"]),
        ]
        for item in original { await store.register(item) }
        let source = Source(RuntimeProjectSnapshot(endpoints: original, scenarios: [:]))
        let app = try await buildApp(store: store, reloadSource: { try source.load() })
        defer { await app.shutdownAfterTest() }
        let session = try await store.createRuntimeSession()
        await store.setVariantOverride(for: "GET /users", variant: "empty")
        await store.setVariantOverride(for: "GET /legacy", variant: "b")

        source.set(
            RuntimeProjectSnapshot(
                endpoints: [endpoint("/users", variants: ["default", "empty"]), endpoint("/orders")],
                scenarios: ["empty-users": ["GET /users": "empty"]]))
        try await app.test(.post, "/_admin/reload") { res async in
            #expect(res.status == .ok)
            let summary = try? JSONDecoder().decode(ReloadSummary.self, from: res.body.data)
            #expect(summary?.endpoints == 2)
            #expect(summary?.sessions == 1)
            #expect(summary?.warnings == ["[global] dropped variant override GET /legacy → b"])
        }
        try await app.test(.get, "/orders") { res async in #expect(res.status == .ok) }
        try await app.test(.get, "/legacy") { res async in #expect(res.status == .notFound) }
        try await app.test(.get, "/users") { res async in #expect(res.body.string == "empty") }
        try await app.test(.get, "/orders", headers: ["X-Mock-Session": session]) { res async in
            #expect(res.status == .ok)
        }
        #expect(await store.allScenarios().map(\.name) == ["empty-users"])
    }

    @Test("Reload reports bundle warnings apart from dropped state")
    func reloadReportsDiagnostics() async throws {
        let store = InMemoryMockStore()
        await store.register(endpoint("/users"))
        let warning = ValidationDiagnostic(
            severity: .warning, message: "m", file: "endpoints/users.yml", field: "variants[0].body",
            code: .undeclaredVariable, endpointID: "users", variantName: "ok")
        let source = Source(
            RuntimeProjectSnapshot(
                endpoints: [endpoint("/users")], scenarios: [:],
                diagnostics: [ValidationDiagnostic(severity: .error, message: "e"), warning]))
        let app = try await buildApp(store: store, reloadSource: { try source.load() })
        defer { await app.shutdownAfterTest() }
        try await app.test(.post, "/_admin/reload") { res async in
            #expect(res.status == .ok)
            let summary = try? JSONDecoder().decode(ReloadSummary.self, from: res.body.data)
            #expect(summary?.warnings == [])
            #expect(summary?.diagnostics == [ReloadDiagnostic(warning)])
            #expect(res.body.string.contains(#""code":"W_UNDECLARED_VARIABLE""#))
            #expect(res.body.string.contains(#""endpointId":"users""#))
        }

        source.set(RuntimeProjectSnapshot(endpoints: [endpoint("/users")], scenarios: [:]))
        try await app.test(.post, "/_admin/reload") { res async in
            #expect(res.body.string.contains(#""diagnostics":[]"#))
        }
    }

    @Test("The variable list follows a successful reload and survives a failed one")
    func reloadUpdatesVariables() async throws {
        let store = InMemoryMockStore()
        await store.register(endpoint("/users"))
        let source = Source(
            RuntimeProjectSnapshot(
                endpoints: [endpoint("/users")], scenarios: [:],
                variables: [ServerVariable(name: "region", source: .project)]))
        let app = try await buildApp(
            store: store, variables: [ServerVariable(name: "baseURL", source: .argument)],
            reloadSource: { try source.load() })
        defer { await app.shutdownAfterTest() }
        let before = ServerVariableList(variables: [ServerVariable(name: "baseURL", source: .argument)])
        try await app.test(.get, "/_admin/variables") { res async in
            #expect((try? res.content.decode(ServerVariableList.self)) == before)
        }
        try await app.test(.post, "/_admin/reload") { res async in #expect(res.status == .ok) }
        let after = ServerVariableList(variables: [ServerVariable(name: "region", source: .project)])
        try await app.test(.get, "/_admin/variables") { res async in
            #expect((try? res.content.decode(ServerVariableList.self)) == after)
        }
        source.fail(Broken())
        try await app.test(.post, "/_admin/reload") { res async in #expect(res.status == .unprocessableContent) }
        try await app.test(.get, "/_admin/variables") { res async in
            #expect((try? res.content.decode(ServerVariableList.self)) == after)
        }
    }

    @Test("A failed reload keeps serving the previous project")
    func failedReloadKeepsProject() async throws {
        let store = InMemoryMockStore()
        await store.register(endpoint("/users"))
        let source = Source(RuntimeProjectSnapshot(endpoints: [endpoint("/users")], scenarios: [:]))
        source.fail(Broken())
        let app = try await buildApp(store: store, reloadSource: { try source.load() })
        defer { await app.shutdownAfterTest() }
        try await app.test(.post, "/_admin/reload") { res async in
            #expect(res.status == .unprocessableContent)
        }
        try await app.test(.get, "/users") { res async in #expect(res.status == .ok) }
    }

    @Test("A reload applies the bundle's new credential names to request capture")
    func reloadUpdatesCredentialNames() async throws {
        let store = InMemoryMockStore()
        await store.register(endpoint("/users"))
        let source = Source(RuntimeProjectSnapshot(endpoints: [endpoint("/users")], scenarios: [:]))
        let app = try await buildApp(store: store, captureRequestHeaders: true, reloadSource: { try source.load() })
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/users", headers: ["X-Session-Ref": "ref-1"]) { _ async in }
        #expect(
            await store.recentRequests().first?.requestHeaders?.first { $0.name == "x-session-ref" }?.value == "ref-1")

        source.set(
            RuntimeProjectSnapshot(
                endpoints: [endpoint("/users")], scenarios: [:],
                credentialNames: CredentialNames(extraHeaders: ["X-Session-Ref"])))
        try await app.test(.post, "/_admin/reload") { res async in #expect(res.status == .ok) }
        try await app.test(.get, "/users", headers: ["X-Session-Ref": "ref-2"]) { _ async in }
        let header = await store.recentRequests().first?.requestHeaders?.first { $0.name == "x-session-ref" }
        #expect(header?.redacted == true)
        #expect(header?.value == nil)
    }

    @Test("Without a reload source the route answers 501")
    func reloadUnavailable() async throws {
        let app = try await buildApp(store: InMemoryMockStore())
        defer { await app.shutdownAfterTest() }
        try await app.test(.post, "/_admin/reload") { res async in
            #expect(res.status == .notImplemented)
        }
    }
}

@Suite("Config override keys are checked against the project")
struct ConfigOverrideWarningTests {
    @Test("Typos and unknown variants are reported, valid keys are not")
    func warnings() {
        let endpoints = [
            makeTestEndpoint(
                method: .get, path: "/users",
                variants: [ResponseVariant(name: "default"), ResponseVariant(name: "empty")])
        ]
        let config = ServerConfig(
            variantOverrides: ["GET /users": "empty", "get /users/": "empty", "GET /orders": "x", "GET /users ": "y"],
            delayOverrides: ["GET /users": 1, "POST /users": 2])
        let warnings = config.unknownOverrideWarnings(endpoints: endpoints)
        #expect(warnings.contains { $0.hasPrefix("variantOverrides[get /users/]") && $0.contains("`GET /users`") })
        #expect(warnings.contains { $0.hasPrefix("variantOverrides[GET /orders]") })
        #expect(warnings.contains { $0.hasPrefix("delayOverrides[POST /users]") })
        #expect(!warnings.contains { $0.hasPrefix("variantOverrides[GET /users]") })
        #expect(!warnings.contains { $0.hasPrefix("delayOverrides[GET /users]") })

        let badVariant = ServerConfig(variantOverrides: ["GET /users": "missing"])
        #expect(badVariant.unknownOverrideWarnings(endpoints: endpoints).first?.contains("no variant") == true)
    }
}
