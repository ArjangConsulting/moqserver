import Foundation

/// A JSON value to compare a request body against, written as a Swift literal:
/// `"purchase"`, `3`, `1.5`, `true`, `nil`, `["a", "b"]` or `["qty": 2]`.
public enum MoqJSONValue: Encodable, Equatable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral
{
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MoqJSONValue])
    case object([String: MoqJSONValue])

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(nilLiteral: ()) { self = .null }
    public init(arrayLiteral elements: MoqJSONValue...) { self = .array(elements) }

    public init(dictionaryLiteral elements: (String, MoqJSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// One condition on the JSON request body, evaluated by the server (`POST /_admin/requests/query`).
/// Body expectations need the server to run with `--capture-request-bodies <bytes>`; the client
/// checks once that the server supports them.
///
/// A path is RFC 9535 JSONPath: `$.type`, `$.items[*].qty`, `$..id`, `$.items[?@.sku == 'A1'].qty`.
/// The condition holds when at least one selected node satisfies it; ``all()`` and ``none()`` change
/// that. Comparisons never convert between types, so `"5"` is not `5`.
///
/// ```swift
/// try client.assertRequest(endpoint: "POST /v1/events", times: 1, body: [.equals("$.type", "purchase")])
/// try client.assertRequest(
///     endpoint: "POST /v1/orders", body: [.greaterThan("$.items[*].qty", 0).all(), .absent("$.coupon")])
/// ```
///
/// Credential members (`password`, `refresh_token`, ...) are redacted by the server; compare them
/// with ``fingerprint(_:of:)``. Values are ``MoqJSONValue``s: write literals directly, and wrap
/// variables, e.g. `.equals("$.id", .string(uid))` or `.equals("$.count", .int(Int64(count)))`.
public struct MoqBodyExpectation: Encodable, Equatable, Sendable {
    public enum Quantifier: String, Encodable, Sendable {
        case any
        case all
        case none
    }

    public enum JSONType: String, Encodable, Sendable {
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
    /// How many selected nodes must satisfy the condition; ``all()`` and ``none()`` set it.
    public var quantifier: Quantifier = .any
    var present: Bool?
    var equals: MoqJSONValue?
    var oneOf: [MoqJSONValue]?
    var contains: String?
    var startsWith: String?
    var endsWith: String?
    var matchesRegex: String?
    var greaterThan: MoqJSONValue?
    var atLeast: MoqJSONValue?
    var lessThan: MoqJSONValue?
    var atMost: MoqJSONValue?
    var type: JSONType?
    var length: Int?
    var fingerprintOf: String?
    var ignoreCase: Bool?

    init(path: String) {
        self.path = path
    }

    private static func make(_ path: String, _ configure: (inout MoqBodyExpectation) -> Void) -> Self {
        var expectation = MoqBodyExpectation(path: path)
        configure(&expectation)
        return expectation
    }

    /// The path selects something; a `null` member counts.
    public static func present(_ path: String) -> Self { make(path) { $0.present = true } }
    /// The path selects nothing.
    public static func absent(_ path: String) -> Self { make(path) { $0.present = false } }
    /// A selected node deep-equals `value`; `1` equals `1.0`, object member order does not matter.
    public static func equals(_ path: String, _ value: MoqJSONValue) -> Self { make(path) { $0.equals = value } }
    /// A selected node equals one of `values`.
    public static func oneOf(_ path: String, _ values: [MoqJSONValue]) -> Self { make(path) { $0.oneOf = values } }
    /// A selected node is a string containing `text`.
    public static func contains(_ path: String, _ text: String) -> Self { make(path) { $0.contains = text } }
    public static func startsWith(_ path: String, _ text: String) -> Self { make(path) { $0.startsWith = text } }
    public static func endsWith(_ path: String, _ text: String) -> Self { make(path) { $0.endsWith = text } }
    /// A selected node is a string in which `pattern` is found; use `^...$` for a whole-string match.
    public static func matchesRegex(_ path: String, _ pattern: String) -> Self {
        make(path) { $0.matchesRegex = pattern }
    }
    /// A number greater than a number, or a string after a string (by Unicode scalar, so ISO 8601 dates sort).
    public static func greaterThan(_ path: String, _ value: MoqJSONValue) -> Self {
        make(path) { $0.greaterThan = value }
    }
    public static func atLeast(_ path: String, _ value: MoqJSONValue) -> Self { make(path) { $0.atLeast = value } }
    public static func lessThan(_ path: String, _ value: MoqJSONValue) -> Self { make(path) { $0.lessThan = value } }
    public static func atMost(_ path: String, _ value: MoqJSONValue) -> Self { make(path) { $0.atMost = value } }
    public static func type(_ path: String, _ type: JSONType) -> Self { make(path) { $0.type = type } }
    /// A string with this many Unicode scalars, an array with this many elements, or an object with
    /// this many members.
    public static func length(_ path: String, _ length: Int) -> Self { make(path) { $0.length = length } }
    /// A selected credential carried `credential`. The server compares fingerprints; the value is
    /// never stored.
    public static func fingerprint(_ path: String, of credential: String) -> Self {
        make(path) { $0.fingerprintOf = credential }
    }

    /// Every selected node must satisfy the condition, and at least one must be selected.
    public func all() -> Self { with { $0.quantifier = .all } }
    /// No selected node may satisfy the condition; holds when nothing is selected.
    public func none() -> Self { with { $0.quantifier = Quantifier.none } }
    /// Ignores case in `equals`, `oneOf`, `contains`, `startsWith`, `endsWith` and `matchesRegex`.
    public func ignoringCase() -> Self { with { $0.ignoreCase = true } }

    /// Adds `other`'s operators to this condition, for checks on one node such as "greater than 0
    /// and less than 10". Both must have the same path, and `other` no quantifier of its own.
    public func and(_ other: Self) -> Self {
        precondition(other.path == path, "and(_:) combines conditions on one path: \(path) and \(other.path)")
        precondition(other.quantifier == .any, "Set all() or none() on the combined condition, not on its parts")
        return with { merged in
            merged.present = other.present ?? merged.present
            merged.equals = other.equals ?? merged.equals
            merged.oneOf = other.oneOf ?? merged.oneOf
            merged.contains = other.contains ?? merged.contains
            merged.startsWith = other.startsWith ?? merged.startsWith
            merged.endsWith = other.endsWith ?? merged.endsWith
            merged.matchesRegex = other.matchesRegex ?? merged.matchesRegex
            merged.greaterThan = other.greaterThan ?? merged.greaterThan
            merged.atLeast = other.atLeast ?? merged.atLeast
            merged.lessThan = other.lessThan ?? merged.lessThan
            merged.atMost = other.atMost ?? merged.atMost
            merged.type = other.type ?? merged.type
            merged.length = other.length ?? merged.length
            merged.fingerprintOf = other.fingerprintOf ?? merged.fingerprintOf
            merged.ignoreCase = other.ignoreCase ?? merged.ignoreCase
        }
    }

    private func with(_ change: (inout MoqBodyExpectation) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case path, quantifier, present, equals
        case oneOf = "in"
        case contains, startsWith, endsWith, matchesRegex
        case greaterThan = "gt"
        case atLeast = "gte"
        case lessThan = "lt"
        case atMost = "lte"
        case type, length, fingerprintOf, ignoreCase
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        if quantifier != .any { try container.encode(quantifier, forKey: .quantifier) }
        try container.encodeIfPresent(present, forKey: .present)
        if let equals { try container.encode(equals, forKey: .equals) }
        try container.encodeIfPresent(oneOf, forKey: .oneOf)
        try container.encodeIfPresent(contains, forKey: .contains)
        try container.encodeIfPresent(startsWith, forKey: .startsWith)
        try container.encodeIfPresent(endsWith, forKey: .endsWith)
        try container.encodeIfPresent(matchesRegex, forKey: .matchesRegex)
        try container.encodeIfPresent(greaterThan, forKey: .greaterThan)
        try container.encodeIfPresent(atLeast, forKey: .atLeast)
        try container.encodeIfPresent(lessThan, forKey: .lessThan)
        try container.encodeIfPresent(atMost, forKey: .atMost)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(length, forKey: .length)
        try container.encodeIfPresent(fingerprintOf, forKey: .fingerprintOf)
        try container.encodeIfPresent(ignoreCase, forKey: .ignoreCase)
    }
}
