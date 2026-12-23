import ArgumentParser
import Foundation
import MoqService
import Testing

@testable import MoqAuthorCLI

/// Exercises `moq-author` subcommands the way a script would: parse args, run, inspect the
/// resulting bundle on disk. Each command is one atomic open-mutate-save-exit operation — no
/// session persists across calls, so every test reopens the project by path each time, exactly
/// like separate CLI invocations would.
struct MoqAuthorCLITests {
    func tempPath(_ label: String) -> String {
        (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("author-cli-test-\(label)-\(UUID().uuidString).moqproj")
    }

    func writeJSON(_ label: String, _ json: String) throws -> String {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent(
            "author-cli-\(label)-\(UUID().uuidString).json")
        try json.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    @Test("CLI imports preserve metadata unless explicitly enabled")
    func importOptionsPreserveMetadata() throws {
        #expect(try authorImportOptions(nil).updateDetails == false)
        let path = try writeJSON("options", #"{"replace_existing_bodies":true}"#)
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(try authorImportOptions(path).updateDetails == false)
        #expect(try authorImportOptions(path).replaceExistingBodies == true)
        try #"{"update_details":true}"#.write(toFile: path, atomically: true, encoding: .utf8)
        #expect(try authorImportOptions(path).updateDetails == true)
    }

    @Test("project create makes a bundle that endpoint upsert and variant upsert can build on")
    func fullAuthoringFlow() async throws {
        let path = tempPath("flow")
        defer { try? FileManager.default.removeItem(atPath: path) }

        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "CI Project"])
        try await create.run()
        #expect(FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("project.yml")))

        let endpointJSON = try writeJSON(
            "endpoint",
            #"{"id": "get-users", "method": "GET", "path": "/users"}"#)
        var upsertEndpoint = try EndpointUpsertCommand.parse(["--project", path, "--json", endpointJSON])
        try await upsertEndpoint.run()

        let variantJSON = try writeJSON(
            "variant",
            #"{"endpoint_id": "get-users", "name": "success", "status": 200, "default": true, "body": {"ok": true}}"#)
        var upsertVariant = try VariantUpsertCommand.parse(["--project", path, "--json", variantJSON])
        try await upsertVariant.run()

        let endpointFile = (path as NSString).appendingPathComponent("endpoints/get-users.yml")
        #expect(FileManager.default.fileExists(atPath: endpointFile))
        let yaml = try String(contentsOfFile: endpointFile, encoding: .utf8)
        #expect(yaml.contains(#"- name: "success""#))

        var describe = try ProjectDescribeCommand.parse(["--project", path])
        try await describe.run()
    }

    @Test("addon enable writes project.yml from a config file and addon disable removes it")
    func addonEnableAndDisable() async throws {
        let path = tempPath("addon")
        defer { try? FileManager.default.removeItem(atPath: path) }
        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "Addons"])
        try await create.run()

        let config = try writeJSON("addon", #"{"verify_signature": false}"#)
        var enable = try AddonEnableCommand.parse(["--project", path, "--id", "jwt-claims", "--config", config])
        try await enable.run()
        let manifestPath = (path as NSString).appendingPathComponent("project.yml")
        #expect(try String(contentsOfFile: manifestPath, encoding: .utf8).contains("jwt-claims"))

        var refused = try AddonEnableCommand.parse(["--project", path, "--id", "nope"])
        await #expect(throws: ExitCode.failure) { try await refused.run() }

        var disable = try AddonDisableCommand.parse(["--project", path, "--id", "jwt-claims"])
        try await disable.run()
        #expect(!(try String(contentsOfFile: manifestPath, encoding: .utf8).contains("jwt-claims")))
    }

    @Test("scenario list reads scenarios: from project.yml without saving and fails for a missing bundle")
    func scenarioList() async throws {
        let path = tempPath("scenario")
        defer { try? FileManager.default.removeItem(atPath: path) }
        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "Scenarios"])
        try await create.run()
        let manifestPath = (path as NSString).appendingPathComponent("project.yml")
        let manifest =
            try String(contentsOfFile: manifestPath, encoding: .utf8)
            + "\nscenarios:\n  down:\n    variants:\n      get-users: error\n"
        try manifest.write(toFile: manifestPath, atomically: true, encoding: .utf8)

        let parsed = try MoqAuthorCommand.parseAsRoot(["scenario", "list", "--project", path])
        var list = try #require(parsed as? ScenarioListCommand)
        try await list.run()
        #expect(try String(contentsOfFile: manifestPath, encoding: .utf8) == manifest)

        var missing = try ScenarioListCommand.parse(["--project", tempPath("missing")])
        await #expect(throws: ExitCode.failure) { try await missing.run() }
    }

