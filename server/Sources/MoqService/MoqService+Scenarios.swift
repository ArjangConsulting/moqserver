import MoqCore
import MoqFormat

/// The scenarios a bundle declares in `project.yml`.
public struct ScenarioState: Encodable, Equatable, Sendable {
    /// Scenario name → its description and the variant each listed endpoint id serves. Encoded with
    /// sorted keys, so listings are ordered by name.
    public let scenarios: [String: ProjectScenario]
}

extension MoqService {
    /// Lists the scenarios the bundle declares. Reads only the bundle: scenarios defined on a running
    /// server (`PUT /_admin/scenarios`) and the active one never show up here.
    public func scenarioState(handle: String) async throws -> ScenarioState {
        let store = try await self.session(handle).currentStore()
        return ScenarioState(scenarios: await store.currentProject.manifest.scenarios ?? [:])
    }
}
