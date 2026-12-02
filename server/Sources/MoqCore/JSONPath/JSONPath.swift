import Foundation

/// A JSONPath query (RFC 9535), parsed and ready to evaluate.
///
/// Everything the parser accepts means exactly what the RFC says. The one part of the RFC it does
/// not support is function extensions (`length()`, `count()`, `match()`, `search()`, `value()`);
/// a query that uses one is refused with ``JSONPathError/Kind/unsupported``.
public struct JSONPath: Sendable, Equatable, CustomStringConvertible {
    /// The query as written.
    public let text: String
    let segments: [JSONPathSegment]

    /// Parses `text`, which must start with `$` and have no surrounding whitespace.
    public init(_ text: String) throws {
        var parser = JSONPathParser(text)
        self.text = text
        self.segments = try parser.parseQuery()
    }

    public var description: String { text }

    /// The nodes the query selects from `document`, in the order RFC 9535 defines.
    ///
    /// - Throws: ``JSONPathEvaluationError`` when evaluation needs more work than
    ///   `options.maximumWork` or deeper recursion than ``JSONPathEvaluationOptions/maximumRecursion``,
    ///   or when a filter comparison could depend on a redacted value.
    public func select(
        in document: JSONValue, options: JSONPathEvaluationOptions = JSONPathEvaluationOptions()
    ) throws -> [JSONPathNode] {
        var nodes: [JSONPathNode] = []
        try forEachNode(in: document, options: options) { node in
            nodes.append(node)
            return true
        }
        return nodes
    }

    /// Calls `body` with each node the query selects from `document`, in order, until it returns
    /// `false`. Nothing is selected ahead of `body`, so stopping early saves the rest of the work.
    ///
    /// - Returns: the units of work spent, out of `options.maximumWork`.
    /// - Throws: ``JSONPathEvaluationError``, as ``select(in:options:)`` does.
    @discardableResult
    public func forEachNode(
        in document: JSONValue, options: JSONPathEvaluationOptions = JSONPathEvaluationOptions(),
        _ body: (JSONPathNode) -> Bool
    ) throws -> Int {
        let evaluator = JSONPathEvaluator(root: document, options: options)
        _ = try evaluator.visit(segments[...], from: evaluator.rootNode) { body($0) }
        return evaluator.workSpent
    }

    /// The member names the query's last segment names literally, e.g. `["password"]` for
    /// `$.user.password` and `["a", "b"]` for `$.x['a','b']`: the members whose values the query
    /// selects, as opposed to members it goes through.
    public var lastSegmentMemberNames: [String] {
        guard let last = segments.last else { return [] }
        return last.selectors.compactMap { selector -> String? in
            if case .name(let name) = selector { return name }
            return nil
        }
    }

    /// The member names the query's segments name literally, in order, e.g. `["user", "password"]`
    /// for `$.user.password`. Names inside filters are not included; see ``comparedMemberNames``.
    public var literalMemberNames: [String] {
        segments.flatMap { segment in
            segment.selectors.compactMap { selector -> String? in
                if case .name(let name) = selector { return name }
                return nil
            }
        }
    }

    /// The member names named in any query a filter compares with `==`, `<` and the like, at any
    /// nesting, e.g. `["password"]` for `$[?@.password == 'x']`, and the names that lead to a filter
    /// that compares, e.g. `["token"]` for `$[?@.token[?@ == 'x']]`. Names only tested for existence
    /// (`$[?@.password]`) are not included, since an existence test reads no value.
    public var comparedMemberNames: [String] {
        var names: [String] = []
        JSONPathSegment.collectComparedNames(in: segments, into: &names)
        return names
    }

    /// Whether the query selects at most one node: one name or index selector per segment, and no
    /// descendant segments, e.g. `$.user.id` or `$['items'][0]`.
    public var isSingular: Bool {
        segments.allSatisfy { segment in
            guard !segment.descendant, segment.selectors.count == 1 else { return false }
            switch segment.selectors[0] {
            case .name, .index: return true
            default: return false
            }
        }
    }

    /// Whether the query uses a filter selector `[?...]`.
    public var usesFilters: Bool {
        segments.contains { $0.selectors.contains { if case .filter = $0 { return true } else { return false } } }
    }
}

/// Limits and redaction rules for one evaluation of a ``JSONPath``.
public struct JSONPathEvaluationOptions: Sendable {
    /// Enough for a descendant query over a body of several megabytes, and about a tenth of a
    /// second of work.
    public static let defaultMaximumWork = 4_000_000

    /// How deeply evaluation may recurse: one level per path segment that selects something, per
    /// document level a descendant segment walks, and per filter query it starts. Keeps a hostile
    /// path from exhausting a 512 KB thread stack.
    public static let maximumRecursion = 96

