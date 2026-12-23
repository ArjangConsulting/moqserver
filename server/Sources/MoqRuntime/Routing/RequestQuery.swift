import Foundation
import MoqCore

/// A question about request history, answered by `POST /_admin/requests/query`. The Swift and Kotlin
/// test clients and any other tool send this instead of filtering `GET /_admin/requests` themselves,
/// so every caller evaluates the same predicates the same way.
///
/// Rows are first narrowed by ``scope``, ``since``, ``endpoint``, ``method`` and ``path``. Those are
/// the candidates. A candidate matches when it also passes ``rejected``, ``unmatched``, ``headers``,
/// ``query``, ``claims`` and ``body``; candidates that fail are reported as near misses with the
/// predicates they failed. A candidate whose body was truncated or withheld, or is JSON beyond the
/// server's limits, cannot be checked against ``body`` and is reported as undecided.
///
/// Unknown fields are refused, at the top level and inside each predicate, so a misspelled
/// condition fails loudly instead of being ignored.
public struct RequestQuery: Codable, Sendable, Equatable {
    public enum Scope: String, Codable, Sendable {
        /// The caller's history: its session's when it sends `X-Mock-Session`, else the global one.
        case session
        /// Global-history rows recorded at or after the caller's session was created: requests that
        /// reached the server without `X-Mock-Session` while the caller's test ran. Needs
        /// `X-Mock-Session`.
        case sessionless
    }

    /// A matched endpoint key such as `GET /v1/users/{id}`. Method compares case-insensitively.
    public var endpoint: String?
    public var method: String?
    /// A concrete request path such as `/v1/users/42`.
    public var path: String?
    /// Unix seconds; only rows recorded at or after this time.
    public var since: Double?
    /// `true` keeps only rows the server rejected itself, `false` only rows it served.
    public var rejected: Bool?
    /// `true` keeps only requests to a path no endpoint serves (no `endpoint` and no `rejection`),
    /// `false` only the others. The one definition every client's `assertNoUnmatchedRequests` uses.
    public var unmatched: Bool?
    public var headers: [HeaderPredicate]?
    /// Conditions on the query parameters the request sent. Needs `serve --capture-request-query`.
    public var query: [QueryPredicate]?
    /// Each claim must equal the `jwt-claims` add-on's annotation on the row.
    public var claims: [String: String]?
    /// Exact number of matches expected; `nil` means at least one.
    public var times: Int?
    public var scope: Scope?
    /// With ``Scope/sessionless`` and ``claims``: also count rows that carry no token claims at all.
    /// They are listed in `unattributed` either way.
    public var includeUnattributed: Bool?
    /// Conditions on the JSON request body. Needs `serve --capture-request-bodies <bytes>`.
    public var body: [BodyPredicate]?
    /// Keys such as `header:Authorization` on which the matched rows must all differ.
    public var distinct: [String]?
    /// Keys such as `body:$.sequence` whose value must increase from each matched row to the next.
    public var increasing: [String]?

    public init(
        endpoint: String? = nil, method: String? = nil, path: String? = nil, since: Double? = nil,
        rejected: Bool? = nil, unmatched: Bool? = nil, headers: [HeaderPredicate]? = nil,
        query: [QueryPredicate]? = nil, claims: [String: String]? = nil, times: Int? = nil, scope: Scope? = nil,
        includeUnattributed: Bool? = nil, body: [BodyPredicate]? = nil, distinct: [String]? = nil,
        increasing: [String]? = nil
    ) {
        self.endpoint = endpoint
        self.method = method
        self.path = path
        self.since = since
        self.rejected = rejected
        self.unmatched = unmatched
        self.headers = headers
        self.query = query
        self.claims = claims
        self.times = times
        self.scope = scope
        self.includeUnattributed = includeUnattributed
        self.body = body
        self.distinct = distinct
        self.increasing = increasing
    }

    /// Every field a request query may carry, in wire spelling.
    static let fieldNames = [
        "endpoint", "method", "path", "since", "rejected", "unmatched", "headers", "query", "claims", "times", "scope",
        "includeUnattributed", "body", "distinct", "increasing",
    ]
}

/// One header condition. Every field that is set must hold for the same header occurrence.
/// `present: false` alone means no header with this name was sent.
public struct HeaderPredicate: Codable, Sendable, Equatable {
    public var name: String
    public var present: Bool?
    /// Auth scheme, compared case-insensitively, e.g. `Bearer`.
    public var scheme: String?
    /// The recorded fingerprint (16 hex characters).
    public var fingerprint: String?
    /// A credential the server fingerprints and compares, e.g. the expected token without `Bearer `.
    public var fingerprintOf: String?
    /// Exact value; only for headers that are not credentials, since those store no value.
    public var equals: String?

