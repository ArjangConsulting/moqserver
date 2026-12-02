import Foundation
import MoqCore

/// A check across the matched rows of a request query: `distinct` (no two rows share a value) or
/// `increasing` (each value greater than the one before).
enum RowComparisonCheck: String, Sendable {
    case distinct
    case increasing
}

/// One key a row comparison reads from every matched row, written `source:name`, e.g.
/// `header:Authorization`, `query:page`, `claim:jti` or `body:$.user.id`.
struct RowKey: Sendable {
    enum Source: Sendable {
        /// A lowercased, trimmed header name.
        case header(String)
        case query(String)
        case claim(String)
        case body(JSONPath)
    }

    static let maximumLength = 1024

    let source: Source
    /// The normalized key, used as its label: header names lowercased.
    let label: String

    /// The label as UTF-8, so keys compare by Unicode scalars, not canonical equivalence.
    var id: [UInt8] { Array(label.utf8) }

    /// Parses `text`, the key at `index` of `check`'s list. Throws with the message the design gives.
    static func parse(_ text: String, check: RowComparisonCheck, index: Int) throws -> RowKey {
        let position = "\(check.rawValue)[\(index)]"
        guard text.count <= maximumLength else {
            throw RequestQueryError.invalidComparison("\(position): a key is limited to \(maximumLength) characters")
        }
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let notAKey = RequestQueryError.invalidComparison(
            "\(position): '\(text)' is not a key; use header:<name>, query:<name>, claim:<name> or body:<path>")
        guard parts.count == 2, !parts[1].isEmpty else { throw notAKey }
        let name = String(parts[1])
        switch parts[0] {
        case "header":
            let header = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !header.isEmpty else { throw notAKey }
            guard header != "cookie" else {
                throw RequestQueryError.invalidComparison(
                    "\(position): the cookie header keeps only cookie names, so it cannot be compared")
            }
            return RowKey(source: .header(header), label: "header:\(header)")
        case "query":
            return RowKey(source: .query(name), label: "query:\(name)")
        case "claim":
            return RowKey(source: .claim(name), label: "claim:\(name)")
        case "body":
            let path: JSONPath
            do {
                path = try JSONPath(name)
            } catch {
                throw RequestQueryError.invalidComparison("\(position): body path '\(name)': \(error)")
            }
            guard path.isSingular else {
                throw RequestQueryError.invalidComparison(
                    "\(position): body path '\(name)' can select several values; use names and indexes only")
            }
            return RowKey(source: .body(path), label: "body:\(name)")
        default:
            throw notAKey
        }
    }

    /// Whether the key names a credential, whose value keeps only a fingerprint.
    func isCredential(_ names: CredentialNames) -> Bool {
        switch source {
        case .header(let name): return names.isCredentialHeader(name)
        case .query(let name): return names.isCredentialQueryParameter(name)
        case .claim: return false
        case .body(let path): return path.literalMemberNames.contains(where: names.isCredentialBodyField)
        }
    }
}

/// The value a key yields on one row.
enum RowValue: Sendable {
    /// A stored header, query parameter or claim value, with the fingerprint capture would have
    /// recorded for it.
    case text(String, fingerprint: String)
    /// A body scalar.
    case json(JSONValue)
    /// A redacted value's recorded fingerprint.
    case fingerprint(String)

    /// The fingerprint form, used when two rows hold the same key in different forms (credential
    /// names can change on reload).
    var fingerprintForm: String {
        switch self {
        case .text(_, let fingerprint): return fingerprint
        case .json(let value): return CapturedBody.fingerprint(of: value)
        case .fingerprint(let fingerprint): return fingerprint
        }
    }

    var isFingerprint: Bool {
        if case .fingerprint = self { return true }
        return false
    }

    /// A key that is equal for equal values of the same form: text as itself, a JSON value in one
    /// spelling per value (`1` and `1.0` alike), a fingerprint as itself.
    var groupingKey: String {
        switch self {
        case .text(let text, _): return "t" + text
        case .json(let value): return "j" + Self.canonical(value)
        case .fingerprint(let fingerprint): return "f" + fingerprint
        }
    }

    private static func canonical(_ value: JSONValue) -> String {
        if case .number(let number) = value { return number.canonicalText }
        return value.jsonText
    }

    /// The value as reasons echo it: a fingerprint as such, anything else cut to 64 characters.
    var echo: String {
        switch self {
        case .text(let text, _): return BodyPredicate.literal(.string(text))
        case .json(let value): return BodyPredicate.literal(value)
        case .fingerprint(let fingerprint): return "fingerprint \(fingerprint)"
        }
    }
}

