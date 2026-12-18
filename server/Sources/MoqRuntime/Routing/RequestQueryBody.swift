import Foundation
import MoqCore

/// One condition on the JSON request body: a JSONPath (RFC 9535) that selects nodes, and operators
/// the selected nodes must satisfy. Needs `serve --capture-request-bodies <bytes>`.
///
/// A node satisfies the condition when every operator that is set holds for it. ``quantifier``
/// says how many selected nodes must: `any` (the default), `all` (and at least one is selected) or
/// `none`. A condition with only a path means the path selects something; `present: false` means it
/// selects nothing. Comparisons never convert between types: `"5"` is not `5`.
public struct BodyPredicate: Codable, Sendable, Equatable {
    public enum Quantifier: String, Codable, Sendable {
        case any
        case all
        case none
    }

    public enum ValueType: String, Codable, Sendable {
        case string
        case number
        /// A number with no fractional part, such as `3` or `1.0`.
        case integer
        case boolean
        case null
        case object
        case array
    }

    public var path: String
    public var quantifier: Quantifier?
    public var present: Bool?
    /// Deep equality; `1` equals `1.0`, objects compare without regard to member order.
    public var equals: JSONValue?
    /// The node equals one of these. Sent as `in`.
    public var oneOf: [JSONValue]?
    public var contains: String?
    public var startsWith: String?
    public var endsWith: String?
    /// Found anywhere in the string (unanchored); use `^...$` for a whole-string match.
    public var matchesRegex: String?
    public var gt: JSONValue?
    public var gte: JSONValue?
    public var lt: JSONValue?
    public var lte: JSONValue?
    public var type: ValueType?
    /// Unicode scalars of a string, elements of an array, or members of an object.
    public var length: Int?
    /// A credential the server fingerprints and compares with the node, redacted or not.
    public var fingerprintOf: String?
    /// Makes `equals`, `in`, `contains`, `startsWith`, `endsWith` and `matchesRegex` ignore case.
    public var ignoreCase: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case path, quantifier, present, equals
        case oneOf = "in"
        case contains, startsWith, endsWith, matchesRegex, gt, gte, lt, lte, type, length, fingerprintOf, ignoreCase
    }

    public init(
        path: String, quantifier: Quantifier? = nil, present: Bool? = nil, equals: JSONValue? = nil,
        oneOf: [JSONValue]? = nil, contains: String? = nil, startsWith: String? = nil, endsWith: String? = nil,
        matchesRegex: String? = nil, gt: JSONValue? = nil, gte: JSONValue? = nil, lt: JSONValue? = nil,
        lte: JSONValue? = nil, type: ValueType? = nil, length: Int? = nil, fingerprintOf: String? = nil,
        ignoreCase: Bool? = nil
    ) {
        self.path = path
        self.quantifier = quantifier
        self.present = present
        self.equals = equals
        self.oneOf = oneOf
        self.contains = contains
        self.startsWith = startsWith
        self.endsWith = endsWith
        self.matchesRegex = matchesRegex
        self.gt = gt
        self.gte = gte
        self.lt = lt
        self.lte = lte
        self.type = type
        self.length = length
        self.fingerprintOf = fingerprintOf
        self.ignoreCase = ignoreCase
    }

    /// Decodes a condition. A missing `path` decodes as empty so validation can name the condition;
    /// `"equals": null` decodes as JSON `null`, not as "no equals".
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        quantifier = try container.decodeIfPresent(Quantifier.self, forKey: .quantifier)
        present = try container.decodeIfPresent(Bool.self, forKey: .present)
        equals = container.contains(.equals) ? try container.decode(JSONValue.self, forKey: .equals) : nil
        oneOf = try container.decodeIfPresent([JSONValue].self, forKey: .oneOf)
        contains = try container.decodeIfPresent(String.self, forKey: .contains)
        startsWith = try container.decodeIfPresent(String.self, forKey: .startsWith)
        endsWith = try container.decodeIfPresent(String.self, forKey: .endsWith)
        matchesRegex = try container.decodeIfPresent(String.self, forKey: .matchesRegex)
        gt = try container.decodeIfPresent(JSONValue.self, forKey: .gt)
        gte = try container.decodeIfPresent(JSONValue.self, forKey: .gte)
        lt = try container.decodeIfPresent(JSONValue.self, forKey: .lt)
        lte = try container.decodeIfPresent(JSONValue.self, forKey: .lte)
        type = try container.decodeIfPresent(ValueType.self, forKey: .type)
        length = try container.decodeIfPresent(Int.self, forKey: .length)
        fingerprintOf = try container.decodeIfPresent(String.self, forKey: .fingerprintOf)
        ignoreCase = try container.decodeIfPresent(Bool.self, forKey: .ignoreCase)
    }

    /// This condition with its JSON operands taken from `raw`, the condition as sent, so numbers
    /// keep their exact value instead of the one `Codable` decoded.
    func withExactOperands(from raw: JSONObject) -> BodyPredicate {
        var exact = self
        if let value = raw["equals"] { exact.equals = value }
        if case .array(let values)? = raw["in"] { exact.oneOf = values }
        if let value = raw["gt"] { exact.gt = value }
        if let value = raw["gte"] { exact.gte = value }
        if let value = raw["lt"] { exact.lt = value }
        if let value = raw["lte"] { exact.lte = value }
        return exact
    }

    /// Whether the operators could reveal a credential's value. Comparing with `null` or a boolean and
    /// checking `type` cannot: capture keeps those values, and redacts only strings and numbers.
    var readsSecretValue: Bool {
        func revealing(_ value: JSONValue) -> Bool {
            switch value {
            case .null, .bool: return false
            default: return true
            }
        }
        return equals.map(revealing) == true || oneOf?.contains(where: revealing) == true || contains != nil
            || startsWith != nil || endsWith != nil || matchesRegex != nil || gt != nil || gte != nil || lt != nil
            || lte != nil || length != nil
    }

    /// Operators that read the node's value, as opposed to `present` and `fingerprintOf`.
    var usesValueOperator: Bool {
        equals != nil || oneOf != nil || contains != nil || startsWith != nil || endsWith != nil
            || matchesRegex != nil || gt != nil || gte != nil || lt != nil || lte != nil || type != nil
            || length != nil
    }

    private var usesStringOperator: Bool {
        equals != nil || oneOf != nil || contains != nil || startsWith != nil || endsWith != nil
            || matchesRegex != nil
    }

    /// The names of the operators that are set, in wire spelling.
    private var operatorNames: [String] {
        let pairs: [(String, Bool)] = [
            ("equals", equals != nil), ("in", oneOf != nil), ("contains", contains != nil),
            ("startsWith", startsWith != nil), ("endsWith", endsWith != nil), ("matchesRegex", matchesRegex != nil),
            ("gt", gt != nil), ("gte", gte != nil), ("lt", lt != nil), ("lte", lte != nil), ("type", type != nil),
            ("length", length != nil), ("fingerprintOf", fingerprintOf != nil), ("quantifier", quantifier != nil),
        ]
        return pairs.filter(\.1).map(\.0)
    }

    var label: String {
        if present == false { return "no body \(path)" }
        var parts: [String] = []
        if let equals { parts.append("= \(Self.literal(equals))") }
        if let oneOf { parts.append("in [\(oneOf.map(Self.literal).joined(separator: ", "))]") }
        if let contains { parts.append("contains \(Self.literal(.string(contains)))") }
        if let startsWith { parts.append("starts with \(Self.literal(.string(startsWith)))") }
        if let endsWith { parts.append("ends with \(Self.literal(.string(endsWith)))") }
        if let matchesRegex { parts.append("matches /\(Self.cut(matchesRegex))/") }
        if let gt { parts.append("> \(Self.literal(gt))") }
        if let gte { parts.append(">= \(Self.literal(gte))") }
        if let lt { parts.append("< \(Self.literal(lt))") }
        if let lte { parts.append("<= \(Self.literal(lte))") }
        if let type { parts.append("is \(type.rawValue)") }
        if let length { parts.append("has length \(length)") }
        if fingerprintOf != nil { parts.append("fingerprint of the given credential") }
        if parts.isEmpty { parts.append("present") }
        let quantified: String
        switch quantifier ?? .any {
        case .all: quantified = "all "
        case .none: quantified = "no "
        case .any: quantified = ""
        }
        let text = "body \(quantified)\(path) \(parts.joined(separator: ", "))"
        return ignoreCase == true ? text + " (ignoring case)" : text
    }

    static let echoLimit = 64

    static func cut(_ text: String) -> String {
        guard text.unicodeScalars.count > echoLimit else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(echoLimit))) + "…"
    }

    /// A value as compact JSON, cut to ``echoLimit`` characters; objects and arrays are summarized.
    static func literal(_ value: JSONValue) -> String {
        switch value {
        case .array(let elements): return elements.isEmpty ? "[]" : "an array of \(elements.count) element(s)"
        case .object(let object):
            return object.members.isEmpty ? "{}" : "an object with \(object.members.count) member(s)"
        default: return cut(value.jsonText)
        }
    }

    static let maximumConditions = 16
    static let maximumTextLength = 1024

    /// Refuses a condition that could not be answered, could never match, or would compare a
    /// credential's value.
    func validate(index: Int, credentialNames: CredentialNames) throws {
        let label = "body[\(index)]"
        guard !path.isEmpty else { throw RequestQueryError.missingBodyPath(index: index) }
        guard path.count <= Self.maximumTextLength, (matchesRegex?.count ?? 0) <= Self.maximumTextLength else {
            throw RequestQueryError.invalidBodyOperand(
                index: index,
                detail: "\(label): path and matchesRegex are limited to \(Self.maximumTextLength) characters")
        }
        let compiled: JSONPath
        do {
            compiled = try JSONPath(path)
        } catch let error as JSONPathError {
            if error.kind == .unsupported {
                throw RequestQueryError.unsupportedBodyPath(index: index, detail: error.message)
            }
            throw RequestQueryError.invalidBodyPath(index: index, path: path, detail: error.description)
        }
        if present == false, let other = operatorNames.first {
            throw RequestQueryError.conflictingBodyOperators(
                index: index, detail: "present false cannot be combined with \(other)")
        }
        if ignoreCase == true, !usesStringOperator {
            throw RequestQueryError.conflictingBodyOperators(
                index: index, detail: "ignoreCase needs equals, in, contains, startsWith, endsWith or matchesRegex")
        }
        if let oneOf, oneOf.isEmpty {
            throw RequestQueryError.invalidBodyOperand(index: index, detail: "\(label).in must be a non-empty array")
        }
        for (name, operand) in [("gt", gt), ("gte", gte), ("lt", lt), ("lte", lte)] {
            guard let operand else { continue }
            switch operand {
            case .number, .string: continue
            default:
                throw RequestQueryError.invalidBodyOperand(
                    index: index, detail: "\(label).\(name) must be a number or a string")
            }
        }
        if let length, length < 0 {
            throw RequestQueryError.invalidBodyOperand(index: index, detail: "\(label).length must be 0 or more")
        }
        if let matchesRegex {
            do {
                _ = try NSRegularExpression(pattern: matchesRegex)
            } catch {
                throw RequestQueryError.invalidBodyRegex(
                    index: index, pattern: matchesRegex, detail: error.localizedDescription)
            }
            if let group = RegexBacktrackingCheck.ambiguousRepeatedGroup(in: matchesRegex) {
                throw RequestQueryError.invalidBodyRegex(
                    index: index, pattern: matchesRegex,
                    detail: "\(group) repeats a group that can match the same text in many ways, so the search can "
                        + "take exponential time; give each pass a part the rest of it cannot match, such as a separator, "
                        + "or make the inner quantifier possessive (a++)")
            }
        }
        if readsSecretValue,
            let name = compiled.lastSegmentMemberNames.first(where: credentialNames.isCredentialBodyField)
        {
            throw RequestQueryError.valueOfCredentialMember(index: index, name: name)
        }
        if let name = compiled.comparedMemberNames.first(where: credentialNames.isCredentialBodyField) {
            throw RequestQueryError.filterComparesCredential(index: index, name: name)
        }
    }
}

