import Foundation
import MCP
import MoqCore
import MoqFormat
import MoqService
import Synchronization

/// Thin transport adapter: decode MCP tool arguments into `MoqService`'s own input types, call
/// the service, encode its result back into a `CallTool.Result`. No project mutation, validation,
/// or import logic lives here — that's all in `MoqService`, shared with the `moq-format` JSON-RPC
/// adapter. `moq-mcp` runs one implicit session per stdio process, so `handle` is fixed for the
/// process's lifetime rather than something a tool call ever specifies.
func registerToolHandlers(on server: Server, service: MoqService, handle: String) async {
    let session = ImportCoordination()
    await server.setHandler(for: ListTools.self) { _, _ in
        .init(tools: moqTools)
    }
    await server.setHandler(for: CallTool.self) { params, context in
        let isImport = params.name == "moq_import_har" || params.name == "moq_import_openapi"
        guard let permit = session.acquire(isImport: isImport) else {
            return try toolError(
                code: "session_busy", message: "Wait for the active project operation before retrying.")
        }
        if isImport {
            return try await context.runAsTask { task in
                defer { permit.release() }
                return try await handleImport(params, service: service, handle: handle, task: task)
            }
        }
        defer { permit.release() }
        do {
            return try await dispatch(params, service: service, handle: handle)
        } catch let error as MCPError {
            throw error
        } catch {
            return try toolError(error)
        }
    }
}

private func dispatch(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    switch params.name {
    case "moq_create_project":
        return try await handleCreateProject(params, service: service, handle: handle)
    case "moq_open_project":
        return try await handleOpenProject(params, service: service, handle: handle)
    case "moq_describe_project":
        return try await handleDescribeProject(service: service, handle: handle)
    case "moq_list_endpoints":
        return try await handleListEndpoints(params, service: service, handle: handle)
    case "moq_get_endpoint":
        return try await handleGetEndpoint(params, service: service, handle: handle)
    case "moq_suggest_endpoint_id":
        return try handleSuggestEndpointID(params, service: service)
    case "moq_upsert_endpoint":
        return try await handleUpsertEndpoint(params, service: service, handle: handle)
    case "moq_remove_endpoint":
        return try await handleRemoveEndpoint(params, service: service, handle: handle)
    case "moq_upsert_variant":
        return try await handleUpsertVariant(params, service: service, handle: handle)
    case "moq_remove_variant":
        return try await handleRemoveVariant(params, service: service, handle: handle)
    case "moq_validate_project":
        return try await handleValidateProject(service: service, handle: handle)
    case "moq_save_project":
        return try await handleSaveProject(service: service, handle: handle)
    default:
        throw MCPError.methodNotFound("Unknown tool: \(params.name)")
    }
}

// MARK: - Project lifecycle

private struct CreateProjectInput: Decodable {
    let path: String
    let name: String
    let description: String?
    let force: Bool?
}

private func handleCreateProject(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let input = try decodeArguments(CreateProjectInput.self, from: params.arguments)
        let manifest = ProjectManifest(
            name: input.name, description: input.description,
            defaults: ProjectDefaults(auth: ProjectAuthConfig(type: .none, verify: false), network: NetworkBehavior())
        )
        let description = try await service.createProject(
            handle: handle, manifest: manifest, path: input.path, force: input.force ?? false)
        return try describeProjectResult(description)
    } catch {
        return try toolError(error)
    }
}

private struct OpenProjectInput: Decodable {
    let path: String
    let force: Bool?
}

private func handleOpenProject(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let input = try decodeArguments(OpenProjectInput.self, from: params.arguments)
        let description = try await service.openProject(handle: handle, path: input.path, force: input.force ?? false)
        return try describeProjectResult(description)
    } catch {
        return try toolError(error)
    }
}

private func handleDescribeProject(service: MoqService, handle: String) async throws -> CallTool.Result {
    do {
        return try describeProjectResult(try await service.describeProject(handle: handle))
    } catch {
        return try toolError(error)
    }
}