    /// Units of work evaluation may spend: one per node visited or selected and per filter term
    /// evaluated, more for lookups in large objects and comparisons of long strings and numbers.
    /// Evaluation throws once it is spent, so a hostile query or body cannot take unbounded time.
    public var maximumWork: Int
    /// Whether a node's value was replaced by a redaction placeholder.
    public var isRedacted: (@Sendable (JSONPathNode) -> Bool)?
    /// Whether a redacted node is somewhere below a node.
    public var containsRedacted: (@Sendable (JSONPathNode) -> Bool)?

    /// A filter whose comparison could depend on a redacted value throws
    /// ``JSONPathEvaluationError/Kind/redactedValueCompared`` instead of comparing the placeholder:
    /// when an operand is a redacted node, or contains one and the other operand is an array or
    /// object. Selecting a redacted node and testing that it exists are unaffected.
    ///
    /// Redaction must replace scalar values only, keeping every object and array: then a query that
    /// stops at a placeholder would have stopped at the original value too, and its answer is right.
    public init(
        maximumWork: Int = defaultMaximumWork, isRedacted: (@Sendable (JSONPathNode) -> Bool)? = nil,
        containsRedacted: (@Sendable (JSONPathNode) -> Bool)? = nil
    ) {
        self.maximumWork = maximumWork
        self.isRedacted = isRedacted
        self.containsRedacted = containsRedacted
    }
}

/// Why evaluating a ``JSONPath`` stopped without an answer.
public struct JSONPathEvaluationError: Error, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The query needed more work than ``JSONPathEvaluationOptions/maximumWork``.
        case workLimitExceeded
        /// The query needed deeper recursion than ``JSONPathEvaluationOptions/maximumRecursion``.
        case recursionLimitExceeded
        /// A filter comparison could depend on a redacted value.
        case redactedValueCompared
    }

    public let kind: Kind
    /// For ``Kind/redactedValueCompared``, the readable path of the redacted node.
    public let path: String?

    public var description: String {
        switch kind {
        case .workLimitExceeded: return "the path needs more work than the evaluation limit allows"
        case .recursionLimitExceeded: return "the path nests deeper than the evaluation limit allows"
        case .redactedValueCompared:
            return "a filter compares \(path ?? "a node"), which holds a redacted value"
        }
    }
}

/// Where a node is: one step and the location of its parent. Nodes share their ancestors'
/// locations, so selecting many nodes does not copy their paths.
final class JSONPathLocation: Sendable {
    let parent: JSONPathLocation?
    let step: JSONPathNode.Step

    init(parent: JSONPathLocation?, step: JSONPathNode.Step) {
        self.parent = parent
        self.step = step
    }
}

/// One node a query selected: its value and where it is in the document.
public struct JSONPathNode: Sendable {
    /// One step down from a node. Member names compare by Unicode scalars, as JSON requires.
    public enum Step: Sendable, Hashable {
        case member(String)
        case index(Int)

        public static func == (lhs: Step, rhs: Step) -> Bool {
            switch (lhs, rhs) {
            case (.member(let left), .member(let right)): return left.utf8.elementsEqual(right.utf8)
            case (.index(let left), .index(let right)): return left == right
            default: return false
            }
        }

        public func hash(into hasher: inout Hasher) {
            switch self {
            case .member(let name):
                hasher.combine(0)
                for byte in name.utf8 { hasher.combine(byte) }
            case .index(let index):
                hasher.combine(1)
                hasher.combine(index)
            }
        }
    }

    public let value: JSONValue
    let tail: JSONPathLocation?

    init(value: JSONValue, tail: JSONPathLocation?) {
        self.value = value
        self.tail = tail
    }

    func child(_ value: JSONValue, _ step: Step) -> JSONPathNode {
        JSONPathNode(value: value, tail: JSONPathLocation(parent: tail, step: step))
    }

    /// The last step to this node; `nil` for the root.
    public var lastStep: Step? { tail?.step }

    /// The steps from the root to this node.
    public var location: [Step] {
        var steps: [Step] = []
        var link = tail
        while let current = link {
            steps.append(current.step)
            link = current.parent
        }
        return steps.reversed()
    }

    /// The member names on the way from the root to this node, in order, e.g. `["items", "qty"]`
    /// for `$.items[2].qty`. A credential check looks at every one: a node inside a credential
    /// member is part of that credential.
    public var memberNames: [String] {
        location.compactMap { step in
            if case .member(let name) = step { return name }
            return nil
        }
    }

    /// The node's location as an RFC 9535 normalized path, e.g. `$['items'][2]['qty']`.
    public var normalizedPath: String { JSONPathNode.normalizedPath(location) }

    /// The node's location in a readable form, e.g. `$.items[2].qty` or `$['content-type']`.
    public var readablePath: String { JSONPathNode.readablePath(location) }

    public static func normalizedPath(_ location: [Step]) -> String {
        "$"
            + location.map { step in
                switch step {
                case .member(let name): return "['\(normalizedName(name))']"
                case .index(let index): return "[\(index)]"
                }
            }.joined()
    }