/// A captured JSON body, ready for path conditions: the parsed (redacted) document and what was
/// redacted in it.
struct BodyDocument {
    /// What a captured body offers to path conditions.
    enum Read {
        case document(BodyDocument)
        /// No JSON document: every condition fails with this reason.
        case fails(String)
        /// The body cannot be checked; `truncated` says whether a larger capture limit would help.
        case undecided(String, truncated: Bool)
    }

    /// Parses a captured body for path conditions, or says why it cannot be used.
    static func read(_ body: CapturedBody?) -> Read {
        guard let body else { return .fails("no body") }
        if body.encoding == .base64 { return .fails("body is binary (\(body.size) bytes)") }
        if let withheld = body.withheld { return .undecided("body not stored: \(withheld)", truncated: false) }
        if body.truncated {
            let total = body.redactedSize ?? body.size
            let note = body.redactedSize == nil ? "" : " after redaction"
            return .undecided(
                "body truncated: \(body.value.utf8.count) of \(total) bytes captured\(note)", truncated: true)
        }
        let contentType = body.contentType.map { " (Content-Type: \($0))" } ?? ""
        if let redactions = body.redactions, redactions.contains(where: { $0.path == nil }) {
            return .fails("body is not JSON\(contentType)")
        }
        do {
            return .document(BodyDocument(value: try JSONValue.parse(body.value), redactions: body.redactions ?? []))
        } catch let error as JSONParseError where error.exceedsLimits {
            return .undecided("body is JSON this server cannot read: \(error.message)", truncated: false)
        } catch {
            return .fails("body is not JSON: \(error)\(contentType)")
        }
    }

