import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqRuntime

struct RequestQueryComparisonTests {
    private static let jwt = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ."

    /// A history row for `GET /v1/me`, with whatever was captured.
    private func row(
        _ id: String, status: Int = 200, headers: [(String, String)] = [], query: String? = nil,
        claims: [String: String]? = nil, body: String? = nil, names: CredentialNames = .builtIn
    ) -> RequestTrace {
        RequestTrace(
            id: id, timestamp: 1, method: "GET", path: "/v1/me", endpoint: "GET /v1/me", status: status,
            variant: "ok", reason: "declared default", callNumber: 1,
            addons: claims.map { ["jwt-claims": $0] },
            requestBody: body.map {
                CapturedBody.capture(
                    Data($0.utf8), limit: 10_000, contentType: "application/json", credentialNames: names)
            },
            requestHeaders: headers.map { CapturedHeader.capture(name: $0.0, value: $0.1, credentialNames: names) },
            requestQuery: query.map { CapturedQueryParameter.captureAll($0, credentialNames: names) })
    }

    private func evaluate(_ query: RequestQuery, _ rows: [RequestTrace]) throws -> RequestQueryResult {
        try query.validate(headerCaptureEnabled: true, queryCaptureEnabled: true, bodyCaptureEnabled: true)
        return try query.evaluate(rows)
    }

    private func refusal(_ query: RequestQuery, captures: Bool = true) -> String? {
        do {
            try query.validate(
                headerCaptureEnabled: captures, queryCaptureEnabled: captures, bodyCaptureEnabled: captures)
            return nil
        } catch {
            return (error as? RequestQueryError)?.description
        }
    }

    // MARK: - distinct

