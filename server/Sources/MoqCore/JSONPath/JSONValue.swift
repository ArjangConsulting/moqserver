import Foundation

/// A JSON value as RFC 8259 defines it, with object members kept in document order.
///
/// Equality is JSONPath equality (RFC 9535 section 2.3.5.2.2): numbers are equal when they are
/// mathematically equal (`1` equals `1.0` and `1e0`, compared exactly at any size), strings when
/// they have the same Unicode scalars, arrays when they have equal elements in the same order, and
/// objects when they have the same member names with equal values in any order.
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    /// Parses `text` as one JSON document (any top-level value). See ``parse(_:)-(Data)``.
    public static func parse(_ text: String) throws -> JSONValue {
        var parser = JSONTextParser(bytes: Array(text.utf8))
        return try parser.parseDocument()
    }

    /// Parses UTF-8 `data` as one JSON document (any top-level value), refusing anything RFC 8259
    /// does not allow. A leading byte order mark is skipped. A `\u` escape of an unpaired surrogate
    /// becomes U+FFFD, since a Swift string cannot hold one. A member name that appears twice keeps
    /// its first position and its last value. Nesting deeper than ``maximumDepth`` is refused.
    public static func parse(_ data: Data) throws -> JSONValue {
        var parser = JSONTextParser(bytes: Array(data))
        return try parser.parseDocument()
    }

    /// Parses `data` as ``parse(_:)-(Data)`` does and reports whether a member name appeared twice in
    /// an object, so a caller can tell that the value is not everything the text held.
    public static func parseReportingDuplicates(_ data: Data) throws -> (value: JSONValue, hadDuplicateNames: Bool) {
        var parser = JSONTextParser(bytes: Array(data))
        let value = try parser.parseDocument()
        return (value, parser.sawDuplicateName)
    }

    /// The deepest nesting of arrays and objects ``parse(_:)-(Data)`` accepts. Parsing, evaluation
    /// and equality recurse once per level, so the limit keeps a hostile body within a 512 KB thread
    /// stack, the smallest a request handler runs on.
    public static let maximumDepth = JSONTextParser.maximumDepth

    /// The type name JSONPath conditions use: `null`, `boolean`, `number`, `string`, `array` or `object`.
    public var typeName: String {
        switch self {
        case .null: return "null"
        case .bool: return "boolean"
        case .number: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    /// Compact JSON text. Numbers keep the spelling they were parsed with; object members keep
    /// their order.
    public var jsonText: String {
        var output = ""
        write(to: &output)
        return output
    }

    private func write(to output: inout String) {
        switch self {
        case .null: output += "null"
        case .bool(let value): output += value ? "true" : "false"
        case .number(let number): output += number.text
        case .string(let value): JSONValue.writeQuoted(value, to: &output)
        case .array(let elements):
            output += "["
            for (index, element) in elements.enumerated() {
                if index > 0 { output += "," }
                element.write(to: &output)
            }
            output += "]"
        case .object(let object):
            output += "{"
            for (index, member) in object.members.enumerated() {
                if index > 0 { output += "," }
                JSONValue.writeQuoted(member.name, to: &output)
                output += ":"
                member.value.write(to: &output)
            }
            output += "}"
        }
    }

    /// Writes `value` as a JSON string literal, escaping `"`, `\` and control characters.
    static func writeQuoted(_ value: String, to output: inout String) {
        output += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }

    /// Orders two numbers by value, or two strings by Unicode scalar value (which sorts ISO 8601
    /// dates correctly). `nil` for any other pair, which RFC 9535 says never compares as less.
    public static func order(_ lhs: JSONValue, _ rhs: JSONValue) -> ComparisonResult? {
        switch (lhs, rhs) {
        case (.number(let left), .number(let right)): return JSONNumber.compare(left, right)
        case (.string(let left), .string(let right)): return scalarOrder(left, right)
        default: return nil
        }
    }

    /// Orders strings by Unicode scalar value, as RFC 9535 requires; Swift's own `<` uses
    /// canonical equivalence instead.
    static func scalarOrder(_ left: String, _ right: String) -> ComparisonResult {
        var leftScalars = left.unicodeScalars.makeIterator()
        var rightScalars = right.unicodeScalars.makeIterator()
        while true {
            switch (leftScalars.next(), rightScalars.next()) {
            case (nil, nil): return .orderedSame
            case (nil, _): return .orderedAscending
            case (_, nil): return .orderedDescending
            case (let leftScalar?, let rightScalar?):
                if leftScalar.value != rightScalar.value {
                    return leftScalar.value < rightScalar.value ? .orderedAscending : .orderedDescending
                }
            }
        }
    }

    /// Work units a comparison of two scalars costs beyond the first: one per 32 bytes of the longer
    /// string, or of both numbers' spellings.
    static func comparisonCost(_ lhs: JSONValue, _ rhs: JSONValue) -> Int {
        switch (lhs, rhs) {
        case (.string(let left), .string(let right)): return min(left.utf8.count, right.utf8.count) / 32
        case (.number(let left), .number(let right)): return (left.text.utf8.count + right.text.utf8.count) / 32
        default: return 0
        }
    }

    /// Compares by JSONPath equality, spending one unit of `budget` per value visited. `nil` when
    /// the budget ran out before the answer was known.
    func isEqual(to other: JSONValue, budget: inout Int) -> Bool? {
        budget -= 1
        guard budget >= 0 else { return nil }
        switch (self, other) {
        case (.null, .null): return true
        case (.bool(let left), .bool(let right)): return left == right
        case (.number(let left), .number(let right)):
            budget -= JSONValue.comparisonCost(self, other)
            guard budget >= 0 else { return nil }
            return left == right
        case (.string(let left), .string(let right)):
            guard left.utf8.count == right.utf8.count else { return false }
            budget -= JSONValue.comparisonCost(self, other)
            guard budget >= 0 else { return nil }
            return left.utf8.elementsEqual(right.utf8)
        case (.array(let left), .array(let right)):
            guard left.count == right.count else { return false }
            for (leftElement, rightElement) in zip(left, right) {
                guard let equal = leftElement.isEqual(to: rightElement, budget: &budget) else { return nil }
                if !equal { return false }
            }
            return true
        case (.object(let left), .object(let right)): return left.isEqual(to: right, budget: &budget)
        default: return false
        }
    }

    /// A copy with every node `shouldRedact` picks replaced by `replacement`, and the nodes that
    /// were replaced, with their original values, in document order. Nodes are offered parents
    /// first; nothing below a replaced node is offered.
    public func redacting(
        with replacement: JSONValue, where shouldRedact: (JSONPathNode) -> Bool
    ) -> (value: JSONValue, redacted: [JSONPathNode]) {
        var redacted: [JSONPathNode] = []
        let value = JSONValue.redact(
            JSONPathNode(value: self, tail: nil), replacement: replacement, shouldRedact: shouldRedact,
            redacted: &redacted)
        return (value, redacted)
    }

    private static func redact(
        _ node: JSONPathNode, replacement: JSONValue, shouldRedact: (JSONPathNode) -> Bool,
        redacted: inout [JSONPathNode]
    ) -> JSONValue {
        if shouldRedact(node) {
            redacted.append(node)
            return replacement
        }
        switch node.value {
        case .array(let elements):
            return .array(
                elements.enumerated().map { index, element in
                    redact(
                        node.child(element, .index(index)), replacement: replacement, shouldRedact: shouldRedact,
                        redacted: &redacted)
                })
        case .object(let object):
            return .object(
                JSONObject(
                    uniqueMembers: object.members.map { member in
                        JSONObject.Member(
                            name: member.name,
                            value: redact(
                                node.child(member.value, .member(member.name)), replacement: replacement,
                                shouldRedact: shouldRedact, redacted: &redacted))
                    }))
        default:
            return node.value
        }
    }
}

extension JSONValue: Equatable {
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        var budget = Int.max
        return lhs.isEqual(to: rhs, budget: &budget) ?? false
    }
}