private func describeProjectResult(_ description: ProjectDescription) throws -> CallTool.Result {
    try CallTool.Result(
        content: [
            .text(
                "Project '\(description.name)': \(description.endpointCount) endpoint(s)")
        ],
        structuredContent: description)
}

// MARK: - Endpoint listing / reading

private func handleListEndpoints(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let filter: EndpointFilter
        if let arguments = params.arguments, !arguments.isEmpty {
            filter = try decodeArguments(EndpointFilter.self, from: arguments)
        } else {
            filter = EndpointFilter()
        }
        let summaries = try await service.listEndpoints(handle: handle, filter: filter)
        return try CallTool.Result(
            content: [.text("\(summaries.count) endpoint(s)")],
            structuredContent: EndpointListResult(endpoints: summaries))
    } catch {
        return try toolError(error)
    }
}

private struct EndpointIDInput: Decodable {
    let id: String
}

private func handleGetEndpoint(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let input = try decodeArguments(EndpointIDInput.self, from: params.arguments)
        let endpoint = try await service.getEndpoint(handle: handle, id: input.id)
        return try CallTool.Result(
            content: [.text("Endpoint \(endpoint.id)")], structuredContent: endpoint
        )
    } catch {
        return try toolError(error)
    }
}

// MARK: - Endpoint naming helper (no session required)

private func handleSuggestEndpointID(_ params: CallTool.Parameters, service: MoqService) throws -> CallTool.Result {
    let input = try decodeArguments(SuggestEndpointIDInput.self, from: params.arguments)
    let result = service.suggestEndpointID(input)
    return try CallTool.Result(
        content: [.text(result.id)], structuredContent: result)
}

// MARK: - Endpoint mutation

