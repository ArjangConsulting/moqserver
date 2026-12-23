import ArgumentParser
import Foundation
import Testing

@testable import MoqCLI
@testable import MoqCore
@testable import MoqFormat
@testable import MoqRuntime

@Suite("serve and validate take variable overrides from arguments and the environment")
struct VariableOverrideTests {
    private let defaultHost = "http://localhost:8080"

    private func manifest(variables: [String: String]) -> String {
        var yaml = """
            version: "1"
            name: ExampleApp
            defaults:
              delay_ms: 0
              auth:
                type: none
                verify: false
              network:
                latency_ms: 0
                jitter_ms: 0
                packet_loss_percent: 0
            """
        if !variables.isEmpty {
            yaml += "\nvariables:\n"
            for (name, value) in variables.sorted(by: { $0.key < $1.key }) {
                yaml += "  \(name): \"\(value)\"\n"
            }
        }
        return yaml
    }

    private func makeBundle(variables: [String: String]) throws -> String {
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("vars-\(UUID().uuidString).moqproj")
        let endpoints = (root as NSString).appendingPathComponent("endpoints")
        try FileManager.default.createDirectory(atPath: endpoints, withIntermediateDirectories: true)
        try writeManifest(in: root, variables: variables)
        try """
        id: profile
        method: GET
        path: /profile
        variants:
          - name: ok
            default: true
            status: 200
            headers:
              Content-Type: "application/json"
              Location: "{{baseURL}}/profile"
            body:
              self: "{{baseURL}}/profile"
              greeting: "{{greeting}}"
        """.write(
            toFile: (endpoints as NSString).appendingPathComponent("profile.yml"), atomically: true, encoding: .utf8)
        return root
    }

    private func writeManifest(in root: String, variables: [String: String]) throws {
        try manifest(variables: variables).write(
            toFile: (root as NSString).appendingPathComponent("project.yml"), atomically: true, encoding: .utf8)
    }

    private func served(_ store: InMemoryMockStore) async throws -> (body: [String: String], location: String?) {
        let variant = try #require(await store.lookup(method: .get, path: "/profile")?.variants.first)
        let body = try #require(variant.body)
        let decoded = try JSONDecoder().decode([String: String].self, from: body)
        return (decoded, variant.headers.first { $0.0 == "Location" }?.1)
    }

    private func body(of snapshot: RuntimeProjectSnapshot) throws -> [String: String] {
        let data = try #require(snapshot.endpoints.first?.variants.first?.body)
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    @Test("serve reads repeated --variable arguments and MOQ_VAR_ entries")
    func serveParsing() throws {
        let command = try ServeCommand.parse([
            "--project", "p.moqproj", "--variable", "baseURL=http://10.0.2.2:8080", "--variable", "empty=",
        ])
        #expect(command.variables == ["baseURL=http://10.0.2.2:8080", "empty="])

        let overrides = try command.variableOverrides(
            environment: ["MOQ_VAR_greeting": "hi", "MOQ_VAR_baseURL": "http://ignored.example.test", "PATH": "/bin"])
        #expect(
            overrides.effective == [
                .init(name: "baseURL", value: "http://10.0.2.2:8080", source: .argument),
                .init(name: "empty", value: "", source: .argument),
                .init(name: "greeting", value: "hi", source: .environment(variable: "MOQ_VAR_greeting")),
            ])
    }

    @Test("validate reads the same option and environment")
    func validateParsing() throws {
        let command = try ValidateCommand.parse(["--project", "p.moqproj", "--variable", "a=1"])
        let overrides = try command.variableOverrides(environment: ["MOQ_VAR_b": "2"])
        #expect(overrides.effective.map(\.name) == ["a", "b"])
    }