    public init(
        name: String, present: Bool? = nil, scheme: String? = nil, fingerprint: String? = nil,
        fingerprintOf: String? = nil, equals: String? = nil
    ) {
        self.name = name
        self.present = present
        self.scheme = scheme
        self.fingerprint = fingerprint
        self.fingerprintOf = fingerprintOf
        self.equals = equals
    }

    var label: String {
        let lowered = name.lowercased()
        if present == false { return "no \(lowered) header" }
        var parts: [String] = []
        if let scheme { parts.append("scheme \(scheme)") }
        if let fingerprint { parts.append("fingerprint \(fingerprint)") }
        if fingerprintOf != nil { parts.append("fingerprint of the given credential") }
        if let equals { parts.append("= '\(equals)'") }
        return parts.isEmpty ? "\(lowered) header" : "\(lowered) " + parts.joined(separator: ", ")
    }
}

/// One query-parameter condition. Every field that is set must hold for the same occurrence of the
/// parameter; names compare case-sensitively. `present: false` alone means the parameter was not sent.
public struct QueryPredicate: Codable, Sendable, Equatable {
    public var name: String
    public var present: Bool?
    /// Exact decoded value; only for parameters that are not credentials, since those store no value.
    public var equals: String?
    /// The recorded fingerprint (16 hex characters) of a redacted value.
    public var fingerprint: String?
    /// A credential the server fingerprints and compares with a redacted value.
    public var fingerprintOf: String?

    public init(
        name: String, present: Bool? = nil, equals: String? = nil, fingerprint: String? = nil,
        fingerprintOf: String? = nil
    ) {
        self.name = name
        self.present = present
        self.equals = equals
        self.fingerprint = fingerprint
        self.fingerprintOf = fingerprintOf
    }

    var label: String {
        if present == false { return "no query \(name)" }
        var parts: [String] = []
        if let equals { parts.append("= '\(equals)'") }
        if let fingerprint { parts.append("fingerprint \(fingerprint)") }
        if fingerprintOf != nil { parts.append("fingerprint of the given credential") }
        return parts.isEmpty ? "query \(name)" : "query \(name) " + parts.joined(separator: ", ")
    }
}

public struct RequestQueryNearMiss: Codable, Sendable {
    public let request: RequestTrace
    /// Labels of the predicates this row failed, e.g. `authorization scheme Bearer`.
    public let failed: [String]
}

/// A candidate that passed every other predicate but whose body conditions could not be checked:
/// its body was truncated or withheld, or is JSON beyond the server's limits.
public struct RequestQueryUndecided: Codable, Sendable {
    public let request: RequestTrace
    /// Why, e.g. `body truncated: 4096 of 18234 bytes captured`.
    public let reason: String
}

public struct RequestQueryResult: Codable, Sendable {
    /// Whether the match count meets ``RequestQuery/times`` (at least one when `times` is `nil`).
    public let ok: Bool
    public let count: Int
    public let expected: Int?
    /// Matching rows, oldest first, so callers can compare consecutive calls (e.g. a retry's token).
    public let matched: [RequestTrace]
    /// Up to 10 candidates that failed a predicate, oldest first.
    public let nearMisses: [RequestQueryNearMiss]
    /// Up to 10 candidates whose body conditions could not be checked (a truncated or withheld body,
    /// or JSON beyond the server's limits), oldest first. While any exist, a query with ``RequestQuery/times`` is not ok.
    public let undecided: [RequestQueryUndecided]
    /// The `distinct` and `increasing` keys that did not hold over the matched rows.
    public let failedComparisons: [RequestQueryFailedComparison]
    /// Session-less rows with no token claims, when the query filtered by claims.
    public let unattributed: [RequestTrace]
    /// A readable verdict, suitable as an assertion failure message.
    public let message: String
}

