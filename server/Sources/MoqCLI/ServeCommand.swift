import ArgumentParser
import Foundation
import Logging
import MoqAddonKit
import MoqAddons
import MoqCore
import MoqFormat
import MoqRuntime
import Vapor

private let logger = Logger(label: "moqserver.cli.ServeCommand")

/// `moqserver serve` — loads a .moqproj directory and starts the mock server.
public struct ServeCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Start the mock server from a .moqproj project"
    )

    @ArgumentParser.Option(name: .long, help: "Path to a .moqproj project directory")
    var project: String

    @ArgumentParser.Option(name: .long, help: "Port to listen on")
    var port: Int = 8080

    @ArgumentParser.Option(name: .long, help: "Hostname to bind to")
    var hostname: String = "127.0.0.1"

    @ArgumentParser.Option(name: .long, help: "Path to a YAML or JSON config file")
    var config: String?

    @ArgumentParser.Option(
        name: .long,
        help: ArgumentHelp(
            "Log level: trace, debug, info, notice, warning, error, or critical. debug adds "
                + "per-request handling/variant-selection detail on top of the always-on "
                + "info-level access log.")
    )
    var logLevel: String = "info"

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Let the jwt-claims add-on accept unverified tokens when --hostname is not loopback. Anyone "
                + "who can reach the server can then forge a token with any claims.")
    )
    var allowUnverifiedJwt = false

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Reject mock requests that have no X-Mock-Session header (428) instead of serving them from "
                + "global state. Admin and health routes are unaffected.")
    )
    var requireSession = false

    @ArgumentParser.Option(
        name: .long,
        help: ArgumentHelp(
            "Record up to this many bytes of each mock request's body in request history "
                + "(GET /_admin/requests). 0 (default) records none. Bodies may contain credentials or "
                + "personal data; enable only for test runs.")
    )
    var captureRequestBodies: Int = 0

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Record each mock request's headers in request history (GET /_admin/requests). Credential "
                + "headers (the built-in list, the bundle's redact: and declared auth headers, "
                + "--redact-header, or a JWT value) keep only their scheme, a SHA-256 fingerprint and "
                + "cookie names, never the value.")
    )
    var captureRequestHeaders = false

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Record each mock request's query parameters in request history (GET /_admin/requests). "
                + "Credential parameters (the built-in list, the bundle's redact:, --redact-query-parameter, "
                + "or a JWT value) keep only a SHA-256 fingerprint, never the value.")
    )
    var captureRequestQuery = false

    @ArgumentParser.Option(
        name: .customLong("redact-header"),
        help: ArgumentHelp(
            "A request header whose value is a credential, on top of the built-in list and the bundle's "
                + "redact: section. Redacted in request history and validation messages. Repeat for several.")
    )
    var redactHeaders: [String] = []

    @ArgumentParser.Option(
        name: .customLong("redact-query-parameter"),
        help: ArgumentHelp(
            "A query parameter whose value is a credential, on top of the built-in list and the bundle's "
                + "redact: section. Repeat for several.")
    )
    var redactQueryParameters: [String] = []

    @ArgumentParser.Option(
        name: .customLong("no-redact-header"),
        help: ArgumentHelp(
            "A built-in credential header this API uses for something else, kept visible. Authorization, "
                + "Proxy-Authorization, Cookie and Set-Cookie are always redacted. Repeat for several.")
    )
    var exceptHeaders: [String] = []

    @ArgumentParser.Option(
        name: .customLong("no-redact-query-parameter"),
        help: ArgumentHelp(
            "A built-in credential query parameter this API uses for something else (e.g. token as a page "
                + "cursor), kept visible. Repeat for several.")
    )
    var exceptQueryParameters: [String] = []

    @ArgumentParser.Option(
        name: .long,
        help: ArgumentHelp("Largest mock request body to accept, in bytes; larger bodies get 413. Default 10 MiB.")
    )
    var maxBodySize: Int = MockRouter.defaultMaxBodySize

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Answer CORS preflights and allow every origin, so browser clients can call the server. This also "
                + "lets any web page you open reach /_admin; pair it with admin credentials off loopback.")
    )
    var cors = false

    @ArgumentParser.Option(name: .long, help: "PEM certificate chain to serve HTTPS with (requires --tls-key)")
    var tlsCert: String?

    @ArgumentParser.Option(name: .long, help: "PEM private key for --tls-cert")
    var tlsKey: String?

    @ArgumentParser.Option(
        name: .long,
        help: ArgumentHelp(
            "Drop a runtime session after this many seconds without a request or admin call. 0 disables expiry.")
    )
    var sessionIdleTimeout: Int = Int(InMemoryMockStore.defaultSessionIdleTimeout)

    @ArgumentParser.Flag(
        name: .long,
        help: ArgumentHelp(
            "Reload the project when files in the bundle change. POST /_admin/reload reloads on demand either way.")
    )
    var watch = false

    @ArgumentParser.Option(
        name: .customLong("variable"),
        help: ArgumentHelp(
            "Override a project variable for this run, as name=value. Wins over MOQ_VAR_<name> in the "
                + "environment and over the default under variables: in project.yml, also on reload. Never "
                + "written to the bundle. Repeat for several.")
    )
    var variables: [String] = []

    public init() {}

    public mutating func validate() throws {
        guard maxBodySize > 0 else {
            throw ValidationError("--max-body-size must be a positive byte count.")
        }
        guard sessionIdleTimeout >= 0 else {
            throw ValidationError("--session-idle-timeout must be 0 (no expiry) or a positive number of seconds.")
        }
        guard (tlsCert == nil) == (tlsKey == nil) else {
            throw ValidationError("--tls-cert and --tls-key must be given together.")
        }
    }

    public mutating func run() async throws {
        // Must happen before any `Logger` is constructed anywhere in the process — Logging's
        // global factory is fixed on first use, not by this call, so every module-level `logger`
        // (this file, MockHandler, AppBootstrap, ...) picks it up lazily on its own first access.
        guard let level = Logger.Level(rawValue: logLevel.lowercased()) else {
            let validLevels = "trace, debug, info, notice, warning, error, critical"
            print("Invalid --log-level \"\(logLevel)\". Valid values: \(validLevels).")
            throw ExitCode.validationFailure
        }
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardOutput(label: label)
            handler.logLevel = level
            return handler
        }

        let store = InMemoryMockStore()
        let configLoader = ConfigLoader()

        var serverConfig: ServerConfig?
        if let configPath = config {
            serverConfig = try configLoader.load(from: configPath)
            logger.info("Loaded config from \(configPath)")
            print("Loaded config from \(configPath)")
        }

        let configErrors = serverConfig?.validationErrors() ?? []
        if !configErrors.isEmpty {
            for error in configErrors {
                logger.error("Invalid config: \(error)")
                print("Invalid config: \(error)")
            }
            throw ExitCode.failure
        }

        let protectedExceptions = exceptHeaders.filter {
            CredentialNames.protectedHeaders.contains(CredentialNames.normalize($0))
        }
        guard protectedExceptions.isEmpty else {
            print("Invalid --no-redact-header \(protectedExceptions.joined(separator: ", ")): always redacted.")
            throw ExitCode.validationFailure
        }

        guard captureRequestBodies >= 0 else {
            print("Invalid --capture-request-bodies \(captureRequestBodies). Use 0 or a positive byte count.")
            throw ExitCode.validationFailure
        }

        let overrides: VariableOverrides
        do {
            overrides = try variableOverrides(environment: ProcessInfo.processInfo.environment)
        } catch {
            logger.error("Invalid variable override", metadata: ["error": "\(error)"])
            print("Aborting: \(error)")
            throw ExitCode.validationFailure
        }

        warnIfExposedWithoutAdminAuth(config: serverConfig)

        await store.configureVariantOverridePersistence(path: serverConfig?.overridesPersistencePath)
        await store.configureSessionExpiry(idleTimeout: TimeInterval(sessionIdleTimeout))

        let flags = CredentialFlags(
            headers: redactHeaders, queryParameters: redactQueryParameters, exceptHeaders: exceptHeaders,
            exceptQueryParameters: exceptQueryParameters)
        logger.info("Loading project from \(project)")
        let prepared = try await loadProject(into: store, credentialFlags: flags, overrides: overrides)
        let loadedProject = prepared.project
        let addons = try activateAddons(for: loadedProject)

        let endpoints = await store.allEndpoints()
        logger.info("Loaded \(endpoints.count) endpoint(s) from project")
        print("Loaded \(endpoints.count) endpoint(s) from project")
        for warning in serverConfig?.unknownOverrideWarnings(endpoints: endpoints) ?? [] {
            logger.warning("Config: \(warning)")
            print("WARNING: config \(warning)")
        }

        let tls = tlsCert.flatMap { cert in tlsKey.map { TLSFiles(certificatePath: cert, privateKeyPath: $0) } }
        let scheme = tls == nil ? "http" : "https"
        print("Starting mock server on \(scheme)://\(hostname):\(port)")
        logger.info(
            "Starting mock server", metadata: ["hostname": "\(hostname)", "port": "\(port)", "scheme": "\(scheme)"])

        let projectPath = project
        let server = try await buildMockServer(
            store: store, config: serverConfig, addons: addons, requireSession: requireSession,
            requestBodyCaptureLimit: captureRequestBodies, captureRequestHeaders: captureRequestHeaders,
            captureRequestQuery: captureRequestQuery, credentialNames: flags.names(for: loadedProject),
            variables: ServerVariable.list(prepared.variables), maxRequestBodySize: maxBodySize, cors: cors, tls: tls,
            reloadSource: {
                try Self.prepare(path: projectPath, credentialFlags: flags, overrides: overrides).snapshot
            },
            hostname: hostname, port: port)

        let watcher = watch ? server.reloader.map { ProjectWatcher(path: projectPath, reloader: $0).start() } : nil
        defer { watcher?.cancel() }

        // `start()` handles SIGINT/SIGTERM and shuts the application down itself, on success and
        // on failure, so only the override file is left to flush here.
        do {
            try await server.app.start()
        } catch {
            await store.flushVariantOverridePersistence()
            throw error
        }
        await store.flushVariantOverridePersistence()
    }

    /// This run's variable overrides: `--variable` arguments and `MOQ_VAR_<name>` entries of
    /// `environment`, which `run()` reads from the process once.
    func variableOverrides(environment: [String: String]) throws -> VariableOverrides {
        try VariableOverrides(arguments: variables, environment: environment)
    }

    /// Loads, validates, resolves variables and converts the bundle. Startup, `POST /_admin/reload`
    /// and `--watch` all come through here with the overrides captured at startup, so a reload
    /// keeps them while picking up new defaults. A failed reload leaves the previous version
    /// serving.
    static func prepare(
        path: String, credentialFlags: CredentialFlags = CredentialFlags(),
        overrides: VariableOverrides = VariableOverrides()
    ) throws -> PreparedProject {
        let project = try ProjectLoader().load(from: path)
        let diagnostics = ProjectValidator().validate(project)
        guard !diagnostics.contains(where: { $0.severity == .error }) else {
            throw ProjectSnapshotError.invalid(diagnostics)
        }
        let variables = try ProjectVariables.resolve(declared: project.manifest.variables, overrides: overrides)
        logger.info(
            "Resolved project variables",
            metadata: [
                "declared": "\(variables.names.count)",
                "overridden": "\(Self.describeOverrides(variables).joined(separator: ", "))",
            ])
        let snapshot = RuntimeProjectSnapshot(
            endpoints: try ProjectToRuntimeConverter.convert(project, variables: variables),
            scenarios: ProjectToRuntimeConverter.scenarioOverrides(project),
            credentialNames: credentialFlags.names(for: project), diagnostics: diagnostics,
            variables: ServerVariable.list(variables))
        return PreparedProject(project: project, diagnostics: diagnostics, variables: variables, snapshot: snapshot)
    }

    /// `name (source)` for every overridden variable, sorted by name, or `name (source, empty)` when
    /// the override is empty: allowed, but also what an unset shell variable expands to. Never the value.
    static func describeOverrides(_ variables: ResolvedVariables) -> [String] {
        variables.overriddenNames.compactMap { name in
            variables.source(of: name).map { source in
                "\(name) (\(source)\(variables.value(of: name)?.isEmpty == true ? ", empty" : ""))"
            }
        }
    }

    /// Warns when the server is reachable from other machines but the admin API has no credentials.
    private func warnIfExposedWithoutAdminAuth(config: ServerConfig?) {
        let loopbackHostnames: Set<String> = ["127.0.0.1", "localhost", "::1"]
        guard !loopbackHostnames.contains(hostname), config?.admin == nil else { return }
        let warning = """
            WARNING: Binding to \(hostname) without admin credentials. Anyone who can reach this host \
            can list endpoints and change active variants via /_admin. Add an `admin` section with a \
            bearerToken or apiKey to the config file to require authentication.
            """
        logger.warning("\(warning)")
        print(warning)
    }

    // MARK: - Add-ons

    private func activateAddons(for project: MoqProject) throws -> ActiveAddons {
        let environment = AddonEnvironment(hostname: hostname, allowUnverifiedJWT: allowUnverifiedJwt)
        do {
            let addons = try AddonCatalog.builtIn.activate(project.manifest.addons, environment: environment)
            if !addons.isEmpty {
                let ids = addons.addons.map { type(of: $0).id }.joined(separator: ", ")
                logger.info("Activated add-ons", metadata: ["addons": "\(ids)"])
                print("Add-ons: \(ids)")
            }
            return addons
        } catch let error as AddonActivationError {
            logger.error(
                "Add-on activation failed", metadata: ["addon": "\(error.addonID)", "error": "\(error.message)"])
            print("Aborting: \(error)")
            throw ExitCode.failure
        }
    }

    // MARK: - Project Loading

    /// Prepares the bundle for startup and registers it in `store`. Validation errors, an override
    /// the bundle cannot take and a conversion error each print why and abort.
    func loadProject(
        into store: InMemoryMockStore, credentialFlags: CredentialFlags, overrides: VariableOverrides
    ) async throws -> PreparedProject {
        let prepared: PreparedProject
        do {
            prepared = try Self.prepare(path: project, credentialFlags: credentialFlags, overrides: overrides)
        } catch ProjectSnapshotError.invalid(let diagnostics) {
            Self.printDiagnostics(diagnostics)
            let errors = diagnostics.filter { $0.severity == .error }
            logger.error("Project validation failed", metadata: ["errors": "\(errors.count)"])
            print(
                "Aborting: project has \(errors.count) validation error(s). Run `moqserver validate --project \(project)` for details."
            )
            throw ExitCode.failure
        } catch let error as VariableError {
            logger.error("Variable override refused", metadata: ["error": "\(error)"])
            print("Aborting: \(error)")
            throw ExitCode.failure
        } catch let error as ProjectConversionError {
            logger.error("Project conversion failed", metadata: ["error": "\(error)"])
            print("Aborting: \(error)")
            throw ExitCode.failure
        }
        Self.printDiagnostics(prepared.diagnostics)
        for override in Self.describeOverrides(prepared.variables) {
            print("Variable \(override)")
        }

        for endpoint in prepared.snapshot.endpoints {
            await store.register(endpoint)
        }
        // Defined after every endpoint is registered (overrides are checked against them), and
        // before any session exists, so each session's snapshot starts with them.
        for (name, overrides) in prepared.snapshot.scenarios.sorted(by: { $0.key < $1.key }) {
            try await store.defineScenario(RuntimeScenario(name: name, overrides: overrides))
        }
        if !prepared.snapshot.scenarios.isEmpty {
            logger.info("Defined bundle scenarios", metadata: ["count": "\(prepared.snapshot.scenarios.count)"])
        }
        logger.info(
            "Loaded project",
            metadata: [
                "name": "\(prepared.project.manifest.name)", "path": "\(project)",
                "endpoints": "\(prepared.snapshot.endpoints.count)",
            ])
        print("Loaded project \"\(prepared.project.manifest.name)\" from \(project)")
        return prepared
    }

    private static func printDiagnostics(_ diagnostics: [ValidationDiagnostic]) {
        guard !diagnostics.isEmpty else { return }
        let errors = diagnostics.filter { $0.severity == .error }.count
        print("Project validation: \(errors) error(s), \(diagnostics.count - errors) warning(s)")
        for diagnostic in diagnostics {
            print("  \(diagnostic)")
        }
    }
}

/// A bundle loaded, validated and converted with this run's variables.
struct PreparedProject: Sendable {
    let project: MoqProject
    /// Warnings only: a bundle with errors is never prepared.
    let diagnostics: [ValidationDiagnostic]
    let variables: ResolvedVariables
    let snapshot: RuntimeProjectSnapshot
}

enum ProjectSnapshotError: Error, CustomStringConvertible {
    /// Every diagnostic of a bundle that has at least one error.
    case invalid([ValidationDiagnostic])

    var description: String {
        switch self {
        case .invalid(let diagnostics):
            let errors = diagnostics.filter { $0.severity == .error }.map(\.description)
            return "Project has \(errors.count) validation error(s): " + errors.joined(separator: "; ")
        }
    }
}

/// The credential names given on the `serve` command line, combined with each loaded bundle's.
struct CredentialFlags: Sendable {
    var headers: [String] = []
    var queryParameters: [String] = []
    var exceptHeaders: [String] = []
    var exceptQueryParameters: [String] = []

    func names(for project: MoqProject) -> CredentialNames {
        CredentialNames.forProject(
            project, extraHeaders: headers, extraQueryParameters: queryParameters, exceptHeaders: exceptHeaders,
            exceptQueryParameters: exceptQueryParameters)
    }
}