    let value: JSONValue
    /// Normalized paths of redacted nodes, as UTF-8 so names compare by Unicode scalars.
    private let redacted: [[UInt8]: String]
    /// Normalized paths of the nodes that contain a redacted node.
    private let containing: Set<[UInt8]>

    init(value: JSONValue, redactions: [BodyRedaction]) {
        self.value = value
        var redacted: [[UInt8]: String] = [:]
        var containing: Set<[UInt8]> = []
        for redaction in redactions {
            guard let path = redaction.path else { continue }
            let bytes = Array(path.utf8)
            redacted[bytes] = redaction.fingerprint
            for end in Self.ancestorEnds(of: bytes) { containing.insert(Array(bytes[..<end])) }
        }
        self.redacted = redacted
        self.containing = containing
    }

    /// Where each ancestor's normalized path ends inside `path`: before every `[` that starts a
    /// segment, skipping brackets inside quoted names.
    static func ancestorEnds(of path: [UInt8]) -> [Int] {
        var ends: [Int] = []
        var inName = false
        var index = 0
        while index < path.count {
            let byte = path[index]
            if inName {
                if byte == UInt8(ascii: "\\") {
                    index += 1
                } else if byte == UInt8(ascii: "'") {
                    inName = false
                }
            } else if byte == UInt8(ascii: "'") {
                inName = true
            } else if byte == UInt8(ascii: "[") {
                ends.append(index)
            }
            index += 1
        }
        return ends
    }