public enum RequestQueryError: Error, Equatable, CustomStringConvertible {
    case negativeTimes
    case emptyHeaderName
    case emptyQueryName
    case valueOfCredential(String)
    case valueOfCredentialParameter(String)
    case headerCaptureDisabled
    case queryCaptureDisabled
    case sessionlessNeedsSession
    case malformedEndpoint(String)
    case operationEndpoint(String)
    case unknownEndpoint(String, suggestion: String?)
    case unknownMethod(String)
    case relativePath(String)
    /// `location` is `nil` at the top level, else e.g. `body[0]` or `headers[1]`.
    case unknownField(location: String?, name: String, suggestion: String?)
    case bodyCaptureDisabled
    case tooManyBodyPredicates
    case missingBodyPath(index: Int)
    case invalidBodyPath(index: Int, path: String, detail: String)
    case unsupportedBodyPath(index: Int, detail: String)
    case invalidBodyRegex(index: Int, pattern: String, detail: String)
    case invalidBodyOperand(index: Int, detail: String)
    case conflictingBodyOperators(index: Int, detail: String)
    case valueOfCredentialMember(index: Int, name: String)
    case filterComparesCredential(index: Int, name: String)
    case bodyComparesRedactedValue(index: Int, path: String)
    case bodyQueryTooExpensive(index: Int)
    case bodyRegexTooSlow(index: Int, pattern: String)
    /// A `distinct` or `increasing` key or list that cannot be answered; the message is complete.
    case invalidComparison(String)

    public var description: String {
        switch self {
        case .negativeTimes: return "times must be 0 or more"
        case .emptyHeaderName: return "Every header predicate needs a name"
        case .emptyQueryName: return "Every query predicate needs a name"
        case .valueOfCredential(let name):
            return
                "'\(name)' is a credential header and stores no value; use present, scheme, fingerprint or fingerprintOf"
        case .valueOfCredentialParameter(let name):
            return
                "query parameter '\(name)' is a credential and stores no value; use present, fingerprint or fingerprintOf"
        case .headerCaptureDisabled:
            return "Header predicates need the server to run with --capture-request-headers"
        case .queryCaptureDisabled:
            return "Query predicates need the server to run with --capture-request-query"
        case .sessionlessNeedsSession:
            return "scope sessionless needs X-Mock-Session: it reports global requests made since that session began"
        case .malformedEndpoint(let endpoint):
            return "endpoint '\(endpoint)' must be 'METHOD /path', e.g. 'GET /v1/users/{id}'"
        case .operationEndpoint(let endpoint):
            return
                "endpoint '\(endpoint)' names a GraphQL operation; history records the route, so query 'POST /graphql'"
        case .unknownEndpoint(let endpoint, let suggestion):
            let hint = suggestion.map { ". Did you mean '\($0)'?" } ?? ". List keys with GET /_admin/endpoints."
            return "No loaded endpoint is '\(endpoint)', so the query could never match\(hint)"
        case .unknownMethod(let method):
            return "'\(method)' is not an HTTP method"
        case .relativePath(let path):
            return "path '\(path)' must start with '/'"
        case .unknownField(let location, let name, let suggestion):
            let hint = suggestion.map { ". Did you mean '\($0)'?" } ?? ""
            return "\(location.map { "\($0): " } ?? "")unknown field '\(name)'\(hint)"
        case .bodyCaptureDisabled:
            return "Body predicates need the server to run with --capture-request-bodies <bytes>"
        case .tooManyBodyPredicates:
            return "A request query takes at most \(BodyPredicate.maximumConditions) body conditions"
        case .missingBodyPath(let index):
            return "body[\(index)]: path is required, e.g. '$.type'"
        case .invalidBodyPath(let index, let path, let detail):
            return "body[\(index)].path '\(path)': \(detail)"
        case .unsupportedBodyPath(let index, let detail):
            return "body[\(index)].path: \(detail)"
        case .invalidBodyRegex(let index, let pattern, let detail):
            return "body[\(index)].matchesRegex '\(pattern)': \(detail)"
        case .invalidBodyOperand(_, let detail):
            return detail
        case .conflictingBodyOperators(let index, let detail):
            return "body[\(index)]: \(detail)"
        case .valueOfCredentialMember(let index, let name):
            return
                "body[\(index)]: member '\(name)' is a credential and its value is not compared; use present or fingerprintOf, or exempt the name under redact.except"
        case .filterComparesCredential(let index, let name):
            return
                "body[\(index)].path: the filter compares credential member '\(name)', whose value is not compared; test it for existence with [?@.\(name)], or use fingerprintOf on its own path"
        case .bodyComparesRedactedValue(let index, let path):
            return
                "body[\(index)]: \(path) holds a redacted credential and its value is not compared; use present or fingerprintOf on the credential's own path, or exempt its name under redact.except"
        case .invalidComparison(let message):
            return message
        case .bodyRegexTooSlow(let index, let pattern):
            return
                "body[\(index)].matchesRegex '\(pattern)' took longer than the server allows on the recorded bodies; use a simpler pattern"
        case .bodyQueryTooExpensive(let index):
            return
                "body[\(index)].path needs more work than the server allows on the recorded bodies; narrow the path, or the rows with endpoint and since"
        }
    }
}