private func handleUpsertEndpoint(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws -> CallTool.Result {
    do {
        let input = try decodeArguments(EndpointUpsertInput.self, from: params.arguments)
        let autosave = try autosaveFlag(from: params.arguments)
        let document = try await service.upsertEndpoint(handle: handle, input: input, autosave: autosave)
        return try CallTool.Result(
            content: [.text("Upserted endpoint \(input.id)")],
            structuredContent: document)
    } catch {
        return try toolError(error)
    }
}

private func handleRemoveEndpoint(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws -> CallTool.Result {
    do {
        let input = try decodeArguments(EndpointIDInput.self, from: params.arguments)
        let autosave = try autosaveFlag(from: params.arguments)
        try await service.removeEndpoint(handle: handle, id: input.id, autosave: autosave)
        return try CallTool.Result(content: [.text("Removed endpoint \(input.id)")])
    } catch {
        return try toolError(error)
    }
}

// MARK: - Variant mutation

private struct VariantEndpointRef: Decodable {
    let endpointId: String
    enum CodingKeys: String, CodingKey { case endpointId = "endpoint_id" }
}

private func handleUpsertVariant(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let ref = try decodeArguments(VariantEndpointRef.self, from: params.arguments)
        let variant = try decodeArguments(ProjectVariant.self, from: params.arguments)
        let autosave = try autosaveFlag(from: params.arguments)
        let outcome = try await service.upsertVariant(
            handle: handle, endpointID: ref.endpointId, variant: variant, autosave: autosave)
        let message: String
        switch outcome {
        case .created:
            message = "Created variant \(variant.name) on \(ref.endpointId)"
        case .replaced(let previousName) where previousName == variant.name:
            message = "Replaced existing variant \(variant.name) on \(ref.endpointId)"
        case .replaced(let previousName):
            message =
                "Replaced variant \(previousName) on \(ref.endpointId): \(variant.name) matched it "
                + "case-insensitively, so the existing variant was updated in place. No separate "
                + "\(previousName) variant remains — do not issue moq_remove_variant for it."
        }
        return try CallTool.Result(
            content: [.text(message)],
            structuredContent: variant)
    } catch {
        return try toolError(error)
    }
}

private func handleRemoveVariant(
    _ params: CallTool.Parameters, service: MoqService, handle: String
) async throws
    -> CallTool.Result
{
    do {
        let input = try decodeArguments(RemoveVariantInput.self, from: params.arguments)
        let autosave = try autosaveFlag(from: params.arguments)
        let removedName = try await service.removeVariant(handle: handle, input: input, autosave: autosave)
        let message =
            removedName == input.name
            ? "Removed variant \(removedName) from \(input.endpointId)"
            : "Removed variant \(removedName) from \(input.endpointId) (matched \"\(input.name)\" case-insensitively)"
        return try CallTool.Result(content: [.text(message)])
    } catch {
        return try toolError(error)
    }
}

// MARK: - Validation / save

private func handleValidateProject(service: MoqService, handle: String) async throws -> CallTool.Result {
    do {
        let result = try await service.validateProject(handle: handle)
        return try CallTool.Result(
            content: [
                .text(
                    "\(result.errorCount) error(s), \(result.warningCount) warning(s)")
            ],
            structuredContent: result)
    } catch {
        return try toolError(error)
    }
}

private func handleSaveProject(service: MoqService, handle: String) async throws -> CallTool.Result {
    do {
        try await service.saveProject(handle: handle)
        return try CallTool.Result(content: [.text("Saved")])
    } catch {
        return try toolError(error)
    }
}

// MARK: - Import

private func handleImport(
    _ params: CallTool.Parameters, service: MoqService, handle: String, task: TaskContext
) async throws -> CallTool.Result {
    let progress: @Sendable (MoqService.ImportStage) async throws -> Void = { stage in
        let (step, message): (Double, String) =
            switch stage {
            case .reading: (0, "Reading import source")
            case .parsing: (1, "Parsing import source")
            case .merging: (2, "Merging endpoints")
            }
        try Task.checkCancellation()
        await task.setStatusMessage(message)
        try await task.reportProgress(step, total: 3, message: message)
    }
    let format = params.name == "moq_import_har" ? "HAR" : "OpenAPI"
    let summary: ImportSummary
    do {
        let common = try decodeArguments(ImportInputCommon.self, from: params.arguments ?? [:])
        let autosave = try autosaveFlag(from: params.arguments)
        if params.name == "moq_import_har" {
            let input = try decodeArguments(ImportHARInput.self, from: params.arguments)
            summary = try await service.importHAR(
                handle: handle, input: input, common: common, autosave: autosave, progress: progress)
        } else {
            let input = try decodeArguments(ImportOpenAPIInput.self, from: params.arguments)
            summary = try await service.importOpenAPI(
                handle: handle, input: input, common: common, autosave: autosave, progress: progress)
        }
    } catch {
        try Task.checkCancellation()
        await task.setStatusMessage("Import failed")
        return try toolError(error)
    }
    await task.setStatusMessage("Import complete")
    try await task.reportProgress(3, total: 3, message: "Import complete")
    return try CallTool.Result(
        content: [.text("Imported \(summary.newEndpointCount) new endpoint(s) from \(format)")],
        structuredContent: summary)
}

final class ImportCoordination: Sendable {
    private let state = Mutex((importing: false, active: 0))

    func acquire(isImport: Bool) -> Permit? {
        state.withLock { state in
            guard !state.importing, !isImport || state.active == 0 else { return nil }
            state.importing = isImport
            state.active += 1
            return Permit {
                self.state.withLock {
                    $0.active -= 1
                    $0.importing = false
                }
            }
        }
    }

    final class Permit: Sendable {
        private let action: Mutex<(@Sendable () -> Void)?>

        init(_ release: @escaping @Sendable () -> Void) {
            action = Mutex(release)
        }

        func release() {
            action.withLock {
                $0?()
                $0 = nil
            }
        }

        deinit { release() }
    }
}

// MARK: - Shared helpers

private struct AutosaveFlag: Decodable {
    let autosave: Bool?
}

private func autosaveFlag(from arguments: [String: Value]?) throws -> Bool {
    guard let arguments, arguments["autosave"] != nil else { return true }
    return try decodeArguments(AutosaveFlag.self, from: arguments).autosave ?? true
}