extension JSONValue: Codable {
    /// The deepest nesting ``init(from:)`` and ``encode(to:)`` accept, counted from the top of the
    /// coded document, so an admin request cannot exhaust the stack through `Codable` recursion.
    public static let maximumCodingDepth = 32

    /// Decodes an operand from a request. Object members come back sorted by name, since a keyed
    /// container does not report document order; equality ignores member order anyway. Numbers
    /// keep their exact value up to `Decimal` precision (38 digits).
    public init(from decoder: Decoder) throws {
        guard decoder.codingPath.count < Self.maximumCodingDepth else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "JSON nested deeper than \(Self.maximumCodingDepth) levels"))
        }
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(JSONNumber(value))
        } else if let value = try? container.decode(Decimal.self), let number = JSONNumber(value) {
            self = .number(number)
        } else if let value = try? container.decode(Double.self), let number = JSONNumber(value) {
            self = .number(number)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(
                JSONObject(
                    members: value.sorted { JSONValue.scalarOrder($0.key, $1.key) == .orderedAscending }.map {
                        JSONObject.Member(name: $0.key, value: $0.value)
                    }))
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        guard encoder.codingPath.count < Self.maximumCodingDepth else {
            throw EncodingError.invalidValue(
                self,
                EncodingError.Context(
                    codingPath: encoder.codingPath,
                    debugDescription: "JSON nested deeper than \(Self.maximumCodingDepth) levels"))
        }
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let number):
            if let integer = number.integerValue {
                try container.encode(integer)
            } else if let decimal = Decimal(string: number.text, locale: Locale(identifier: "en_US_POSIX")),
                !decimal.isNaN
            {
                try container.encode(decimal)
            } else if number.doubleValue.isFinite {
                try container.encode(number.doubleValue)
            } else {
                throw EncodingError.invalidValue(
                    self,
                    EncodingError.Context(
                        codingPath: encoder.codingPath, debugDescription: "\(number.text) is out of range"))
            }
        case .string(let value): try container.encode(value)
        case .array(let elements): try container.encode(elements)
        case .object(let object):
            try container.encode(Dictionary(object.members.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 }))
        }
    }
}

