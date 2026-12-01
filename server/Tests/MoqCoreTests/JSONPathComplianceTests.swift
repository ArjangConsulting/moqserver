import Foundation
import Testing

@testable import MoqCore

/// Runs the official JSONPath Compliance Test Suite (see `Fixtures/jsonpath-compliance/README.md`).
struct JSONPathComplianceTests {
    private struct Case {
        let name: String
        let selector: String
        let document: JSONValue?
        let invalid: Bool
        let usesFunctions: Bool
        /// One expected result, or several when the RFC leaves the order open.
        let results: [[JSONValue]]
        let paths: [[String]]
    }

    private func cases() throws -> [Case] {
        let url = try #require(
            Bundle.module.url(forResource: "cts", withExtension: "json", subdirectory: "Fixtures/jsonpath-compliance"))
        guard case .object(let suite) = try JSONValue.parse(try Data(contentsOf: url)),
            case .array(let tests)? = suite["tests"]
        else {
            Issue.record("cts.json has no tests array")
            return []
        }
        return tests.compactMap { test -> Case? in
            guard case .object(let fields) = test, case .string(let name)? = fields["name"],
                case .string(let selector)? = fields["selector"]
            else { return nil }
            var tags: [String] = []
            if case .array(let values)? = fields["tags"] {
                tags = values.compactMap { if case .string(let tag) = $0 { return tag } else { return nil } }
            }
            func values(_ field: JSONValue?) -> [JSONValue] {
                if case .array(let values)? = field { return values }
                return []
            }
            func strings(_ field: JSONValue?) -> [String] {
                values(field).compactMap { if case .string(let text) = $0 { return text } else { return nil } }
            }
            var results: [[JSONValue]] = []
            var paths: [[String]] = []
            if fields["result"] != nil {
                results = [values(fields["result"])]
                paths = [strings(fields["result_paths"])]
            } else {
                results = values(fields["results"]).map { values($0) }
                paths = values(fields["results_paths"]).map { strings($0) }
            }
            return Case(
                name: name, selector: selector, document: fields["document"],
                invalid: fields["invalid_selector"] != nil,
                usesFunctions: tags.contains("function"), results: results, paths: paths)
        }
    }

    @Test("Every compliance case is answered as RFC 9535 says, or refused as unsupported when it uses a function")
    func complianceSuite() throws {
        let cases = try cases()
        #expect(cases.count == 715)
        var failures: [String] = []
        var evaluated = 0
        var refusedInvalid = 0
        var refusedUnsupported = 0
        for test in cases {
            let path: JSONPath
            do {
                path = try JSONPath(test.selector)
            } catch let error as JSONPathError {
                if test.invalid {
                    refusedInvalid += 1
                } else if test.usesFunctions && error.kind == .unsupported {
                    refusedUnsupported += 1
                } else {
                    failures.append("\(test.name): refused \(test.selector): \(error)")
                }
                continue
            }
            if test.invalid {
                failures.append("\(test.name): accepted invalid selector \(test.selector)")
                continue
            }
            guard let document = test.document else {
                failures.append("\(test.name): no document")
                continue
            }
            evaluated += 1
            let nodes = try path.select(in: document)
            let values = nodes.map(\.value)
            let normalized = nodes.map(\.normalizedPath)
            let matches = zip(test.results, test.paths).contains { $0.0 == values && $0.1 == normalized }
            if !matches {
                failures.append(
                    "\(test.name): \(test.selector) gave \(values.map(\.jsonText)) at \(normalized), expected \(test.results.first?.map(\.jsonText) ?? [])"
                )
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failure(s):\n\(failures.prefix(40).joined(separator: "\n"))")
        #expect(evaluated == JSONPathComplianceTests.expectedEvaluated)
        #expect(refusedInvalid == JSONPathComplianceTests.expectedInvalid)
        #expect(refusedUnsupported == JSONPathComplianceTests.expectedUnsupported)
    }

    /// Pinned so a parser change that starts refusing or accepting a case shows up as a count change.
    static let expectedEvaluated = 383
    static let expectedInvalid = 249
    static let expectedUnsupported = 83
}

struct JSONPathParserTests {
    private func parseError(_ text: String) -> JSONPathError? {
        do {
            _ = try JSONPath(text)
            return nil
        } catch {
            return error as? JSONPathError
        }
    }

    @Test(
        "Malformed paths are refused with the column where they went wrong",
        arguments: [
            ("type", "a path starts with '$', e.g. '$.type'", 1),
            ("$.items[].qty", "expected an index, a quoted name, '*', a slice or a filter", 9),
            ("$. a", "no whitespace is allowed after '.'", 3),
            ("$.a ", "trailing whitespace", 5),
            ("$['a'", "expected ']'", 6),
            ("$.items[01]", "an integer cannot have a leading zero", 9),
            ("$[?@.a == @.*]", "only a singular query (names and indexes only) can be compared", 11),
            ("$[?1]", "a literal on its own is not a test; compare it with a query", 4),
        ])
    func malformed(path: String, message: String, column: Int) throws {
        let error = try #require(parseError(path))
        #expect(error.kind == .invalid)
        #expect(error.message == message)
        #expect(error.column == column)
    }

    @Test("Function extensions are refused as unsupported, not as invalid")
    func functionsUnsupported() throws {
        let error = try #require(parseError("$.items[?length(@.tags) > 1]"))
        #expect(error.kind == .unsupported)
        #expect(error.message == "function extensions are not supported: length()")
        #expect(error.column == 10)
    }

    @Test("Filters nest up to 64 levels")
    func filterNesting() throws {
        func path(_ parentheses: Int) -> String {
            "$[?" + String(repeating: "(", count: parentheses) + "@" + String(repeating: ")", count: parentheses) + "]"
        }
        #expect(parseError(path(63)) == nil)
        let refused = try #require(parseError(path(64)))
        #expect(refused.message == "nested more than 64 levels deep")
    }

    @Test("Literal names in segments, and names compared inside filters, are reported for credential checks")
    func memberNames() throws {
        #expect(try JSONPath("$.user['password']").literalMemberNames == ["user", "password"])
        #expect(try JSONPath("$..token").literalMemberNames == ["token"])
        #expect(try JSONPath("$.a[?@.b == 1]").usesFilters)
        #expect(try !JSONPath("$.a[*]").usesFilters)
        #expect(try JSONPath("$[?@.password == 'x']").comparedMemberNames == ["password"])
        #expect(try JSONPath("$[?@.token.value >= 'h']").comparedMemberNames == ["token", "value"])
        #expect(try JSONPath("$[?$.secret == @.a]").comparedMemberNames == ["secret", "a"])
        #expect(try JSONPath("$[?@.items[?@.password != 1]]").comparedMemberNames == ["items", "password"])
        #expect(try JSONPath("$[?@.token[?@ == 'abc']]").comparedMemberNames == ["token"])
        #expect(try JSONPath("$[?$.token[?@ == 1]]").comparedMemberNames == ["token"])
        #expect(try JSONPath("$[?@.token[?@]]").comparedMemberNames.isEmpty)
        #expect(try JSONPath("$[?!(@.a == 1) || @.b < 2]").comparedMemberNames == ["a", "b"])
        #expect(try JSONPath("$[?@.password]").comparedMemberNames.isEmpty)
    }
}

struct JSONPathNodeTests {
    @Test("Nodes report normalized and readable paths and every member name on the way")
    func paths() throws {
        let document = try JSONValue.parse(#"{"items":[{"qty":1},{"qty":2}],"content-type":"x","o'k":true}"#)
        #expect(
            try JSONPath("$.items[*].qty").select(in: document).map(\.readablePath) == [
                "$.items[0].qty", "$.items[1].qty",
            ])
        #expect(try JSONPath("$['content-type']").select(in: document).map(\.readablePath) == ["$['content-type']"])
        #expect(try JSONPath("$[\"o'k\"]").select(in: document).map(\.normalizedPath) == [#"$['o\'k']"#])
        #expect(try JSONPath("$.items[1].qty").select(in: document).first?.memberNames == ["items", "qty"])
        #expect(try JSONPath("$").select(in: document).first?.memberNames == [])
        #expect(try JSONPath("$[0]").select(in: .array([.null])).first?.memberNames == [])
    }

    @Test(
        "Normalized paths escape control characters, quotes and backslashes as RFC 9535 section 2.7 says",
        arguments: [
            ("\u{0B}", #"$['\u000b']"#), ("\u{00}", #"$['\u0000']"#), ("\u{1F}", #"$['\u001f']"#),
            ("\u{7F}", "$['\u{7F}']"), ("\"", #"$['"']"#), ("\\", #"$['\\']"#), ("\n", #"$['\n']"#),
        ])
    func normalizedEscapes(name: String, expected: String) {
        #expect(JSONPathNode.normalizedPath([.member(name)]) == expected)
    }

    @Test("Readable paths quote names that are not identifiers")
    func readable() {
        #expect(JSONPathNode.readablePath([.member("")]) == "$['']")
        #expect(JSONPathNode.readablePath([.member("é"), .index(0)]) == "$.é[0]")
        #expect(JSONPathNode.readablePath([.member("a b")]) == "$['a b']")
    }

    @Test("Steps compare member names by Unicode scalars")
    func steps() {
        let composed = JSONPathNode.Step.member("\u{E9}")
        let decomposed = JSONPathNode.Step.member("e\u{301}")
        #expect(composed != decomposed)
        #expect(Set([composed, decomposed]).count == 2)
    }
}

struct JSONPathEvaluationTests {
    private func nested(_ depth: Int, open: String = "[", close: String = "]", inner: String = "") -> String {
        String(repeating: open, count: depth) + inner + String(repeating: close, count: depth)
    }

    private func workLimit(_ path: String, _ document: JSONValue) throws -> Bool {
        do {
            _ = try JSONPath(path).select(in: document)
            return false
        } catch let error as JSONPathEvaluationError {
            return error.kind == .workLimitExceeded
        }
    }

    @Test("Repeated descendant segments stop at the work limit instead of exhausting memory")
    func repeatedDescendants() throws {
        let document = try JSONValue.parse(nested(60))
        #expect(try workLimit("$..*..*..*..*..*", document))
    }

    @Test("Comparisons are charged by the length of what they compare")
    func longComparisons() throws {
        let zeros = Array(repeating: "0", count: 1_000).joined(separator: ",")
        let long = String(repeating: "x", count: 400_000)
        let strings = try JSONValue.parse(#"{"a":[\#(zeros)],"b":"\#(long)","c":"\#(long)"}"#)
        #expect(try workLimit("$.a[?$.b == $.c]", strings))
        #expect(try workLimit("$.a[?$.b < $.c]", strings))
        #expect(throws: JSONParseError.self) {
            try JSONValue.parse("1." + String(repeating: "7", count: JSONNumber.maximumLength))
        }
    }

    @Test("Every filter term is charged")
    func filterTerms() throws {
        let document = JSONValue.array(Array(repeating: .number(JSONNumber(0)), count: 100_000))
        let terms = Array(repeating: "@.a<1", count: 50).joined(separator: "||")
        #expect(try workLimit("$[?\(terms)]", document))
    }

    @Test("A '$' query restarted inside deep filters stops at the recursion limit")
    func recursionLimit() throws {
        let document = try JSONValue.parse(nested(62, open: #"{"a":"#, close: "}", inner: #"{"b":1}"#))
        #expect(throws: JSONPathEvaluationError(kind: .recursionLimitExceeded, path: nil)) {
            _ = try JSONPath("$..[?@.b && $..[?@.b && $..[?@.b]]]").select(in: document)
        }
    }

    @Test("Filters that compare whole documents stop at the work limit")
    func quadraticEquality() throws {
        let document = JSONValue.array(Array(repeating: .number(JSONNumber(0)), count: 20_000))
        #expect(try workLimit("$[?$ == $]", document))
    }

    @Test("A '$' query inside a filter is evaluated once per evaluation, so nesting stays linear")
    func absoluteQueriesCached() throws {
        let document = JSONValue.array(Array(repeating: .number(JSONNumber(0)), count: 2_000))
        let nodes = try JSONPath("$[?$[?$[?$[?@ == 1]]]]").select(in: document)
        #expect(nodes.isEmpty)
        let matching = try JSONPath("$[?$[?$[?$[?@ == 0]]]]").select(in: document)
        #expect(matching.count == 2_000)
    }

    @Test("A descendant search over a wide body stays within the default limit")
    func wideDescendants() throws {
        let document = try JSONValue.parse(
            nested(60, inner: Array(repeating: "0", count: 50_000).joined(separator: ",")))
        #expect(try JSONPath("$..x").select(in: document).isEmpty)
    }

    @Test("Stopping early skips the rest of the work")
    func stopsEarly() throws {
        let document = JSONValue.array(Array(repeating: .number(JSONNumber(1)), count: 100_000))
        var seen = 0
        try JSONPath("$..*").forEachNode(in: document, options: JSONPathEvaluationOptions(maximumWork: 50)) { _ in
            seen += 1
            return seen < 3
        }
        #expect(seen == 3)
    }

    private func redactionOptions(_ paths: Set<String>) -> JSONPathEvaluationOptions {
        JSONPathEvaluationOptions(
            isRedacted: { paths.contains($0.normalizedPath) },
            containsRedacted: { node in
                let path = node.normalizedPath
                return paths.contains { $0 != path && $0.hasPrefix(path) }
            })
    }

    @Test("A filter comparison that could depend on a redacted value is refused; selecting or testing it is not")
    func redactedComparisons() throws {
        let document = try JSONValue.parse(#"[{"password":"[redacted]","name":"a"},{"name":"b"}]"#)
        let options = redactionOptions(["$[0]['password']"])
        for path in ["$[?@.password == 'x']", "$[?@.password != 'x']", "$[?@.password >= 'h']"] {
            #expect(throws: JSONPathEvaluationError(kind: .redactedValueCompared, path: "$[0].password")) {
                _ = try JSONPath(path).select(in: document, options: options)
            }
        }
        #expect(throws: JSONPathEvaluationError(kind: .redactedValueCompared, path: "$[0]")) {
            _ = try JSONPath("$[?@ == $[1]]").select(in: document, options: options)
        }
        #expect(try JSONPath("$[?@ == 'x']").select(in: document, options: options).isEmpty)
        #expect(try JSONPath("$[?@ != null]").select(in: document, options: options).count == 2)
        #expect(try JSONPath("$[?@.password]").select(in: document, options: options).count == 1)
        #expect(try JSONPath("$[*].password").select(in: document, options: options).count == 1)
        #expect(try JSONPath("$[?@.name == 'b']").select(in: document, options: options).count == 1)
    }
}

struct JSONValueTests {
    private func number(_ text: String) throws -> JSONNumber {
        guard case .number(let number) = try JSONValue.parse(text) else {
            Issue.record("\(text) is not a number")
            return JSONNumber(0)
        }
        return number
    }

    @Test("Numbers compare by exact value at any size")
    func numbers() throws {
        #expect(try number("1") == number("1.0"))
        #expect(try number("1") == number("1e0"))
        #expect(try number("100") == number("1E2"))
        #expect(try number("-0") == number("0"))
        #expect(try number("-0.0") == number("0"))
        #expect(try number("9007199254740993") != number("9007199254740992"))
        #expect(try number("9223372036854775807") != number("9223372036854775808"))
        #expect(try number("9223372036854775807") < number("9223372036854775808"))
        #expect(try number("18446744073709551615") != number("18446744073709551614"))
        #expect(try number("9007199254740993") == number("9007199254740993.0"))
        #expect(try number("9007199254740993") == number("9.007199254740993e15"))
        #expect(try number("1e400") > number("1e399"))
        #expect(try number("1e-400") > number("0"))
        #expect(try number("-1e-400") < number("0"))
        #expect(try number("-2.5") < number("-2.25"))
        #expect(try number("0.05") == number("5e-2"))
        #expect(try JSONValue.parse("\"1\"") != JSONValue.parse("1"))
    }

    @Test("Integers are recognized whatever their spelling")
    func integers() throws {
        #expect(try number("1e30").isInteger)
        #expect(try number("1.0").isInteger)
        #expect(try number("-0").isInteger)
        #expect(try !number("1.5").isInteger)
        #expect(try !number("1e-1").isInteger)
        #expect(try number("1e3").integerValue == 1000)
        #expect(try number("-7.0").integerValue == -7)
        #expect(try number("1e19").integerValue == nil)
        #expect(try number("9223372036854775807").integerValue == Int64.max)
    }

    @Test("Numbers JSON cannot spell are refused")
    func unspellable() {
        #expect(JSONNumber(Double.nan) == nil)
        #expect(JSONNumber(Double.infinity) == nil)
        #expect(JSONNumber(1e20)?.text == "1e+20")
        #expect(JSONNumber(2.0)?.text == "2")
        #expect(throws: JSONParseError.self) { try JSONValue.parse("1e1000000001") }
    }

    @Test("Objects compare without regard to member order, and keep their order when written")
    func objects() throws {
        let value = try JSONValue.parse(#"{"b":1,"a":[true,null,"x"],"n":1.50}"#)
        #expect(value == (try JSONValue.parse(#"{"a":[true,null,"x"],"n":1.5,"b":1}"#)))
        #expect(value.jsonText == #"{"b":1,"a":[true,null,"x"],"n":1.50}"#)
    }

    @Test("Large objects compare by member name, in any order")
    func largeObjects() {
        let members = (0..<200).map { JSONObject.Member(name: "m\($0)", value: .number(JSONNumber(Int64($0)))) }
        let forward = JSONValue.object(JSONObject(members: members))
        let reversed = JSONValue.object(JSONObject(members: members.reversed()))
        var changed = members
        changed[150] = JSONObject.Member(name: "m150", value: .null)
        #expect(forward == reversed)
        #expect(forward != .object(JSONObject(members: changed)))
    }

    @Test("Strings compare by Unicode scalars, not canonical equivalence")
    func scalars() {
        #expect(JSONValue.string("\u{E9}") != JSONValue.string("e\u{301}"))
        #expect(JSONValue.order(.string("2026-01-02"), .string("2026-01-10")) == .orderedAscending)
        #expect(JSONValue.order(.string("a"), .number(JSONNumber(1))) == nil)
    }

    @Test(
        "Escapes decode, and unpaired surrogates become U+FFFD",
        arguments: [
            (#""\ud83d\ude00""#, "\u{1F600}"), (#""\ud800""#, "\u{FFFD}"), (#""\udc00""#, "\u{FFFD}"),
            (#""\ud800\u0041""#, "\u{FFFD}A"), (#""\u0000""#, "\u{0}"), (#""a\/b""#, "a/b"),
        ])
    func escapes(text: String, expected: String) throws {
        #expect(try JSONValue.parse(text) == .string(expected))
    }

    @Test(
        "Text that is not JSON is refused",
        arguments: ["", "{", "[1,]", "01", "1.", "{\"a\" 1}", "\"\u{01}\"", "tru", "1 2", "{'a':1}", "\"\\x\""])
    func refused(text: String) {
        #expect(throws: JSONParseError.self) { try JSONValue.parse(text) }
    }

    @Test(
        "Bytes that are not UTF-8 are refused",
        arguments: [
            [0x22, 0xFF, 0x22], [0x22, 0xC0, 0xAF, 0x22], [0x22, 0xED, 0xA0, 0x80, 0x22], [0x22, 0xE2, 0x82],
        ]
            as [[UInt8]])
    func invalidUTF8(bytes: [UInt8]) {
        #expect(throws: JSONParseError.self) { try JSONValue.parse(Data(bytes)) }
    }

    @Test("A leading byte order mark is skipped")
    func byteOrderMark() throws {
        #expect(try JSONValue.parse(Data([0xEF, 0xBB, 0xBF]) + Data(#"{"a":1}"#.utf8)).jsonText == #"{"a":1}"#)
    }

    @Test("A repeated member name keeps its first position and its last value, however it is spelled")
    func duplicates() throws {
        #expect(try JSONValue.parse(#"{"a":1,"b":2,"a":3}"#).jsonText == #"{"a":3,"b":2}"#)
        #expect(try JSONValue.parse(#"{"a":1,"\u0061":2}"#).jsonText == #"{"a":2}"#)
        let object = JSONObject(members: [.init(name: "a", value: .null), .init(name: "a", value: .bool(true))])
        #expect(object.members == [.init(name: "a", value: .bool(true))])
    }

    @Test("Nesting is limited to 64 levels")
    func depthBoundary() throws {
        _ = try JSONValue.parse(String(repeating: "[", count: 64) + String(repeating: "]", count: 64))
        #expect(throws: JSONParseError.self) {
            try JSONValue.parse(String(repeating: "[", count: 65) + String(repeating: "]", count: 65))
        }
        #expect(throws: JSONParseError.self) {
            try JSONValue.parse(String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000))
        }
    }

    /// Runs `work` on a thread with the 512 KB stack macOS gives every secondary thread.
    private func onSmallStack(_ work: @escaping @Sendable () -> Bool) -> Bool {
        let result = LockedFlag()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.set(work())
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        return result.value
    }

    @Test("Documents at the nesting limit parse, evaluate, compare, print and redact on a 512 KB stack")
    func smallStack() {
        let depth = JSONValue.maximumDepth
        let objects = String(repeating: #"{"a":"#, count: depth) + "1" + String(repeating: "}", count: depth)
        let mixed =
            String(repeating: #"{"a":["#, count: depth / 2) + "1" + String(repeating: "]}", count: depth / 2)
        let longPath = "$" + String(repeating: ".a", count: depth - 1) + "[?@ == 1]"
        let restarts = "$..[?@.a && $..[?@.a && $..[?@.a && $..[?@.a]]]]"
        for text in [objects, mixed] {
            let survived = onSmallStack {
                guard let value = try? JSONValue.parse(text), let copy = try? JSONValue.parse(text) else {
                    return false
                }
                guard let nodes = try? JSONPath("$..*").select(in: value), nodes.count == depth else { return false }
                guard (try? JSONPath("$..[?@.a == 2]").select(in: value)) != nil else { return false }
                guard (try? JSONPath(longPath).select(in: value)) != nil else { return false }
                do {
                    _ = try JSONPath(restarts).select(in: value)
                } catch {
                    guard (error as? JSONPathEvaluationError)?.kind == .recursionLimitExceeded else { return false }
                }
                let redacted = value.redacting(with: .null) { $0.value == .number(JSONNumber(1)) }
                return value == copy && value.jsonText == text && redacted.redacted.count == 1
            }
            #expect(survived)
        }
    }

    @Test("Codable keeps types and exact numbers, and refuses deep nesting")
    func codable() throws {
        let text = #"[true,1,1.0,12345678901234567890,0.1,"x",null,{"b":1,"a":2}]"#
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(decoded == (try JSONValue.parse(text)))
        guard case .array(let elements) = decoded else {
            Issue.record("not an array")
            return
        }
        #expect(elements[0] == .bool(true))
        #expect(elements[1] == .number(JSONNumber(1)))
        let roundTrip = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(decoded))
        #expect(roundTrip == decoded)
        let deep = String(repeating: "[", count: 100) + String(repeating: "]", count: 100)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(JSONValue.self, from: Data(deep.utf8)) }
    }

    @Test("Redacting replaces the chosen nodes and reports where they were")
    func redacting() throws {
        let value = try JSONValue.parse(#"{"user":{"password":"p","name":"n"},"tokens":[{"token":{"v":1}}]}"#)
        let result = value.redacting(with: .string("[redacted]")) { node in
            guard case .member(let name)? = node.location.last else { return false }
            return name == "password" || name == "token"
        }
        #expect(
            result.value.jsonText
                == #"{"user":{"password":"[redacted]","name":"n"},"tokens":[{"token":"[redacted]"}]}"#)
        #expect(result.redacted.map(\.normalizedPath) == ["$['user']['password']", "$['tokens'][0]['token']"])
        #expect(result.redacted.map(\.value) == [.string("p"), try JSONValue.parse(#"{"v":1}"#)])
    }
}

/// A flag one thread sets and another reads after a semaphore orders them.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ newValue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        stored = newValue
    }
}