    public static func readablePath(_ location: [Step]) -> String {
        "$"
            + location.map { step in
                switch step {
                case .member(let name):
                    return isShorthandName(name) ? ".\(name)" : "['\(normalizedName(name))']"
                case .index(let index): return "[\(index)]"
                }
            }.joined()
    }

    private static func normalizedName(_ name: String) -> String {
        var output = ""
        for scalar in name.unicodeScalars {
            switch scalar {
            case "'": output += "\\'"
            case "\\": output += "\\\\"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }

    static func isShorthandName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, JSONPathParser.isNameFirst(first) else { return false }
        return name.unicodeScalars.allSatisfy(JSONPathParser.isNameChar)
    }
}

extension JSONPathNode: Equatable {
    public static func == (lhs: JSONPathNode, rhs: JSONPathNode) -> Bool {
        lhs.location == rhs.location && lhs.value == rhs.value
    }
}

/// Why a JSONPath query was refused, with the 1-based column (in Unicode scalars) where it failed.
public struct JSONPathError: Error, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// Not valid RFC 9535 syntax.
        case invalid
        /// Valid RFC 9535 that this implementation does not support.
        case unsupported
    }

    public let kind: Kind
    public let message: String
    public let column: Int

    public var description: String { "\(message) at column \(column)" }
}

// MARK: - Syntax tree

struct JSONPathSegment: Sendable, Equatable {
    /// `true` for a descendant segment (`..`).
    let descendant: Bool
    let selectors: [JSONPathSelector]

    /// Collects the names compared in filters, and the names that lead to a filter that compares,
    /// since such a filter compares the children of the member those names reach.
    static func collectComparedNames(in segments: [JSONPathSegment], into names: inout [String]) {
        var leading: [String] = []
        for segment in segments {
            for selector in segment.selectors {
                switch selector {
                case .name(let name):
                    leading.append(name)
                case .filter(let expression):
                    if expression.containsComparison { names += leading }
                    expression.collectComparedNames(into: &names)
                default:
                    break
                }
            }
        }
    }
}

enum JSONPathSelector: Sendable, Equatable {
    case name(String)
    case wildcard
    case index(Int)
    case slice(start: Int?, end: Int?, step: Int?)
    case filter(JSONPathLogical)
}

indirect enum JSONPathLogical: Sendable, Equatable {
    case or([JSONPathLogical])
    case and([JSONPathLogical])
    case not(JSONPathLogical)
    /// An existence test: the query selects at least one node.
    case exists(JSONPathFilterQuery)
    case comparison(JSONPathComparable, JSONPathComparisonOperator, JSONPathComparable)

    var containsComparison: Bool {
        switch self {
        case .or(let operands), .and(let operands): return operands.contains { $0.containsComparison }
        case .not(let operand): return operand.containsComparison
        case .exists(let query):
            return query.segments.contains { segment in
                segment.selectors.contains { selector in
                    if case .filter(let expression) = selector { return expression.containsComparison }
                    return false
                }
            }
        case .comparison: return true
        }
    }

    func collectComparedNames(into names: inout [String]) {
        switch self {
        case .or(let operands), .and(let operands):
            for operand in operands { operand.collectComparedNames(into: &names) }
        case .not(let operand):
            operand.collectComparedNames(into: &names)
        case .exists(let query):
            JSONPathSegment.collectComparedNames(in: query.segments, into: &names)
        case .comparison(let left, _, let right):
            for case .query(let query) in [left, right] {
                for segment in query.segments {
                    for case .name(let name) in segment.selectors { names.append(name) }
                }
            }
        }
    }
}

struct JSONPathFilterQuery: Sendable, Equatable {
    /// Numbers the queries of one path in parse order, so an evaluation can cache `$...` results.
    let id: Int
    /// `true` for `@...`, `false` for `$...`.
    let relative: Bool
    let segments: [JSONPathSegment]

    /// Whether the query selects at most one node: only name and index selectors, one per segment,
    /// no descendants.
    var isSingular: Bool {
        segments.allSatisfy { segment in
            guard !segment.descendant, segment.selectors.count == 1 else { return false }
            switch segment.selectors[0] {
            case .name, .index: return true
            default: return false
            }
        }
    }
}

enum JSONPathComparable: Sendable, Equatable {
    case literal(JSONValue)
    case query(JSONPathFilterQuery)
}

enum JSONPathComparisonOperator: String, Sendable, Equatable {
    case equal = "=="
    case notEqual = "!="
    case less = "<"
    case lessOrEqual = "<="
    case greater = ">"
    case greaterOrEqual = ">="
}

// MARK: - Parser

/// A recursive-descent parser for the RFC 9535 grammar.
struct JSONPathParser {
    static let maximumNesting = 64
    /// RFC 9535 integers must be within the I-JSON exact range.
    static let maximumInteger = 9_007_199_254_740_991

    private let scalars: [Unicode.Scalar]
    private var index = 0
    private var nesting = 0
    private var nextQueryID = 0

    init(_ text: String) {
        scalars = Array(text.unicodeScalars)
    }