/// A JSON number, kept as the text it was written with, so it compares exactly at any size and a
/// document written back out spells its numbers the same way.
public struct JSONNumber: Sendable, CustomStringConvertible {
    /// The JSON spelling, e.g. `42`, `1.50` or `1e3`.
    public let text: String

    public init(_ value: Int64) {
        text = String(value)
    }

    /// `nil` for NaN and infinities, which JSON cannot spell.
    public init?(_ value: Double) {
        guard value.isFinite else { return nil }
        if value.rounded(.towardZero) == value, abs(value) < 1e15 {
            text = String(Int64(value))
        } else {
            text = "\(value)"
        }
    }

    /// `nil` for NaN, which JSON cannot spell.
    public init?(_ value: Decimal) {
        guard !value.isNaN else { return nil }
        self.init(validatedText: value.description)
    }

    /// The longest number spelling accepted. Comparing numbers costs time in proportion to their
    /// length, and no real document needs more.
    public static let maximumLength = 1024

    /// A number whose `text` has RFC 8259 number syntax. `nil` when it is longer than
    /// ``maximumLength`` or its exponent is beyond a billion, which no real document needs.
    init?(validatedText text: String) {
        self.text = text
        guard text.utf8.count <= Self.maximumLength, decomposed != nil else { return nil }
    }

    public var description: String { text }

    /// Whether the number has no fractional part, e.g. `3`, `-0`, `1.0` or `1e30`.
    public var isInteger: Bool {
        guard let parts = decomposed else { return false }
        return parts.digits.count <= parts.exponent || parts.digits.isEmpty
    }

    /// The value when it is an integer within 64 bits, such as `42`, `-7`, `1.0` or `1e3`.
    public var integerValue: Int64? {
        if let direct = Int64(text) { return direct }
        guard isInteger, let parts = decomposed else { return nil }
        if parts.digits.isEmpty { return 0 }
        guard parts.exponent <= 19 else { return nil }
        let digits = parts.digits + Array(repeating: UInt8(ascii: "0"), count: parts.exponent - parts.digits.count)
        return Int64((parts.negative ? "-" : "") + String(decoding: digits, as: UTF8.self))
    }

    /// One spelling for each value, so equal numbers have equal text: `1`, `1.0` and `1e0` are all
    /// `0.1e1`, zero is `0`. For grouping numbers by value.
    public var canonicalText: String {
        guard let parts = decomposed else { return text }
        guard !parts.digits.isEmpty else { return "0" }
        return (parts.negative ? "-" : "") + "0." + String(decoding: parts.digits, as: UTF8.self) + "e\(parts.exponent)"
    }

    /// The nearest `Double`; infinite for a number beyond its range.
    public var doubleValue: Double { Double(text) ?? .nan }

    /// The exact value as `0.DIGITS × 10^exponent`, with no leading or trailing zero digits; no
    /// digits for zero.
    struct Parts {
        let negative: Bool
        let digits: [UInt8]
        let exponent: Int
    }

    static let maximumExponent = 1_000_000_000

