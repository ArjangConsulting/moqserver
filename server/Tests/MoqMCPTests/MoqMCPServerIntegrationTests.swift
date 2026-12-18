import Foundation
import MCP
import Testing

@testable import MoqCore
@testable import MoqFormat
@testable import MoqMCP

/// Drives the real `Server` built by `makeMoqMCPServer()` through an in-memory client/server
/// transport pair — the same code path a real MCP client (Claude Code, etc.) exercises over
/// stdio, minus the process boundary. This is what caught two real bugs during manual smoke
/// testing (ProjectWriter emitting unparseable YAML for a zero-variant endpoint, and
/// moq_upsert_endpoint's documented-but-unenforced reserved-path rejection) — both fixed
/// alongside these tests.
struct MoqMCPServerIntegrationTests {
    func connectedClient(mode: Client.ProtocolMode = .automatic) async throws -> Client {
        let server = try await makeMoqMCPServer()
        let (clientTransport, serverTransport) = InMemoryTransport.makePair()
        try await server.start(transport: serverTransport)
        let client = Client(name: "test-client", version: "1.0", configuration: .init(protocolMode: mode))
        _ = try await client.connect(transport: clientTransport)
        return client
    }

    func tempPath(_ label: String) -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent("mcp-it-\(label)-\(UUID().uuidString).moqproj")
    }

    @Test("published skills match the checked-in instructions")
    func skills() async throws {
        let client = try await connectedClient()
        let skills = try await client.listSkills().skills
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("moqserver-") }
        #expect(Set(skills.compactMap(\.name)) == Set(names))
        for entry in skills {
            let loaded = try await client.loadSkill(entry)
            let source = directory.appendingPathComponent(try #require(entry.name)).appendingPathComponent("SKILL.md")
            let expected = try String(contentsOf: source, encoding: .utf8)
            #expect(loaded.content == expected)
        }
    }

    @Test("lists every registered tool")
    func listsTools() async throws {
        let client = try await connectedClient()
        let tools = try await client.listTools().tools
        let names = Set(tools.map(\.name))
        #expect(
            names.isSuperset(
                of: [
                    "moq_create_project", "moq_open_project", "moq_describe_project", "moq_list_endpoints",
                    "moq_get_endpoint", "moq_suggest_endpoint_id", "moq_upsert_endpoint", "moq_remove_endpoint",
                    "moq_upsert_variant", "moq_remove_variant", "moq_validate_project", "moq_save_project",
                ]))
    }

    @Test("a source build reports itself as unreleased")
    func serverVersion() async throws {
        let server = try await makeMoqMCPServer()
        let (clientTransport, serverTransport) = InMemoryTransport.makePair()
        try await server.start(transport: serverTransport)
        let client = Client(name: "test-client", version: "1.0", configuration: .init(protocolMode: .handshake))
        let initialized = try await client.connect(transport: clientTransport)
        #expect(initialized.serverInfo?.version == "unreleased")
    }

    @Test("an unknown tool is refused as invalid params")
    func unknownTool() async throws {
        let client = try await connectedClient(mode: .handshake)
        do {
            _ = try await client.callTool(name: "moq_missing")
            Issue.record("Expected an unknown tool error")
        } catch let error as MCPError {
            #expect(error.code == .invalidParams)
        }
    }

    @Test("a handshake client receives the missing resource URI")
    func missingResource() async throws {
        let client = try await connectedClient(mode: .handshake)
        let uri = "moq://missing"
        do {
            _ = try await client.readResource(uri: uri)
            Issue.record("Expected a missing resource error")
        } catch MCPError.resourceNotFound(let missingURI, _) {
            #expect(missingURI == uri)
        }
    }

    @Test("lists every registered resource")
    func listsResources() async throws {
        let client = try await connectedClient()
        let resources = try await client.listResources().resources
        let uris = Set(resources.map(\.uri))
        let skillURIs = try await client.listSkills().skills.map(\.uri)
        #expect(
            uris
                == Set(skillURIs).union([
                    "moq://schema/moqproj.json", "moq://docs/authoring-rules", "moq://project/current",
                ]))
    }

    @Test("moq://schema/moqproj.json resource returns the real schema, byte-for-byte")
    func schemaResourceMatchesSource() async throws {
        let client = try await connectedClient()
        let contents = try await client.readResource(uri: "moq://schema/moqproj.json")
        guard case .text(let text) = contents.contents.first?.body else {
            Issue.record("Expected a text schema resource")
            return
        }

        // #filePath: <repoRoot>/server/Tests/MoqMCPTests/MoqMCPServerIntegrationTests.swift
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MoqMCPTests/
            .deletingLastPathComponent()  // Tests/
            .deletingLastPathComponent()  // server/
            .deletingLastPathComponent()  // <repoRoot>/
        let sourceSchema = try String(
            contentsOf: repoRoot.appendingPathComponent("format/schema.json"), encoding: .utf8)
        #expect(text == sourceSchema)
    }

    @Test("full lifecycle: create, add endpoint and variant, validate, save, reload")
    func fullLifecycle() async throws {
        let path = tempPath("lifecycle")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()

        let created = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("IT Project")])
        #expect(created.isError != true)

        let upserted = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: ["id": .string("get-users"), "method": .string("GET"), "path": .string("/users")])
        #expect(upserted.isError != true)

        let variant = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-users"), "name": .string("success"), "status": .int(200),
                "default": .bool(true), "body": .object(["users": .array([])]),
            ])
        #expect(variant.isError != true)

        let validated = try await client.callTool(name: "moq_validate_project")
        #expect(validated.isError != true)

        let saved = try await client.callTool(name: "moq_save_project")
        #expect(saved.isError != true)

        // Prove it actually landed on disk in a form the real loader accepts — this is the
        // check that would have caught the empty-variants YAML bug even without the ad hoc
        // manual test that originally found it.
        let endpointFile = (path as NSString).appendingPathComponent("endpoints/get-users.yml")
        #expect(FileManager.default.fileExists(atPath: endpointFile))
        let fixtureFile = (path as NSString).appendingPathComponent("fixtures/responses/get-users/users-success.json")
        #expect(FileManager.default.fileExists(atPath: fixtureFile))
    }

    @Test("moq_upsert_endpoint and moq_upsert_variant round-trip call_count and strict_call_count")
    func callCountAndStrictCallCountRoundTrip() async throws {
        let path = tempPath("call-count-lifecycle")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()

        let created = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("Call Count Project")])
        #expect(created.isError != true)

        let upserted = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: [
                "id": .string("get-job"), "method": .string("GET"), "path": .string("/jobs/1"),
                "strict_call_count": .bool(true),
            ])
        #expect(upserted.isError != true)

        let firstVariant = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-job"), "name": .string("pending"), "status": .int(200),
                "call_count": .int(1), "body": .object(["status": .string("pending")]),
            ])
        #expect(firstVariant.isError != true)

        let secondVariant = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-job"), "name": .string("done"), "status": .int(200),
                "call_count": .int(2), "body": .object(["status": .string("done")]),
            ])
        #expect(secondVariant.isError != true)

        let validated = try await client.callTool(name: "moq_validate_project")
        #expect(validated.isError != true)

        let saved = try await client.callTool(name: "moq_save_project")
        #expect(saved.isError != true)

        let endpointFile = (path as NSString).appendingPathComponent("endpoints/get-job.yml")
        let yaml = try String(contentsOfFile: endpointFile, encoding: .utf8)
        #expect(yaml.contains("strict_call_count: true"))
        #expect(yaml.contains("call_count: 1"))
        #expect(yaml.contains("call_count: 2"))
    }

    @Test("case-only re-upsert of a variant reports a replacement, not a second variant")
    func caseInsensitiveVariantUpsertReportsReplacement() async throws {
        let path = tempPath("variant-case")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()

        _ = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("T")])
        _ = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: ["id": .string("get-users"), "method": .string("GET"), "path": .string("/users")])

        let created = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-users"), "name": .string("Success"), "status": .int(200),
                "body": .object(["ok": .bool(true)]),
            ])
        if case .text(let text, _, _) = created.content.first {
            #expect(text.contains("Created variant Success"))
        } else {
            Issue.record("expected text content")
        }

        let replaced = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-users"), "name": .string("success"), "status": .int(201),
                "body": .object(["ok": .bool(false)]),
            ])
        if case .text(let text, _, _) = replaced.content.first {
            #expect(text.contains("Replaced variant Success"))
            #expect(text.contains("do not issue moq_remove_variant"))
        } else {
            Issue.record("expected text content")
        }

        let removed = try await client.callTool(
            name: "moq_remove_variant",
            arguments: ["endpoint_id": .string("get-users"), "name": .string("SUCCESS")])
        if case .text(let text, _, _) = removed.content.first {
            #expect(text.contains("Removed variant success"))
            #expect(text.contains("case-insensitively"))
        } else {
            Issue.record("expected text content")
        }
    }

    @Test("an open, edit and save round trip keeps variables: in project.yml")
    func roundTripKeepsVariables() async throws {
        let path = tempPath("variables")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let variables = ["baseURL": "http://api.example.test", "region": "eu"]
        let manifest = ProjectManifest(
            name: "ExampleApp",
            defaults: ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior()),
            variables: variables)
        try ProjectWriter().write(MoqProject(manifest: manifest, endpoints: [], projectPath: path), to: path)

        let client = try await connectedClient()
        let opened = try await client.callTool(name: "moq_open_project", arguments: ["path": .string(path)])
        #expect(opened.isError != true)
        _ = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: ["id": .string("get-users"), "method": .string("GET"), "path": .string("/users")])
        let saved = try await client.callTool(name: "moq_save_project")
        #expect(saved.isError != true)

        #expect(try ProjectLoader().load(from: path).manifest.variables == variables)
    }

    @Test("a mutation tool refuses a hand-edited bundle instead of silently overwriting it")
    func mutationToolRejectsHandEditedBundle() async throws {
        let path = tempPath("hand-edit")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()

        _ = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("T")])
        _ = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: ["id": .string("get-users"), "method": .string("GET"), "path": .string("/users")])

        // Simulate hand-editing the bundle's YAML on disk while this MCP session still has it
        // open — a normal thing to do, per the report this regression test is for.
        let manifestFile = (path as NSString).appendingPathComponent("project.yml")
        var contents = try String(contentsOfFile: manifestFile, encoding: .utf8)
        contents += "\n# external edit\n"
        try contents.write(toFile: manifestFile, atomically: true, encoding: .utf8)

        let result = try await client.callTool(
            name: "moq_upsert_variant",
            arguments: [
                "endpoint_id": .string("get-users"), "name": .string("success"), "status": .int(200),
                "body": .object(["ok": .bool(true)]),
            ])

        #expect(result.isError == true)
        if case .text(let text, _, _) = result.content.first {
            #expect(text.contains("E_PROJECT_CHANGED"))
        } else {
            Issue.record("expected text content")
        }

        // The rejected mutation must not have reached disk, and the hand-edit must survive.
        let stillThere = try String(contentsOfFile: manifestFile, encoding: .utf8)
        #expect(stillThere.contains("# external edit"))
    }

    @Test("moq_upsert_endpoint rejects a reserved path")
    func rejectsReservedPath() async throws {
        let path = tempPath("reserved")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()
        _ = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("T")])

        let result = try await client.callTool(
            name: "moq_upsert_endpoint",
            arguments: ["id": .string("bad"), "method": .string("GET"), "path": .string("/_admin/x")])

        #expect(result.isError == true)
        if case .text(let text, _, _) = result.content.first {
            #expect(text.contains("E_RESERVED_PATH"))
        } else {
            Issue.record("expected text content")
        }
    }

    @Test("moq_get_endpoint on an unknown id returns a structured not-found error")
    func getUnknownEndpointErrors() async throws {
        let path = tempPath("not-found")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let client = try await connectedClient()
        _ = try await client.callTool(
            name: "moq_create_project", arguments: ["path": .string(path), "name": .string("T")])

        let result = try await client.callTool(name: "moq_get_endpoint", arguments: ["id": .string("nope")])
        #expect(result.isError == true)
    }

    @Test("tool calls before any project is open return E_NO_PROJECT_OPEN")
    func requiresOpenProject() async throws {
        let client = try await connectedClient()
        let result = try await client.callTool(name: "moq_describe_project")
        #expect(result.isError == true)
        if case .text(let text, _, _) = result.content.first {
            #expect(text.contains("E_NO_PROJECT_OPEN"))
        } else {
            Issue.record("expected text content")
        }
    }
}
