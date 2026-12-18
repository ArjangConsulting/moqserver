import Foundation
import MCP
import MoqCore
import MoqService

func registerResourceHandlers(on server: Server, service: MoqService, handle: String, queue: ProjectQueue) async {
    func register(_ resource: Resource, text: @escaping @Sendable () async throws -> String) async {
        await server.addResource(resource) { _ in
            let body = try await text()
            return .init(contents: [.text(body, uri: resource.uri, mimeType: resource.mimeType)])
        }
    }

    await register(
        Resource(
            name: "moqproj JSON Schema", uri: "moq://schema/moqproj.json",
            description: "The canonical JSON Schema for .moqproj YAML documents.", mimeType: "application/json")
    ) {
        AuthoringReference.schemaJSON
    }
    await register(
        Resource(
            name: "Authoring rules", uri: "moq://docs/authoring-rules",
            description:
                "Format constraints not fully expressible in the JSON Schema: id patterns, reserved paths, enum values.",
            mimeType: "text/markdown")
    ) {
        AuthoringReference.rulesMarkdown()
    }
    await register(
        Resource(
            name: "Current project", uri: "moq://project/current",
            description: "A live snapshot of the project currently open in this session.", mimeType: "application/json")
    ) {
        try await queue.run {
            try await currentProjectJSON(service: service, handle: handle)
        }
    }
}

private func currentProjectJSON(service: MoqService, handle: String) async throws -> String {
    let project = try await service.projectSnapshot(handle: handle)
    let data = try JSONEncoder().encode(project.endpoints)
    let endpointsJSON = String(data: data, encoding: .utf8) ?? "[]"
    return """
        {"name":\(jsonString(project.manifest.name)),"path":\(jsonString(project.projectPath)),"endpoints":\(endpointsJSON)}
        """
}

private func jsonString(_ value: String) -> String {
    let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
    return String(data: data, encoding: .utf8) ?? "\"\""
}