    /// The recorded fingerprint when `node` was redacted, else `nil`.
    func redactionFingerprint(of node: JSONPathNode) -> String? {
        guard !redacted.isEmpty else { return nil }
        return redacted[Array(node.normalizedPath.utf8)]
    }

    func isRedacted(_ node: JSONPathNode) -> Bool { redactionFingerprint(of: node) != nil }

    /// Whether a redacted node is below `node`.
    func containsRedacted(_ node: JSONPathNode) -> Bool {
        !containing.isEmpty && containing.contains(Array(node.normalizedPath.utf8))
    }
}

/// Evaluates the body conditions of one query over many rows, sharing compiled paths, regular
/// expressions and one work budget.
final class BodyConditionEvaluator {
    /// Work all body conditions of one query may spend over every row.
    static let queryWorkLimit = 20_000_000

    enum RowOutcome {
        /// Every condition holds.
        case holds
        /// Labels of the failed conditions, with reasons.
        case fails([String])
        /// The body was cut short or not stored, so the conditions cannot be decided. `truncated` says
        /// whether a larger `--capture-request-bodies` would help.
        case undecided(String, truncated: Bool)
    }

    private struct Compiled {
        let predicate: BodyPredicate
        let path: JSONPath
        let regex: NSRegularExpression?
        let fingerprint: String?
    }

