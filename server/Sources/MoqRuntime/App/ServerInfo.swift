import MoqCore
import Vapor

/// What `GET /_admin/version` reports: the release this binary was built from, when it was
/// stamped, and the admin-API capabilities it supports.
public struct ServerInfo: Content, Equatable, Sendable {
    /// The release tag (bare SemVer), or `nil` for a build from source.
    public let version: String?
    /// The commit a release was built from, or `nil` for a build from source.
    public let commit: String?
    /// Behaviours a client can rely on, by name. See ``ServerCapability``.
    public let capabilities: [String]

    public static let current = ServerInfo(
        version: BuildStamp.version, commit: BuildStamp.commit, capabilities: ServerCapability.allCases.map(\.rawValue))

    /// The text `moqserver --version` prints.
    public static var versionDescription: String {
        BuildInfo.versionDescription
    }
}

/// Admin-API behaviours a client may need to check for before relying on them.
///
/// Names are permanent: a capability is never renamed, and is removed only together with the
/// behaviour it names. Add a case whenever a route, field or behaviour lands that a client could
/// depend on, and list it in docs/ADMIN_API.md.
public enum ServerCapability: String, CaseIterable, Sendable {
    /// `serve --capture-request-headers` records redacted request headers on history rows.
    case requestHeaders = "request-headers"
    /// History rows carry `rejection` when the server refused a request itself.
    case requestRejections = "request-rejections"
    /// `POST /_admin/requests/query` and `POST /_admin/requests/mark`, including the `unmatched`
    /// filter and the 400 for an unknown `endpoint` key.
    case requestQuery = "request-query"
    /// `PUT /_admin/endpoints/:method/**/variant` accepts `times` for an override that clears itself.
    case limitedOverrides = "limited-overrides"
    /// `serve --capture-request-query` records query parameters on history rows (`requestQuery`), and
    /// request queries accept `query` predicates.
    case requestQueryParameters = "request-query-parameters"
    /// Credentials are recognized by exact names only: the built-in lists, the bundle's `redact:`,
    /// declared auth headers and `--redact-header`/`--redact-query-parameter`, with exemptions via
    /// `redact.except` and `--no-redact-*`. Other names such as `keyword` keep their values.
    case credentialNameLists = "credential-name-lists"
    /// `serve --capture-request-bodies <bytes>` records `requestBody {value, encoding, size, truncated,
    /// contentType}` on history rows.
    case requestBodies = "request-bodies"
    /// Request queries accept `body` conditions: RFC 9535 JSONPath with filters and without function
    /// extensions, the body operators and quantifiers, and the `undecided` result list.
    case requestBodyPredicates = "request-body-predicates"
    /// Captured bodies replace credential members and parameters with `[redacted]` and list them in
    /// `requestBody.redactions` with a fingerprint.
    case requestBodyRedaction = "request-body-redaction"
    /// Request queries refuse unknown fields, at the top level and inside each predicate, with `400`.
    case requestQueryStrictFields = "request-query-strict-fields"
    /// Request queries accept `distinct`: keys on which the matched rows must all differ, with the
    /// `failedComparisons` result field.
    case requestQueryDistinct = "request-query-distinct"
    /// Request queries accept `increasing`: keys whose value must increase from each matched row to
    /// the next.
    case requestQueryIncreasing = "request-query-increasing"
    /// `POST /_admin/reload` returns `diagnostics`: what validation warns about in the reloaded bundle.
    case reloadDiagnostics = "reload-diagnostics"
    /// `GET /_admin/settings` reports the launch options a client can depend on.
    case serverSettings = "server-settings"
    /// Response headers and text bodies render `{{name}}` from the bundle's `variables:`, with
    /// `--variable` and `MOQ_VAR_` overrides, and `GET /_admin/variables` lists the names in effect.
    case projectVariables = "project-variables"
}