/// A key that did not hold over the matched rows.
public struct RequestQueryFailedComparison: Codable, Sendable, Equatable {
    /// `distinct` or `increasing`.
    public let check: String
    /// The normalized key, e.g. `header:authorization`.
    public let key: String
    /// Why, naming rows by their position in `matched`, e.g. `#1 GET /v1/me → 401 and #2 GET /v1/me
    /// → 200 sent the same value (fingerprint 9f86d081884c7d65)`.
    public let reason: String
    /// Ids of the rows concerned, at most 10.
    public let requests: [String]
}

/// The `distinct` and `increasing` checks of one query, parsed and validated.
struct RowComparisons {
    static let maximumKeys = 8
    static let reportedRows = 10

    let distinct: [RowKey]
    let increasing: [RowKey]

    var isEmpty: Bool { distinct.isEmpty && increasing.isEmpty }

    /// The first check in use, for messages that name one.
    var firstCheck: RowComparisonCheck? {
        if !distinct.isEmpty { return .distinct }
        return increasing.isEmpty ? nil : .increasing
    }

    /// Parses both lists.
    init(distinct: [String]?, increasing: [String]?) throws {
        self.distinct = try Self.parse(distinct, check: .distinct)
        self.increasing = try Self.parse(increasing, check: .increasing)
    }

    /// Refuses `increasing` keys that are credentials by name: their values keep only a fingerprint.
    func refuseUnorderedKeys(_ credentialNames: CredentialNames) throws {
        for (index, key) in increasing.enumerated() where key.isCredential(credentialNames) {
            throw RequestQueryError.invalidComparison(
                "increasing[\(index)]: \(key.label) is a credential and keeps only a fingerprint, which has no order")
        }
    }

    private static func parse(_ texts: [String]?, check: RowComparisonCheck) throws -> [RowKey] {
        guard let texts else { return [] }
        guard !texts.isEmpty else {
            throw RequestQueryError.invalidComparison(
                "\(check.rawValue) must be a non-empty array of keys such as \"header:Authorization\"")
        }
        guard texts.count <= maximumKeys else {
            throw RequestQueryError.invalidComparison("\(check.rawValue) takes at most \(maximumKeys) keys")
        }
        var keys: [RowKey] = []
        for (index, text) in texts.enumerated() {
            let key = try RowKey.parse(text, check: check, index: index)
            if let earlier = keys.firstIndex(where: { $0.id == key.id }) {
                throw RequestQueryError.invalidComparison(
                    "\(check.rawValue)[\(index)] repeats \(check.rawValue)[\(earlier)]")
            }
            keys.append(key)
        }
        return keys
    }

    var needsHeaders: Bool { allKeys.contains { if case .header = $0.source { return true } else { return false } } }
    var needsQuery: Bool { allKeys.contains { if case .query = $0.source { return true } else { return false } } }
    var needsBodies: Bool { allKeys.contains { if case .body = $0.source { return true } else { return false } } }

    private var allKeys: [RowKey] { distinct + increasing }

    /// The labels for the verdict, e.g. `distinct header:authorization`.
    var labels: [String] {
        distinct.map { "distinct \($0.label)" } + increasing.map { "increasing \($0.label)" }
    }

    /// Every key that does not hold over `matched`, in list order. A value under a key that is now a
    /// credential is compared and echoed only as a fingerprint.
    func failures(
        over matched: [RequestTrace], credentialNames: CredentialNames
    ) throws
        -> [RequestQueryFailedComparison]
    {
        guard !isEmpty else { return [] }
        let credentialKeys = Set(allKeys.filter { $0.isCredential(credentialNames) }.map(\.id))
        let values: [[[UInt8]: Result<RowValue, Unavailable>]] = try matched.map { row in
            var found = try rowValues(row)
            for label in credentialKeys {
                if case .success(let value)? = found[label], !value.isFingerprint {
                    found[label] = .success(.fingerprint(value.fingerprintForm))
                }
            }
            return found
        }
        var failed: [RequestQueryFailedComparison] = []
        for key in distinct {
            if let failure = check(.distinct, key, values: values.map { $0[key.id] }, rows: matched) {
                failed.append(failure)
            }
        }
        for key in increasing {
            if let failure = check(.increasing, key, values: values.map { $0[key.id] }, rows: matched) {
                failed.append(failure)
            }
        }
        return failed
    }