    private let conditions: [Compiled]
    private var remainingWork = BodyConditionEvaluator.queryWorkLimit
    private var remainingRegexTime = BodyConditionEvaluator.regexTimeLimit

    var isEmpty: Bool { conditions.isEmpty }

    init(_ predicates: [BodyPredicate]) throws {
        conditions = try predicates.enumerated().map { index, predicate in
            let path: JSONPath
            do {
                path = try JSONPath(predicate.path)
            } catch {
                throw RequestQueryError.invalidBodyPath(
                    index: index, path: predicate.path, detail: String(describing: error))
            }
            var regex: NSRegularExpression?
            if let pattern = predicate.matchesRegex {
                do {
                    regex = try NSRegularExpression(
                        pattern: pattern, options: predicate.ignoreCase == true ? [.caseInsensitive] : [])
                } catch {
                    throw RequestQueryError.invalidBodyRegex(
                        index: index, pattern: pattern, detail: error.localizedDescription)
                }
            }
            return Compiled(
                predicate: predicate, path: path, regex: regex,
                fingerprint: predicate.fingerprintOf.map(CapturedHeader.fingerprint(of:)))
        }
    }

    /// Evaluates every condition on `row`'s body.
    func outcome(of row: RequestTrace) throws -> RowOutcome {
        let document: BodyDocument
        switch BodyDocument.read(row.requestBody) {
        case .document(let read): document = read
        case .fails(let reason): return .fails(conditions.map { "\($0.predicate.label) (\(reason))" })
        case .undecided(let reason, let truncated): return .undecided(reason, truncated: truncated)
        }
        var failed: [String] = []
        for (index, condition) in conditions.enumerated() {
            if let reason = try failure(of: condition, index: index, in: document) {
                failed.append("\(condition.predicate.label) (\(reason))")
            }
        }
        return failed.isEmpty ? .holds : .fails(failed)
    }

    /// Why `condition` fails on `document`, or `nil` when it holds.
    private func failure(of condition: Compiled, index: Int, in document: BodyDocument) throws -> String? {
        var nodes: [JSONPathNode] = []
        let options = JSONPathEvaluationOptions(
            maximumWork: min(JSONPathEvaluationOptions.defaultMaximumWork, remainingWork),
            isRedacted: { document.isRedacted($0) }, containsRedacted: { document.containsRedacted($0) })
        do {
            remainingWork -= try condition.path.forEachNode(in: document.value, options: options) { node in
                nodes.append(node)
                return true
            }
        } catch let error as JSONPathEvaluationError {
            switch error.kind {
            case .workLimitExceeded, .recursionLimitExceeded:
                throw RequestQueryError.bodyQueryTooExpensive(index: index)
            case .redactedValueCompared:
                throw RequestQueryError.bodyComparesRedactedValue(
                    index: index, path: error.path ?? condition.predicate.path)
            }
        }
        let predicate = condition.predicate
        if predicate.present == false {
            guard let first = nodes.first else { return nil }
            return "found \(describe(first, in: document))"
        }
        var satisfying: [Bool] = []
        for node in nodes { satisfying.append(try holds(condition, for: node, index: index, in: document)) }
        switch predicate.quantifier ?? .any {
        case .any:
            if satisfying.contains(true) { return nil }
            guard !nodes.isEmpty else { return "path selected nothing" }
            if condition.fingerprint != nil, !predicate.usesValueOperator { return "value differs" }
            return "was " + describe(nodes, condition: condition, in: document)
        case .all:
            guard !nodes.isEmpty else { return "path selected nothing" }
            guard let failing = satisfying.firstIndex(of: false) else { return nil }
            let node = nodes[failing]
            return "\(node.readablePath) was \(describe(node, condition: condition, in: document))"
        case .none:
            guard let matching = satisfying.firstIndex(of: true) else { return nil }
            return "matched at \(nodes[matching].readablePath)"
        }
    }

