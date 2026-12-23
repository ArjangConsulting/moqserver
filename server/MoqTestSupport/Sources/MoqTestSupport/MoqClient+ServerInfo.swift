import Foundation

/// What `GET /_admin/version` reports about the server.
public struct MoqServerInfo: Codable, Equatable, Sendable {
    /// The release tag, or `nil` for a server built from source.
    public let version: String?
    /// The commit a release was built from, or `nil` for a server built from source.
    public let commit: String?
    /// Admin-API behaviours the server supports, such as `request-query`.
    public let capabilities: [String]

    public init(version: String? = nil, commit: String? = nil, capabilities: [String]) {
        self.version = version
        self.commit = commit
        self.capabilities = capabilities
    }

    public func supports(_ capability: String) -> Bool { capabilities.contains(capability) }
}

/// What `GET /_admin/settings` reports: how the server was started.
public struct MoqServerSettings: Codable, Equatable, Sendable {
    /// Mock requests without a session are refused.
    public let requireSession: Bool
    public let captureRequestHeaders: Bool
    public let captureRequestQuery: Bool
    /// The bytes of each request body kept in history, `0` when bodies are not captured.
    public let captureRequestBodies: Int
    /// The largest mock request body accepted, in bytes.
    public let maxBodySize: Int

    public init(
        requireSession: Bool, captureRequestHeaders: Bool, captureRequestQuery: Bool, captureRequestBodies: Int,
        maxBodySize: Int
    ) {
        self.requireSession = requireSession
        self.captureRequestHeaders = captureRequestHeaders
        self.captureRequestQuery = captureRequestQuery
        self.captureRequestBodies = captureRequestBodies
        self.maxBodySize = maxBodySize
    }
}

/// A project variable the served bundle declares. The server never reports its value.
public struct MoqVariable: Codable, Equatable, Sendable {
    public let name: String
    /// Where the value in use comes from: `project`, `environment` or `argument`.
    public let source: String

    public init(name: String, source: String) {
        self.name = name
        self.source = source
    }
}

struct MoqVariableList: Decodable {
    let variables: [MoqVariable]
}

/// Capabilities a client has confirmed, so checks that run before every query cost one request.
final class MoqCapabilityCache: @unchecked Sendable {
    private let lock = NSLock()
    private var confirmed: Set<String> = []

    func isConfirmed(_ capability: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return confirmed.contains(capability)
    }

    func confirm(_ capability: String) {
        lock.lock()
        defer { lock.unlock() }
        confirmed.insert(capability)
    }
}

/// Thrown by `requireCapabilities` when the server lacks behaviour the caller depends on.
public struct MoqMissingCapabilitiesError: Error, CustomStringConvertible, Sendable {
    public let missing: [String]
    /// `nil` when the server predates `GET /_admin/version`.
    public let server: MoqServerInfo?

    public var description: String {
        let found = server.map { "\($0.version ?? "an unreleased build")" } ?? "a server without /_admin/version"
        return "moqserver lacks \(missing.joined(separator: ", ")) (found \(found)); upgrade the server."
    }
}

extension MoqClient {
    var versionURL: URL { baseURL.appendingPathComponent("_admin/version") }
    var settingsURL: URL { baseURL.appendingPathComponent("_admin/settings") }
    var variablesURL: URL { baseURL.appendingPathComponent("_admin/variables") }

    /// The server's release, commit and capabilities.
    public func serverInfo() throws -> MoqServerInfo {
        try Self.decode(MoqServerInfo.self, from: send("GET", url: versionURL))
    }

    /// How the server was started. Checks once that the server has the `server-settings` capability and
    /// throws ``MoqMissingCapabilitiesError`` without asking for the settings when it doesn't: an older
    /// server would record the request in its history as unmatched.
    public func serverSettings() throws -> MoqServerSettings {
        try confirmCapabilities([Self.serverSettingsCapability])
        return try Self.decode(MoqServerSettings.self, from: send("GET", url: settingsURL))
    }

    /// The project variables the bundle declares, sorted by name. Checks once that the server has the
    /// `project-variables` capability and throws ``MoqMissingCapabilitiesError``, as ``serverSettings()``
    /// does, when it doesn't.
    public func variables() throws -> [MoqVariable] {
        try confirmCapabilities([Self.projectVariablesCapability])
        return try Self.decode(MoqVariableList.self, from: send("GET", url: variablesURL)).variables
    }

    /// Throws ``MoqMissingCapabilitiesError`` unless the server supports every capability named.
    public func requireCapabilities(_ capabilities: String...) throws {
        try Self.check(capabilities, against: Result { try serverInfo() })
    }

    static let serverSettingsCapability = "server-settings"
    static let projectVariablesCapability = "project-variables"

    /// Checks, once per client and its session clients, that the server supports `capabilities`.
    func confirmCapabilities(_ capabilities: [String]) throws {
        let missing = capabilities.filter { !capabilityCache.isConfirmed($0) }
        guard !missing.isEmpty else { return }
        try Self.check(missing, against: Result { try serverInfo() })
        missing.forEach(capabilityCache.confirm)
    }

    static func check(_ capabilities: [String], against result: Result<MoqServerInfo, Error>) throws {
        let info: MoqServerInfo?
        switch result {
        case .success(let value): info = value
        case .failure(MoqControlError.rejected(status: 404, _)): info = nil
        case .failure(let error): throw error
        }
        let missing = capabilities.filter { info?.supports($0) != true }
        if !missing.isEmpty { throw MoqMissingCapabilitiesError(missing: missing, server: info) }
    }
}

extension MoqAsyncClient {
    public func serverInfo() async throws -> MoqServerInfo {
        try MoqClient.decode(MoqServerInfo.self, from: await client.sendAsync("GET", url: client.versionURL))
    }

    public func serverSettings() async throws -> MoqServerSettings {
        try await confirmCapabilities([MoqClient.serverSettingsCapability])
        return try MoqClient.decode(MoqServerSettings.self, from: await client.sendAsync("GET", url: client.settingsURL))
    }

    public func variables() async throws -> [MoqVariable] {
        try await confirmCapabilities([MoqClient.projectVariablesCapability])
        return try MoqClient.decode(MoqVariableList.self, from: await client.sendAsync("GET", url: client.variablesURL))
            .variables
    }

    public func requireCapabilities(_ capabilities: String...) async throws {
        try await check(capabilities)
    }

    /// ``MoqClient/confirmCapabilities(_:)`` without blocking.
    func confirmCapabilities(_ capabilities: [String]) async throws {
        let missing = capabilities.filter { !client.capabilityCache.isConfirmed($0) }
        guard !missing.isEmpty else { return }
        try await check(missing)
        missing.forEach(client.capabilityCache.confirm)
    }

    private func check(_ capabilities: [String]) async throws {
        let result: Result<MoqServerInfo, Error>
        do { result = .success(try await serverInfo()) } catch { result = .failure(error) }
        try MoqClient.check(capabilities, against: result)
    }
}
