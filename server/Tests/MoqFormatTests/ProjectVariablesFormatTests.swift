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

private func resolved(_ declared: [String: String]) throws -> ResolvedVariables {
    try ProjectVariables.resolve(declared: declared, overrides: VariableOverrides())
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

    @Test("Unquoted scalars under variables: load as their text")
    func looseScalarsLoadAsText() throws {
        let bundle = try TemporaryBundle(
            manifestYAML: manifestHead + """

                variables:
                  port: 8080
                  ratio: 1.5
                  flag: true
                  nothing: null
                  tilde: ~
                  bare:
                """,
            endpoints: ["ping.yml": pingEndpoint])
        defer { bundle.remove() }

        let loaded = try ProjectLoader().load(from: bundle.path)
        #expect(
            loaded.manifest.variables == [
                "port": "8080", "ratio": "1.5", "flag": "true", "nothing": "null", "tilde": "~", "bare": "",
            ])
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

@Suite("ProjectValidator checks variables and references to them")
struct ProjectVariablesValidationTests {
    let validator = ProjectValidator()

    @Test("An invalid name is an error on project.yml")
    func invalidName() {
        let diagnostics = validator.validate(
            project(variables: ["base-url": "x", "ok": "y"], variants: [ProjectVariant(name: "ok", status: 200)]))
        let errors = diagnostics.filter { $0.code == .invalidVariableName }
        #expect(errors.count == 1)
        #expect(errors.first?.severity == .error)
        #expect(errors.first?.file == "project.yml")
        #expect(errors.first?.field == "variables.base-url")
    }

    @Test("A value with a control character is an error that does not quote the value")
    func controlCharacterValue() {
        let diagnostics = validator.validate(
            project(variables: ["token": "line\nbreak"], variants: [ProjectVariant(name: "ok", status: 200)]))
        let errors = diagnostics.filter { $0.code == .invalidVariableValue }
        #expect(errors.count == 1)
        #expect(errors.first?.severity == .error)
        #expect(errors.first?.field == "variables.token")
        #expect(errors.first?.message.contains("line") == false)
    }

    @Test("A declared reference and an empty value raise nothing")
    func declaredIsClean() {
        let diagnostics = validator.validate(
            project(
                variables: ["host": "", "_x": "1"],
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200, headers: ["Location": "{{host}}/a"],
                        body: .object(["next": .string("{{host}}/{{_x}}")]))
                ]))
        #expect(diagnostics.filter { $0.code == .undeclaredVariable || $0.severity == .error }.isEmpty)
    }

    @Test("Undeclared references in a header and an inline body are warnings with their location")
    func undeclaredInline() {
        let diagnostics = validator.validate(
            project(
                variables: ["host": "h"],
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200,
                        headers: ["Content-Type": "text/plain", "Location": "{{scheme}}://{{host}}"],
                        body: .string("{{count}} items, {{count}} again, {{ spaced }}"))
                ]))
        let warnings = diagnostics.filter { $0.code == .undeclaredVariable }
        #expect(warnings.allSatisfy { $0.severity == .warning })
        #expect(warnings.allSatisfy { $0.endpointID == "users" && $0.variantName == "ok" })
        #expect(warnings.allSatisfy { $0.file == "endpoints/users.yml" })
        #expect(warnings.map(\.field) == ["variants[0].headers.Location", "variants[0].body"])
        #expect(warnings.first?.message.contains("{{scheme}}") == true)
        #expect(warnings.last?.message.contains("{{count}}") == true)
    }

    @Test("A textual fixture with an undeclared reference warns on the endpoint file and names the fixture")
    func undeclaredInFixture() throws {
        let bundle = try TemporaryBundle(
            manifestYAML: manifestHead, fixtures: ["users.json": Data(#"{"next":"{{baseURL}}/page/2"}"#.utf8)])
        defer { bundle.remove() }
        let diagnostics = validator.validate(
            project(
                variables: nil,
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200, headers: ["Content-Type": "application/json"],
                        bodyFile: "fixtures/users.json")
                ],
                projectPath: bundle.path))
        let warnings = diagnostics.filter { $0.code == .undeclaredVariable }
        #expect(warnings.count == 1)
        #expect(warnings.first?.file == "endpoints/users.yml")
        #expect(warnings.first?.field == "variants[0].body_file")
        #expect(warnings.first?.message.contains("{{baseURL}}") == true)
        #expect(warnings.first?.message.contains("fixtures/users.json") == true)
    }

    @Test("A body with an explicit non-textual Content-Type raises no warning, however it is encoded")
    func unrenderedBodiesAreSkipped() throws {
        let bundle = try TemporaryBundle(
            manifestYAML: manifestHead, fixtures: ["logo.png": Data("{{baseURL}}".utf8)])
        defer { bundle.remove() }
        let diagnostics = validator.validate(
            project(
                variables: nil,
                variants: [
                    ProjectVariant(
                        name: "binary", isDefault: true, status: 200, headers: ["Content-Type": "image/png"],
                        bodyFile: "fixtures/logo.png"),
                    ProjectVariant(
                        name: "octets", status: 200, headers: ["Content-Type": "application/octet-stream"],
                        body: .string(Data("{{baseURL}}".utf8).base64EncodedString()), bodyEncoding: .base64),
                ],
                projectPath: bundle.path))
        #expect(diagnostics.filter { $0.code == .undeclaredVariable }.isEmpty)
    }

    @Test("A body without a Content-Type, or base64-encoded text, is checked like any textual body")
    func untypedAndBase64BodiesAreChecked() {
        let diagnostics = validator.validate(
            project(
                variables: nil,
                variants: [
                    ProjectVariant(
                        name: "untyped", isDefault: true, status: 200, headers: ["X-Trace": "1"],
                        body: .string("{{baseURL}}")),
                    ProjectVariant(
                        name: "base64", status: 200, headers: ["Content-Type": "text/plain"],
                        body: .string(Data("{{baseURL}}".utf8).base64EncodedString()), bodyEncoding: .base64),
                ]))
        let warnings = diagnostics.filter { $0.code == .undeclaredVariable }
        #expect(warnings.map(\.variantName) == ["untyped", "base64"])
        #expect(warnings.allSatisfy { $0.field?.hasSuffix(".body") == true })
    }

    @Test("A declared name with spaces inside the braces warns once per place and counts as a use")
    func spacedReference() {
        let diagnostics = validator.validate(
            project(
                variables: ["host": "h"],
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200,
                        headers: ["Content-Type": "text/plain", "Location": "{{ host }}/a"],
                        body: .string("{{host }} {{host }} {{ other }} {{#each items}}"))
                ]))
        #expect(
            diagnostics.map(\.code) == [.variableReferenceSpacing, .variableReferenceSpacing], "\(diagnostics)")
        #expect(diagnostics.map(\.field) == ["variants[0].headers.Location", "variants[0].body"])
        #expect(diagnostics.allSatisfy { $0.severity == .warning && $0.endpointID == "users" })
        #expect(diagnostics.allSatisfy { $0.message.contains("{{host}}") })
    }

    @Test("A declared name nothing refers to warns on project.yml without its value")
    func unusedVariable() {
        let diagnostics = validator.validate(
            project(
                variables: ["host": "h", "image": "only-in-an-image", "idle": "hidden-value"],
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200, headers: ["Location": "{{host}}"]),
                    ProjectVariant(
                        name: "image", status: 200, headers: ["Content-Type": "image/png"], body: .string("{{image}}")),
                ]))
        #expect(diagnostics.map(\.code) == [.unusedVariable, .unusedVariable], "\(diagnostics)")
        #expect(diagnostics.map(\.field) == ["variables.idle", "variables.image"])
        #expect(diagnostics.allSatisfy { $0.severity == .warning && $0.file == "project.yml" })
        #expect(!diagnostics.contains { $0.message.contains("hidden-value") })
    }

    @Test("A body that cannot be read raises no unused-variable warning, since it may hold the reference")
    func unusedVariableNeedsEveryBody() {
        let diagnostics = validator.validate(
            project(
                variables: ["host": "h"],
                variants: [
                    ProjectVariant(name: "ok", isDefault: true, status: 200, bodyFile: "fixtures/missing.json")
                ]))
        #expect(diagnostics.contains { $0.code == .bodyFileNotFound })
        #expect(!diagnostics.contains { $0.code == .unusedVariable })
    }

    @Test("A header value with CR, LF or NUL is an error even without a reference")
    func invalidHeaderValue() {
        for value in ["a\nb", "a\r\nX-Injected: 1", "a\u{0}b"] {
            let diagnostics = validator.validate(
                project(
                    variables: nil,
                    variants: [ProjectVariant(name: "ok", isDefault: true, status: 200, headers: ["X-Value": value])]
                ))
            let errors = diagnostics.filter { $0.code == .invalidHeaderValue }
            #expect(errors.count == 1)
            #expect(errors.first?.severity == .error)
            #expect(errors.first?.file == "endpoints/users.yml")
            #expect(errors.first?.field == "variants[0].headers.X-Value")
            #expect(errors.first?.variantName == "ok")
        }
        let clean = validator.validate(
            project(
                variables: nil,
                variants: [ProjectVariant(name: "ok", isDefault: true, status: 200, headers: ["X-Value": "a\tb"])]))
        #expect(clean.filter { $0.code == .invalidHeaderValue }.isEmpty)
    }
}

