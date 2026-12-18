import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqRuntime

struct StreamingResponseTests {
    @Test func surfacesASimulatedDisconnectAsATransportFailure() async throws {
        let store = InMemoryMockStore()
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/events",
                variants: [
                    ResponseVariant(
                        name: "disconnect", body: Data("partial answer".utf8),
                        stream: ResponseStream(chunkBytes: 2, disconnectAfterBytes: 4))
                ]))
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        await #expect(throws: ResponseStream.Failure.simulatedDisconnect) {
            try await app.test(.get, "/events") { _ async in }
        }
    }

    @Test func servesFixtureBytesThroughTheStreamingWriter() async throws {
        let store = InMemoryMockStore()
        let fixture = "event: update\ndata: café\n\n"
        await store.register(
            makeTestEndpoint(
                method: .get, path: "/events",
                variants: [
                    ResponseVariant(
                        name: "stream", headers: [("Content-Type", "text/event-stream")],
                        body: Data(fixture.utf8), stream: ResponseStream(chunkBytes: 1))
                ]))
        let app = try await buildApp(store: store)
        defer { await app.shutdownAfterTest() }
        do {
            try await app.test(.get, "/events") { response async in
                #expect(response.status == .ok)
                #expect(response.body.string == fixture)
                #expect(response.headers.first(name: .contentType) == "text/event-stream")
            }
        } catch {
            throw error
        }
    }
}