    mutating func parseQuery() throws -> [JSONPathSegment] {
        guard peek == "$" else {
            throw invalid("a path starts with '$', e.g. '$.type'")
        }
        index += 1
        let segments = try parseSegments(insideFilter: false)
        guard index == scalars.count else { throw invalid("unexpected '\(scalars[index])'") }
        return segments
    }

    // MARK: Helpers

    private var peek: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    private func peek(at offset: Int) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }

    private func invalid(_ message: String, at position: Int? = nil) -> JSONPathError {
        JSONPathError(kind: .invalid, message: message, column: (position ?? index) + 1)
    }

    private func unsupported(_ message: String, at position: Int) -> JSONPathError {
        JSONPathError(kind: .unsupported, message: message, column: position + 1)
    }

    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
    }

    private mutating func skipBlanks() {
        while let scalar = peek, Self.isBlank(scalar) { index += 1 }
    }

    static func isDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0x30 && scalar.value <= 0x39 }

    static func isAlpha(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    static func isNameFirst(_ scalar: Unicode.Scalar) -> Bool {
        isAlpha(scalar) || scalar == "_" || scalar.value >= 0x80
    }

    static func isNameChar(_ scalar: Unicode.Scalar) -> Bool { isNameFirst(scalar) || isDigit(scalar) }

    private mutating func enterNesting() throws {
        nesting += 1
        guard nesting <= Self.maximumNesting else {
            throw invalid("nested more than \(Self.maximumNesting) levels deep")
        }
    }

    // MARK: Segments

    /// Parses `*(S segment)`. Whitespace that is not followed by a segment is left unconsumed inside
    /// a filter (it belongs to the expression) and refused at the top level.
    private mutating func parseSegments(insideFilter: Bool) throws -> [JSONPathSegment] {
        var segments: [JSONPathSegment] = []
        while true {
            let beforeBlanks = index
            skipBlanks()
            guard let scalar = peek, scalar == "." || scalar == "[" else {
                if insideFilter {
                    index = beforeBlanks
                } else if index > beforeBlanks {
                    throw invalid(index == scalars.count ? "trailing whitespace" : "unexpected whitespace")
                }
                return segments
            }
            segments.append(try parseSegment())
        }
    }

    private mutating func parseSegment() throws -> JSONPathSegment {
        if peek == "[" {
            return JSONPathSegment(descendant: false, selectors: try parseBracketedSelection())
        }
        index += 1
        if peek == "." {
            index += 1
            guard let scalar = peek else { throw invalid("expected a name, '*' or '[' after '..'") }
            if scalar == "[" { return JSONPathSegment(descendant: true, selectors: try parseBracketedSelection()) }
            if scalar == "*" {
                index += 1
                return JSONPathSegment(descendant: true, selectors: [.wildcard])
            }
            guard Self.isNameFirst(scalar) else { throw invalid("expected a name, '*' or '[' after '..'") }
            return JSONPathSegment(descendant: true, selectors: [.name(parseShorthandName())])
        }
        guard let scalar = peek else { throw invalid("expected a name or '*' after '.'") }
        if scalar == "*" {
            index += 1
            return JSONPathSegment(descendant: false, selectors: [.wildcard])
        }
        guard Self.isNameFirst(scalar) else {
            throw invalid(
                Self.isBlank(scalar)
                    ? "no whitespace is allowed after '.'"
                    : "expected a name or '*' after '.'; quote other names, e.g. ['\(scalar)']"
            )
        }
        return JSONPathSegment(descendant: false, selectors: [.name(parseShorthandName())])
    }

    private mutating func parseShorthandName() -> String {
        var name = String.UnicodeScalarView()
        while let scalar = peek, Self.isNameChar(scalar) {
            name.append(scalar)
            index += 1
        }
        return String(name)
    }

    private mutating func parseBracketedSelection() throws -> [JSONPathSelector] {
        index += 1
        var selectors: [JSONPathSelector] = []
        while true {
            skipBlanks()
            selectors.append(try parseSelector())
            skipBlanks()
            guard let scalar = peek else { throw invalid("expected ']'") }
            if scalar == "," {
                index += 1
                continue
            }
            guard scalar == "]" else { throw invalid("expected ',' or ']'") }
            index += 1
            return selectors
        }
    }

    private mutating func parseSelector() throws -> JSONPathSelector {
        guard let scalar = peek else { throw invalid("expected a selector") }
        switch scalar {
        case "'", "\"": return .name(try parseStringLiteral())
        case "*":
            index += 1
            return .wildcard
        case "?":
            index += 1
            skipBlanks()
            try enterNesting()
            defer { nesting -= 1 }
            return .filter(try parseLogicalOr())
        default:
            if Self.isDigit(scalar) || scalar == "-" || scalar == ":" { return try parseIndexOrSlice() }
            throw invalid("expected an index, a quoted name, '*', a slice or a filter")
        }
    }

    private mutating func parseIndexOrSlice() throws -> JSONPathSelector {
        let start = peek == ":" ? nil : try parseInteger()
        skipBlanks()
        guard peek == ":" else {
            guard let start else { throw invalid("expected an index") }
            return .index(start)
        }
        index += 1
        skipBlanks()
        var end: Int?
        if let scalar = peek, Self.isDigit(scalar) || scalar == "-" {
            end = try parseInteger()
            skipBlanks()
        }
        var step: Int?
        if peek == ":" {
            index += 1
            skipBlanks()
            if let scalar = peek, Self.isDigit(scalar) || scalar == "-" { step = try parseInteger() }
        }
        return .slice(start: start, end: end, step: step)
    }

    /// `int = "0" / (["-"] DIGIT1 *DIGIT)`, within ±(2^53 − 1).
    private mutating func parseInteger() throws -> Int {
        let start = index
        var negative = false
        if peek == "-" {
            negative = true
            index += 1
        }
        guard let first = peek, Self.isDigit(first) else { throw invalid("expected a digit", at: index) }
        if first == "0" {
            index += 1
            if let next = peek, Self.isDigit(next) { throw invalid("an integer cannot have a leading zero", at: start) }
            if negative { throw invalid("-0 is not an integer index", at: start) }
            return 0
        }
        var digits = ""
        while let scalar = peek, Self.isDigit(scalar) {
            digits.unicodeScalars.append(scalar)
            index += 1
        }
        guard digits.count <= 16, let magnitude = Int(digits), magnitude <= Self.maximumInteger else {
            throw invalid("integer out of range", at: start)
        }
        return negative ? -magnitude : magnitude
    }

    private mutating func parseStringLiteral() throws -> String {
        guard let quote = peek else { throw invalid("expected a string") }
        let start = index
        index += 1
        var value = String.UnicodeScalarView()
        while let scalar = peek {
            index += 1
            if scalar == quote { return String(value) }
            if scalar == "\\" {
                value.append(try parseEscape(quote: quote))
                continue
            }
            guard scalar.value >= 0x20 else { throw invalid("unescaped control character in a string", at: index - 1) }
            value.append(scalar)
        }
        throw invalid("unterminated string", at: start)
    }

    private mutating func parseEscape(quote: Unicode.Scalar) throws -> Unicode.Scalar {
        guard let scalar = peek else { throw invalid("unterminated string") }
        let position = index - 1
        index += 1
        switch scalar {
        case "b": return "\u{08}"
        case "f": return "\u{0C}"
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "/": return "/"
        case "\\": return "\\"
        case "'" where quote == "'": return "'"
        case "\"" where quote == "\"": return "\""
        case "u":
            let unit = try parseHex4()
            if (0xD800...0xDBFF).contains(unit) {
                guard peek == "\\", peek(at: 1) == "u" else { throw invalid("unpaired surrogate", at: position) }
                index += 2
                let low = try parseHex4()
                guard (0xDC00...0xDFFF).contains(low),
                    let combined = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
                else { throw invalid("unpaired surrogate", at: position) }
                return combined
            }
            guard let decoded = Unicode.Scalar(unit) else { throw invalid("unpaired surrogate", at: position) }
            return decoded
        default:
            throw invalid("invalid escape '\\\(scalar)'", at: position)
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let scalar = peek, let digit = hexValue(scalar) else {
                throw invalid("expected four hex digits after \\u")
            }
            value = value * 16 + digit
            index += 1
        }
        return value
    }

    private func hexValue(_ scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 0x30...0x39: return scalar.value - 0x30
        case 0x41...0x46: return scalar.value - 0x41 + 10
        case 0x61...0x66: return scalar.value - 0x61 + 10
        default: return nil
        }
    }

    // MARK: Filter expressions

    private mutating func parseLogicalOr() throws -> JSONPathLogical {
        var operands = [try parseLogicalAnd()]
        while true {
            let before = index
            skipBlanks()
            guard peek == "|", peek(at: 1) == "|" else {
                index = before
                break
            }
            index += 2
            skipBlanks()
            operands.append(try parseLogicalAnd())
        }
        return operands.count == 1 ? operands[0] : .or(operands)
    }

    private mutating func parseLogicalAnd() throws -> JSONPathLogical {
        var operands = [try parseBasic()]
        while true {
            let before = index
            skipBlanks()
            guard peek == "&", peek(at: 1) == "&" else {
                index = before
                break
            }
            index += 2
            skipBlanks()
            operands.append(try parseBasic())
        }
        return operands.count == 1 ? operands[0] : .and(operands)
    }

    private mutating func parseBasic() throws -> JSONPathLogical {
        if peek == "!" {
            index += 1
            skipBlanks()
            if peek == "(" { return .not(try parseParenthesized()) }
            let start = index
            guard let query = try parseComparableOrTest(), case .query(let filterQuery) = query else {
                throw invalid("'!' must be followed by a query or a parenthesized expression", at: start)
            }
            return .not(.exists(filterQuery))
        }
        if peek == "(" { return try parseParenthesized() }
        let start = index
        guard let left = try parseComparableOrTest() else {
            throw invalid("expected a query, a literal or '('", at: start)
        }
        let beforeOperator = index
        skipBlanks()
        guard let comparison = parseComparisonOperator() else {
            index = beforeOperator
            guard case .query(let query) = left else {
                throw invalid("a literal on its own is not a test; compare it with a query", at: start)
            }
            return .exists(query)
        }
        try requireComparable(left, at: start)
        skipBlanks()
        let rightStart = index
        guard let right = try parseComparableOrTest() else {
            throw invalid("expected a query or a literal after '\(comparison.rawValue)'", at: rightStart)
        }
        try requireComparable(right, at: rightStart)
        return .comparison(left, comparison, right)
    }

    private func requireComparable(_ comparable: JSONPathComparable, at position: Int) throws {
        if case .query(let query) = comparable, !query.isSingular {
            throw invalid("only a singular query (names and indexes only) can be compared", at: position)
        }
    }

    private mutating func parseParenthesized() throws -> JSONPathLogical {
        index += 1
        try enterNesting()
        defer { nesting -= 1 }
        skipBlanks()
        let expression = try parseLogicalOr()
        skipBlanks()
        guard peek == ")" else { throw invalid("expected ')'") }
        index += 1
        return expression
    }

    private mutating func parseComparisonOperator() -> JSONPathComparisonOperator? {
        guard let first = peek else { return nil }
        let second = peek(at: 1)
        let pair: (JSONPathComparisonOperator, Int)?
        switch (first, second) {
        case ("=", "="): pair = (.equal, 2)
        case ("!", "="): pair = (.notEqual, 2)
        case ("<", "="): pair = (.lessOrEqual, 2)
        case (">", "="): pair = (.greaterOrEqual, 2)
        case ("<", _): pair = (.less, 1)
        case (">", _): pair = (.greater, 1)
        default: pair = nil
        }
        guard let (comparison, length) = pair else { return nil }
        index += length
        return comparison
    }

    /// A literal, a filter query, or `nil` when neither starts here. Refuses function extensions.
    private mutating func parseComparableOrTest() throws -> JSONPathComparable? {
        guard let scalar = peek else { return nil }
        if scalar == "@" || scalar == "$" {
            index += 1
            let id = nextQueryID
            nextQueryID += 1
            return .query(
                JSONPathFilterQuery(id: id, relative: scalar == "@", segments: try parseSegments(insideFilter: true)))
        }
        if scalar == "'" || scalar == "\"" { return .literal(.string(try parseStringLiteral())) }
        if scalar == "-" || Self.isDigit(scalar) { return .literal(.number(try parseNumberLiteral())) }
        if Self.isAlpha(scalar) {
            let start = index
            var word = String.UnicodeScalarView()
            while let next = peek, Self.isAlpha(next) || Self.isDigit(next) || next == "_" {
                word.append(next)
                index += 1
            }
            let name = String(word)
            if peek == "(" {
                throw unsupported("function extensions are not supported: \(name)()", at: start)
            }
            switch name {
            case "true": return .literal(.bool(true))
            case "false": return .literal(.bool(false))
            case "null": return .literal(.null)
            default: throw invalid("unknown word '\(name)'; quote strings, e.g. '\(name)'", at: start)
            }
        }
        return nil
    }

    /// `number = (int / "-0") [frac] [exp]`.
    private mutating func parseNumberLiteral() throws -> JSONNumber {
        let start = index
        var text = ""
        if peek == "-" {
            text += "-"
            index += 1
        }
        guard let first = peek, Self.isDigit(first) else { throw invalid("expected a digit", at: index) }
        if first == "0" {
            text += "0"
            index += 1
            if let next = peek, Self.isDigit(next) { throw invalid("a number cannot have a leading zero", at: start) }
        } else {
            while let scalar = peek, Self.isDigit(scalar) {
                text.unicodeScalars.append(scalar)
                index += 1
            }
        }
        if peek == "." {
            text += "."
            index += 1
            guard let digit = peek, Self.isDigit(digit) else { throw invalid("expected a digit after '.'") }
            while let scalar = peek, Self.isDigit(scalar) {
                text.unicodeScalars.append(scalar)
                index += 1
            }
        }
        if peek == "e" || peek == "E" {
            text += "e"
            index += 1
            if let sign = peek, sign == "+" || sign == "-" {
                text.unicodeScalars.append(sign)
                index += 1
            }
            guard let digit = peek, Self.isDigit(digit) else { throw invalid("expected a digit in the exponent") }
            while let scalar = peek, Self.isDigit(scalar) {
                text.unicodeScalars.append(scalar)
                index += 1
            }
        }
        guard let number = JSONNumber(validatedText: text) else {
            throw invalid("number out of range", at: start)
        }
        return number
    }
}