    /// The value, or why there is none, of every key on `row`. The body is parsed once per row and
    /// only its scalars are kept.
    private func rowValues(_ row: RequestTrace) throws -> [[UInt8]: Result<RowValue, Unavailable>] {
        var values: [[UInt8]: Result<RowValue, Unavailable>] = [:]
        var body: BodyDocument.Read?
        for key in allKeys where values[key.id] == nil {
            switch key.source {
            case .header(let name): values[key.id] = Self.headerValue(name, row)
            case .query(let name): values[key.id] = Self.queryValue(name, row)
            case .claim(let name): values[key.id] = Self.claimValue(name, row)
            case .body(let path):
                if body == nil { body = BodyDocument.read(row.requestBody) }
                values[key.id] = try Self.bodyValue(path, key: key, body ?? .fails("no body"))
            }
        }
        return values
    }

    /// Why a row has no comparable value for a key.
    struct Unavailable: Error {
        let reason: String
    }

    private static func headerValue(_ name: String, _ row: RequestTrace) -> Result<RowValue, Unavailable> {
        let sent = (row.requestHeaders ?? []).filter { $0.name == name }
        guard let header = sent.first else { return .failure(Unavailable(reason: "sent no \(name) header")) }
        guard sent.count == 1 else {
            return .failure(Unavailable(reason: "sent the \(name) header \(sent.count) times"))
        }
        if header.redacted {
            guard let fingerprint = header.fingerprint else {
                return .failure(Unavailable(reason: "cannot be compared: the \(name) header keeps no fingerprint"))
            }
            return .success(.fingerprint(fingerprint))
        }
        guard !header.truncated, let value = header.value else {
            return .failure(Unavailable(reason: "cannot be compared: the \(name) header was cut at 256 characters"))
        }
        let credential = CapturedHeader.schemeAndCredential(name: name, value: value).credential
        return .success(.text(credential, fingerprint: CapturedHeader.fingerprint(of: credential)))
    }

    private static func queryValue(_ name: String, _ row: RequestTrace) -> Result<RowValue, Unavailable> {
        let sent = (row.requestQuery ?? []).filter { $0.name == name }
        guard let parameter = sent.first else {
            return .failure(Unavailable(reason: "sent no query parameter \(name)"))
        }
        guard sent.count == 1 else {
            return .failure(Unavailable(reason: "sent query parameter \(name) \(sent.count) times"))
        }
        if parameter.redacted {
            guard let fingerprint = parameter.fingerprint else {
                return .failure(Unavailable(reason: "cannot be compared: query parameter \(name) keeps no fingerprint"))
            }
            return .success(.fingerprint(fingerprint))
        }
        guard !parameter.truncated, let value = parameter.value else {
            return .failure(
                Unavailable(reason: "cannot be compared: query parameter \(name) was cut at 256 characters"))
        }
        return .success(.text(value, fingerprint: CapturedHeader.fingerprint(of: value)))
    }

    private static func claimValue(_ name: String, _ row: RequestTrace) -> Result<RowValue, Unavailable> {
        guard let value = row.addons?["jwt-claims"]?[name] else {
            return .failure(
                Unavailable(
                    reason:
                        "recorded no \(name) claim: enable the jwt-claims add-on and list \(name) under trace_claims"))
        }
        return .success(.text(value, fingerprint: CapturedHeader.fingerprint(of: value)))
    }

    private static func bodyValue(
        _ path: JSONPath, key: RowKey, _ read: BodyDocument.Read
    ) throws -> Result<RowValue, Unavailable> {
        let document: BodyDocument
        switch read {
        case .document(let parsed): document = parsed
        case .fails(let reason), .undecided(let reason, _):
            return .failure(Unavailable(reason: "cannot be compared: \(reason)"))
        }
        var selected: JSONPathNode?
        do {
            try path.forEachNode(in: document.value) { node in
                selected = node
                return false
            }
        } catch {
            throw RequestQueryError.invalidComparison(
                "\(key.label): body path '\(path.text)' needs more work than the server allows on the recorded bodies")
        }
        guard let node = selected else { return .failure(Unavailable(reason: "body selected nothing at \(path.text)")) }
        if let fingerprint = document.redactionFingerprint(of: node) { return .success(.fingerprint(fingerprint)) }
        switch node.value {
        case .object: return .failure(Unavailable(reason: "\(path.text) is an object"))
        case .array: return .failure(Unavailable(reason: "\(path.text) is an array"))
        default: return .success(.json(node.value))
        }
    }

    // MARK: - Checks

