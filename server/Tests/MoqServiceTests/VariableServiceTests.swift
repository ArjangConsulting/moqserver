import Foundation
import Testing

@testable import MoqCore
@testable import MoqFormat
@testable import MoqService

@Suite("Variable authoring through MoqService")
struct VariableServiceTests {
    let service = MoqService()
    private let redact = ProjectRedaction(headers: ["X-Session-Ref"], except: nil)

    private func newProject(variables: [String: String]? = nil) async throws -> (handle: String, path: String) {
        let handle = await service.openSession()
        let path = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("variable-service-\(UUID().uuidString).moqproj")
        let manifest = ProjectManifest(
            name: "ExampleApp",
            defaults: ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior()),
            redact: redact, variables: variables)
        _ = try await service.createProject(handle: handle, manifest: manifest, path: path, force: false)
        return (handle, path)
    }

    private func reopened(_ path: String) throws -> MoqProject { try ProjectLoader().load(from: path) }

    @Test("set declares a variable, replaces an existing one, and keeps the rest of the manifest")
    func setDeclaresAndReplaces() async throws {
        let (handle, path) = try await newProject()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let first = try await service.setVariable(
            handle: handle, name: "baseURL", value: "http://api.example.test", autosave: true)
        #expect(first.variables == ["baseURL": "http://api.example.test"])
        _ = try await service.setVariable(handle: handle, name: "region", value: "", autosave: true)
        let replaced = try await service.setVariable(
            handle: handle, name: "baseURL", value: "http://localhost:8080", autosave: true)
        #expect(replaced.variables == ["baseURL": "http://localhost:8080", "region": ""])

        let saved = try reopened(path)
        #expect(saved.manifest.variables == replaced.variables)
        #expect(saved.manifest.redact == redact)
        // Nothing refers to them yet, which is a warning and never refuses the write.
        let problems = ProjectValidator().validate(saved).filter { $0.field?.hasPrefix("variables") == true }
        #expect(problems.map(\.code) == [.unusedVariable, .unusedVariable])
    }

    @Test("set refuses an invalid name or a value with a control character and writes nothing")
    func setRefusesInvalidInput() async throws {
        let (handle, path) = try await newProject()
        defer { try? FileManager.default.removeItem(atPath: path) }

        for name in ["", "1st", "has-dash", "has space", "a.b", "{{x}}"] {
            await #expect(throws: MoqServiceError.invalidVariableName(name)) {
                _ = try await service.setVariable(handle: handle, name: name, value: "x", autosave: true)
            }
        }
        for value in ["a\nb", "a\tb", "a\u{0}b", "a\rb"] {
            await #expect(throws: MoqServiceError.invalidVariableValue(name: "token")) {
                _ = try await service.setVariable(handle: handle, name: "token", value: value, autosave: true)
            }
        }
        #expect(try reopened(path).manifest.variables == nil)
        #expect(MoqServiceError.invalidVariableName("1st").code == "E_INVALID_VARIABLE_NAME")
        #expect(MoqServiceError.invalidVariableValue(name: "token").code == "E_INVALID_VARIABLE_VALUE")
        #expect(!MoqServiceError.invalidVariableValue(name: "token").description.contains("\n"))
    }

    @Test("Names are case-sensitive and values keep their text, including braces and quotes")
    func namesAreCaseSensitive() async throws {
        let (handle, path) = try await newProject()
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try await service.setVariable(handle: handle, name: "Host", value: "a", autosave: true)
        _ = try await service.setVariable(
            handle: handle, name: "host", value: "say \"hi\" {{Host}} $1 \\", autosave: true)
        let saved = try reopened(path)
        #expect(saved.manifest.variables == ["Host": "a", "host": "say \"hi\" {{Host}} $1 \\"])
    }

    @Test("remove drops a variable, clears variables: when it was the last, and refuses a missing name")
    func removeDropsAndRefuses() async throws {
        let (handle, path) = try await newProject(variables: ["a": "1", "b": "2"])
        defer { try? FileManager.default.removeItem(atPath: path) }

        let afterFirst = try await service.removeVariable(handle: handle, name: "a", autosave: true)
        #expect(afterFirst.variables == ["b": "2"])
        await #expect(throws: MoqServiceError.variableNotFound("a")) {
            _ = try await service.removeVariable(handle: handle, name: "a", autosave: true)
        }
        #expect(MoqServiceError.variableNotFound("a").code == "E_VARIABLE_NOT_FOUND")
        let afterLast = try await service.removeVariable(handle: handle, name: "b", autosave: true)
        #expect(afterLast.variables.isEmpty)
        let saved = try reopened(path)
        #expect(saved.manifest.variables == nil)
        #expect(saved.manifest.redact == redact)
    }

    @Test("remove of a variable a response still uses is allowed and validation then warns")
    func removeReferencedVariable() async throws {
        let (handle, path) = try await newProject(variables: ["baseURL": "http://api.example.test"])
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try await service.upsertEndpoint(
            handle: handle,
            input: JSONDecoder().decode(
                EndpointUpsertInput.self, from: Data(#"{"id":"get-me","method":"GET","path":"/v1/me"}"#.utf8)),
            autosave: true)
        try await service.upsertVariant(
            handle: handle, endpointID: "get-me",
            variant: ProjectVariant(
                name: "ok", isDefault: true, status: 200, headers: ["Location": "{{baseURL}}/v1/me"], body: nil),
            autosave: true)
        let before = try await service.validateProject(handle: handle)
        #expect(!before.diagnostics.contains { $0.code == "W_UNDECLARED_VARIABLE" })

        _ = try await service.removeVariable(handle: handle, name: "baseURL", autosave: true)
        let after = try await service.validateProject(handle: handle)
        #expect(after.diagnostics.contains { $0.code == "W_UNDECLARED_VARIABLE" && $0.severity == "warning" })
    }

    @Test("list shows the declared defaults and ignores MOQ_VAR_ environment overrides")
    func listIgnoresEnvironment() async throws {
        let (handle, path) = try await newProject(variables: ["zeta": "z", "alpha": "a"])
        defer { try? FileManager.default.removeItem(atPath: path) }

        setenv("MOQ_VAR_alpha", "overridden", 1)
        defer { unsetenv("MOQ_VAR_alpha") }
        let state = try await service.variableState(handle: handle)
        #expect(state.variables == ["alpha": "a", "zeta": "z"])

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(state), as: UTF8.self)
        #expect(json == #"{"variables":{"alpha":"a","zeta":"z"}}"#)
        #expect(try reopened(path).manifest.variables == ["zeta": "z", "alpha": "a"])
    }
}
