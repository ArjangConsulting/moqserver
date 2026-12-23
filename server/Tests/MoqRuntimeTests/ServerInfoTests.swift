import Foundation
import HTTPTypes
import MoqCore
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqRuntime

struct ServerInfoTests {
    @Test("GET /_admin/version reports the build and every capability")
    func versionRoute() async throws {
        let app = try await buildApp(store: InMemoryMockStore())
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/_admin/version") { res async in
            #expect(res.status == .ok)
            let info = try? res.content.decode(ServerInfo.self)
            #expect(info == ServerInfo.current)
            #expect(info?.capabilities.contains("request-query") == true)
        }
    }

    @Test("GET /_admin/settings reports the launch options, whatever session the request names")
    func settingsRoute() async throws {
        let app = try await buildApp(
            store: InMemoryMockStore(), requireSession: true, requestBodyCaptureLimit: 1024,
            captureRequestHeaders: true,
            maxRequestBodySize: 2048)
        defer { await app.shutdownAfterTest() }
        let expected =
            #"{"captureRequestBodies":1024,"captureRequestHeaders":true,"captureRequestQuery":false,"#
            + #""maxBodySize":2048,"requireSession":true}"#
        for headers in [TestHeaders(), ["X-Mock-Session": "no-such-session"]] {
            try await app.test(.get, "/_admin/settings", headers: headers) { res async in
                #expect(res.status == .ok)
                let object = try? JSONSerialization.jsonObject(with: res.body.data)
                let sorted = object.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
                #expect(sorted.map { String(decoding: $0, as: UTF8.self) } == expected)
            }
        }
    }

    @Test("GET /_admin/settings defaults to everything off")
    func defaultSettings() async throws {
        let app = try await buildApp(store: InMemoryMockStore())
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/_admin/settings") { res async in
            let settings = try? res.content.decode(ServerSettings.self)
            #expect(settings == ServerSettings())
            #expect(settings?.maxBodySize == 10 * 1024 * 1024)
            #expect(settings?.captureRequestBodies == 0)
        }
    }

    @Test("GET /_admin/settings needs admin credentials when the server has them")
    func settingsNeedAdminAuth() async throws {
        let app = try await buildApp(
            store: InMemoryMockStore(), config: ServerConfig(admin: .init(bearerToken: "admin-token")))
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/_admin/settings") { res async in #expect(res.status == .unauthorized) }
        try await app.test(.get, "/_admin/settings", headers: ["Authorization": "Bearer admin-token"]) { res async in
            #expect(res.status == .ok)
            #expect(!res.body.string.contains("admin-token"))
        }
    }

    @Test("GET /_admin/variables lists names and sources, never values, and ignores the session")
    func variablesRoute() async throws {
        let resolved = try ProjectVariables.resolve(
            declared: ["region": "hidden-default", "baseURL": "hidden-default", "token": "hidden-default"],
            overrides: VariableOverrides(
                arguments: ["baseURL=hidden-argument"], environment: ["MOQ_VAR_token": "hidden-environment"]))
        let app = try await buildApp(store: InMemoryMockStore(), variables: ServerVariable.list(resolved))
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/_admin/variables", headers: ["X-Mock-Session": "no-such-session"]) { res async in
            #expect(res.status == .ok)
            let list = try? res.content.decode(ServerVariableList.self)
            #expect(
                list?.variables == [
                    ServerVariable(name: "baseURL", source: .argument),
                    ServerVariable(name: "region", source: .project),
                    ServerVariable(name: "token", source: .environment),
                ])
            #expect(!res.body.string.contains("hidden"))
        }
    }

    @Test("GET /_admin/variables is empty without variables and needs admin credentials when configured")
    func variablesEmptyAndProtected() async throws {
        let app = try await buildApp(
            store: InMemoryMockStore(), config: ServerConfig(admin: .init(bearerToken: "admin-token")))
        defer { await app.shutdownAfterTest() }
        try await app.test(.get, "/_admin/variables") { res async in #expect(res.status == .unauthorized) }
        try await app.test(.get, "/_admin/variables", headers: ["Authorization": "Bearer admin-token"]) { res async in
            #expect(res.body.string == #"{"variables":[]}"#)
        }
    }

    @Test("A source build reports itself as unreleased")
    func unstampedBuild() {
        #expect(ServerInfo.current.version == nil)
        #expect(ServerInfo.current.commit == nil)
        #expect(ServerInfo.versionDescription == "unreleased build")
    }

    @Test("Capability names are unique kebab-case")
    func capabilityNames() {
        let names = ServerCapability.allCases.map(\.rawValue)
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.range(of: "^[a-z]+(-[a-z]+)*$", options: .regularExpression) != nil })
    }

    @Test("Every capability is documented in ADMIN_API.md")
    func capabilitiesDocumented() throws {
        let docs = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/ADMIN_API.md")
        let text = try String(contentsOf: docs, encoding: .utf8)
        for capability in ServerCapability.allCases {
            #expect(text.contains("`\(capability.rawValue)`"), "\(capability.rawValue) missing from ADMIN_API.md")
        }
    }
}
