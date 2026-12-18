import Foundation
import Testing

@testable import MoqCore
@testable import MoqFormat

/// A bundle on disk in a fresh temporary directory, removed by `remove()`.
private struct TemporaryBundle {
    let path: String

    init(manifestYAML: String, endpoints: [String: String] = [:], fixtures: [String: Data] = [:]) throws {
        path = (NSTemporaryDirectory() as NSString).appendingPathComponent("variables-\(UUID().uuidString).moqproj")
        let fileManager = FileManager.default
        let endpointsPath = (path as NSString).appendingPathComponent("endpoints")
        let fixturesPath = (path as NSString).appendingPathComponent("fixtures")
        try fileManager.createDirectory(atPath: endpointsPath, withIntermediateDirectories: true)
        try fileManager.createDirectory(atPath: fixturesPath, withIntermediateDirectories: true)
        try manifestYAML.write(
            toFile: (path as NSString).appendingPathComponent("project.yml"), atomically: true, encoding: .utf8)
        for (name, yaml) in endpoints {
            try yaml.write(
                toFile: (endpointsPath as NSString).appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        for (name, data) in fixtures {
            try data.write(to: URL(fileURLWithPath: (fixturesPath as NSString).appendingPathComponent(name)))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

private let manifestHead = """
    version: "1"
    name: "ExampleApp"
    defaults:
      delay_ms: 0
      auth:
        type: none
        verify: false
        header_name: null
      network:
        latency_ms: 0
        jitter_ms: 0
        packet_loss_percent: 0
    """

private let pingEndpoint = """
    id: ping
    method: GET
    path: /ping
    variants:
      - name: ok
        default: true
        status: 200
        body: "pong"
    """

private func defaults() -> ProjectDefaults {
    ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior())
}

private func project(
    variables: [String: String]?, variants: [ProjectVariant], projectPath: String = "/tmp/variables.moqproj"
) -> MoqProject {
    MoqProject(
        manifest: ProjectManifest(name: "ExampleApp", defaults: defaults(), variables: variables),
        endpoints: [EndpointDocument(id: "users", method: "GET", path: "/users", variants: variants)],
        projectPath: projectPath)
}

@Suite("variables: in project.yml loads and writes")
struct ProjectVariablesLoadWriteTests {
    @Test("The loader reads variables as strings")
    func loads() throws {
        let bundle = try TemporaryBundle(
            manifestYAML: manifestHead + """

                variables:
                  baseURL: "http://api.example.test"
                  port: "8080"
                  empty: ""
                """,
            endpoints: ["ping.yml": pingEndpoint])
        defer { bundle.remove() }

        let loaded = try ProjectLoader().load(from: bundle.path)
        #expect(loaded.manifest.variables == ["baseURL": "http://api.example.test", "port": "8080", "empty": ""])
    }

    @Test("A manifest without variables loads with none")
    func absent() throws {
        let bundle = try TemporaryBundle(manifestYAML: manifestHead, endpoints: ["ping.yml": pingEndpoint])
        defer { bundle.remove() }
        #expect(try ProjectLoader().load(from: bundle.path).manifest.variables == nil)
    }

    @Test("A name given twice under variables: is rejected by the loader")
    func duplicateKey() throws {
        let bundle = try TemporaryBundle(
            manifestYAML: manifestHead + """

                variables:
                  host: "a.example.test"
                  host: "b.example.test"
                """,
            endpoints: ["ping.yml": pingEndpoint])
        defer { bundle.remove() }

        let error = #expect(throws: ProjectLoadError.self) {
            try ProjectLoader().load(from: bundle.path)
        }
        guard case .invalidManifest(_, let underlying) = error else {
            Issue.record("Expected an invalid manifest, got \(String(describing: error))")
            return
        }
        let message = String(describing: underlying)
        #expect(message.contains("duplicate") && message.contains("host"))
    }

    @Test("The writer emits variables sorted by name with every value quoted")
    func writes() throws {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("write-\(UUID().uuidString).moqproj")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let source = project(
            variables: ["zeta": "8080", "alpha": "true", "mid": "null"],
            variants: [ProjectVariant(name: "ok", isDefault: true, status: 200)], projectPath: path)

        try ProjectWriter().write(source, to: path)

        let yaml = try String(contentsOfFile: (path as NSString).appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(yaml.hasSuffix("\nvariables:\n  \"alpha\": \"true\"\n  \"mid\": \"null\"\n  \"zeta\": \"8080\"\n"))
    }

    @Test("Variables survive a write and reload unchanged, awkward values included")
    func roundTrip() throws {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("trip-\(UUID().uuidString).moqproj")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let variables = [
            "baseURL": "http://api.example.test:8080/v1",
            "port": "8080",
            "flag": "true",
            "nothing": "null",
            "empty": "",
            "quoted": "say \"hi\" \\ back",
            "reference": "{{other}}",
            "colon": "key: value # not a comment",
            "unicode": "caf\u{E9} \u{1F600}",
            "_": "underscore",
        ]
        let source = project(
            variables: variables, variants: [ProjectVariant(name: "ok", isDefault: true, status: 200)],
            projectPath: path)

        try ProjectWriter().write(source, to: path)
        let reloaded = try ProjectLoader().load(from: path)

        #expect(reloaded.manifest.variables == variables)

        let manifestPath = (path as NSString).appendingPathComponent("project.yml")
        let firstWrite = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        try ProjectWriter().write(reloaded, to: path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: manifestPath)) == firstWrite)
    }

    @Test("No variables or an empty map writes no variables: key")
    func omittedWhenEmpty() throws {
        for variables in [nil, [:]] as [[String: String]?] {
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("none-\(UUID().uuidString).moqproj")
            defer { try? FileManager.default.removeItem(atPath: path) }
            try ProjectWriter().write(
                project(
                    variables: variables, variants: [ProjectVariant(name: "ok", isDefault: true, status: 200)],
                    projectPath: path),
                to: path)
            let yaml = try String(
                contentsOfFile: (path as NSString).appendingPathComponent("project.yml"), encoding: .utf8)
            #expect(!yaml.contains("variables"))
        }
    }

    @Test("Copy helpers replace one field and keep every other")
    func copyHelpers() {
        let manifest = ProjectManifest(
            name: "ExampleApp", description: "d", defaults: defaults(),
            globalRules: GlobalRules(requiredHeaders: [], verifyCookies: true), addons: ["jwt-claims": .object([:])],
            scenarios: ["s": ProjectScenario(variants: ["users": "ok"])],
            redact: ProjectRedaction(headers: ["X-Session-Ref"]), variables: ["a": "1"])

        let withoutAddons = manifest.replacing(addons: nil)
        #expect(withoutAddons.addons == nil)
        #expect(withoutAddons.replacing(addons: manifest.addons) == manifest)

        let withVariables = manifest.replacing(variables: ["b": "2"])
        #expect(withVariables.variables == ["b": "2"])
        #expect(withVariables.redact == manifest.redact)
        #expect(withVariables.replacing(variables: ["a": "1"]) == manifest)
    }
}