    private func check(
        _ check: RowComparisonCheck, _ key: RowKey, values: [Result<RowValue, Unavailable>?], rows: [RequestTrace]
    ) -> RequestQueryFailedComparison? {
        func failure(_ reason: String, _ indexes: [Int]) -> RequestQueryFailedComparison {
            RequestQueryFailedComparison(
                check: check.rawValue, key: key.label, reason: reason,
                requests: indexes.prefix(Self.reportedRows).map { rows[$0].id })
        }
        var present: [RowValue] = []
        var missing: [(Int, String)] = []
        for (index, value) in values.enumerated() {
            switch value {
            case .success(let found)?: present.append(found)
            case .failure(let unavailable)?: missing.append((index, unavailable.reason))
            case nil: missing.append((index, "has no value"))
            }
        }
        if let (index, reason) = missing.first {
            let more = missing.count > 1 ? ", and \(missing.count - 1) more request(s) have no value" : ""
            return failure("\(Self.row(index, rows)) \(reason)\(more)", missing.map(\.0))
        }
        switch check {
        case .distinct: return distinctFailure(present, rows: rows, failure: failure)
        case .increasing: return increasingFailure(present, key: key, rows: rows, failure: failure)
        }
    }

    private func distinctFailure(
        _ values: [RowValue], rows: [RequestTrace], failure: (String, [Int]) -> RequestQueryFailedComparison
    ) -> RequestQueryFailedComparison? {
        let byFingerprint = values.contains(where: \.isFingerprint)
        var groups: [[UInt8]: [Int]] = [:]
        var order: [[UInt8]] = []
        for (index, value) in values.enumerated() {
            let key = Array((byFingerprint ? value.fingerprintForm : value.groupingKey).utf8)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(index)
        }
        let repeated = order.compactMap { groups[$0] }.filter { $0.count > 1 }
        guard let first = repeated.first else { return nil }
        let names = first.prefix(Self.reportedRows).map { Self.row($0, rows) }
        var listed = names.count == 2 ? names.joined(separator: " and ") : names.joined(separator: ", ")
        if first.count > names.count { listed += " and \(first.count - names.count) more" }
        let echo = byFingerprint ? "fingerprint \(values[first[0]].fingerprintForm)" : values[first[0]].echo
        let more = repeated.count > 1 ? "; \(repeated.count - 1) other value(s) repeat too" : ""
        return failure("\(listed) sent the same value (\(echo))\(more)", first)
    }

    private func increasingFailure(
        _ values: [RowValue], key: RowKey, rows: [RequestTrace],
        failure: (String, [Int]) -> RequestQueryFailedComparison
    ) -> RequestQueryFailedComparison? {
        var ordered: [JSONValue] = []
        for (index, value) in values.enumerated() {
            switch value {
            case .fingerprint:
                return failure("\(Self.row(index, rows)) holds a redacted value, which has no order", [index])
            case .text(let text, _):
                guard case .number(let number)? = try? JSONValue.parse(text), Self.isExactNumber(text) else {
                    return failure(
                        "\(Self.row(index, rows)) sent \(value.echo), which is not a number", [index])
                }
                ordered.append(.number(number))
            case .json(let json):
                switch json {
                case .number, .string: ordered.append(json)
                case .null:
                    return failure("\(Self.row(index, rows)) sent null, which has no order", [index])
                default:
                    return failure(
                        "\(Self.row(index, rows)) sent \(value.echo), a \(json.typeName), which has no order", [index])
                }
            }
        }
        let numbers = ordered.allSatisfy { if case .number = $0 { return true } else { return false } }
        let strings = ordered.allSatisfy { if case .string = $0 { return true } else { return false } }
        guard numbers || strings else {
            let firstNumber = ordered.firstIndex { if case .number = $0 { return true } else { return false } } ?? 0
            let firstString = ordered.firstIndex { if case .string = $0 { return true } else { return false } } ?? 0
            let pair = [firstNumber, firstString].sorted()
            return failure(
                "values mix numbers and strings: \(Self.row(firstNumber, rows)) sent a number, \(Self.row(firstString, rows)) a string",
                pair)
        }
        for index in ordered.indices.dropFirst()
        where JSONValue.order(ordered[index - 1], ordered[index]) != .orderedAscending {
            return failure(
                "\(Self.row(index - 1, rows)) sent \(values[index - 1].echo) and \(Self.row(index, rows)) sent \(values[index].echo), which is not greater",
                [index - 1, index])
        }
        return nil
    }

    /// Whether `text` is exactly one JSON number, with nothing around it.
    private static func isExactNumber(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, let last = text.unicodeScalars.last else { return false }
        return (first == "-" || ("0"..."9").contains(first)) && ("0"..."9").contains(last)
    }

    /// `#2 GET /v1/me → 200`: a row by its position in `matched`.
    private static func row(_ index: Int, _ rows: [RequestTrace]) -> String {
        "#\(index + 1) \(rows[index].method) \(rows[index].path) → \(rows[index].status)"
    }
}