@Suite("ProjectToRuntimeConverter renders variables")
struct ProjectVariablesConversionTests {
    private func convert(
        _ variants: [ProjectVariant], variables declared: [String: String], projectPath: String = "/tmp/x.moqproj"
    ) throws -> [ResponseVariant] {
        let source = project(variables: declared, variants: variants, projectPath: projectPath)
        let endpoints = try ProjectToRuntimeConverter.convert(source, variables: try resolved(declared))
        return try #require(endpoints.first).variants
    }

    @Test("A structured inline body served as JSON gets JSON-escaped values")
    func inlineStructuredJSON() throws {
        let variants = try convert(
            [
                ProjectVariant(
                    name: "ok", status: 200, body: .object(["next": .string("{{host}}/page/2"), "n": .int(1)]))
            ],
            variables: ["host": "http://api.example.test/\"quoted\""])
        let body = try #require(variants.first?.body)
        let parsed = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(parsed["next"] as? String == "http://api.example.test/\"quoted\"/page/2")
    }

    @Test("An inline string body served as text gets raw values")
    func inlineText() throws {
        let variants = try convert(
            [
                ProjectVariant(
                    name: "ok", status: 200, headers: ["Content-Type": "text/plain; charset=utf-8"],
                    body: .string("Visit {{host}} \"now\" {{unknown}}"))
            ],
            variables: ["host": "a\"b"])
        #expect(variants.first?.body == Data("Visit a\"b \"now\" {{unknown}}".utf8))
    }