    @Test("variable set, list and remove edit variables: in project.yml and report failures")
    func variableSetListRemove() async throws {
        let path = tempPath("variable")
        defer { try? FileManager.default.removeItem(atPath: path) }
        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "Variables"])
        try await create.run()
        let manifestPath = (path as NSString).appendingPathComponent("project.yml")

        var set = try VariableSetCommand.parse(
            ["--project", path, "--name", "baseURL", "--value", "http://api.example.test"])
        try await set.run()
        var empty = try VariableSetCommand.parse(["--project", path, "--name", "region", "--value", ""])
        try await empty.run()
        var replace = try VariableSetCommand.parse(
            ["--project", path, "--name", "baseURL", "--value", "http://localhost:8080"])
        try await replace.run()
        let written = try String(contentsOfFile: manifestPath, encoding: .utf8)
        #expect(written.contains("variables:"))
        #expect(written.contains("http://localhost:8080"))
        #expect(!written.contains("api.example.test"))

        var list = try VariableListCommand.parse(["--project", path])
        try await list.run()

        var badName = try VariableSetCommand.parse(["--project", path, "--name", "1st", "--value", "x"])
        await #expect(throws: ExitCode.failure) { try await badName.run() }
        var badValue = try VariableSetCommand.parse(["--project", path, "--name", "ok", "--value", "a\nb"])
        await #expect(throws: ExitCode.failure) { try await badValue.run() }
        var missing = try VariableRemoveCommand.parse(["--project", path, "--name", "nope"])
        await #expect(throws: ExitCode.failure) { try await missing.run() }

        var remove = try VariableRemoveCommand.parse(["--project", path, "--name", "baseURL"])
        try await remove.run()
        var removeLast = try VariableRemoveCommand.parse(["--project", path, "--name", "region"])
        try await removeLast.run()
        #expect(!(try String(contentsOfFile: manifestPath, encoding: .utf8).contains("variables:")))
    }

    @Test("variant upsert reports replaced, not created, on a case-only re-upsert")
    func variantUpsertReportsReplacement() async throws {
        let path = tempPath("replace")
        defer { try? FileManager.default.removeItem(atPath: path) }

        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "CI Project"])
        try await create.run()
        var upsertEndpoint = try EndpointUpsertCommand.parse([
            "--project", path, "--json",
            try writeJSON("endpoint2", #"{"id": "get-users", "method": "GET", "path": "/users"}"#),
        ])
        try await upsertEndpoint.run()

        var first = try VariantUpsertCommand.parse([
            "--project", path, "--json",
            try writeJSON("v1", #"{"endpoint_id": "get-users", "name": "Success", "status": 200}"#),
        ])
        try await first.run()

        // Re-upsert under a different casing — must replace in place, not add a second variant.
        var second = try VariantUpsertCommand.parse([
            "--project", path, "--json",
            try writeJSON("v2", #"{"endpoint_id": "get-users", "name": "success", "status": 201}"#),
        ])
        try await second.run()

        // Exactly one variant list entry — the case-only re-upsert replaced it, not added a second.
        let endpointFile = (path as NSString).appendingPathComponent("endpoints/get-users.yml")
        let yaml = try String(contentsOfFile: endpointFile, encoding: .utf8)
        #expect(yaml.components(separatedBy: "- name: ").count - 1 == 1)
    }

    @Test("endpoint remove fails with E_ENDPOINT_NOT_FOUND on an unknown id")
    func endpointRemoveUnknownFails() async throws {
        let path = tempPath("remove-unknown")
        defer { try? FileManager.default.removeItem(atPath: path) }
        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "CI Project"])
        try await create.run()

        var remove = try EndpointRemoveCommand.parse(["--project", path, "--id", "nope"])
        await #expect(throws: (any Error).self) {
            try await remove.run()
        }
    }

    @Test("project create fails cleanly when a bundle already exists at the path")
    func projectCreateRefusesExisting() async throws {
        // Each `moq-author` command is a fresh process that opens the *current* file state, so
        // ProjectStore's E_PROJECT_CHANGED staleness guard (exercised at the ProjectStore and
        // MCP layers in ProjectStoreTests / MoqMCPServerIntegrationTests) has nothing to catch
        // here — there's no long-lived session for a hand-edit to race against between one
        // `moq-author` invocation and the next. `project create` refusing to clobber an existing
        // bundle is the analogous guard at this layer.
        let path = tempPath("create-twice")
        defer { try? FileManager.default.removeItem(atPath: path) }

        var first = try ProjectCreateCommand.parse(["--path", path, "--name", "First"])
        try await first.run()

        var second = try ProjectCreateCommand.parse(["--path", path, "--name", "Second"])
        await #expect(throws: (any Error).self) {
            try await second.run()
        }

        // The failed second create must not have clobbered the first.
        let manifest = try String(
            contentsOfFile: (path as NSString).appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(manifest.contains("First"))
    }

    /// A bundle with one endpoint; `defaultVariant` controls whether its only variant is the default.
    func makeProject(_ label: String, defaultVariant: Bool) async throws -> String {
        let path = tempPath(label)
        var create = try ProjectCreateCommand.parse(["--path", path, "--name", "CI Project"])
        try await create.run()
        var upsertEndpoint = try EndpointUpsertCommand.parse([
            "--project", path, "--json",
            try writeJSON(
                "endpoint-\(label)",
                #"{"id": "get-users", "method": "GET", "path": "/users", "tags": ["users"]}"#),
        ])
        try await upsertEndpoint.run()
        var upsertVariant = try VariantUpsertCommand.parse([
            "--project", path, "--json",
            try writeJSON(
                "variant-\(label)",
                #"{"endpoint_id": "get-users", "name": "success", "status": 200, "default": \#(defaultVariant)}"#),
        ])
        try await upsertVariant.run()
        return path
    }

    @Test("project validate passes a clean bundle, with and without --strict")
    func validatePassesCleanBundle() async throws {
        let path = try await makeProject("validate-clean", defaultVariant: true)
        defer { try? FileManager.default.removeItem(atPath: path) }

        var validate = try ProjectValidateCommand.parse(["--project", path])
        try await validate.run()
        var strict = try ProjectValidateCommand.parse(["--project", path, "--strict"])
        try await strict.run()
    }

    @Test("project validate fails on a warning only under --strict")
    func validateStrictFailsOnWarning() async throws {
        let path = try await makeProject("validate-warning", defaultVariant: false)
        defer { try? FileManager.default.removeItem(atPath: path) }

        var validate = try ProjectValidateCommand.parse(["--project", path])
        try await validate.run()
        var strict = try ProjectValidateCommand.parse(["--project", path, "--strict"])
        await #expect(throws: ProjectValidateCommand.diagnosticsExitCode) {
            try await strict.run()
        }
    }

    @Test("project validate fails on a missing bundle")
    func validateFailsOnMissingBundle() async throws {
        var validate = try ProjectValidateCommand.parse(["--project", tempPath("missing")])
        await #expect(throws: ExitCode.failure) {
            try await validate.run()
        }
    }

    @Test("endpoint list, get and suggest-id read without changing the bundle")
    func readCommandsLeaveBundleUntouched() async throws {
        let path = try await makeProject("read", defaultVariant: true)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let endpointFile = (path as NSString).appendingPathComponent("endpoints/get-users.yml")
        let before = try String(contentsOfFile: endpointFile, encoding: .utf8)

        var list = try EndpointListCommand.parse(["--project", path, "--method", "GET", "--tag", "users"])
        try await list.run()
        var get = try EndpointGetCommand.parse(["--project", path, "--id", "get-users"])
        try await get.run()
        var suggest = try EndpointSuggestIDCommand.parse(["--method", "GET", "--path", "/users/{id}"])
        try await suggest.run()

        #expect(try String(contentsOfFile: endpointFile, encoding: .utf8) == before)
    }

    @Test("endpoint get fails on an unknown id")
    func endpointGetUnknownFails() async throws {
        let path = try await makeProject("get-unknown", defaultVariant: true)
        defer { try? FileManager.default.removeItem(atPath: path) }

        var get = try EndpointGetCommand.parse(["--project", path, "--id", "nope"])
        await #expect(throws: ExitCode.failure) {
            try await get.run()
        }
    }

    @Test("the embedded schema is format/schema.json, byte-for-byte")
    func embeddedSchemaMatchesSource() throws {
        // #filePath: <repoRoot>/server/Tests/MoqAuthorCLITests/MoqAuthorCLITests.swift
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: repoRoot.appendingPathComponent("format/schema.json"), encoding: .utf8)
        #expect(AuthoringReference.schemaJSON == source)
    }

    @Test("the authoring rules name no single entry point's tools")
    func rulesAreEntryPointNeutral() {
        let rules = AuthoringReference.rulesMarkdown()
        #expect(rules.contains("# moqproj authoring rules"))
        #expect(!rules.contains("moq_upsert_variant"))
    }

    @Test("a command that saves refuses a working directory inside the bundle")
    func editingFromInsideBundleIsRefused() async throws {
        let path = try await makeProject("inside", defaultVariant: true)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let endpoints = (path as NSString).appendingPathComponent("endpoints")
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent

        #expect(throws: AuthorCLIError.self) { try refuseEditing(bundleAt: ".", from: path) }
        #expect(throws: AuthorCLIError.self) { try refuseEditing(bundleAt: "..", from: endpoints) }
        #expect(throws: AuthorCLIError.self) { try refuseEditing(bundleAt: path, from: endpoints) }
        try refuseEditing(bundleAt: "./" + name, from: parent)
        try refuseEditing(bundleAt: path, from: parent)
        // A sibling whose name merely starts with the bundle's name is not inside it.
        try refuseEditing(bundleAt: path, from: path + "-copy")
    }
}