    var decomposed: Parts? {
        let bytes = Array(text.utf8)
        var index = 0
        var negative = false
        if index < bytes.count, bytes[index] == UInt8(ascii: "-") {
            negative = true
            index += 1
        }
        var digits: [UInt8] = []
        var pointPosition = 0
        var seenPoint = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: ".") {
                seenPoint = true
            } else if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                if digits.isEmpty, byte == UInt8(ascii: "0") {
                    if seenPoint { pointPosition -= 1 }
                } else {
                    digits.append(byte)
                    if !seenPoint { pointPosition += 1 }
                }
            } else {
                break
            }
            index += 1
        }
        var exponent = 0
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            var exponentNegative = false
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                exponentNegative = bytes[index] == UInt8(ascii: "-")
                index += 1
            }
            var overflow = false
            while index < bytes.count {
                exponent = min(exponent * 10 + Int(bytes[index] - UInt8(ascii: "0")), Self.maximumExponent + 1)
                overflow = overflow || exponent > Self.maximumExponent
                index += 1
            }
            if overflow {
                guard digits.isEmpty else { return nil }
                return Parts(negative: false, digits: [], exponent: 0)
            }
            if exponentNegative { exponent = -exponent }
        }
        while digits.last == UInt8(ascii: "0") { digits.removeLast() }
        if digits.isEmpty { return Parts(negative: false, digits: [], exponent: 0) }
        return Parts(negative: negative, digits: digits, exponent: pointPosition + exponent)
    }

    /// Orders two numbers by their exact values.
    static func compare(_ lhs: JSONNumber, _ rhs: JSONNumber) -> ComparisonResult {
        if let left = Int64(lhs.text), let right = Int64(rhs.text) {
            return left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        }
        guard let left = lhs.decomposed, let right = rhs.decomposed else {
            return lhs.doubleValue == rhs.doubleValue
                ? .orderedSame : (lhs.doubleValue < rhs.doubleValue ? .orderedAscending : .orderedDescending)
        }
        let leftSign = left.digits.isEmpty ? 0 : (left.negative ? -1 : 1)
        let rightSign = right.digits.isEmpty ? 0 : (right.negative ? -1 : 1)
        if leftSign != rightSign { return leftSign < rightSign ? .orderedAscending : .orderedDescending }
        if leftSign == 0 { return .orderedSame }
        let magnitude: ComparisonResult
        if left.exponent != right.exponent {
            magnitude = left.exponent < right.exponent ? .orderedAscending : .orderedDescending
        } else if left.digits == right.digits {
            magnitude = .orderedSame
        } else {
            magnitude = left.digits.lexicographicallyPrecedes(right.digits) ? .orderedAscending : .orderedDescending
        }
        guard leftSign < 0 else { return magnitude }
        switch magnitude {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}

extension JSONNumber: Equatable, Comparable {
    public static func == (lhs: JSONNumber, rhs: JSONNumber) -> Bool { compare(lhs, rhs) == .orderedSame }
    public static func < (lhs: JSONNumber, rhs: JSONNumber) -> Bool { compare(lhs, rhs) == .orderedAscending }
}

/// A member name compared and hashed by its Unicode scalars, as JSON requires, instead of by
/// Swift's canonical equivalence.
struct ScalarKey: Hashable {
    let name: String

    static func == (lhs: ScalarKey, rhs: ScalarKey) -> Bool { lhs.name.utf8.elementsEqual(rhs.name.utf8) }

    func hash(into hasher: inout Hasher) {
        for byte in name.utf8 { hasher.combine(byte) }
    }
}

/// A JSON object's members in document order, with unique names.
public struct JSONObject: Sendable {
    public struct Member: Sendable, Equatable {
        public let name: String
        public let value: JSONValue

        public init(name: String, value: JSONValue) {
            self.name = name
            self.value = value
        }

        /// Names compare by Unicode scalars, as everywhere in JSON.
        public static func == (lhs: Member, rhs: Member) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.value == rhs.value
        }
    }

    public let members: [Member]

    /// A name that appears twice keeps its first position and its last value, as the parser does.
    public init(members: [Member]) {
        var positions: [ScalarKey: Int] = [:]
        var unique: [Member] = []
        for member in members {
            let key = ScalarKey(name: member.name)
            if let position = positions[key] {
                unique[position] = member
            } else {
                positions[key] = unique.count
                unique.append(member)
            }
        }
        self.members = unique
    }

    init(uniqueMembers: [Member]) {
        members = uniqueMembers
    }

    /// The value of the member named `name`, compared by Unicode scalars.
    public subscript(name: String) -> JSONValue? {
        members.first { $0.name.utf8.elementsEqual(name.utf8) }?.value
    }

    static let indexedComparisonThreshold = 8

    func isEqual(to other: JSONObject, budget: inout Int) -> Bool? {
        guard members.count == other.members.count else { return false }
        if members.count <= Self.indexedComparisonThreshold {
            for member in members {
                budget -= other.members.count
                guard let otherValue = other[member.name] else { return false }
                guard let equal = member.value.isEqual(to: otherValue, budget: &budget) else { return nil }
                if !equal { return false }
            }
            return true
        }
        budget -= other.members.count
        guard budget >= 0 else { return nil }
        var index: [ScalarKey: JSONValue] = [:]
        index.reserveCapacity(other.members.count)
        for member in other.members { index[ScalarKey(name: member.name)] = member.value }
        for member in members {
            guard let otherValue = index[ScalarKey(name: member.name)] else { return false }
            guard let equal = member.value.isEqual(to: otherValue, budget: &budget) else { return nil }
            if !equal { return false }
        }
        return true
    }
}