    /// Whether every operator of `condition` holds for `node`.
    private func holds(
        _ condition: Compiled, for node: JSONPathNode, index: Int, in document: BodyDocument
    ) throws
        -> Bool
    {
        let predicate = condition.predicate
        let redactedFingerprint = document.redactionFingerprint(of: node)
        if redactedFingerprint != nil {
            if Self.excludesRedactedScalar(predicate) { return false }
            if predicate.usesValueOperator {
                throw RequestQueryError.bodyComparesRedactedValue(index: index, path: node.readablePath)
            }
        }
        let comparesContainers = (predicate.equals.map { [$0] } ?? []) + (predicate.oneOf ?? [])
        if comparesContainers.contains(where: Self.isContainer), document.containsRedacted(node) {
            throw RequestQueryError.bodyComparesRedactedValue(index: index, path: node.readablePath)
        }
        let value = node.value
        if let expected = condition.fingerprint {
            if let redactedFingerprint {
                guard redactedFingerprint == expected else { return false }
            } else {
                guard Self.fingerprint(of: value) == expected else { return false }
            }
        }
        let ignoreCase = predicate.ignoreCase == true
        if let equals = predicate.equals, !Self.equal(value, equals, ignoreCase: ignoreCase) { return false }
        if let oneOf = predicate.oneOf, !oneOf.contains(where: { Self.equal(value, $0, ignoreCase: ignoreCase) }) {
            return false
        }
        let text: String?
        if case .string(let string) = value { text = string } else { text = nil }
        let options: String.CompareOptions = ignoreCase ? [.literal, .caseInsensitive] : [.literal]
        if let contains = predicate.contains {
            guard let text, contains.isEmpty || text.range(of: contains, options: options) != nil else { return false }
        }
        if let prefix = predicate.startsWith {
            guard let text, prefix.isEmpty || text.range(of: prefix, options: options.union(.anchored)) != nil else {
                return false
            }
        }
        if let suffix = predicate.endsWith {
            guard let text,
                suffix.isEmpty || text.range(of: suffix, options: options.union([.anchored, .backwards])) != nil
            else { return false }
        }
        if let regex = condition.regex {
            guard let text, try matches(regex, text, index: index) else { return false }
        }
        let orderings: [(JSONValue?, Set<ComparisonResult>)] = [
            (predicate.gt, [.orderedDescending]), (predicate.gte, [.orderedDescending, .orderedSame]),
            (predicate.lt, [.orderedAscending]), (predicate.lte, [.orderedAscending, .orderedSame]),
        ]
        for (operand, allowed) in orderings {
            guard let operand else { continue }
            guard let order = JSONValue.order(value, operand), allowed.contains(order) else { return false }
        }
        if let type = predicate.type, !Self.hasType(value, type) { return false }
        if let length = predicate.length, Self.length(of: value) != length { return false }
        return true
    }

    /// Seconds all `matchesRegex` searches of one query may take. A pattern such as `^(a+)+$` takes
    /// time exponential in the subject's length, so each search is stopped once this is spent.
    static let regexTimeLimit: TimeInterval = 1