// MARK: - Evaluator

/// Evaluates one query over one document. Nodes are produced depth first and handed to a sink as
/// they are found, which yields RFC 9535 order without building intermediate node lists.
final class JSONPathEvaluator {
    private enum CachedOperand {
        case nothing
        case node(JSONPathNode)
    }

    let rootNode: JSONPathNode
    private let isRedacted: ((JSONPathNode) -> Bool)?
    private let containsRedacted: ((JSONPathNode) -> Bool)?
    private let maximumWork: Int
    private var remainingWork: Int
    private var depth = 0
    /// Results of `$...` filter queries, which do not depend on the current node.
    private var cachedExistence: [Int: Bool] = [:]
    private var cachedOperands: [Int: CachedOperand] = [:]

    init(root: JSONValue, options: JSONPathEvaluationOptions) {
        rootNode = JSONPathNode(value: root, tail: nil)
        isRedacted = options.isRedacted
        containsRedacted = options.containsRedacted
        maximumWork = options.maximumWork
        remainingWork = options.maximumWork
    }

    var workSpent: Int { maximumWork - remainingWork }

    private func spend(_ amount: Int = 1) throws {
        remainingWork -= amount
        guard remainingWork >= 0 else {
            throw JSONPathEvaluationError(kind: .workLimitExceeded, path: nil)
        }
    }

