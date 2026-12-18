import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqFormat
@testable import MoqRuntime

@Suite("Project variables: bundle → resolve → serve")
struct ProjectVariablesIntegrationTests {
    private let emulatorHost = "http://10.0.2.2:8080"

    private var bundlePath: String {
        get throws {
            try #require(
                Bundle.module.url(forResource: "variables-app.moqproj", withExtension: nil, subdirectory: "Fixtures")
            ).path
        }
    }

    private func serve(_ overrides: VariableOverrides) async throws -> Application {
        let project = try ProjectLoader().load(from: try bundlePath)
        #expect(ProjectValidator().validate(project).isEmpty)
        let variables = try ProjectVariables.resolve(declared: project.manifest.variables, overrides: overrides)
        let store = InMemoryMockStore()
        for endpoint in try ProjectToRuntimeConverter.convert(project, variables: variables) {
            await store.register(endpoint)
        }
        return try await buildApp(store: store)
    }

    private func fileContents() throws -> [String: Data] {
        let root = try bundlePath
        let enumerator = try #require(FileManager.default.enumerator(atPath: root))
        var contents: [String: Data] = [:]
        while let relative = enumerator.nextObject() as? String {
            let path = (root as NSString).appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue
            else { continue }
            contents[relative] = try Data(contentsOf: URL(fileURLWithPath: path))
        }
        return contents
    }

    private func profile(_ app: Application) async throws -> [String: String] {
        var decoded: [String: String] = [:]
        try await app.test(.get, "/api/v1/profile") { res in
            #expect(res.status == .ok)
            decoded = try res.content.decode([String: String].self)
        }
        return decoded
    }

    @Test("Defaults render into a JSON body and a Location header")
    func defaults() async throws {
        let app = try await serve(VariableOverrides())
        defer { await app.shutdownAfterTest() }

        let body = try await profile(app)
        #expect(body["self"] == "http://localhost:8080/api/v1/profile")
        #expect(body["avatar"] == "https://cdn.example.test/avatars/1.png")
        #expect(body["email"] == "user@example.com")

        try await app.test(.post, "/api/v1/sessions") { res in
            #expect(res.status == .created)
            #expect(res.headers[.location] == "http://localhost:8080/api/v1/sessions/1")
            #expect(res.body.string == "Session created at http://localhost:8080/api/v1/sessions/1")
        }
    }

    @Test("An override replaces its default everywhere and leaves the other variables alone")
    func override() async throws {
        let overrides = try VariableOverrides(environment: ["MOQ_VAR_baseURL": emulatorHost])
        let app = try await serve(overrides)
        defer { await app.shutdownAfterTest() }

        let body = try await profile(app)
        #expect(body["self"] == "\(emulatorHost)/api/v1/profile")
        #expect(body["avatar"] == "https://cdn.example.test/avatars/1.png")

        try await app.test(.post, "/api/v1/sessions") { res in
            #expect(res.headers[.location] == "\(emulatorHost)/api/v1/sessions/1")
        }
    }

    @Test("A streamed body_file fixture is rendered and JSON-escaped per its Content-Type")
    func streamedFixture() async throws {
        let quoted = #"http://10.0.2.2:8080/"q""#
        let app = try await serve(try VariableOverrides(arguments: ["baseURL=\(quoted)"]))
        defer { await app.shutdownAfterTest() }

        try await app.testing(.running) { client in
            let response = try await client.send(
                ClientRequest(method: .get, url: URI(path: "/api/v1/events"), headers: [:], body: .empty))
            var responseBody = response.body
            let data = try await responseBody.collect() ?? Data()
            #expect(response.status == .ok)
            #expect(response.headers[.transferEncoding] == "chunked")
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            #expect(lines.count == 2)
            for (index, line) in lines.enumerated() {
                let event = try JSONDecoder().decode(Event.self, from: Data(line.utf8))
                #expect(event.href == "\(quoted)/api/v1/events/\(index + 1)")
            }
        }
    }

    @Test("Serving with and without overrides leaves every bundle file as it was")
    func bundleUnchanged() async throws {
        let before = try fileContents()
        #expect(before.keys.contains("fixtures/events.ndjson"))

        for overrides in [VariableOverrides(), try VariableOverrides(arguments: ["baseURL=\(emulatorHost)"])] {
            let app = try await serve(overrides)
            _ = try await profile(app)
            try await app.testing(.running) { client in
                let response = try await client.send(
                    ClientRequest(method: .get, url: URI(path: "/api/v1/events"), headers: [:], body: .empty))
                var responseBody = response.body
                _ = try await responseBody.collect()
            }
            await app.shutdownAfterTest()
        }

        #expect(try fileContents() == before)
        let fixture = try String(
            contentsOfFile: ((try bundlePath) as NSString).appendingPathComponent("fixtures/events.ndjson"),
            encoding: .utf8)
        #expect(fixture.contains("{{baseURL}}"))
    }

    private struct Event: Decodable {
        let id: Int
        let href: String
    }
}