    /// Whether `regex` is found in `text`, within what is left of ``regexTimeLimit``.
    private func matches(_ regex: NSRegularExpression, _ text: String, index: Int) throws -> Bool {
        let start = Date()
        let deadline = start.addingTimeInterval(max(0, remainingRegexTime))
        var found = false
        var timedOut = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) {
            result, _, stop in
            if result != nil {
                found = true
                stop.pointee = true
            } else if Date() > deadline {
                timedOut = true
                stop.pointee = true
            }
        }
        remainingRegexTime -= Date().timeIntervalSince(start)
        if timedOut || remainingRegexTime < 0 {
            throw RequestQueryError.bodyRegexTooSlow(index: index, pattern: regex.pattern)
        }
        return found
    }

    private static func equal(_ value: JSONValue, _ expected: JSONValue, ignoreCase: Bool) -> Bool {
        if ignoreCase, case .string(let left) = value, case .string(let right) = expected {
            return left.compare(right, options: [.literal, .caseInsensitive]) == .orderedSame
        }
        return value == expected
    }

    /// Whether an operator already rules out a redacted node without its value: redaction replaces only
    /// strings and numbers, so `equals` or `in` with only `null`, booleans, objects or arrays, and
    /// `type` other than `string`, `number` or `integer`, cannot hold for it.
    private static func excludesRedactedScalar(_ predicate: BodyPredicate) -> Bool {
        func scalarCandidate(_ value: JSONValue) -> Bool {
            switch value {
            case .string, .number: return true
            default: return false
            }
        }
        if let equals = predicate.equals, !scalarCandidate(equals) { return true }
        if let oneOf = predicate.oneOf, !oneOf.contains(where: scalarCandidate) { return true }
        if let type = predicate.type, ![.string, .number, .integer].contains(type) { return true }
        return false
    }

    private static func isContainer(_ value: JSONValue) -> Bool {
        switch value {
        case .array, .object: return true
        default: return false
        }
    }

    /// A string's fingerprint, or a number's by its JSON spelling, as capture records them.
    private static func fingerprint(of value: JSONValue) -> String? {
        switch value {
        case .string, .number: return CapturedBody.fingerprint(of: value)
        default: return nil
        }
    }

    private static func hasType(_ value: JSONValue, _ type: BodyPredicate.ValueType) -> Bool {
        switch (type, value) {
        case (.string, .string), (.number, .number), (.boolean, .bool), (.null, .null), (.object, .object),
            (.array, .array):
            return true
        case (.integer, .number(let number)): return number.isInteger
        default: return false
        }
    }

    private static func length(of value: JSONValue) -> Int? {
        switch value {
        case .string(let text): return text.unicodeScalars.count
        case .array(let elements): return elements.count
        case .object(let object): return object.members.count
        default: return nil
        }
    }

    /// A node's value for a near-miss reason: bounded, and `<redacted>` for a redacted credential.
    private func describe(_ node: JSONPathNode, in document: BodyDocument) -> String {
        document.isRedacted(node) ? "<redacted>" : BodyPredicate.literal(node.value)
    }

    /// Like ``describe(_:in:)``, adding the node's type when the condition expects another one, so
    /// `"5"` against `5` reads `"5", a string`.
    private func describe(_ node: JSONPathNode, condition: Compiled, in document: BodyDocument) -> String {
        let text = describe(node, in: document)
        guard !document.isRedacted(node), let expected = expectedTypeName(condition.predicate),
            expected != node.value.typeName
        else { return text }
        switch node.value {
        case .string, .number: return "\(text), a \(node.value.typeName)"
        default: return text
        }
    }

    private func describe(_ nodes: [JSONPathNode], condition: Compiled, in document: BodyDocument) -> String {
        if nodes.count == 1 { return describe(nodes[0], condition: condition, in: document) }
        let shown = nodes.prefix(3).map { "\(describe($0, condition: condition, in: document)) at \($0.readablePath)" }
        let more = nodes.count > 3 ? ", and \(nodes.count - 3) more" : ""
        return shown.joined(separator: "; ") + more
    }

    private func expectedTypeName(_ predicate: BodyPredicate) -> String? {
        if let operand = predicate.equals ?? predicate.gt ?? predicate.gte ?? predicate.lt ?? predicate.lte {
            return operand.typeName
        }
        if predicate.contains != nil || predicate.startsWith != nil || predicate.endsWith != nil
            || predicate.matchesRegex != nil || predicate.fingerprintOf != nil
        {
            return "string"
        }
        return nil
    }
}