    /// Runs `body` one recursion level deeper, refusing to go past the limit.
    private func nested<T>(_ body: () throws -> T) throws -> T {
        depth += 1
        defer { depth -= 1 }
        guard depth <= JSONPathEvaluationOptions.maximumRecursion else {
            throw JSONPathEvaluationError(kind: .recursionLimitExceeded, path: nil)
        }
        return try body()
    }

    /// Hands every node `segments` select from `node` to `sink`. `false` when `sink` asked to stop.
    func visit(
        _ segments: ArraySlice<JSONPathSegment>, from node: JSONPathNode, _ sink: (JSONPathNode) throws -> Bool
    ) throws -> Bool {
        guard let segment = segments.first else { return try sink(node) }
        let rest = segments.dropFirst()
        return try nested {
            if segment.descendant {
                return try visitDescendants(of: node) { descendant in
                    try self.select(segment.selectors, from: descendant) { child in
                        try self.visit(rest, from: child, sink)
                    }
                }
            }
            return try select(segment.selectors, from: node) { child in try self.visit(rest, from: child, sink) }
        }
    }

    /// The node and everything below it, parents before children, in document order.
    private func visitDescendants(of node: JSONPathNode, _ body: (JSONPathNode) throws -> Bool) throws -> Bool {
        try spend()
        guard try body(node) else { return false }
        return try nested {
            switch node.value {
            case .array(let elements):
                for (index, element) in elements.enumerated() {
                    guard try visitDescendants(of: node.child(element, .index(index)), body) else { return false }
                }
            case .object(let object):
                for member in object.members {
                    guard try visitDescendants(of: node.child(member.value, .member(member.name)), body) else {
                        return false
                    }
                }
            default:
                break
            }
            return true
        }
    }

