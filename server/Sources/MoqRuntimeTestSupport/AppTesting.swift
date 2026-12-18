import Foundation
import HTTPTypes
import Testing
import Vapor
import VaporTesting

/// Request headers for a test, written with plain string names: `["X-Mock-Variant": "error"]`.
public struct TestHeaders: ExpressibleByDictionaryLiteral, Sendable {
    public private(set) var fields = HTTPFields()

    public init(dictionaryLiteral elements: (String, String)...) {
        for (name, value) in elements {
            add(name: name, value: value)
        }
    }

    public mutating func replaceOrAdd(name: HTTPField.Name, value: String) {
        fields[name] = value
    }

    public mutating func add(name: String, value: String) {
        guard let fieldName = HTTPField.Name(name) else {
            Issue.record("\(name) is not a valid HTTP header name")
            return
        }
        fields.append(HTTPField(name: fieldName, value: value))
    }
}

/// A fully buffered response, so a test can assert on it without awaiting the body.
public struct TestResponse: Sendable {
    public let status: HTTPResponse.Status
    public let headers: HTTPFields
    public let body: Body

    public var content: Content { Content(data: body.data) }

    public struct Body: Sendable {
        public let data: Data

        public var string: String { String(decoding: data, as: UTF8.self) }
        public var readableBytes: Int { data.count }
    }

    public struct Content: Sendable {
        let data: Data

        public func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try JSONDecoder().decode(type, from: data)
        }
    }
}

extension Application {
    /// Sends one request through the application's middleware and routes in memory, with no
    /// socket, and hands the buffered response to `afterResponse`. `afterResponse` has no default
    /// so that a single trailing closure binds to it and not to `beforeRequest`.
    nonisolated(nonsending) public func test(
        _ method: HTTPRequest.Method,
        _ path: String,
        headers: TestHeaders = [:],
        body: Data? = nil,
        beforeRequest: (inout ClientRequest) async throws -> Void = { _ in },
        afterResponse: (TestResponse) async throws -> Void
    ) async throws {
        try await send(
            .inMemory, method, path, headers: headers, body: body, beforeRequest: beforeRequest,
            afterResponse: afterResponse)
    }

    /// As `test`, over a real socket on an ephemeral port, for behaviour the HTTP server itself
    /// provides: body size limits, `HEAD` without a body, chunked streaming.
    nonisolated(nonsending) public func liveTest(
        _ method: HTTPRequest.Method,
        _ path: String,
        headers: TestHeaders = [:],
        body: Data? = nil,
        beforeRequest: (inout ClientRequest) async throws -> Void = { _ in },
        afterResponse: (TestResponse) async throws -> Void
    ) async throws {
        try await send(
            .running, method, path, headers: headers, body: body, beforeRequest: beforeRequest,
            afterResponse: afterResponse)
    }

    nonisolated(nonsending) private func send(
        _ transport: Application.Method,
        _ method: HTTPRequest.Method,
        _ path: String,
        headers: TestHeaders,
        body: Data?,
        beforeRequest: (inout ClientRequest) async throws -> Void,
        afterResponse: (TestResponse) async throws -> Void
    ) async throws {
        try await self.testing(transport) { client in
            var request = ClientRequest(
                method: method, url: URI(path: path), headers: headers.fields,
                body: body.map { .init(data: $0) } ?? .empty)
            try await beforeRequest(&request)
            let response = try await client.send(request)
            var responseBody = response.body
            let data = try await responseBody.collect() ?? Data()
            try await afterResponse(
                TestResponse(status: response.status, headers: response.headers, body: .init(data: data)))
        }
    }
}

extension Data {
    /// The UTF-8 bytes of a request body written as a string.
    public init(string: String) {
        self.init(string.utf8)
    }
}

extension Application {
    public func shutdownAfterTest() async {
        do {
            try await shutdown()
        } catch {
            Issue.record(error)
        }
    }
}
