import Foundation

/// A value every matched request carries, compared across the requests by the `distinct` and
/// `increasing` arguments of `assertRequest`.
///
/// A credential header or parameter compares by the fingerprint the server recorded, so no raw
/// token is needed: `.header("Authorization")` proves a retry sent a different token.
public struct MoqRequestKey: Encodable, Hashable, Sendable {
    /// The key as the server reads it, e.g. `header:Authorization`.
    public let wire: String

    /// A request header (case-insensitive name). Needs `serve --capture-request-headers`.
    public static func header(_ name: String) -> Self { Self(wire: "header:\(name)") }
    /// A query parameter (case-sensitive name). Needs `serve --capture-request-query`.
    public static func query(_ name: String) -> Self { Self(wire: "query:\(name)") }
    /// A token claim the `jwt-claims` add-on records; list it under `trace_claims`.
    public static func claim(_ name: String) -> Self { Self(wire: "claim:\(name)") }
    /// A single value in the JSON body, by a path of names and indexes such as `$.user.id`. Needs
    /// `serve --capture-request-bodies <bytes>`.
    public static func body(_ path: String) -> Self { Self(wire: "body:\(path)") }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wire)
    }
}

/// A `distinct` or `increasing` key that did not hold over the matched requests.
public struct MoqFailedComparison: Decodable, Equatable, Sendable {
    /// `distinct` or `increasing`.
    public let check: String
    /// The key as the server normalized it, e.g. `header:authorization`.
    public let key: String
    /// Why, naming requests by their position in `matched`, e.g. `#1 GET /v1/me → 401 and #2 GET
    /// /v1/me → 200 sent the same value (fingerprint 9f86d081884c7d65)`.
    public let reason: String
    /// Ids of the requests concerned.
    public let requests: [String]
}
