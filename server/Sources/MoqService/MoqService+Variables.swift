import Foundation
import MoqCore
import MoqFormat

/// The project variables a bundle declares in `project.yml`, with their default values.
public struct VariableState: Encodable, Equatable, Sendable {
    /// Declared name → default value. Encoded with sorted keys, so listings are ordered by name.
    public let variables: [String: String]
}

extension MoqService {
    /// Lists the variables the bundle declares. Reads only the bundle: `MOQ_VAR_` environment
    /// variables and serve-time overrides are deployment inputs and never show up here.
    public func variableState(handle: String) async throws -> VariableState {
        let store = try await self.session(handle).currentStore()
        return Self.variableState(of: await store.currentProject)
    }

    /// Declares variable `name` with default `value`, or replaces the value of one already
    /// declared. Refuses an invalid name or a value with a control character before anything is
    /// written. An empty value is allowed.
    public func setVariable(
        handle: String, name: String, value: String, autosave: Bool
    ) async throws -> VariableState {
        guard ProjectVariables.isValidName(name) else { throw MoqServiceError.invalidVariableName(name) }
        guard !ProjectVariables.containsControlCharacter(value) else {
            throw MoqServiceError.invalidVariableValue(name: name)
        }
        let session = try await self.session(handle)
        let store = try await session.currentStore()
        let project = await store.currentProject
        var variables = project.manifest.variables ?? [:]
        variables[name] = value
        let candidate = project.replacingVariables(variables)
        await store.replace(manifest: candidate.manifest, endpoints: candidate.endpoints)
        try await session.recordMutation(autosave: autosave)
        return Self.variableState(of: candidate)
    }

    /// Removes variable `name`. Refuses a name that isn't declared. A response that still refers
    /// to `{{name}}` is not a reason to refuse: validation warns about it (`W_UNDECLARED_VARIABLE`)
    /// and the text is served as written.
    public func removeVariable(handle: String, name: String, autosave: Bool) async throws -> VariableState {
        let session = try await self.session(handle)
        let store = try await session.currentStore()
        let project = await store.currentProject
        guard var variables = project.manifest.variables, variables[name] != nil else {
            throw MoqServiceError.variableNotFound(name)
        }
        variables[name] = nil
        let candidate = project.replacingVariables(variables.isEmpty ? nil : variables)
        await store.replace(manifest: candidate.manifest, endpoints: candidate.endpoints)
        try await session.recordMutation(autosave: autosave)
        return Self.variableState(of: candidate)
    }

    static func variableState(of project: MoqProject) -> VariableState {
        VariableState(variables: project.manifest.variables ?? [:])
    }
}

extension MoqProject {
    fileprivate func replacingVariables(_ variables: [String: String]?) -> MoqProject {
        MoqProject(manifest: manifest.replacing(variables: variables), endpoints: endpoints, projectPath: projectPath)
    }
}