    @Test("A malformed or repeated --variable is refused before anything loads")
    func malformedArguments() throws {
        let missingEquals = try ServeCommand.parse(["--project", "p.moqproj", "--variable", "baseURL"])
        #expect(throws: VariableError.missingSeparator(argumentIndex: 0)) {
            try missingEquals.variableOverrides(environment: [:])
        }
        let repeated = try ServeCommand.parse(["--project", "p.moqproj", "--variable", "a=1", "--variable", "a=2"])
        #expect(throws: VariableError.duplicateArgument(name: "a")) {
            try repeated.variableOverrides(environment: [:])
        }
    }

    @Test("An argument wins over the environment, which wins over the default")
    func precedence() throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }

        let neither = try ServeCommand.prepare(path: root)
        #expect(try body(of: neither.snapshot)["self"] == "\(defaultHost)/profile")

        let environment = ["MOQ_VAR_baseURL": "http://env.example.test"]
        let fromEnvironment = try ServeCommand.prepare(
            path: root, overrides: try VariableOverrides(environment: environment))
        #expect(try body(of: fromEnvironment.snapshot)["self"] == "http://env.example.test/profile")

        let both = try ServeCommand.prepare(
            path: root,
            overrides: try VariableOverrides(arguments: ["baseURL=http://arg.example.test"], environment: environment))
        #expect(try body(of: both.snapshot)["self"] == "http://arg.example.test/profile")
        #expect(both.variables.source(of: "baseURL") == .argument)
        #expect(
            both.snapshot.variables == [
                ServerVariable(name: "baseURL", source: .argument), ServerVariable(name: "greeting", source: .project),
            ])
        #expect(ServeCommand.describeOverrides(both.variables) == ["baseURL (argument)"])
        #expect(try body(of: both.snapshot)["greeting"] == "hello")
    }

    @Test("An override for an undeclared variable fails startup and registers nothing")
    func unknownOverrideFailsStartup() async throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let command = try ServeCommand.parse(["--project", root, "--variable", "port=9090"])
        let overrides = try command.variableOverrides(environment: [:])
        let store = InMemoryMockStore()

        await #expect(throws: ExitCode.failure) {
            _ = try await command.loadProject(into: store, credentialFlags: CredentialFlags(), overrides: overrides)
        }
        #expect(await store.allEndpoints().isEmpty)
        #expect(throws: VariableError.undeclared(name: "port", source: .argument)) {
            try ServeCommand.prepare(path: root, overrides: overrides)
        }
    }

    @Test("Startup serves the overridden value in the body and the Location header")
    func startupServesOverride() async throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let command = try ServeCommand.parse(["--project", root])
        let overrides = try command.variableOverrides(environment: ["MOQ_VAR_baseURL": "http://10.0.2.2:8080"])
        let store = InMemoryMockStore()

        _ = try await command.loadProject(into: store, credentialFlags: CredentialFlags(), overrides: overrides)

        let served = try await served(store)
        #expect(served.body["self"] == "http://10.0.2.2:8080/profile")
        #expect(served.location == "http://10.0.2.2:8080/profile")
        let manifestOnDisk = try String(
            contentsOfFile: (root as NSString).appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(!manifestOnDisk.contains("10.0.2.2"))
    }

    @Test("A reload keeps the startup overrides and picks up changed defaults")
    func reloadKeepsOverrides() async throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let overrides = try VariableOverrides(arguments: ["baseURL=http://10.0.2.2:8080"])
        let (store, reloader) = try await startedServer(root: root, overrides: overrides)

        try writeManifest(in: root, variables: ["baseURL": "http://changed.example.test", "greeting": "welcome"])
        _ = try await reloader.reload()

        let served = try await served(store)
        #expect(served.body["self"] == "http://10.0.2.2:8080/profile")
        #expect(served.body["greeting"] == "welcome")
    }

    @Test("A reload reports the new bundle's validation warnings, never an overridden value")
    func reloadReportsBundleWarnings() async throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let overrides = try VariableOverrides(arguments: ["baseURL=http://10.0.2.2:8080"])
        let (_, reloader) = try await startedServer(root: root, overrides: overrides)
        #expect(try await reloader.reload().diagnostics.isEmpty)

        try writeManifest(in: root, variables: ["baseURL": defaultHost, "idle": "x"])
        let summary = try await reloader.reload()
        #expect(summary.warnings.isEmpty)
        #expect(summary.diagnostics.map(\.code) == ["W_UNDECLARED_VARIABLE", "W_UNUSED_VARIABLE"])
        #expect(!summary.diagnostics.contains { $0.message.contains("10.0.2.2") })
    }

    @Test("A reload that drops an overridden variable fails and the previous version keeps serving")
    func reloadFailsWhenOverriddenVariableRemoved() async throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let overrides = try VariableOverrides(arguments: ["baseURL=http://10.0.2.2:8080"])
        let (store, reloader) = try await startedServer(root: root, overrides: overrides)

        try writeManifest(in: root, variables: ["greeting": "welcome"])
        do {
            _ = try await reloader.reload()
            Issue.record("the reload must fail while --variable names a variable the bundle no longer declares")
        } catch let error as ProjectReloadError {
            #expect(error.description.contains("baseURL"))
            #expect(!error.description.contains("10.0.2.2"))
        }

        let served = try await served(store)
        #expect(served.body["self"] == "http://10.0.2.2:8080/profile")
        #expect(served.body["greeting"] == "hello")
    }

    @Test("validate reports an override the project cannot take")
    func validateConversionProblem() throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let project = try ProjectLoader().load(from: root)

        #expect(ValidateCommand.conversionProblem(project, overrides: VariableOverrides()) == nil)
        let unknown = ValidateCommand.conversionProblem(
            project, overrides: try VariableOverrides(arguments: ["port=9090"]))
        #expect(unknown?.contains("\"port\"") == true)
    }

    @Test("validate and serve list overrides by name and source, marking an empty one")
    func overrideLines() throws {
        let root = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let overrides = try VariableOverrides(
            arguments: ["greeting=shown-nowhere"], environment: ["MOQ_VAR_baseURL": ""])
        let expected = ["baseURL (environment variable MOQ_VAR_baseURL, empty)", "greeting (argument)"]

        let project = try ProjectLoader().load(from: root)
        #expect(ValidateCommand.overrideLines(project, overrides: overrides) == expected)
        let prepared = try ServeCommand.prepare(path: root, overrides: overrides)
        #expect(ServeCommand.describeOverrides(prepared.variables) == expected)

        let unknown = try VariableOverrides(arguments: ["port=9090"])
        #expect(ValidateCommand.overrideLines(project, overrides: unknown).isEmpty)
    }

    @Test("validate --strict fails on warnings, which pass without it, and not on an empty override")
    func validateStrict() throws {
        let clean = try makeBundle(variables: ["baseURL": defaultHost, "greeting": "hello"])
        defer { try? FileManager.default.removeItem(atPath: clean) }
        var cleanStrict = try ValidateCommand.parse(["--project", clean, "--strict", "--variable", "greeting="])
        #expect(throws: Never.self) { try cleanStrict.run() }

        let undeclared = try makeBundle(variables: ["baseURL": defaultHost])
        defer { try? FileManager.default.removeItem(atPath: undeclared) }
        var relaxed = try ValidateCommand.parse(["--project", undeclared])
        #expect(throws: Never.self) { try relaxed.run() }
        var strict = try ValidateCommand.parse(["--project", undeclared, "--strict"])
        #expect(throws: ExitCode.failure) { try strict.run() }
    }

    private func startedServer(
        root: String, overrides: VariableOverrides
    ) async throws -> (InMemoryMockStore, MockReloader) {
        let command = try ServeCommand.parse(["--project", root])
        let store = InMemoryMockStore()
        _ = try await command.loadProject(into: store, credentialFlags: CredentialFlags(), overrides: overrides)
        let reloader = MockReloader(
            store: store, table: MockRouteTable(endpoints: await store.allEndpoints()),
            source: { try ServeCommand.prepare(path: root, overrides: overrides).snapshot })
        return (store, reloader)
    }
}
