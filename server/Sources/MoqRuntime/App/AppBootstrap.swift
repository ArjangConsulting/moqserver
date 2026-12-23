import Configuration
import Foundation
import Logging
import MoqAddonKit
import MoqAddons
import MoqCore
import Vapor

private let bootstrapLogger = Logger(label: "moqserver.runtime.AppBootstrap")

/// A configured application and the runtime handles its owner drives from outside a request.
public struct MockServer: Sendable {
    public let app: Application
    /// Reloads the served project; set when `buildMockServer` was given a `reloadSource`.
    public let reloader: MockReloader?
}

/// Configures and returns a Vapor Application ready to serve mock endpoints.
public func buildApp(
    store: any MockStoring,
    config: ServerConfig? = nil,
    authValidator: (any AuthValidating)? = nil,
    requestValidator: (any RequestValidating)? = nil,
    addons: ActiveAddons = .none,
    requireSession: Bool = false,
    requestBodyCaptureLimit: Int = 0,
    captureRequestHeaders: Bool = false,
    captureRequestQuery: Bool = false,
    credentialNames: CredentialNames = .builtIn,
    variables: [ServerVariable] = [],
    maxRequestBodySize: Int = MockRouter.defaultMaxBodySize,
    cors: Bool = false,
    tls: TLSFiles? = nil,
    reloadSource: RuntimeProjectSource? = nil,
    hostname: String = "127.0.0.1",
    port: Int = 8080
) async throws -> Application {
    try await buildMockServer(
        store: store, config: config, authValidator: authValidator, requestValidator: requestValidator,
        addons: addons, requireSession: requireSession, requestBodyCaptureLimit: requestBodyCaptureLimit,
        captureRequestHeaders: captureRequestHeaders, captureRequestQuery: captureRequestQuery,
        credentialNames: credentialNames, variables: variables,
        maxRequestBodySize: maxRequestBodySize, cors: cors, tls: tls, reloadSource: reloadSource,
        hostname: hostname, port: port
    ).app
}

/// As `buildApp`, also returning the reloader, which Vapor 5 gives an application nowhere to keep.
public func buildMockServer(
    store: any MockStoring,
    config: ServerConfig? = nil,
    authValidator: (any AuthValidating)? = nil,
    requestValidator: (any RequestValidating)? = nil,
    addons: ActiveAddons = .none,
    requireSession: Bool = false,
    requestBodyCaptureLimit: Int = 0,
    captureRequestHeaders: Bool = false,
    captureRequestQuery: Bool = false,
    credentialNames: CredentialNames = .builtIn,
    variables: [ServerVariable] = [],
    maxRequestBodySize: Int = MockRouter.defaultMaxBodySize,
    cors: Bool = false,
    tls: TLSFiles? = nil,
    reloadSource: RuntimeProjectSource? = nil,
    hostname: String = "127.0.0.1",
    port: Int = 8080
) async throws -> MockServer {
    bootstrapLogger.info("Building app on \(hostname):\(port)")
    var serverConfiguration = ServerConfiguration(address: .hostname(hostname, port: port))
    if let tls {
        serverConfiguration.tlsConfiguration = try tls.serverConfiguration()
        bootstrapLogger.info("TLS enabled", metadata: ["certificate": "\(tls.certificatePath)"])
    }
    // Vapor's default reader takes `--hostname`/`--port` and the `HOSTNAME`/`PORT` environment
    // variables and applies them over the address above when the server starts. moqserver parses
    // its own arguments, and a container's `HOSTNAME` is not a bind address, so give it nothing.
    let app = try Application(
        .development,
        configuration: serverConfiguration,
        configReader: ConfigReader(provider: InMemoryProvider(values: [:])))

    // CORS runs outermost so error responses carry the CORS headers too; structured error
    // responses for all unhandled errors come next.
    app.middleware = Middlewares()
    if cors {
        app.middleware.use(MockCORSMiddleware())
        bootstrapLogger.info("CORS enabled for all origins")
    }
    app.middleware.use(MockErrorMiddleware())
    bootstrapLogger.debug("Registered MockErrorMiddleware")

    // oauth-mock is always active (it replaced the built-in /_auth router), configured from the
    // server config rather than the bundle, unless the caller already supplied one.
    let addons =
        addons[OAuthMockAddon.id] == nil
        ? ActiveAddons(addons.addons + [OAuthMockAddon(config: config?.oauthMockConfig ?? OAuthMockConfig())])
        : addons

    let runtimeCredentialNames = RuntimeCredentialNames(credentialNames)
    let runtimeVariables = RuntimeVariables(variables)
    let handler = MockHandler(
        store: store,
        config: config,
        authValidator: authValidator,
        requestValidator: requestValidator,
        addons: addons,
        requireSession: requireSession,
        requestBodyCaptureLimit: requestBodyCaptureLimit,
        captureRequestHeaders: captureRequestHeaders,
        captureRequestQuery: captureRequestQuery,
        credentialNames: runtimeCredentialNames
    )

    app.get("health") { _ async -> [String: String] in
        ["status": "ready"]
    }

    AddonRouter(addons: addons).registerRoutes(on: app)

    let table = MockRouteTable(endpoints: await store.allEndpoints())
    var reloader: MockReloader?
    if let reloadSource, let root = store as? InMemoryMockStore {
        reloader = MockReloader(
            store: root, table: table, source: reloadSource, credentialNames: runtimeCredentialNames,
            variables: runtimeVariables)
    }

    let adminHandler = AdminHandler(
        store: store, config: config, reloader: reloader,
        settings: ServerSettings(
            requireSession: requireSession, captureRequestHeaders: captureRequestHeaders,
            captureRequestQuery: captureRequestQuery, captureRequestBodies: requestBodyCaptureLimit,
            maxBodySize: maxRequestBodySize),
        credentialNames: runtimeCredentialNames, variables: runtimeVariables)
    let adminRouter = AdminRouter(handler: adminHandler)
    adminRouter.registerRoutes(on: app)

    let router = MockRouter(handler: handler, table: table, maxBodySize: maxRequestBodySize)
    router.registerRoutes(on: app)

    bootstrapLogger.info("App configured: auth, add-on, admin, and mock routes registered")
    return MockServer(app: app, reloader: reloader)
}