extension JSONObject: Equatable {
    public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool {
        var budget = Int.max
        return lhs.isEqual(to: rhs, budget: &budget) ?? false
    }
}

/// Why a document is not JSON, with the byte offset where parsing stopped.
public struct JSONParseError: Error, Equatable, CustomStringConvertible {
    public let message: String
    /// Zero-based byte offset into the UTF-8 text.
    public let offset: Int
    /// `true` when the text may be valid JSON that exceeds this parser's limits (nesting deeper than
    /// ``JSONValue/maximumDepth``, or a number beyond ``JSONNumber/maximumLength`` characters or an
    /// exponent of a billion), rather than text that is not JSON.
    public var exceedsLimits: Bool = false

    public init(message: String, offset: Int, exceedsLimits: Bool = false) {
        self.message = message
        self.offset = offset
        self.exceedsLimits = exceedsLimits
    }

    public var description: String { "\(message) at byte \(offset)" }
}

/// A strict RFC 8259 parser over UTF-8 bytes.
struct JSONTextParser {
    static let maximumDepth = 64

    private let bytes: [UInt8]
    private var index = 0
    /// Whether an object repeated a member name; the parser keeps the last value.
    private(set) var sawDuplicateName = false

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func parseDocument() throws -> JSONValue {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        skipWhitespace()
        let value = try parseValue(depth: 0)
        skipWhitespace()
        guard index == bytes.count else { throw error("unexpected text after the JSON value") }
        return value
    }