    private func forEachChild(of node: JSONPathNode, _ body: (JSONPathNode) throws -> Bool) throws -> Bool {
        switch node.value {
        case .array(let elements):
            for (index, element) in elements.enumerated() {
                try spend()
                guard try body(node.child(element, .index(index))) else { return false }
            }
        case .object(let object):
            for member in object.members {
                try spend()
                guard try body(node.child(member.value, .member(member.name))) else { return false }
            }
        default:
            break
        }
        return true
    }

    private func select(
        _ selectors: [JSONPathSelector], from node: JSONPathNode, _ sink: (JSONPathNode) throws -> Bool
    ) throws -> Bool {
        for selector in selectors {
            try spend()
            switch selector {
            case .name(let name):
                guard case .object(let object) = node.value else { continue }
                try spend(object.members.count / 8)
                guard let value = object[name] else { continue }
                guard try sink(node.child(value, .member(name))) else { return false }
            case .wildcard:
                guard try forEachChild(of: node, sink) else { return false }
            case .index(let index):
                guard case .array(let elements) = node.value, let resolved = Self.resolve(index, count: elements.count)
                else { continue }
                guard try sink(node.child(elements[resolved], .index(resolved))) else { return false }
            case .slice(let start, let end, let step):
                guard case .array(let elements) = node.value else { continue }
                let completed = try Self.forEachSliceIndex(
                    count: elements.count, start: start, end: end, step: step
                ) { index in
                    try self.spend()
                    return try sink(node.child(elements[index], .index(index)))
                }
                guard completed else { return false }
            case .filter(let expression):
                let completed = try forEachChild(of: node) { child in
                    guard try self.holds(expression, current: child) else { return true }
                    return try sink(child)
                }
                guard completed else { return false }
            }
        }
        return true
    }

    private static func resolve(_ index: Int, count: Int) -> Int? {
        let resolved = index >= 0 ? index : count + index
        return resolved >= 0 && resolved < count ? resolved : nil
    }

