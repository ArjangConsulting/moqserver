import Vapor

/// What `GET /_admin/settings` reports: the launch options that decide what a client can rely on.
///
/// Every admin caller can read this, so it never holds credentials, config file contents, redacted
/// names, addresses or paths.
public struct ServerSettings: Content, Equatable, Sendable {
    /// `--require-session`: mock requests without a session are refused.
    public let requireSession: Bool
    /// `--capture-request-headers`: history rows carry `requestHeaders`, so header predicates can be
    /// answered.
    public let captureRequestHeaders: Bool
    /// `--capture-request-query`: history rows carry `requestQuery`, so query predicates can be answered.
    public let captureRequestQuery: Bool
    /// `--capture-request-bodies`: the bytes of each body kept in `requestBody`, `0` when off. Body
    /// predicates can be answered when it is not.
    public let captureRequestBodies: Int
    /// `--max-body-size`: the largest mock request body accepted, in bytes.
    public let maxBodySize: Int

    public init(
        requireSession: Bool = false, captureRequestHeaders: Bool = false, captureRequestQuery: Bool = false,
        captureRequestBodies: Int = 0, maxBodySize: Int = MockRouter.defaultMaxBodySize
    ) {
        self.requireSession = requireSession
        self.captureRequestHeaders = captureRequestHeaders
        self.captureRequestQuery = captureRequestQuery
        self.captureRequestBodies = captureRequestBodies
        self.maxBodySize = maxBodySize
    }
}