extension RequestQuery {
    static let nearMissLimit = 10
    static let httpMethods: Set<String> = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE", "CONNECT",
    ]

    /// Checks `endpoint`, `method` and `path` against what can ever be recorded, so a typo fails the
    /// query instead of making a `times: 0` check pass vacuously. An endpoint that differs from a
    /// loaded key only by a trailing slash resolves to that key.
    ///
    /// `routeKeys` are the loaded `METHOD /template` keys, as history records them.
    func resolvingFilters(routeKeys: Set<String>) throws -> RequestQuery {
        if let method, !Self.httpMethods.contains(method.uppercased()) { throw RequestQueryError.unknownMethod(method) }
        if let path, !path.hasPrefix("/") { throw RequestQueryError.relativePath(path) }
        guard let endpoint else { return self }
        let parts = endpoint.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[1].hasPrefix("/") else { throw RequestQueryError.malformedEndpoint(endpoint) }
        if parts[1].contains("#") { throw RequestQueryError.operationEndpoint(endpoint) }
        let method = parts[0].uppercased()
        let path = String(parts[1])
        let alternate = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path + "/"
        var resolved = self
        for candidate in ["\(method) \(path)", "\(method) \(alternate)"] where routeKeys.contains(candidate) {
            resolved.endpoint = candidate
            return resolved
        }
        throw RequestQueryError.unknownEndpoint(
            endpoint, suggestion: Self.closest(to: "\(method) \(path)", in: routeKeys))
    }

    /// The loaded key nearest to `key` by edit distance, when it is plausibly a typo of it.
    static func closest(to key: String, in keys: Set<String>) -> String? {
        let scored = keys.map { ($0, editDistance(key, $0)) }.min { ($0.1, $0.0) < ($1.1, $1.0) }
        guard let (best, distance) = scored, distance <= max(3, key.count / 4) else { return nil }
        return best
    }

    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        for (i, leftChar) in left.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: right.count)
            for (j, rightChar) in right.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (leftChar == rightChar ? 0 : 1))
            }
            previous = current
        }
        return previous[right.count]
    }

    /// Checks the query before evaluation, so a predicate that cannot be answered fails loudly
    /// instead of silently passing.
    func validate(
        headerCaptureEnabled: Bool, queryCaptureEnabled: Bool = false, bodyCaptureEnabled: Bool = false,
        credentialNames: CredentialNames = .builtIn
    ) throws {
        if let times, times < 0 { throw RequestQueryError.negativeTimes }
        for predicate in headers ?? [] {
            let name = predicate.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { throw RequestQueryError.emptyHeaderName }
            if predicate.equals != nil, credentialNames.isCredentialHeader(name) {
                throw RequestQueryError.valueOfCredential(name.lowercased())
            }
        }
        for predicate in query ?? [] {
            if predicate.name.isEmpty { throw RequestQueryError.emptyQueryName }
            if predicate.equals != nil, credentialNames.isCredentialQueryParameter(predicate.name) {
                throw RequestQueryError.valueOfCredentialParameter(predicate.name)
            }
        }
        let bodyConditions = body ?? []
        if bodyConditions.count > BodyPredicate.maximumConditions { throw RequestQueryError.tooManyBodyPredicates }
        for (index, predicate) in bodyConditions.enumerated() {
            try predicate.validate(index: index, credentialNames: credentialNames)
        }
        let comparisons = try RowComparisons(distinct: distinct, increasing: increasing)
        try comparisons.refuseUnorderedKeys(credentialNames)
        if let check = comparisons.firstCheck, let times, times < 2 {
            throw RequestQueryError.invalidComparison(
                "\(check.rawValue) compares matched requests with each other; times must be 2 or more, or omitted")
        }
        if !(headers ?? []).isEmpty, !headerCaptureEnabled { throw RequestQueryError.headerCaptureDisabled }
        if !(query ?? []).isEmpty, !queryCaptureEnabled { throw RequestQueryError.queryCaptureDisabled }
        if !bodyConditions.isEmpty, !bodyCaptureEnabled { throw RequestQueryError.bodyCaptureDisabled }
        if comparisons.needsHeaders, !headerCaptureEnabled { throw RequestQueryError.headerCaptureDisabled }
        if comparisons.needsQuery, !queryCaptureEnabled { throw RequestQueryError.queryCaptureDisabled }
        if comparisons.needsBodies, !bodyCaptureEnabled { throw RequestQueryError.bodyCaptureDisabled }
    }

    /// A `distinct` or `increasing` field in `json`, the query as sent, that is not an array of strings.
    static func comparisonTypeError(in json: JSONValue) -> RequestQueryError? {
        guard case .object(let object) = json else { return nil }
        for check in [RowComparisonCheck.distinct.rawValue, RowComparisonCheck.increasing.rawValue] {
            switch object[check] {
            case nil, .null?:
                continue
            case .array(let keys)?
            where !keys.isEmpty && keys.allSatisfy({ if case .string = $0 { true } else { false } }):
                continue
            default:
                return .invalidComparison(
                    "\(check) must be a non-empty array of keys such as \"header:Authorization\"")
            }
        }
        return nil
    }

    /// This query with its body operands taken from `json`, the query as sent; see
    /// ``BodyPredicate/withExactOperands(from:)``.
    func withExactBodyOperands(from json: JSONValue) -> RequestQuery {
        guard let conditions = body, case .object(let object) = json, case .array(let raw)? = object["body"],
            raw.count == conditions.count
        else { return self }
        var exact = self
        exact.body = zip(conditions, raw).map { condition, raw in
            guard case .object(let fields) = raw else { return condition }
            return condition.withExactOperands(from: fields)
        }
        return exact
    }

    /// The first field `json`, a request query as sent, carries that no version of this server
    /// defines, at the top level or inside a header, query or body predicate.
    static func unknownField(in json: JSONValue) -> RequestQueryError? {
        guard case .object(let object) = json else { return nil }
        if let error = unknownField(in: object, known: fieldNames, location: nil) { return error }
        let nested: [(String, [String])] = [
            ("headers", ["name", "present", "scheme", "fingerprint", "fingerprintOf", "equals"]),
            ("query", ["name", "present", "equals", "fingerprint", "fingerprintOf"]),
            ("body", BodyPredicate.CodingKeys.allCases.map(\.stringValue)),
        ]
        for (field, known) in nested {
            guard case .array(let elements)? = object[field] else { continue }
            for (index, element) in elements.enumerated() {
                guard case .object(let predicate) = element else { continue }
                if let error = unknownField(in: predicate, known: known, location: "\(field)[\(index)]") {
                    return error
                }
            }
        }
        return nil
    }

    /// The first body-condition operand in `json` whose JSON type is wrong, with the message design
    /// section 8.1 gives, so the caller never sees a `Codable` error for it.
    static func bodyOperandError(in json: JSONValue) -> RequestQueryError? {
        guard case .object(let object) = json, case .array(let conditions)? = object["body"] else { return nil }
        for (index, element) in conditions.enumerated() {
            let label = "body[\(index)]"
            guard case .object(let condition) = element else {
                return .invalidBodyOperand(index: index, detail: "\(label) must be an object")
            }
            for member in condition.members {
                if let problem = operandProblem(member.name, member.value) {
                    return .invalidBodyOperand(index: index, detail: "\(label).\(member.name) \(problem)")
                }
            }
        }
        return nil
    }

    private static func operandProblem(_ name: String, _ value: JSONValue) -> String? {
        switch (name, value) {
        case ("path", .string), ("contains", .string), ("startsWith", .string), ("endsWith", .string),
            ("matchesRegex", .string), ("fingerprintOf", .string), ("present", .bool), ("ignoreCase", .bool),
            ("equals", _), ("in", .array):
            return nil
        case ("path", _), ("contains", _), ("startsWith", _), ("endsWith", _), ("matchesRegex", _),
            ("fingerprintOf", _):
            return "must be a string"
        case ("present", _), ("ignoreCase", _): return "must be true or false"
        case ("in", _): return "must be a non-empty array"
        case ("quantifier", .string(let text)) where ["any", "all", "none"].contains(text): return nil
        case ("quantifier", _): return "must be any, all or none"
        case ("type", .string(let text)) where BodyPredicate.ValueType(rawValue: text) != nil: return nil
        case ("type", _): return "must be string, number, integer, boolean, null, object or array"
        case ("length", .number(let number)) where number.integerValue.map({ $0 >= 0 && $0 <= Int32.max }) == true:
            return nil
        case ("length", _): return "must be 0 or more"
        case ("gt", .number), ("gt", .string), ("gte", .number), ("gte", .string), ("lt", .number),
            ("lt", .string), ("lte", .number), ("lte", .string):
            return nil
        case ("gt", _), ("gte", _), ("lt", _), ("lte", _): return "must be a number or a string"
        default: return nil
        }
    }

    private static func unknownField(
        in object: JSONObject, known: [String], location: String?
    )
        -> RequestQueryError?
    {
        guard let name = object.members.map(\.name).first(where: { !known.contains($0) }) else { return nil }
        let scored = known.map { ($0, editDistance(name.lowercased(), $0.lowercased())) }.min { $0.1 < $1.1 }
        let suggestion = scored.flatMap { $0.1 <= max(1, name.count / 3) && $0.1 < name.count ? $0.0 : nil }
        return .unknownField(location: location, name: name, suggestion: suggestion)
    }

    /// Evaluates the query over `rows`, which must be oldest first.
    ///
    /// - Throws: ``RequestQueryError`` when a body condition cannot be answered on a recorded body:
    ///   it would compare a redacted credential, or needs more work than the server allows.
    func evaluate(_ rows: [RequestTrace], credentialNames: CredentialNames = .builtIn) throws -> RequestQueryResult {
        let candidates = rows.filter(isCandidate)
        let filtersClaims = !(claims ?? [:]).isEmpty
        let countsUnattributed = scope == .sessionless && filtersClaims && includeUnattributed == true
        let bodyConditions = try BodyConditionEvaluator(body ?? [])
        let comparisons = try RowComparisons(distinct: distinct, increasing: increasing)
        var matched: [RequestTrace] = []
        var unattributed: [RequestTrace] = []
        var nearMisses: [RequestQueryNearMiss] = []
        var undecided: [RequestQueryUndecided] = []
        var undecidedCount = 0
        var largestUndecided = 0
        for row in candidates {
            let rowClaims = row.addons?["jwt-claims"] ?? [:]
            let isUnattributed = scope == .sessionless && filtersClaims && rowClaims.isEmpty
            if isUnattributed { unattributed.append(row) }
            if isUnattributed, !countsUnattributed { continue }
            var failed = failures(of: row, checkClaims: !isUnattributed)
            if failed.isEmpty, !bodyConditions.isEmpty {
                switch try bodyConditions.outcome(of: row) {
                case .holds:
                    break
                case .fails(let bodyFailures):
                    failed = bodyFailures
                case .undecided(let reason, let truncated):
                    undecidedCount += 1
                    if truncated, let body = row.requestBody {
                        largestUndecided = max(largestUndecided, body.redactedSize ?? body.size)
                    }
                    if undecided.count < Self.nearMissLimit {
                        undecided.append(RequestQueryUndecided(request: row, reason: reason))
                    }
                    continue
                }
            }
            if failed.isEmpty {
                matched.append(row)
            } else if !isUnattributed, nearMisses.count < Self.nearMissLimit {
                nearMisses.append(RequestQueryNearMiss(request: row, failed: failed))
            }
        }
        let failedComparisons = try comparisons.failures(over: matched, credentialNames: credentialNames)
        let countHolds = times.map { matched.count == $0 } ?? (matched.count >= (comparisons.isEmpty ? 1 : 2))
        let blockedByUndecided = (times != nil || !comparisons.isEmpty) && undecidedCount > 0
        let ok = countHolds && !blockedByUndecided && failedComparisons.isEmpty
        return RequestQueryResult(
            ok: ok, count: matched.count, expected: times, matched: matched, nearMisses: nearMisses,
            undecided: undecided, failedComparisons: failedComparisons,
            unattributed: filtersClaims && scope == .sessionless ? unattributed : [],
            message: message(
                ok: ok, matched: matched, nearMisses: nearMisses,
                undecided: (undecided, undecidedCount, largestUndecided), comparisons: comparisons,
                failedComparisons: failedComparisons, unattributed: unattributed))
    }

    private func isCandidate(_ row: RequestTrace) -> Bool {
        if let since, row.timestamp < since { return false }
        if let method, row.method.caseInsensitiveCompare(method) != .orderedSame { return false }
        if let path, row.path != path { return false }
        if let endpoint {
            guard let rowEndpoint = row.endpoint, Self.sameEndpoint(rowEndpoint, endpoint) else { return false }
        }
        return true
    }

    private static func sameEndpoint(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.split(separator: " ", maxSplits: 1)
        let right = rhs.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard left.count == 2, right.count == 2 else { return lhs == rhs }
        return left[0].caseInsensitiveCompare(right[0]) == .orderedSame && left[1] == right[1]
    }

    private func failures(of row: RequestTrace, checkClaims: Bool) -> [String] {
        var failed: [String] = []
        if let rejected, rejected != (row.rejection != nil) {
            failed.append(rejected ? "rejected" : "not rejected")
        }
        if let unmatched, unmatched != row.isUnmatched {
            failed.append(unmatched ? "unmatched" : "matched")
        }
        for predicate in headers ?? [] where !Self.holds(predicate, in: row.requestHeaders ?? []) {
            failed.append(predicate.label)
        }
        for predicate in query ?? [] where !Self.holds(predicate, in: row.requestQuery ?? []) {
            failed.append(predicate.label)
        }
        if checkClaims {
            let rowClaims = row.addons?["jwt-claims"] ?? [:]
            for (name, value) in (claims ?? [:]).sorted(by: { $0.key < $1.key }) where rowClaims[name] != value {
                failed.append("claim \(name)=\(value)")
            }
        }
        return failed
    }

    private static func holds(_ predicate: HeaderPredicate, in headers: [CapturedHeader]) -> Bool {
        let name = predicate.name.trimmingCharacters(in: .whitespaces).lowercased()
        let sent = headers.filter { $0.name == name }
        if predicate.present == false { return sent.isEmpty }
        let expectedFingerprint = predicate.fingerprintOf.map(CapturedHeader.fingerprint(of:))
        return sent.contains { header in
            if let scheme = predicate.scheme,
                header.scheme?.caseInsensitiveCompare(scheme) != .orderedSame
            {
                return false
            }
            if let fingerprint = predicate.fingerprint, header.fingerprint != fingerprint.lowercased() { return false }
            if let expectedFingerprint, header.fingerprint != expectedFingerprint { return false }
            if let equals = predicate.equals, header.redacted || header.value != equals { return false }
            return true
        }
    }

    private static func holds(_ predicate: QueryPredicate, in parameters: [CapturedQueryParameter]) -> Bool {
        let sent = parameters.filter { $0.name == predicate.name }
        if predicate.present == false { return sent.isEmpty }
        let expectedFingerprint = predicate.fingerprintOf.map(CapturedHeader.fingerprint(of:))
        return sent.contains { parameter in
            if let equals = predicate.equals, parameter.redacted || parameter.value != equals { return false }
            if let fingerprint = predicate.fingerprint, parameter.fingerprint != fingerprint.lowercased() {
                return false
            }
            if let expectedFingerprint, parameter.fingerprint != expectedFingerprint { return false }
            return true
        }
    }

    private func message(
        ok: Bool, matched: [RequestTrace], nearMisses: [RequestQueryNearMiss],
        undecided: (rows: [RequestQueryUndecided], count: Int, largest: Int), comparisons: RowComparisons,
        failedComparisons: [RequestQueryFailedComparison], unattributed: [RequestTrace]
    ) -> String {
        let count = matched.count
        var subject = "request(s)"
        if let endpoint {
            subject += " to \(endpoint)"
        } else if method != nil || path != nil {
            subject += " to \([method?.uppercased(), path].compactMap { $0 }.joined(separator: " "))"
        }
        if scope == .sessionless { subject = "session-less " + subject }
        var conditions: [String] = []
        if let rejected { conditions.append(rejected ? "rejected" : "not rejected") }
        if let unmatched { conditions.append(unmatched ? "unmatched" : "matched") }
        conditions += (headers ?? []).map(\.label)
        conditions += (query ?? []).map(\.label)
        conditions += (claims ?? [:]).sorted(by: { $0.key < $1.key }).map { "claim \($0.key)=\($0.value)" }
        conditions += (body ?? []).map(\.label)
        conditions += comparisons.labels
        let matching = conditions.isEmpty ? "" : " matching [\(conditions.joined(separator: ", "))]"
        let window = since.map { " since \($0)" } ?? ""
        let expectation = times.map { "exactly \($0)" } ?? (comparisons.isEmpty ? "at least 1" : "at least 2")

        guard !ok else { return "Found \(count) \(subject)\(matching)\(window), expected \(expectation)." }
        var lines = ["Expected \(expectation) \(subject)\(matching)\(window), found \(count)."]
        let tracesSenders = scope == .sessionless
        let describeRow = { (row: RequestTrace) -> String in
            tracesSenders ? Self.describeSender(row) : Self.describe(row)
        }
        let listsMatched = times.map { count > $0 } ?? false
        if undecided.count > 0 {
            lines[0].removeLast()
            lines[0] +=
                (times == nil ? "; " : ", but ")
                + "\(undecided.count) candidate request(s) could not be checked against the body conditions."
            if undecided.largest > 0 {
                lines.append(
                    "Bodies were truncated: raise serve --capture-request-bodies to at least \(undecided.largest) bytes."
                )
            }
        }
        if !failedComparisons.isEmpty {
            let broken = failedComparisons.map { "\($0.key) is not \($0.check)" }
            lines[0].removeLast()
            lines[0] += (lines[0].hasSuffix("found \(count)") ? ", but " : "; ") + broken.joined(separator: ", ") + "."
            for check in [RowComparisonCheck.distinct.rawValue, RowComparisonCheck.increasing.rawValue] {
                let failures = failedComparisons.filter { $0.check == check }
                guard !failures.isEmpty else { continue }
                lines.append("Not \(check):")
                lines += failures.map { "  \($0.key): \($0.reason)" }
            }
        }
        if listsMatched {
            lines.append("Matched:")
            lines += matched.prefix(Self.nearMissLimit).map { "  \(describeRow($0))" }
        }
        if !nearMisses.isEmpty {
            lines.append("Near misses:")
            lines += nearMisses.map { miss in
                "  \(Self.describe(miss.request)): failed \(miss.failed.joined(separator: ", "))"
            }
        }
        if !undecided.rows.isEmpty {
            lines.append("Could not check:")
            lines += undecided.rows.map { "  \(describeRow($0.request)): \($0.reason)" }
        }
        if !unattributed.isEmpty {
            lines.append(
                "Session-less requests with no token claims (not counted\(includeUnattributed == true ? "" : " unless includeUnattributed")):"
            )
            lines += unattributed.prefix(Self.nearMissLimit).map { "  \(describeRow($0))" }
        }
        if tracesSenders && (listsMatched || !undecided.rows.isEmpty || !unattributed.isEmpty) {
            lines.append(
                "These requests carried no valid X-Mock-Session. On a server shared by parallel workers they may come "
                    + "from another worker or test, not necessarily this one; the details above help find the sender."
            )
        }
        return lines.joined(separator: "\n")
    }

    /// `?status=done&token=<redacted>` for captured parameters, or nothing.
    static func queryText(_ parameters: [CapturedQueryParameter]) -> String {
        guard !parameters.isEmpty else { return "" }
        return "?"
            + parameters.map { "\($0.name)=\($0.redacted ? "<redacted>" : $0.value ?? "")" }.joined(separator: "&")
    }

    /// `timestamp` cut to milliseconds, never later than `timestamp`. Multiplying by 1000 can round up
    /// to the next whole millisecond, which the floor alone would keep.
    static func arrivalSeconds(_ timestamp: Double) -> Double {
        let milliseconds = (timestamp * 1000).rounded(.down)
        let arrival = milliseconds / 1000
        return arrival <= timestamp ? arrival : (milliseconds - 1) / 1000
    }

    /// ``describe(_:)`` plus what helps trace a session-less request back to its sender: the arrival
    /// time on the server clock (ISO 8601, and the seconds `since` takes, cut to milliseconds so the row
    /// passes as its own `since`), recorded token claims, and the `User-Agent` when request headers are
    /// captured and it isn't redacted.
    static func describeSender(_ row: RequestTrace) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let arrival = arrivalSeconds(row.timestamp)
        var details = [
            "at \(formatter.string(from: Date(timeIntervalSince1970: arrival))) (\(String(format: "%.3f", arrival)))"
        ]
        let claims = row.addons?["jwt-claims"] ?? [:]
        details += claims.sorted(by: { $0.key < $1.key }).map {
            "claim \($0.key)=\(BodyPredicate.literal(.string($0.value)))"
        }
        if let agent = row.requestHeaders?.first(where: { $0.name == "user-agent" }), !agent.redacted,
            let value = agent.value
        {
            details.append("User-Agent \"\(value)\"")
        }
        return "\(describe(row)) [\(details.joined(separator: ", "))]"
    }

    static func describe(_ row: RequestTrace) -> String {
        var text = "\(row.method) \(row.path)\(queryText(row.requestQuery ?? [])) → \(row.status)"
        if let rejection = row.rejection {
            text += " (\(rejection.kind.rawValue) \(rejection.code): \(rejection.message))"
        }
        return text
    }
}