    /// RFC 9535 section 2.3.4.2.2. `false` when `body` asked to stop.
    static func forEachSliceIndex(
        count: Int, start: Int?, end: Int?, step: Int?, _ body: (Int) throws -> Bool
    ) rethrows -> Bool {
        let step = step ?? 1
        guard step != 0 else { return true }
        func normalize(_ index: Int) -> Int { index >= 0 ? index : count + index }
        if step > 0 {
            let lower = min(max(normalize(start ?? 0), 0), count)
            let upper = min(max(normalize(end ?? count), 0), count)
            var index = lower
            while index < upper {
                guard try body(index) else { return false }
                index += step
            }
        } else {
            let upper = min(max(normalize(start ?? count - 1), -1), count - 1)
            let lower = min(max(end.map(normalize) ?? -1, -1), count - 1)
            var index = upper
            while lower < index {
                guard try body(index) else { return false }
                index += step
            }
        }
        return true
    }

    private func holds(_ expression: JSONPathLogical, current: JSONPathNode) throws -> Bool {
        switch expression {
        case .or(let operands):
            for operand in operands {
                if try holds(operand, current: current) { return true }
            }
            return false
        case .and(let operands):
            for operand in operands {
                if try !holds(operand, current: current) { return false }
            }
            return true
        case .not(let operand):
            return try !holds(operand, current: current)
        case .exists(let query):
            try spend()
            return try exists(query, current: current)
        case .comparison(let left, let comparison, let right):
            try spend()
            return try compare(
                operand(left, current: current), comparison, operand(right, current: current))
        }
    }

    private func exists(_ query: JSONPathFilterQuery, current: JSONPathNode) throws -> Bool {
        if !query.relative, let cached = cachedExistence[query.id] { return cached }
        let start = query.relative ? current : rootNode
        var found = false
        _ = try nested {
            try visit(query.segments[...], from: start) { _ in
                found = true
                return false
            }
        }
        if !query.relative { cachedExistence[query.id] = found }
        return found
    }

    /// A comparison operand: a literal, or the node a singular query selected; `nil` for Nothing.
    private struct Operand {
        let value: JSONValue
        let node: JSONPathNode?
    }

    private func operand(_ comparable: JSONPathComparable, current: JSONPathNode) throws -> Operand? {
        switch comparable {
        case .literal(let value):
            return Operand(value: value, node: nil)
        case .query(let query):
            let start = query.relative ? current : rootNode
            let selected: JSONPathNode?
            if !query.relative, let cached = cachedOperands[query.id] {
                if case .node(let node) = cached { selected = node } else { selected = nil }
            } else {
                var first: JSONPathNode?
                _ = try nested {
                    try visit(query.segments[...], from: start) { node in
                        first = node
                        return false
                    }
                }
                if !query.relative { cachedOperands[query.id] = first.map(CachedOperand.node) ?? .nothing }
                selected = first
            }
            guard let selected else { return nil }
            if isRedacted?(selected) == true {
                throw JSONPathEvaluationError(kind: .redactedValueCompared, path: selected.readablePath)
            }
            return Operand(value: selected.value, node: selected)
        }
    }

    /// RFC 9535 section 2.3.5.2.2. `nil` is "Nothing", the result of an empty query.
    private func compare(
        _ left: Operand?, _ comparison: JSONPathComparisonOperator, _ right: Operand?
    ) throws -> Bool {
        if comparison != .less, comparison != .greater {
            try checkContainers(left, right)
            try checkContainers(right, left)
        }
        switch comparison {
        case .equal: return try equal(left?.value, right?.value)
        case .notEqual: return try !equal(left?.value, right?.value)
        case .less: return try less(left?.value, right?.value)
        case .lessOrEqual: return try less(left?.value, right?.value) || equal(left?.value, right?.value)
        case .greater: return try less(right?.value, left?.value)
        case .greaterOrEqual: return try less(right?.value, left?.value) || equal(left?.value, right?.value)
        }
    }

    /// An operand that contains a redacted node is compared by value only with an array or object;
    /// against anything else the type alone decides.
    private func checkContainers(_ operand: Operand?, _ other: Operand?) throws {
        guard let node = operand?.node, let other else { return }
        switch other.value {
        case .array, .object: break
        default: return
        }
        if containsRedacted?(node) == true {
            throw JSONPathEvaluationError(kind: .redactedValueCompared, path: node.readablePath)
        }
    }

    private func equal(_ left: JSONValue?, _ right: JSONValue?) throws -> Bool {
        switch (left, right) {
        case (nil, nil): return true
        case (let left?, let right?):
            var budget = remainingWork
            let result = left.isEqual(to: right, budget: &budget)
            remainingWork = budget
            guard let result else { throw JSONPathEvaluationError(kind: .workLimitExceeded, path: nil) }
            return result
        default: return false
        }
    }

    private func less(_ left: JSONValue?, _ right: JSONValue?) throws -> Bool {
        guard let left, let right else { return false }
        try spend(JSONValue.comparisonCost(left, right))
        return JSONValue.order(left, right) == .orderedAscending
    }
}
