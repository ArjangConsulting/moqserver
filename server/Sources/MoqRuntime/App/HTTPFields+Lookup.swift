import HTTPTypes
import Logging

private let logger = Logger(label: "moqserver.runtime.HTTPFields")

extension HTTPFields {
    /// The first value sent for a header, or `nil` when it is absent. A repeated header is not
    /// folded into one comma-separated value, which is what the plain subscript returns.
    func first(name: HTTPField.Name) -> String? {
        self[values: name].first
    }

    /// As `first(name:)` for a header named at runtime, for example a bundle's API-key header.
    /// A name that is not a valid field name cannot have been sent, so it reads as absent.
    func first(name: String) -> String? {
        guard let fieldName = HTTPField.Name(name) else { return nil }
        return first(name: fieldName)
    }

    /// Appends a header named at runtime. Returns `false`, adding nothing, when the name is not a
    /// valid field name.
    @discardableResult
    mutating func add(name: String, value: String) -> Bool {
        guard let fieldName = HTTPField.Name(name) else {
            logger.warning("Dropped header with an invalid name: \(name)")
            return false
        }
        append(HTTPField(name: fieldName, value: value))
        return true
    }
}

extension HTTPField.Name {
    static let xMockSession = mockHeaderName("X-Mock-Session")
    static let xMockVariant = mockHeaderName("X-Mock-Variant")

    /// Builds a field name from a literal known to be a valid token.
    private static func mockHeaderName(_ name: String) -> HTTPField.Name {
        guard let fieldName = HTTPField.Name(name) else {
            preconditionFailure("\(name) is not a valid HTTP field name")
        }
        return fieldName
    }
}

extension HTTPResponse.Status {
    /// The status for a numeric code. Known codes keep their reason phrase, so the status line a
    /// client sees reads `200 OK` and not a bare `200`.
    init(mockCode code: Int) {
        if let known = Self.knownStatuses[code] {
            self = known
        } else {
            self.init(code: code)
        }
    }

    private static let knownStatuses: [Int: HTTPResponse.Status] = {
        let statuses: [HTTPResponse.Status] = [
            .switchingProtocols, .earlyHints, .ok, .created, .accepted, .nonAuthoritativeInformation, .noContent,
            .resetContent, .partialContent, .multipleChoices, .movedPermanently, .found, .seeOther, .notModified,
            .temporaryRedirect, .permanentRedirect, .badRequest, .unauthorized, .forbidden, .notFound,
            .methodNotAllowed, .notAcceptable, .proxyAuthenticationRequired, .requestTimeout, .conflict, .gone,
            .lengthRequired, .preconditionFailed, .contentTooLarge, .uriTooLong, .unsupportedMediaType,
            .rangeNotSatisfiable, .expectationFailed, .misdirectedRequest, .unprocessableContent, .tooEarly,
            .upgradeRequired, .preconditionRequired, .tooManyRequests, .requestHeaderFieldsTooLarge,
            .unavailableForLegalReasons, .internalServerError, .notImplemented, .badGateway, .serviceUnavailable,
            .gatewayTimeout, .httpVersionNotSupported, .networkAuthenticationRequired,
        ]
        return Dictionary(statuses.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
    }()
}
