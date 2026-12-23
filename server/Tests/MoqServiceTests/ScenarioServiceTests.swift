import Foundation
import Testing

@testable import MoqCore
@testable import MoqFormat
@testable import MoqService

@Suite("Scenario listing through MoqService")
struct ScenarioServiceTests {
    let service = MoqService()

    private func listing(_ scenarios: [String: ProjectScenario]?) async throws -> String {
        let handle = await service.openSession()
        let path = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("scenario-service-\(UUID().uuidString).moqproj")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let manifest = ProjectManifest(
            name: "ExampleApp",
            defaults: ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior()),
            scenarios: scenarios)
        _ = try await service.createProject(handle: handle, manifest: manifest, path: path, force: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(try await service.scenarioState(handle: handle)), as: UTF8.self)
    }

    @Test("The listing mirrors scenarios: in project.yml, omitting a missing description")
    func listsDeclaredScenarios() async throws {
        let json = try await listing([
            "empty-cart": ProjectScenario(variants: ["get-cart": "empty"]),
            "checkout-fails": ProjectScenario(
                description: "Payment is declined", variants: ["post-order": "error", "get-cart": "full"]),
        ])
        #expect(
            json == #"{"scenarios":{"checkout-fails":{"description":"Payment is declined","#
                + #""variants":{"get-cart":"full","post-order":"error"}},"empty-cart":{"variants":{"get-cart":"empty"}}}}"#
        )
    }

    @Test("A bundle without scenarios lists none")
    func listsNone() async throws {
        #expect(try await listing(nil) == #"{"scenarios":{}}"#)
    }
}