    private func error(_ message: String) -> JSONParseError {
        JSONParseError(message: message, offset: index)
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D: index += 1
            default: return
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> JSONValue {
        guard index < bytes.count else { throw error("unexpected end of JSON") }
        switch bytes[index] {
        case UInt8(ascii: "{"):
            guard depth < Self.maximumDepth else {
                throw JSONParseError(
                    message: "nesting deeper than \(Self.maximumDepth) levels", offset: index, exceedsLimits: true)
            }
            return try parseObject(depth: depth)
        case UInt8(ascii: "["):
            guard depth < Self.maximumDepth else {
                throw JSONParseError(
                    message: "nesting deeper than \(Self.maximumDepth) levels", offset: index, exceedsLimits: true)
            }
            return try parseArray(depth: depth)
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): return try parseKeyword("true", .bool(true))
        case UInt8(ascii: "f"): return try parseKeyword("false", .bool(false))
        case UInt8(ascii: "n"): return try parseKeyword("null", .null)
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try parseNumber())
        default: throw error("unexpected character")
        }
    }

    private mutating func parseKeyword(_ keyword: StaticString, _ value: JSONValue) throws -> JSONValue {
        let count = keyword.utf8CodeUnitCount
        let matches = keyword.withUTF8Buffer { expected in
            index + count <= bytes.count && bytes[index..<index + count].elementsEqual(expected)
        }
        guard matches else { throw error("unexpected character") }
        index += count
        return value
    }

    private mutating func parseObject(depth: Int) throws -> JSONValue {
        index += 1
        var members: [JSONObject.Member] = []
        var positions: [ScalarKey: Int] = [:]
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
            index += 1
            return .object(JSONObject(uniqueMembers: []))
        }
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw error("expected a member name") }
            let name = try parseString()
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw error("expected ':'") }
            index += 1
            skipWhitespace()
            let value = try parseValue(depth: depth + 1)
            let key = ScalarKey(name: name)
            if let position = positions[key] {
                sawDuplicateName = true
                members[position] = JSONObject.Member(name: name, value: value)
            } else {
                positions[key] = members.count
                members.append(JSONObject.Member(name: name, value: value))
            }
            skipWhitespace()
            guard index < bytes.count else { throw error("unexpected end of JSON") }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
                continue
            }
            guard bytes[index] == UInt8(ascii: "}") else { throw error("expected ',' or '}'") }
            index += 1
            return .object(JSONObject(uniqueMembers: members))
        }
    }

    private mutating func parseArray(depth: Int) throws -> JSONValue {
        index += 1
        var elements: [JSONValue] = []
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            return .array([])
        }
        while true {
            skipWhitespace()
            elements.append(try parseValue(depth: depth + 1))
            skipWhitespace()
            guard index < bytes.count else { throw error("unexpected end of JSON") }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
                continue
            }
            guard bytes[index] == UInt8(ascii: "]") else { throw error("expected ',' or ']'") }
            index += 1
            return .array(elements)
        }
    }

    private mutating func parseNumber() throws -> JSONNumber {
        let start = index
        if bytes[index] == UInt8(ascii: "-") { index += 1 }
        guard index < bytes.count, isDigit(bytes[index]) else { throw error("expected a digit") }
        if bytes[index] == UInt8(ascii: "0") {
            index += 1
            if index < bytes.count, isDigit(bytes[index]) { throw error("a number cannot have a leading zero") }
        } else {
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard index < bytes.count, isDigit(bytes[index]) else { throw error("expected a digit after '.'") }
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                index += 1
            }
            guard index < bytes.count, isDigit(bytes[index]) else { throw error("expected a digit in the exponent") }
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard let number = JSONNumber(validatedText: text) else {
            throw JSONParseError(message: "number out of range", offset: start, exceedsLimits: true)
        }
        return number
    }

    private func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    private mutating func parseString() throws -> String {
        index += 1
        var scalars = String.UnicodeScalarView()
        var runStart = index
        func flushRun(_ end: Int) throws {
            guard runStart < end else { return }
            var iterator = bytes[runStart..<end].makeIterator()
            var decoder = UTF8()
            while true {
                switch decoder.decode(&iterator) {
                case .scalarValue(let scalar): scalars.append(scalar)
                case .emptyInput: return
                case .error: throw JSONParseError(message: "invalid UTF-8", offset: runStart)
                }
            }
        }
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                try flushRun(index)
                index += 1
                return String(scalars)
            }
            if byte < 0x20 { throw error("unescaped control character in a string") }
            if byte == UInt8(ascii: "\\") {
                try flushRun(index)
                index += 1
                scalars.append(try parseEscape())
                runStart = index
                continue
            }
            index += 1
        }
        throw error("unterminated string")
    }

    private mutating func parseEscape() throws -> Unicode.Scalar {
        guard index < bytes.count else { throw error("unterminated string") }
        let byte = bytes[index]
        index += 1
        switch byte {
        case UInt8(ascii: "\""): return "\""
        case UInt8(ascii: "\\"): return "\\"
        case UInt8(ascii: "/"): return "/"
        case UInt8(ascii: "b"): return "\u{08}"
        case UInt8(ascii: "f"): return "\u{0C}"
        case UInt8(ascii: "n"): return "\n"
        case UInt8(ascii: "r"): return "\r"
        case UInt8(ascii: "t"): return "\t"
        case UInt8(ascii: "u"):
            let unit = try parseHex4()
            if (0xD800...0xDBFF).contains(unit) {
                let afterHigh = index
                if index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                    index += 2
                    let low = try parseHex4()
                    if (0xDC00...0xDFFF).contains(low),
                        let scalar = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
                    {
                        return scalar
                    }
                    index = afterHigh
                }
                return Unicode.Scalar.replacement
            }
            return Unicode.Scalar(unit) ?? Unicode.Scalar.replacement
        default:
            index -= 1
            throw error("invalid escape")
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw error("expected four hex digits after \\u") }
        var value: UInt32 = 0
        for byte in bytes[index..<index + 4] {
            let digit: UInt32
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a")) + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A")) + 10
            default: throw error("expected four hex digits after \\u")
            }
            value = value * 16 + digit
        }
        index += 4
        return value
    }
}

extension Unicode.Scalar {
    /// U+FFFD REPLACEMENT CHARACTER.
    static let replacement: Unicode.Scalar = "\u{FFFD}"
}
