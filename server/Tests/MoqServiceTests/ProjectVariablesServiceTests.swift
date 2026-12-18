import Foundation
import Testing

@testable import MoqCore
@testable import MoqFormat
@testable import MoqService

@Suite("Authoring mutations keep variables: and redact: in project.yml")
struct ProjectVariablesServiceTests {
    let service = MoqService()
    private let variables = ["baseURL": "http://api.example.test", "port": "8080"]
    private let redact = ProjectRedaction(
        headers: ["X-Session-Ref"], except: ProjectRedaction.Exceptions(queryParameters: ["token"]))

    private func newProject() async throws -> (handle: String, path: String) {
        let handle = await service.openSession()
        let path = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("variables-service-\(UUID().uuidString).moqproj")
        let manifest = ProjectManifest(
            name: "ExampleApp",
            defaults: ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior()),
            redact: redact, variables: variables)
        _ = try await service.createProject(handle: handle, manifest: manifest, path: path, force: false)
        return (handle, path)
    }

    private func reopened(_ path: String) throws -> ProjectManifest {
        try ProjectLoader().load(from: path).manifest
    }

    @Test("Enabling and disabling an add-on keeps redact and variables")
    func addonMutationsKeepManifestFields() async throws {
        let (handle, path) = try await newProject()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let config = AnyCodableValue.object(["verify_signature": .bool(false)])
        _ = try await service.enableAddon(handle: handle, id: "jwt-claims", config: config, autosave: true)
        let enabled = try reopened(path)
        #expect(enabled.addons == ["jwt-claims": config])
        #expect(enabled.redact == redact)
        #expect(enabled.variables == variables)

        _ = try await service.disableAddon(handle: handle, id: "jwt-claims", autosave: true)
        let disabled = try reopened(path)
        #expect(disabled.addons == nil)
        #expect(disabled.redact == redact)
        #expect(disabled.variables == variables)
    }

    @Test("Upserting an endpoint and a variant, then saving, keeps variables")
    func endpointMutationsKeepVariables() async throws {
        let (handle, path) = try await newProject()
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try await service.upsertEndpoint(
            handle: handle,
            input: JSONDecoder().decode(
                EndpointUpsertInput.self, from: Data(#"{"id":"get-me","method":"GET","path":"/v1/me"}"#.utf8)),
            autosave: true)
        #expect(try reopened(path).variables == variables)

        try await service.upsertVariant(
            handle: handle, endpointID: "get-me",
            variant: ProjectVariant(
                name: "ok", isDefault: true, status: 200, headers: ["Location": "{{baseURL}}/v1/me"],
                body: .object(["self": .string("{{baseURL}}/v1/me")])),
            autosave: false)
        try await service.saveProject(handle: handle)

        let saved = try ProjectLoader().load(from: path)
        #expect(saved.manifest.variables == variables)
        #expect(saved.manifest.redact == redact)
        let undeclared = ProjectValidator().validate(saved).filter { $0.code == .undeclaredVariable }
        #expect(undeclared.isEmpty)
    }
}
