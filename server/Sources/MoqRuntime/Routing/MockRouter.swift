import HTTPTypes
import Logging
import MoqCore
import RoutingKit
import Synchronization
import Vapor

private let logger = Logger(label: "moqserver.runtime.MockRouter")

/// Routes mock requests. Vapor only sees catch-all routes (registered after the health, add-on
/// and admin routes, which therefore take precedence); each catch-all dispatches through a
/// `MockRouteTable`, which reload can swap without re-registering Vapor routes.
public struct MockRouter: Sendable {
    /// Default upper bound on a buffered mock request body (Vapor's own default is 16 KB).
    public static let defaultMaxBodySize = 10 * 1024 * 1024

    let handler: MockHandler
    let table: MockRouteTable
    let maxBodySize: Int

    public init(handler: MockHandler, table: MockRouteTable, maxBodySize: Int = MockRouter.defaultMaxBodySize) {
        self.handler = handler
        self.table = table
        self.maxBodySize = maxBodySize
    }

    public init(handler: MockHandler, endpoints: [Endpoint], maxBodySize: Int = MockRouter.defaultMaxBodySize) {
        self.init(handler: handler, table: MockRouteTable(endpoints: endpoints), maxBodySize: maxBodySize)
    }

    /// HEAD is absent on purpose: with no HEAD route, Vapor forwards HEAD to the GET catch-all
    /// and strips the body from the response.
    static let catchallMethods: [HTTPRequest.Method] = [
        .get, .post, .put, .patch, .delete, .options, .trace, .connect,
    ]

    public func registerRoutes(on app: Application) {
        for method in Self.catchallMethods {
            app.on(method, .catchall, maxBodySize: ByteCount(value: maxBodySize)) { req async throws -> Response in
                try await dispatch(req)
            }
        }
        logger.info("Registered mock dispatch (max request body \(maxBodySize) bytes)")
    }

    private func dispatch(_ req: Request) async throws -> Response {
        // Vapor 5 hands the handler an unread body. Buffer it once, up to the route's limit, so
        // matching, validation and history all read the same bytes from `req.body.data`.
        _ = try await req.body.collect()
        switch table.target(method: req.method.rawValue, path: req.url.path) {
        case .endpoint(let key):
            return try await handler.handle(req: req, matchedKey: key)
        case .options(let allow):
            return Response(status: .noContent, headers: [.allow: allow])
        case .methodNotAllowed(let allow):
            return try await handler.handleMethodNotAllowed(req: req, allow: allow)
        case nil:
            return try await handler.handleNotFound(req: req)
        }
    }

    // MARK: - Helpers

    /// Converts an OpenAPI-style path template (e.g. `/users/{id}/orders`) into
    /// Vapor path components (e.g. `["users", ":id", "orders"]`).
    static func pathComponents(for templatePath: String) -> [PathComponent] {
        templatePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment -> PathComponent in
                let s = String(segment)
                if s.hasPrefix("{") && s.hasSuffix("}") {
                    let name = String(s.dropFirst().dropLast())
                    return .parameter(name)
                }
                return .constant(s)
            }
    }
}

/// The mock route trie, swappable at runtime. Beyond the declared endpoints, every known path
/// also answers:
/// - `HEAD` via its `GET` endpoint,
/// - `OPTIONS` with `204` and an `Allow` header, unless the bundle declares `OPTIONS` itself,
/// - any other method with `405 method_not_allowed` and an `Allow` header.
public final class MockRouteTable: Sendable {
    public enum Target: Sendable, Equatable {
        case endpoint(EndpointKey)
        case options(allow: String)
        case methodNotAllowed(allow: String)
    }

    /// A built trie is immutable, so reading one outside the lock is safe; the lock only guards
    /// which trie is current.
    private let current: Mutex<TrieRouter<Target>>

    public init(endpoints: [Endpoint]) {
        current = Mutex(Self.build(endpoints))
    }

    /// Atomically replaces the routes; requests already dispatched finish on the old ones.
    public func replace(with endpoints: [Endpoint]) {
        let router = Self.build(endpoints)
        current.withLock { $0 = router }
    }

    public func target(method: String, path: String) -> Target? {
        let router = current.withLock { $0 }
        // Same splitting as Vapor's DefaultResponder, so matching behaves as it did when each
        // endpoint was its own Vapor route.
        let components = path.split(separator: "/").map(String.init)
        var parameters = Parameters()
        if let target = router.route(path: [method] + components, parameters: &parameters) {
            return target
        }
        guard method == HTTPRequest.Method.head.rawValue else { return nil }
        return router.route(path: [HTTPRequest.Method.get.rawValue] + components, parameters: &parameters)
    }

    private static let fallbackMethods = MockRouter.catchallMethods

    private static func build(_ endpoints: [Endpoint]) -> TrieRouter<Target> {
        var router = TrieRouterBuilder(Target.self, logger: logger)
        var registered: Set<String> = []
        var templates: [String: (components: [PathComponent], methods: Set<String>)] = [:]
        var templateOrder: [String] = []

        for endpoint in endpoints {
            let key = endpoint.key
            let method = key.method.rawValue
            guard registered.insert("\(method) \(key.path)").inserted else { continue }
            let components = MockRouter.pathComponents(for: key.path)
            router.register(.endpoint(key), at: [.constant(method)] + components)

            let template = templateIdentity(components)
            if templates[template] == nil {
                templateOrder.append(template)
                templates[template] = (components, [])
            }
            templates[template]?.methods.insert(method)
        }

        for template in templateOrder {
            guard let route = templates[template] else { continue }
            var allowed = route.methods
            if allowed.contains(HTTPRequest.Method.get.rawValue) { allowed.insert(HTTPRequest.Method.head.rawValue) }
            allowed.insert(HTTPRequest.Method.options.rawValue)
            let allow = allowed.sorted().joined(separator: ", ")
            for method in fallbackMethods where !route.methods.contains(method.rawValue) {
                let target: Target = method == .options ? .options(allow: allow) : .methodNotAllowed(allow: allow)
                router.register(target, at: [.constant(method.rawValue)] + route.components)
            }
        }
        logger.debug("Built mock route table for \(registered.count) route(s)")
        return router.build()
    }

    /// Route identity with parameter names erased, so `/users/{id}` and `/users/{userId}` (two
    /// methods on one path) share one `Allow` set.
    private static func templateIdentity(_ components: [PathComponent]) -> String {
        components.map { component -> String in
            if case .parameter = component { return ":" }
            return component.description
        }.joined(separator: "/")
    }
}