    @Test("The driving case: a retry with a new token passes, the same token fails without echoing it")
    func tokenRefresh() throws {
        let query = RequestQuery(endpoint: "GET /v1/me", times: 2, distinct: ["header:Authorization"])
        let refreshed = try evaluate(
            query,
            [
                row("1", status: 401, headers: [("Authorization", "Bearer old-token")]),
                row("2", headers: [("Authorization", "Bearer new-token")]),
            ])
        #expect(refreshed.ok)
        #expect(refreshed.failedComparisons.isEmpty)

        let same = try evaluate(
            query,
            [
                row("1", status: 401, headers: [("Authorization", "Bearer old-token")]),
                row("2", headers: [("Authorization", "Bearer old-token")]),
            ])
        let fingerprint = CapturedHeader.fingerprint(of: "old-token")
        #expect(!same.ok)
        #expect(
            same.failedComparisons == [
                RequestQueryFailedComparison(
                    check: "distinct", key: "header:authorization",
                    reason:
                        "#1 GET /v1/me → 401 and #2 GET /v1/me → 200 sent the same value (fingerprint \(fingerprint))",
                    requests: ["1", "2"])
            ])
        #expect(
            same.message == """
                Expected exactly 2 request(s) to GET /v1/me matching [distinct header:authorization], found 2, but header:authorization is not distinct.
                Not distinct:
                  header:authorization: #1 GET /v1/me → 401 and #2 GET /v1/me → 200 sent the same value (fingerprint \(fingerprint))
                """)
        #expect(!same.message.contains("old-token"))
    }

    @Test("All values must differ, not only neighbours; each source is read")
    func sources() throws {
        let pages = try evaluate(
            RequestQuery(distinct: ["query:page"]),
            [row("1", query: "page=1"), row("2", query: "page=2"), row("3", query: "page=1")])
        #expect(pages.failedComparisons.first?.requests == ["1", "3"])
        #expect(
            pages.failedComparisons.first?.reason
                == #"#1 GET /v1/me → 200 and #3 GET /v1/me → 200 sent the same value ("1")"#)

        let claims = try evaluate(
            RequestQuery(times: 2, distinct: ["claim:jti"]),
            [row("1", claims: ["jti": "a"]), row("2", claims: ["jti": "b"])])
        #expect(claims.ok)

        let bodies = try evaluate(
            RequestQuery(times: 2, distinct: ["body:$.id"]),
            [row("1", body: #"{"id":1}"#), row("2", body: #"{"id":1.0}"#)])
        #expect(bodies.failedComparisons.first?.reason.hasSuffix("sent the same value (1)") == true)
    }

    @Test("Redacted values compare by fingerprint, also against a value stored before its name became a credential")
    func redactedAndMixedForms() throws {
        let leaves = try evaluate(
            RequestQuery(times: 2, distinct: ["body:$.password"]),
            [row("1", body: #"{"password":"hunter2"}"#), row("2", body: #"{"password":"hunter2"}"#)])
        #expect(
            leaves.failedComparisons.first?.reason.contains("fingerprint \(CapturedHeader.fingerprint(of: "hunter2"))")
                == true)

        let listed = CredentialNames(extraHeaders: ["X-Session-Ref"])
        let mixed = try evaluate(
            RequestQuery(times: 2, distinct: ["header:X-Session-Ref"]),
            [
                row("1", headers: [("X-Session-Ref", "abc")]),
                row("2", headers: [("X-Session-Ref", "abc")], names: listed),
            ])
        #expect(!mixed.ok)

        let schemes = try evaluate(
            RequestQuery(times: 2, distinct: ["header:Authorization"]),
            [row("1", headers: [("Authorization", "Bearer x")]), row("2", headers: [("Authorization", "Basic x")])])
        #expect(!schemes.ok)
    }

    @Test(
        "A row without exactly one comparable value fails the check, naming the row",
        arguments: [
            ("header:X-Trace", "#2 GET /v1/me → 200 sent no x-trace header"),
            (
                "claim:jti",
                "#2 GET /v1/me → 200 recorded no jti claim: enable the jwt-claims add-on and list jti under trace_claims"
            ),
            ("body:$.user", "#2 GET /v1/me → 200 $.user is an object"),
            ("query:id", "#2 GET /v1/me → 200 sent query parameter id 2 times"),
            (
                "query:missing",
                "#1 GET /v1/me → 200 sent no query parameter missing, and 1 more request(s) have no value"
            ),
            (
                "body:$.nothing",
                "#1 GET /v1/me → 200 body selected nothing at $.nothing, and 1 more request(s) have no value"
            ),
            ("body:$.list", "#2 GET /v1/me → 200 $.list is an array"),
        ])
    func unavailable(key: String, reason: String) throws {
        let result = try evaluate(
            RequestQuery(times: 2, distinct: [key]),
            [
                row(
                    "1", headers: [("X-Trace", "t1")], query: "id=1", claims: ["jti": "a"],
                    body: #"{"user":1,"list":1}"#),
                row("2", query: "id=2&id=3", claims: [:], body: #"{"user":{"id":1},"list":[1]}"#),
            ])
        #expect(!result.ok)
        #expect(result.failedComparisons.first?.reason == reason)
        #expect(result.failedComparisons.first?.requests.last == "2")
    }

    @Test("One row compares nothing: without times it is not ok, and times 0 or 1 is refused")
    func twoRows() throws {
        let one = try evaluate(RequestQuery(distinct: ["query:page"]), [row("1", query: "page=1")])
        #expect(!one.ok)
        #expect(one.message.hasPrefix("Expected at least 2 request(s)"))
        #expect(
            refusal(RequestQuery(times: 1, distinct: ["query:page"]))
                == "distinct compares matched requests with each other; times must be 2 or more, or omitted")
        #expect(
            refusal(RequestQuery(times: 0, increasing: ["claim:iat"]))
                == "increasing compares matched requests with each other; times must be 2 or more, or omitted")
    }

    @Test("An undecided row blocks the verdict even without times")
    func undecidedBlocks() throws {
        let truncated = RequestTrace(
            id: "3", timestamp: 1, method: "GET", path: "/v1/me", endpoint: "GET /v1/me", status: 200, variant: nil,
            reason: "r", callNumber: 3,
            requestBody: CapturedBody.capture(Data(#"{"type":"x","pad":"0123456789"}"#.utf8), limit: 10),
            requestQuery: CapturedQueryParameter.captureAll("page=3"))
        let result = try evaluate(
            RequestQuery(body: [BodyPredicate(path: "$.type")], distinct: ["query:page"]),
            [
                row("1", query: "page=1", body: #"{"type":"a"}"#), row("2", query: "page=2", body: #"{"type":"b"}"#),
                truncated,
            ])
        #expect(result.count == 2)
        #expect(!result.ok)
    }

    @Test("Unattributed rows counted with includeUnattributed fail a claim key by name")
    func unattributed() throws {
        let anonymous = row("2", claims: nil)
        let query = RequestQuery(
            claims: ["sub": "u1"], scope: .sessionless, includeUnattributed: true, distinct: ["claim:jti"])
        let result = try query.evaluate([row("1", claims: ["sub": "u1", "jti": "a"]), anonymous])
        #expect(result.failedComparisons.first?.reason.contains("#2 GET /v1/me → 200 recorded no jti claim") == true)
    }

    // MARK: - increasing

    @Test("increasing compares numbers in recording order and fails ties")
    func increasing() throws {
        let rising = try evaluate(
            RequestQuery(times: 2, increasing: ["claim:iat"]),
            [row("1", claims: ["iat": "9"]), row("2", claims: ["iat": "10"])])
        #expect(rising.ok)
        let tie = try evaluate(
            RequestQuery(times: 2, increasing: ["claim:iat"]),
            [row("1", claims: ["iat": "100"]), row("2", claims: ["iat": "100"])])
        #expect(
            tie.failedComparisons.first?.reason
                == #"#1 GET /v1/me → 200 sent "100" and #2 GET /v1/me → 200 sent "100", which is not greater"#)
        #expect(tie.message.contains("Not increasing:"))
    }

    @Test(
        "increasing refuses values with no order",
        arguments: [
            (
                #"{"n":true}"#, #"{"n":false}"#, "body:$.n",
                #"#1 GET /v1/me → 200 sent true, a boolean, which has no order"#
            ),
            (
                #"{"n":1}"#, #"{"n":"2"}"#, "body:$.n",
                "values mix numbers and strings: #1 GET /v1/me → 200 sent a number, #2 GET /v1/me → 200 a string"
            ),
            (
                #"{"n":"b"}"#, #"{"n":"a"}"#, "body:$.n",
                #"#1 GET /v1/me → 200 sent "b" and #2 GET /v1/me → 200 sent "a", which is not greater"#
            ),
        ])
    func unordered(first: String, second: String, key: String, reason: String) throws {
        let result = try evaluate(
            RequestQuery(times: 2, increasing: [key]), [row("1", body: first), row("2", body: second)])
        #expect(result.failedComparisons.first?.reason == reason)
    }

    @Test("Text compares only as an exact JSON number", arguments: ["007", "+5", " 5", "abc", "\"5\""])
    func notNumbers(text: String) throws {
        let result = try evaluate(
            RequestQuery(times: 2, increasing: ["claim:n"]),
            [row("1", claims: ["n": "1"]), row("2", claims: ["n": text])])
        #expect(result.failedComparisons.first?.reason.hasSuffix("which is not a number") == true)
    }

    @Test("A credential key cannot be increasing; a value redacted for holding a JWT fails the check")
    func increasingRedacted() throws {
        #expect(
            refusal(RequestQuery(increasing: ["header:Authorization"]))
                == "increasing[0]: header:authorization is a credential and keeps only a fingerprint, which has no order"
        )
        let result = try evaluate(
            RequestQuery(times: 2, increasing: ["header:X-Ref"]),
            [row("1", headers: [("X-Ref", "1")]), row("2", headers: [("X-Ref", Self.jwt)])])
        #expect(
            result.failedComparisons.first?.reason == "#2 GET /v1/me → 200 holds a redacted value, which has no order")
    }

    @Test("The same key may appear in both lists")
    func bothLists() throws {
        let result = try evaluate(
            RequestQuery(times: 2, distinct: ["query:n"], increasing: ["query:n"]),
            [row("1", query: "n=2"), row("2", query: "n=1")])
        #expect(result.failedComparisons.map(\.check) == ["increasing"])
    }

    // MARK: - Refusals

    @Test(
        "Keys that cannot be answered are refused with a precise message",
        arguments: [
            (
                ["Authorization"],
                "distinct[0]: 'Authorization' is not a key; use header:<name>, query:<name>, claim:<name> or body:<path>"
            ),
            (
                ["cookie:a"],
                "distinct[0]: 'cookie:a' is not a key; use header:<name>, query:<name>, claim:<name> or body:<path>"
            ),
            (
                ["header:"],
                "distinct[0]: 'header:' is not a key; use header:<name>, query:<name>, claim:<name> or body:<path>"
            ),
            (["header:Cookie"], "distinct[0]: the cookie header keeps only cookie names, so it cannot be compared"),
            (
                ["body:$.items[*].id"],
                "distinct[0]: body path '$.items[*].id' can select several values; use names and indexes only"
            ),
            (["query:a", "query:a"], "distinct[1] repeats distinct[0]"),
            (Array((0..<9).map { "query:k\($0)" }), "distinct takes at most 8 keys"),
            ([], "distinct must be a non-empty array of keys such as \"header:Authorization\""),
        ])
    func refusals(keys: [String], message: String) {
        #expect(refusal(RequestQuery(distinct: keys)) == message)
        #expect(
            refusal(RequestQuery(increasing: keys)) == message.replacingOccurrences(of: "distinct", with: "increasing"))
    }

    @Test("Keys need their capture flag")
    func captureFlags() {
        #expect(
            refusal(RequestQuery(distinct: ["header:Authorization"]), captures: false)
                == RequestQueryError.headerCaptureDisabled.description)
        #expect(
            refusal(RequestQuery(distinct: ["query:a"]), captures: false)
                == RequestQueryError.queryCaptureDisabled.description)
        #expect(
            refusal(RequestQuery(distinct: ["body:$.a"]), captures: false)
                == RequestQueryError.bodyCaptureDisabled.description)
        #expect(refusal(RequestQuery(distinct: ["claim:jti"]), captures: false) == nil)
    }

    @Test("Over HTTP: mistyped lists are refused, null means absent, and failed comparisons come back")
    func overHTTP() async throws {
        let store = InMemoryMockStore()
        await store.register(makeTestEndpoint(method: .get, path: "/v1/items"))
        let app = try await buildApp(store: store, captureRequestQuery: true)
        defer { await app.shutdownAfterTest() }
        for page in ["1", "1"] { try await app.test(.get, "/v1/items?page=\(page)") { _ async in } }
        var status: HTTPResponse.Status = .ok
        var reason = ""
        var result: RequestQueryResult?
        for (body, expected) in [
            (#"{"distinct":"query:page"}"#, HTTPResponse.Status.badRequest), (#"{"distinct":["a",1]}"#, .badRequest),
            (#"{"distinct":[]}"#, .badRequest), (#"{"increasing":{"a":1}}"#, .badRequest),
            (#"{"distinct":null,"times":2}"#, .ok),
            (#"{"endpoint":"GET /v1/items","distinct":["query:page"]}"#, .ok),
        ] {
            try await app.test(
                .post, "/_admin/requests/query", headers: ["Content-Type": "application/json"],
                body: Data(string: body)
            ) { res async in
                status = res.status
                reason = (try? res.content.decode(ErrorResponse.self).error) ?? ""
                result = try? res.content.decode(RequestQueryResult.self)
            }
            #expect(status == expected, "\(body): \(reason)")
        }
        #expect(result?.failedComparisons.first?.key == "query:page")
    }

    // MARK: - Review additions

    @Test("Values are never echoed when a key mixes forms or is now a credential")
    func noCredentialEcho() throws {
        let listed = CredentialNames(extraHeaders: ["X-Session-Ref"])
        let mixed = try evaluate(
            RequestQuery(times: 2, distinct: ["header:X-Session-Ref"]),
            [
                row("1", headers: [("X-Session-Ref", "secret-abc")]),
                row("2", headers: [("X-Session-Ref", "secret-abc")], names: listed),
            ])
        #expect(
            mixed.failedComparisons.first?.reason.hasSuffix(
                "(fingerprint \(CapturedHeader.fingerprint(of: "secret-abc")))") == true)
        #expect(!mixed.message.contains("secret-abc"))
        let bodies = [row("1", body: #"{"pin":"1234"}"#), row("2", body: #"{"pin":"1234"}"#)]
        let plain = try RequestQuery(times: 2, distinct: ["body:$.pin"]).evaluate(bodies)
        #expect(plain.failedComparisons.first?.reason.hasSuffix(#"("1234")"#) == true)
        let listedPin = try RequestQuery(times: 2, distinct: ["body:$.pin"])
            .evaluate(bodies, credentialNames: CredentialNames(extraQueryParameters: ["pin"]))
        #expect(listedPin.failedComparisons.first?.reason.contains("1234") == false)
        let leaves = try evaluate(
            RequestQuery(times: 2, distinct: ["body:$.password"]),
            [row("1", body: #"{"password":"hunter2"}"#), row("2", body: #"{"password":"hunter2"}"#)])
        #expect(!leaves.message.contains("hunter2"))
    }

    @Test("Stored header values compare by the credential after the scheme")
    func storedSchemes() throws {
        let exempt = CredentialNames(exceptHeaders: ["X-Authorization"])
        let result = try evaluate(
            RequestQuery(times: 2, distinct: ["header:X-Authorization"]),
            [
                row("1", headers: [("X-Authorization", "Bearer x")], names: exempt),
                row("2", headers: [("X-Authorization", "Basic x")], names: exempt),
            ])
        #expect(!result.ok)
    }

    @Test("Bodies and values that cannot be read fail the check with the reason")
    func unreadable() throws {
        func reason(_ second: RequestTrace, key: String = "body:$.id") throws -> String? {
            try evaluate(
                RequestQuery(times: 2, distinct: [key]),
                [row("1", headers: [("X-Long", "a")], query: "q=a", body: #"{"id":1}"#), second]
            ).failedComparisons.first?.reason
        }
        let base = RequestTrace(
            id: "2", timestamp: 1, method: "GET", path: "/v1/me", endpoint: "GET /v1/me", status: 200, variant: nil,
            reason: "r", callNumber: 2)
        let row2 = "#2 GET /v1/me → 200"
        #expect(try reason(base) == "\(row2) cannot be compared: no body")
        var binary = base
        binary.requestBody = CapturedBody.capture(Data([0xFF, 0xFE]), limit: 10)
        #expect(try reason(binary) == "\(row2) cannot be compared: body is binary (2 bytes)")
        var text = base
        text.requestBody = CapturedBody.capture(Data("hello".utf8), limit: 100, contentType: "text/plain")
        #expect(try reason(text)?.hasPrefix("\(row2) cannot be compared: body is not JSON: ") == true)
        var truncated = base
        truncated.requestBody = CapturedBody.capture(Data(#"{"id":1,"pad":"xxxxxxxxxx"}"#.utf8), limit: 8)
        #expect(try reason(truncated) == "\(row2) cannot be compared: body truncated: 8 of 27 bytes captured")
        var withheld = base
        let deep = String(repeating: "[", count: 70) + String(repeating: "]", count: 70)
        withheld.requestBody = CapturedBody.capture(Data(deep.utf8), limit: 1000)
        #expect(try reason(withheld)?.hasPrefix("\(row2) cannot be compared: body not stored: ") == true)
        var long = base
        long.requestHeaders = [CapturedHeader.capture(name: "X-Long", value: String(repeating: "a", count: 300))]
        #expect(
            try reason(long, key: "header:X-Long")
                == "\(row2) cannot be compared: the x-long header was cut at 256 characters")
        var longQuery = base
        longQuery.requestQuery = CapturedQueryParameter.captureAll("q=" + String(repeating: "a", count: 300))
        #expect(
            try reason(longQuery, key: "query:q")
                == "\(row2) cannot be compared: query parameter q was cut at 256 characters")
        var twice = base
        twice.requestHeaders = [
            CapturedHeader.capture(name: "X-Long", value: "a"), CapturedHeader.capture(name: "X-Long", value: "b"),
        ]
        #expect(try reason(twice, key: "header:X-Long") == "\(row2) sent the x-long header 2 times")
        var noFingerprint = base
        noFingerprint.requestHeaders = [CapturedHeader(name: "x-long", value: nil, redacted: true)]
        #expect(
            try reason(noFingerprint, key: "header:X-Long")
                == "\(row2) cannot be compared: the x-long header keeps no fingerprint")
    }

    @Test("increasing accepts numbers in any JSON spelling and ascending strings; the second pair can fail")
    func increasingForms() throws {
        let spellings = try evaluate(
            RequestQuery(times: 3, increasing: ["claim:n"]),
            [row("1", claims: ["n": "-1"]), row("2", claims: ["n": "0.5"]), row("3", claims: ["n": "1e1"])])
        #expect(spellings.ok)
        let strings = try evaluate(
            RequestQuery(times: 2, increasing: ["body:$.d"]),
            [row("1", body: #"{"d":"2026-01-02"}"#), row("2", body: #"{"d":"2026-01-10"}"#)])
        #expect(strings.ok)
        let scalarOrder = try evaluate(
            RequestQuery(times: 2, increasing: ["body:$.d"]),
            [row("1", body: #"{"d":"10"}"#), row("2", body: #"{"d":"9"}"#)])
        #expect(scalarOrder.ok)
        let numberTie = try evaluate(
            RequestQuery(times: 2, increasing: ["body:$.n"]),
            [row("1", body: #"{"n":1.5}"#), row("2", body: #"{"n":1.50}"#)])
        #expect(!numberTie.ok)
        let nulls = try evaluate(
            RequestQuery(times: 2, increasing: ["body:$.n"]),
            [row("1", body: #"{"n":null}"#), row("2", body: #"{"n":1}"#)])
        #expect(nulls.failedComparisons.first?.reason == "#1 GET /v1/me → 200 sent null, which has no order")
        let second = try evaluate(
            RequestQuery(times: 3, increasing: ["claim:n"]),
            [row("1", claims: ["n": "1"]), row("2", claims: ["n": "2"]), row("3", claims: ["n": "2"])])
        #expect(second.failedComparisons.first?.requests == ["2", "3"])
    }

    @Test("distinct reports the rows sharing the first repeated value, and counts the others")
    func distinctReporting() throws {
        let rows =
            (1...12).map { row("\($0)", query: "page=1") } + [row("13", query: "page=2"), row("14", query: "page=2")]
        let result = try evaluate(RequestQuery(distinct: ["query:page"]), rows)
        let reason = try #require(result.failedComparisons.first?.reason)
        #expect(reason.contains("#10 GET /v1/me → 200 and 2 more sent the same value"))
        #expect(reason.hasSuffix("; 1 other value(s) repeat too"))
        #expect(result.failedComparisons.first?.requests.count == 10)
        let passing = try evaluate(
            RequestQuery(times: 2, distinct: ["query:page"]), [row("1", query: "page=1"), row("2", query: "page=2")])
        #expect(passing.message == "Found 2 request(s) matching [distinct query:page], expected exactly 2.")
    }

    @Test("Long keys, invalid body paths and credential increasing keys are refused")
    func moreRefusals() {
        #expect(
            refusal(RequestQuery(distinct: ["query:" + String(repeating: "a", count: 1100)]))
                == "distinct[0]: a key is limited to 1024 characters")
        #expect(refusal(RequestQuery(distinct: ["body:$.a["]))?.hasPrefix("distinct[0]: body path '$.a[': ") == true)
        #expect(
            refusal(RequestQuery(increasing: ["query:access_token"]))
                == "increasing[0]: query:access_token is a credential and keeps only a fingerprint, which has no order")
        #expect(
            refusal(RequestQuery(increasing: ["body:$.user.password"]))
                == "increasing[0]: body:$.user.password is a credential and keeps only a fingerprint, which has no order"
        )
    }

    @Test("Values and keys compare by Unicode scalars, not canonical equivalence")
    func unicode() throws {
        let names = try evaluate(
            RequestQuery(times: 2, distinct: ["body:$.name"]),
            [row("1", body: "{\"name\":\"\u{E9}\"}"), row("2", body: "{\"name\":\"e\u{301}\"}")])
        #expect(names.ok)
        let keys = try evaluate(
            RequestQuery(times: 2, distinct: ["body:$['\u{E9}']", "body:$['e\u{301}']"]),
            [
                row("1", body: "{\"\u{E9}\":1,\"e\u{301}\":7}"),
                row("2", body: "{\"\u{E9}\":2,\"e\u{301}\":7}"),
            ])
        #expect(!keys.ok)
        #expect(keys.failedComparisons.map(\.key) == ["body:$['e\u{301}']"])
    }
}