    @Test("A textual fixture is rendered; the file on disk is not changed")
    func fixture() throws {
        let original = Data(#"{"next":"{{host}}/page/2"}"#.utf8)
        let bundle = try TemporaryBundle(manifestYAML: manifestHead, fixtures: ["users.json": original])
        defer { bundle.remove() }
        let variants = try convert(
            [
                ProjectVariant(
                    name: "ok", status: 200, headers: ["Content-Type": "application/vnd.api+json"],
                    bodyFile: "fixtures/users.json")
            ],
            variables: ["host": "http://api.example.test"], projectPath: bundle.path)
        #expect(variants.first?.body == Data(#"{"next":"http://api.example.test/page/2"}"#.utf8))
        let onDisk = try Data(
            contentsOf: URL(fileURLWithPath: (bundle.path as NSString).appendingPathComponent("fixtures/users.json")))
        #expect(onDisk == original)
    }

    @Test("A body with an explicit non-textual Content-Type is served byte for byte, however it is encoded")
    func binaryUntouched() throws {
        let binary = Data([0x89, 0x50, 0x4E, 0x47]) + Data("{{host}}".utf8)
        let bundle = try TemporaryBundle(manifestYAML: manifestHead, fixtures: ["logo.png": binary])
        defer { bundle.remove() }
        let variants = try convert(
            [
                ProjectVariant(
                    name: "png", status: 200, headers: ["Content-Type": "image/png"], bodyFile: "fixtures/logo.png"),
                ProjectVariant(
                    name: "octets", status: 200, headers: ["Content-Type": "application/octet-stream"],
                    body: .string(binary.base64EncodedString()), bodyEncoding: .base64),
            ],
            variables: ["host": "h"], projectPath: bundle.path)
        #expect(variants.first?.body == binary)
        #expect(variants.last?.body == binary)
    }

    @Test("A body without a Content-Type is rendered raw")
    func noContentType() throws {
        let variants = try convert(
            [
                ProjectVariant(
                    name: "ok", status: 200, headers: ["X-Trace": "1"], body: .string(#"{"self":"{{host}}"}"#))
            ],
            variables: ["host": "a\"b"])
        #expect(variants.first?.headers.contains { $0.0.lowercased() == "content-type" } == false)
        #expect(variants.first?.body == Data(#"{"self":"a"b"}"#.utf8))
    }

    @Test("Each listed textual type is rendered, JSON-escaped only for the JSON types")
    func listedTextualTypes() throws {
        let cases: [(type: String, expected: String)] = [
            ("application/x-ndjson", #"{"v":"a\"b"}"#),
            ("application/jsonl", #"{"v":"a\"b"}"#),
            ("application/yaml", #"{"v":"a"b"}"#),
            ("application/x-yaml", #"{"v":"a"b"}"#),
            ("application/openapi+yaml", #"{"v":"a"b"}"#),
            ("application/vnd.apple.mpegurl", #"{"v":"a"b"}"#),
            ("audio/mpegurl", #"{"v":"a"b"}"#),
        ]
        for testCase in cases {
            let variants = try convert(
                [
                    ProjectVariant(
                        name: "ok", status: 200, headers: ["Content-Type": testCase.type],
                        body: .string(#"{"v":"{{v}}"}"#))
                ],
                variables: ["v": "a\"b"])
            #expect(variants.first?.body == Data(testCase.expected.utf8), "\(testCase.type)")
        }
    }

    @Test("A base64 body with a textual Content-Type renders the same before and after ProjectStore.save")
    func base64RendersTheSameAfterSave() async throws {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("save-\(UUID().uuidString).moqproj")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let declared = ["host": "http://api.example.test"]
        let variables = try resolved(declared)
        let store = try ProjectStore.create(
            manifest: ProjectManifest(name: "ExampleApp", defaults: defaults(), variables: declared), at: path)
        try await store.addEndpoint(
            EndpointDocument(
                id: "users", method: "GET", path: "/users",
                variants: [
                    ProjectVariant(
                        name: "ok", isDefault: true, status: 200, headers: ["Content-Type": "text/plain"],
                        body: .string(Data("Visit {{host}}".utf8).base64EncodedString()), bodyEncoding: .base64)
                ]))

        let before = try ProjectToRuntimeConverter.convert(await store.currentProject, variables: variables)
        try await store.save()
        let saved = try ProjectLoader().load(from: path)
        let after = try ProjectToRuntimeConverter.convert(saved, variables: variables)

        #expect(saved.endpoints.first?.variants.first?.bodyFile != nil)
        #expect(before.first?.variants.first?.body == Data("Visit http://api.example.test".utf8))
        #expect(after.first?.variants.first?.body == before.first?.variants.first?.body)
    }

    @Test("Every header value is rendered without escaping, Content-Type included")
    func headers() throws {
        let variants = try convert(
            [
                ProjectVariant(
                    name: "created", status: 201,
                    headers: ["Location": "{{host}}/users/1", "Content-Type": "{{type}}", "X-Other": "{{other}}"],
                    body: .string("\"{{host}}\""))
            ],
            variables: ["host": "http://api.example.test", "type": "application/json"])
        let headers = try #require(variants.first?.headers)
        #expect(headers.first { $0.0 == "Location" }?.1 == "http://api.example.test/users/1")
        #expect(headers.first { $0.0 == "Content-Type" }?.1 == "application/json")
        #expect(headers.first { $0.0 == "X-Other" }?.1 == "{{other}}")
        #expect(variants.first?.body == Data("\"http://api.example.test\"".utf8))
    }

    @Test("A rendered header value with CR, LF or NUL is a conversion error")
    func headerInjection() throws {
        for value in ["a\r\nX-Injected: 1", "a\nb", "a\u{0}b"] {
            let expected = ProjectConversionError.invalidRenderedHeader(
                endpointID: "users", variant: "ok", header: "X-Value")
            #expect(throws: expected) {
                try convert(
                    [ProjectVariant(name: "ok", status: 200, headers: ["X-Value": "{{v}}"])], variables: ["v": value])
            }
        }
    }

    @Test("Conversion errors describe themselves without variable values")
    func conversionErrorDescriptions() {
        let header = ProjectConversionError.invalidRenderedHeader(endpointID: "users", variant: "ok", header: "X-Value")
        #expect(header.description.contains("X-Value"))
        #expect(header.description.contains("\"users\""))
        #expect(header.description.contains("\"ok\""))
        #expect(ProjectConversionError.invalidStatus(42).description.contains("42"))
        #expect(ProjectConversionError.fixtureOutsideProject("fixtures/../x").description.contains("fixtures/../x"))
        #expect(!ProjectConversionError.delayOverflow.description.isEmpty)
        #expect(!ProjectConversionError.invalidDelay.description.isEmpty)
    }

    @Test("Overrides reach the rendered body")
    func overrides() throws {
        let declared = ["host": "http://localhost:8080"]
        let source = project(
            variables: declared, variants: [ProjectVariant(name: "ok", status: 200, body: .string("{{host}}"))])
        let variables = try ProjectVariables.resolve(
            declared: declared, overrides: try VariableOverrides(arguments: ["host=http://10.0.2.2:8080"]))
        let endpoints = try ProjectToRuntimeConverter.convert(source, variables: variables)
        #expect(endpoints.first?.variants.first?.body == Data("http://10.0.2.2:8080".utf8))
    }
}
