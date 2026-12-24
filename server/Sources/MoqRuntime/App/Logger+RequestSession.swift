import Logging
import Vapor

extension Logger {
    /// The longest session id copied onto a log line. The header is client-supplied, so a line must
    /// not grow without bound; ids the server issues are far shorter.
    static let sessionMetadataLimit = 128

    /// A copy that tags every line with the request's `X-Mock-Session` as `session` metadata, so
    /// lines from several sessions on one server can be told apart. Unchanged without the header.
    func taggingSession(of request: Request) -> Logger {
        guard let id = request.headers.first(name: .xMockSession) else { return self }
        var tagged = self
        tagged[metadataKey: "session"] = "\(id.prefix(Self.sessionMetadataLimit))"
        return tagged
    }
}
