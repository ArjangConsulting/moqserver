import Foundation
import HTTPTypes
import Logging
import MoqCore
import Synchronization
import Testing
import Vapor

@testable import MoqRuntime

private final class LogSink: Sendable {
    private let events = Mutex<[(message: String, session: String?)]>([])

    var lines: [(message: String, session: String?)] { events.withLock { $0 } }

    var logger: Logger {
        var logger = Logger(label: "test.session-logging") { _ in Handler(sink: self) }
        logger.logLevel = .trace
        return logger
    }

    private struct Handler: LogHandler {
        let sink: LogSink
        var logLevel: Logger.Level = .trace
        var metadata: Logger.Metadata = [:]

        subscript(metadataKey key: String) -> Logger.Metadata.Value? {
            get { metadata[key] }
            set { metadata[key] = newValue }
        }

        func log(event: LogEvent) {
            let session = metadata["session"].map { "\($0)" }
            sink.events.withLock { $0.append(("\(event.message)", session)) }
        }
    }
}

@Suite("Per-request log lines carry the session id")
struct RequestSessionLoggingTests {
    private let key = EndpointKey(method: .get, path: "/users")

    private func request(_ path: String, session: String?) -> Request {
        var request = Request(method: .get, url: URI(path: path))
        if let session { request.headers[.xMockSession] = session }
        return request
    }

    private func handler(_ sink: LogSink, requireSession: Bool = false) async -> (MockHandler, InMemoryMockStore) {
        let store = InMemoryMockStore()
        await store.register(makeTestEndpoint(method: .get, path: "/users"))
        var handler = MockHandler(store: store, requireSession: requireSession)
        handler.logger = sink.logger
        return (handler, store)
    }

    @Test("Matched and unmatched requests in a session are tagged; requests without one are not")
    func tagsSessionLines() async throws {
        let sink = LogSink()
        let (handler, store) = await handler(sink)
        let id = try await store.createRuntimeSession()

        _ = try await handler.handle(req: request("/users", session: id), matchedKey: key)
        _ = try await handler.handleNotFound(req: request("/nope", session: id))
        let tagged = sink.lines
        #expect(tagged.contains { $0.message.contains("GET /users → 200") })
        #expect(tagged.contains { $0.message.contains("No endpoint found") })
        #expect(tagged.allSatisfy { $0.session == id })

        _ = try await handler.handle(req: request("/users", session: nil), matchedKey: key)
        #expect(sink.lines.dropFirst(tagged.count).allSatisfy { $0.session == nil })
    }

    @Test("A rejected unknown session is tagged, with the client's value bounded")
    func tagsUnknownSession() async throws {
        let sink = LogSink()
        let (handler, _) = await handler(sink)
        let long = String(repeating: "a", count: Logger.sessionMetadataLimit + 50)

        await #expect(throws: (any Error).self) {
            _ = try await handler.handle(req: request("/users", session: long), matchedKey: key)
        }
        #expect(sink.lines.map(\.session) == [String(long.prefix(Logger.sessionMetadataLimit))])
    }

    @Test("A session's variant override, set and reset through the admin API, is tagged")
    func tagsOverrideLines() async throws {
        let sink = LogSink()
        let root = InMemoryMockStore(logger: sink.logger)
        await root.register(makeTestEndpoint(method: .get, path: "/users"))
        let id = try await root.createRuntimeSession()
        let session = try #require(await root.runtimeSession(id))

        await session.setVariantOverride(for: "GET /users", variant: "default")
        await session.resetVariantOverride(for: "GET /users")
        var admin = AdminHandler(store: session)
        admin.logger = sink.logger
        _ = try await admin.listEndpoints(req: request("/_admin/endpoints", session: id))
        let tagged = sink.lines.filter { $0.session != nil }
        for expected in ["Setting variant override", "Resetting variant override", "Listing all endpoints"] {
            #expect(tagged.contains { $0.message.contains(expected) && $0.session == id })
        }

        let before = sink.lines.count
        await root.setVariantOverride(for: "GET /users", variant: "default")
        #expect(sink.lines.dropFirst(before).map(\.session) == [nil])
    }

    @Test("Errors turned into responses by the middleware are tagged")
    func tagsMiddlewareErrors() async throws {
        struct Failing: Responder {
            func respond(to request: Request) async throws -> Response {
                throw Abort(.notFound, reason: "Unknown mock session")
            }
        }
        let sink = LogSink()
        var middleware = MockErrorMiddleware()
        middleware.logger = sink.logger

        _ = try await middleware.respond(to: request("/users", session: "gone"), chainingTo: Failing())
        #expect(sink.lines.map(\.session) == ["gone"])
    }
}
