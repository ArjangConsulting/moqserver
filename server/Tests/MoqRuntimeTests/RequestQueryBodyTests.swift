import Foundation
import HTTPTypes
import MoqRuntimeTestSupport
import Testing
import Vapor
import VaporTesting

@testable import MoqCore
@testable import MoqRuntime

struct RequestQueryBodyTests {
    private struct Answer {
        let status: HTTPResponse.Status
        let result: RequestQueryResult?
        let error: String?
    }

    private static let jwt = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ."

    private func makeApp(
        captureLimit: Int = 65_536, captureRequestHeaders: Bool = false,
        credentialNames: CredentialNames = .builtIn
    ) async throws -> (Application, InMemoryMockStore) {
        let store = InMemoryMockStore()
        await store.register(makeTestEndpoint(method: .post, path: "/v1/events"))
        await store.register(makeTestEndpoint(method: .post, path: "/v1/login"))
        let app = try await buildApp(
            store: store, requestBodyCaptureLimit: captureLimit, captureRequestHeaders: captureRequestHeaders,
            credentialNames: credentialNames)
        return (app, store)
    }

    private func send(
        _ app: Application, _ body: String, path: String = "/v1/events",
        contentType: String = "application/json", headers: TestHeaders = [:]
    ) async throws {
        var allHeaders = headers
        allHeaders.replaceOrAdd(name: .contentType, value: contentType)
        try await app.test(.post, path, headers: allHeaders, body: Data(string: body)) { _ async in }
    }

    private func send(_ app: Application, bytes: [UInt8]) async throws {
        try await app.test(
            .post, "/v1/events", headers: ["Content-Type": "application/octet-stream"],
            body: Data(bytes)
        ) { _ async in }
    }

    private func ask(_ app: Application, _ json: String, headers: TestHeaders = [:]) async throws -> Answer {
        var answer = Answer(status: .internalServerError, result: nil, error: nil)
        var allHeaders = headers
        allHeaders.replaceOrAdd(name: .contentType, value: "application/json")
        try await app.test(
            .post, "/_admin/requests/query", headers: allHeaders, body: Data(string: json)
        ) { res async in
            let result = res.status == .ok ? try? res.content.decode(RequestQueryResult.self) : nil
            let error = res.status == .ok ? nil : try? res.content.decode(ErrorResponse.self).error
            answer = Answer(status: res.status, result: result, error: error)
        }
        return answer
    }

    /// The result of a query that must be answered.
    private func verdict(_ app: Application, _ json: String) async throws -> RequestQueryResult {
        let answer = try await ask(app, json)
        #expect(answer.status == .ok, "\(answer.error ?? "")")
        return try #require(answer.result)
    }

    /// The reason a query was refused, after checking its status.
    private func refusal(
        _ app: Application, _ json: String, status: HTTPResponse.Status = .badRequest
    ) async throws -> String {
        let answer = try await ask(app, json)
        #expect(answer.status == status)
        return answer.error ?? ""
    }

    private func holds(_ app: Application, _ condition: String) async throws -> Bool {
        try await verdict(app, #"{"endpoint":"POST /v1/events","body":[\#(condition)]}"#).ok
    }

    // MARK: - Matching

    @Test("The driving case: two kinds of call share an endpoint and only one kind is counted")
    func drivingCase() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"type":"view","item":"sku-1"}"#)
        try await send(app, #"{"type":"purchase","item":"sku-1"}"#)
        try await send(app, #"{"type":"view","item":"sku-2"}"#)
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":1,"body":[{"path":"$.type","equals":"purchase"}]}"#)
        #expect(result.ok)
        #expect(result.count == 1)
        #expect(result.undecided.isEmpty)
        #expect(
            result.nearMisses.map(\.failed) == Array(repeating: [#"body $.type = "purchase" (was "view")"#], count: 2))

        let none = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":0,"body":[{"path":"$.type","equals":"refund"}]}"#)
        #expect(none.ok)
    }

    @Test("equals compares booleans, strings, numbers, null, objects without member order, and arrays in order")
    func equalsValues() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(
            app,
            #"{"done":true,"name":"x","n":1,"nil":null,"obj":{"a":1,"b":[1,2]},"arr":[1,2],"id":1234567890123456789,"s":"1","big":123456789012345678901234567890123456789012345678901}"#
        )
        #expect(try await holds(app, #"{"path":"$.done","equals":true}"#))
        #expect(try await holds(app, #"{"path":"$.name","equals":"x"}"#))
        #expect(try await holds(app, #"{"path":"$.n","equals":1.0}"#))
        #expect(try await holds(app, #"{"path":"$.nil","equals":null}"#))
        #expect(try await holds(app, #"{"path":"$.obj","equals":{"b":[1,2],"a":1}}"#))
        #expect(try await !holds(app, #"{"path":"$.arr","equals":[2,1]}"#))
        #expect(try await holds(app, #"{"path":"$.id","equals":1234567890123456789}"#))
        #expect(try await holds(app, #"{"path":"$.big","equals":123456789012345678901234567890123456789012345678901}"#))
        #expect(
            try await !holds(app, #"{"path":"$.big","equals":123456789012345678901234567890123456789012345678900}"#))
        #expect(try await !holds(app, #"{"path":"$.id","equals":1234567890123456788}"#))
        #expect(try await !holds(app, #"{"path":"$.missing","equals":null}"#))
        let typed = try await verdict(app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.s","equals":1}]}"#)
        #expect(typed.nearMisses.first?.failed == [#"body $.s = 1 (was "1", a string)"#])
    }

    @Test("String operators, with and without ignoreCase")
    func stringOperators() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"currency":"EUR","email":"Ann@Example.test"}"#)
        #expect(try await holds(app, #"{"path":"$.currency","in":["USD","EUR"]}"#))
        #expect(try await !holds(app, #"{"path":"$.currency","in":["usd","eur"]}"#))
        #expect(try await holds(app, #"{"path":"$.currency","in":["usd","eur"],"ignoreCase":true}"#))
        #expect(try await holds(app, #"{"path":"$.currency","equals":"eur","ignoreCase":true}"#))
        #expect(try await holds(app, #"{"path":"$.email","contains":"@Example"}"#))
        #expect(try await !holds(app, #"{"path":"$.email","contains":"@example"}"#))
        #expect(try await holds(app, #"{"path":"$.email","contains":"@example","ignoreCase":true}"#))
        #expect(try await holds(app, #"{"path":"$.email","startsWith":"Ann"}"#))
        #expect(try await holds(app, #"{"path":"$.email","startsWith":"ann","ignoreCase":true}"#))
        #expect(try await holds(app, #"{"path":"$.email","endsWith":".test"}"#))
        #expect(try await !holds(app, #"{"path":"$.email","endsWith":"Example"}"#))
        #expect(try await holds(app, #"{"path":"$.email","endsWith":"EXAMPLE.TEST","ignoreCase":true}"#))
        #expect(try await holds(app, #"{"path":"$.email","matchesRegex":"@Example\\.test$"}"#))
        #expect(try await !holds(app, #"{"path":"$.email","matchesRegex":"^ann"}"#))
        #expect(try await holds(app, #"{"path":"$.email","matchesRegex":"^ann","ignoreCase":true}"#))
    }

    @Test("Ordering compares numbers with numbers and strings with strings, never across types")
    func ordering() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"qty":3,"date":"2026-11-29","code":"5"}"#)
        #expect(try await holds(app, #"{"path":"$.qty","gt":2}"#))
        #expect(try await holds(app, #"{"path":"$.qty","gte":3,"lte":3.0}"#))
        #expect(try await !holds(app, #"{"path":"$.qty","lt":3}"#))
        #expect(try await holds(app, #"{"path":"$.date","gt":"2026-11-01","lt":"2026-12-01"}"#))
        #expect(try await !holds(app, #"{"path":"$.code","gt":1}"#))
    }

    @Test("type and length")
    func typeAndLength() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"a":1.0,"b":1.5,"s":"héllo","l":[1,2,3],"o":{"x":1,"y":2},"z":null}"#)
        #expect(try await holds(app, #"{"path":"$.a","type":"integer"}"#))
        #expect(try await !holds(app, #"{"path":"$.b","type":"integer"}"#))
        #expect(try await holds(app, #"{"path":"$.b","type":"number"}"#))
        #expect(try await holds(app, #"{"path":"$.z","type":"null"}"#))
        #expect(try await holds(app, #"{"path":"$.s","length":5}"#))
        #expect(try await holds(app, #"{"path":"$.l","length":3}"#))
        #expect(try await holds(app, #"{"path":"$.o","length":2,"type":"object"}"#))
    }

    @Test("Quantifiers: any, all (false when nothing is selected), none (true when nothing is selected)")
    func quantifiers() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"items":[{"sku":"A1","qty":1},{"sku":"B2","qty":0}],"empty":[]}"#)
        #expect(try await holds(app, #"{"path":"$.items[*].qty","equals":0}"#))
        #expect(try await !holds(app, #"{"path":"$.items[*].qty","gt":0,"quantifier":"all"}"#))
        #expect(try await !holds(app, #"{"path":"$.empty[*]","gt":0,"quantifier":"all"}"#))
        #expect(try await holds(app, #"{"path":"$.items[*].sku","equals":"C3","quantifier":"none"}"#))
        #expect(try await holds(app, #"{"path":"$.empty[*]","equals":1,"quantifier":"none"}"#))
        #expect(try await holds(app, #"{"path":"$.items[?@.sku == 'A1'].qty","equals":1}"#))
        let all = try await verdict(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.items[*].qty","gt":0,"quantifier":"all"}]}"#)
        #expect(all.nearMisses.first?.failed == ["body all $.items[*].qty > 0 ($.items[1].qty was 0)"])
        let none = try await verdict(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.items[*].sku","equals":"A1","quantifier":"none"}]}"#
        )
        #expect(none.nearMisses.first?.failed == [#"body no $.items[*].sku = "A1" (matched at $.items[0].sku)"#])
    }

    @Test("present: a bare path is present, present false means nothing is selected, and a null member is present")
    func presence() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"debug":null,"a":1}"#)
        #expect(try await holds(app, #"{"path":"$.a"}"#))
        #expect(try await holds(app, #"{"path":"$.debug","present":true}"#))
        #expect(try await holds(app, #"{"path":"$.coupon","present":false}"#))
        let found = try await verdict(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.debug","present":false}]}"#)
        #expect(found.nearMisses.first?.failed == ["no body $.debug (found null)"])
        let nothing = try await verdict(app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.b","equals":1}]}"#)
        #expect(nothing.nearMisses.first?.failed == ["body $.b = 1 (path selected nothing)"])
    }

    // MARK: - Rows

    @Test("Rows without a JSON body fail every path condition, including present false")
    func rowsWithoutJSON() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await app.test(.post, "/v1/events") { _ async in }
        try await send(app, "not json", contentType: "text/plain; charset=utf-8")
        try await send(app, bytes: [0xFF, 0xFE, 0x00])
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":0,"body":[{"path":"$.x","present":false}]}"#)
        #expect(result.ok)
        #expect(
            result.nearMisses.map(\.failed) == [
                ["no body $.x (no body)"],
                ["no body $.x (body is not JSON: unexpected character at byte 0 (Content-Type: text/plain))"],
                ["no body $.x (body is binary (3 bytes))"],
            ])
    }

    @Test("Any complete UTF-8 body that parses as JSON qualifies, whatever its Content-Type, BOM included")
    func contentTypeDoesNotGate() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"type":"purchase"}"#, contentType: "application/x-www-form-urlencoded")
        try await send(app, "\u{FEFF}" + #"{"type":"purchase"}"#, contentType: "text/plain")
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":2,"body":[{"path":"$.type","equals":"purchase"}]}"#)
        #expect(result.ok)
    }

    @Test("A truncated body is undecided: an exact times check fails, while one definite match still passes")
    func truncatedRows() async throws {
        let (app, _) = try await makeApp(captureLimit: 24, captureRequestHeaders: true)
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"type":"purchase","padding":"xxxxxxxxxxxxxxxx"}"#)
        let exact = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":0,"body":[{"path":"$.type","equals":"purchase"}]}"#)
        #expect(!exact.ok)
        #expect(exact.undecided.map(\.reason) == ["body truncated: 24 of 48 bytes captured"])
        #expect(
            exact.message == """
                Expected exactly 0 request(s) to POST /v1/events matching [body $.type = "purchase"], found 0, but \
                1 candidate request(s) could not be checked against the body conditions.
                Bodies were truncated: raise serve --capture-request-bodies to at least 48 bytes.
                Could not check:
                  POST /v1/events → 200: body truncated: 24 of 48 bytes captured
                """)

        try await send(app, #"{"type":"purchase"}"#)
        let atLeastOne = try await verdict(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.type","equals":"purchase"}]}"#)
        #expect(atLeastOne.ok)

        let header = try await verdict(
            app,
            #"{"endpoint":"POST /v1/events","times":0,"headers":[{"name":"X-Kind","present":true}],"body":[{"path":"$.type","equals":"purchase"}]}"#
        )
        #expect(header.ok)
        #expect(header.undecided.isEmpty)
        #expect(header.nearMisses.count == 2)
    }

    @Test("Body conditions combine with scope sessionless")
    func sessionless() async throws {
        let (app, store) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        let id = try await store.createRuntimeSession()
        try await send(app, #"{"type":"purchase"}"#)
        try await send(app, #"{"type":"purchase"}"#, headers: ["X-Mock-Session": id])
        let answer = try await ask(
            app, #"{"scope":"sessionless","times":1,"body":[{"path":"$.type","equals":"purchase"}]}"#,
            headers: ["X-Mock-Session": id])
        #expect(answer.result?.ok == true)
    }

    // MARK: - Credentials

    @Test("Credential members are redacted at capture, matched by fingerprint and never compared or echoed")
    func credentials() async throws {
        let (app, store) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"user":"ann","password":"hunter2","refreshToken":"rt-1"}"#, path: "/v1/login")
        let row = try #require(await store.recentRequests().first?.requestBody)
        #expect(row.value == #"{"user":"ann","password":"[redacted]","refreshToken":"[redacted]"}"#)
        #expect(
            row.redactions == [
                BodyRedaction(path: "$['password']", fingerprint: CapturedHeader.fingerprint(of: "hunter2")),
                BodyRedaction(path: "$['refreshToken']", fingerprint: CapturedHeader.fingerprint(of: "rt-1")),
            ])

        let matched = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.password","fingerprintOf":"hunter2"}]}"#)
        #expect(matched.ok)
        let differs = try await verdict(
            app, #"{"endpoint":"POST /v1/login","body":[{"path":"$.password","fingerprintOf":"other"}]}"#)
        #expect(
            differs.nearMisses.first?.failed == ["body $.password fingerprint of the given credential (value differs)"])
        #expect(!differs.message.contains("hunter2") && !differs.message.contains("other"))

        #expect(
            try await refusal(app, #"{"body":[{"path":"$.password","equals":"hunter2"}]}"#)
                == "body[0]: member 'password' is a credential and its value is not compared; use present or fingerprintOf, or exempt the name under redact.except"
        )
        #expect(
            try await refusal(app, #"{"body":[{"path":"$[?@.password == 'x']"}]}"#)
                == "body[0].path: the filter compares credential member 'password', whose value is not compared; test it for existence with [?@.password], or use fingerprintOf on its own path"
        )
        #expect(
            try await refusal(app, #"{"endpoint":"POST /v1/login","body":[{"path":"$.*","equals":"hunter2"}]}"#)
                == "body[0]: $.password holds a redacted credential and its value is not compared; use present or fingerprintOf on the credential's own path, or exempt its name under redact.except"
        )
        #expect(
            try await refusal(
                app, #"{"endpoint":"POST /v1/login","body":[{"path":"$","equals":{"user":"ann"}}]}"#
            )
            .hasPrefix("body[0]: $ holds a redacted credential"))
        #expect(
            try await refusal(app, #"{"endpoint":"POST /v1/login","body":[{"path":"$[?@ == 'x']"}]}"#)
                .hasPrefix("body[0]: $.password holds a redacted credential"))
        let user = try await verdict(app, #"{"endpoint":"POST /v1/login","body":[{"path":"$.user","equals":"ann"}]}"#)
        #expect(user.ok)
        let existence = try await ask(app, #"{"endpoint":"POST /v1/login","body":[{"path":"$[?@.password]"}]}"#)
        #expect(existence.status == .ok, "\(existence.error ?? "")")
    }

    @Test("A credential object keeps its structure: each scalar inside it is redacted and fingerprinted")
    func credentialObjects() async throws {
        let (app, store) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"token":{"value":"abc","ttl":60},"items":[{"id":5}]}"#, path: "/v1/login")
        let row = try #require(await store.recentRequests().first?.requestBody)
        #expect(row.value == #"{"token":{"value":"[redacted]","ttl":"[redacted]"},"items":[{"id":5}]}"#)
        #expect(
            row.redactions == [
                BodyRedaction(path: "$['token']['value']", fingerprint: CapturedHeader.fingerprint(of: "abc")),
                BodyRedaction(path: "$['token']['ttl']", fingerprint: CapturedHeader.fingerprint(of: "60")),
            ])
        let fingerprint = try await verdict(
            app,
            #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.token.value","fingerprintOf":"abc"},{"path":"$.token.scope","present":false}]}"#
        )
        #expect(fingerprint.ok)
        #expect(
            try await refusal(app, #"{"endpoint":"POST /v1/login","body":[{"path":"$.token.value","equals":"abc"}]}"#)
                .hasPrefix("body[0]: $.token.value holds a redacted credential"))
        let descendant = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$..[?@.id == 5]"}]}"#)
        #expect(descendant.ok)
    }

    @Test("An exempt name is stored and compared normally; a JWT under an unlisted name is redacted")
    func exemptionsAndJWTs() async throws {
        let (app, store) = try await makeApp(credentialNames: CredentialNames(exceptQueryParameters: ["password"]))
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"password":"hunter2","note":"\#(Self.jwt)","list":["\#(Self.jwt)"]}"#, path: "/v1/login")
        let row = try #require(await store.recentRequests().first?.requestBody)
        #expect(row.value == #"{"password":"hunter2","note":"[redacted]","list":["[redacted]"]}"#)
        #expect(row.redactions?.compactMap(\.path) == ["$['note']", "$['list'][0]"])
        let equals = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.password","equals":"hunter2"}]}"#)
        #expect(equals.ok)
        let note = try await verdict(
            app,
            #"{"endpoint":"POST /v1/login","body":[{"path":"$.note","fingerprintOf":"wrong"},{"path":"$.list","length":2}]}"#
        )
        #expect(note.nearMisses.first?.failed.last == "body $.list has length 2 (was an array of 1 element(s))")
    }

    // MARK: - Refusals

    @Test("Body conditions need body capture")
    func captureOff() async throws {
        let (app, _) = try await makeApp(captureLimit: 0)
        defer { await app.shutdownAfterTest() }
        #expect(
            try await refusal(app, #"{"body":[{"path":"$.type"}]}"#, status: .conflict)
                == "Body predicates need the server to run with --capture-request-bodies <bytes>")
    }

    @Test(
        "Conditions that cannot be answered are refused with a precise message",
        arguments: [
            (#"{"path":"$.type","equal":"x"}"#, "body[0]: unknown field 'equal'. Did you mean 'equals'?"),
            (#"{"equals":"x"}"#, "body[0]: path is required, e.g. '$.type'"),
            (
                #"{"path":"$.items[].qty"}"#,
                "body[0].path '$.items[].qty': expected an index, a quoted name, '*', a slice or a filter at column 9"
            ),
            (#"{"path":"type"}"#, "body[0].path 'type': a path starts with '$', e.g. '$.type' at column 1"),
            (#"{"path":"$[?length(@) > 1]"}"#, "body[0].path: function extensions are not supported: length()"),
            (#"{"path":"$.a","gt":true}"#, "body[0].gt must be a number or a string"),
            (#"{"path":"$.a","in":[]}"#, "body[0].in must be a non-empty array"),
            (#"{"path":"$.a","length":-1}"#, "body[0].length must be 0 or more"),
            (#"{"path":"$.a","present":false,"equals":1}"#, "body[0]: present false cannot be combined with equals"),
            (
                #"{"path":"$.a","present":false,"quantifier":"all"}"#,
                "body[0]: present false cannot be combined with quantifier"
            ),
            (
                #"{"path":"$.a","gt":1,"ignoreCase":true}"#,
                "body[0]: ignoreCase needs equals, in, contains, startsWith, endsWith or matchesRegex"
            ),
        ])
    func refusals(condition: String, message: String) async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(try await refusal(app, #"{"body":[\#(condition)]}"#) == message)
    }

    @Test("A regex that does not compile, too many conditions and an overlong path are refused")
    func limits() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(
            try await refusal(app, #"{"body":[{"path":"$.a","matchesRegex":"([a-z"}]}"#)
                .hasPrefix("body[0].matchesRegex '([a-z': "))
        let many = Array(repeating: #"{"path":"$.a"}"#, count: 17).joined(separator: ",")
        #expect(
            try await refusal(app, #"{"body":[\#(many)]}"#) == "A request query takes at most 16 body conditions")
        let long = "$." + String(repeating: "a", count: 1100)
        #expect(
            try await refusal(app, #"{"body":[{"path":"\#(long)"}]}"#)
                == "body[0]: path and matchesRegex are limited to 1024 characters")
    }

    @Test("Unknown fields are refused at the top level and inside header and query predicates")
    func strictFields() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(
            try await refusal(app, #"{"endpont":"POST /v1/events"}"#)
                == "unknown field 'endpont'. Did you mean 'endpoint'?")
        #expect(
            try await refusal(app, #"{"headers":[{"name":"a","equal":"b"}]}"#)
                == "headers[0]: unknown field 'equal'. Did you mean 'equals'?")
        #expect(
            try await refusal(app, #"{"query":[{"name":"a","colour":"b"}]}"#) == "query[0]: unknown field 'colour'")
    }

    @Test("Every field of a query, as encoded, is a known field")
    func knownFieldsMatchTheModel() throws {
        let query = RequestQuery(
            endpoint: "GET /a", method: "GET", path: "/a", since: 1, rejected: false, unmatched: false,
            headers: [
                HeaderPredicate(
                    name: "a", present: true, scheme: "s", fingerprint: "f", fingerprintOf: "o", equals: "e")
            ],
            query: [QueryPredicate(name: "a", present: true, equals: "e", fingerprint: "f", fingerprintOf: "o")],
            claims: ["a": "b"], times: 1, scope: .session, includeUnattributed: true,
            body: [
                BodyPredicate(
                    path: "$", quantifier: .any, present: true, equals: .null, oneOf: [.null], contains: "c",
                    startsWith: "s", endsWith: "e", matchesRegex: "r", gt: .null, gte: .null, lt: .null, lte: .null,
                    type: .string, length: 1, fingerprintOf: "f", ignoreCase: true)
            ], distinct: ["query:a"], increasing: ["claim:iat"])
        let json = try JSONValue.parse(try JSONEncoder().encode(query))
        #expect(RequestQuery.unknownField(in: json) == nil)
        guard case .object(let object) = json else {
            Issue.record("not an object")
            return
        }
        #expect(Set(object.members.map(\.name)) == Set(RequestQuery.fieldNames))
        guard case .array(let body)? = object["body"], case .object(let condition)? = body.first else {
            Issue.record("no body condition")
            return
        }
        #expect(condition.members.count == BodyPredicate.CodingKeys.allCases.count)
    }

    @Test("Labels and the full verdict read as the design specifies")
    func labels() {
        let cases: [(BodyPredicate, String)] = [
            (BodyPredicate(path: "$.type", equals: .string("purchase")), #"body $.type = "purchase""#),
            (BodyPredicate(path: "$.debug", present: false), "no body $.debug"),
            (
                BodyPredicate(path: "$.items[*].qty", quantifier: .all, gt: .number(JSONNumber(0))),
                "body all $.items[*].qty > 0"
            ),
            (
                BodyPredicate(path: "$.items[*].sku", quantifier: BodyPredicate.Quantifier.none, equals: .string("A1")),
                #"body no $.items[*].sku = "A1""#
            ),
            (
                BodyPredicate(path: "$.email", matchesRegex: #"@example\.test$"#),
                #"body $.email matches /@example\.test$/"#
            ),
            (
                BodyPredicate(path: "$.refresh_token", fingerprintOf: "x"),
                "body $.refresh_token fingerprint of the given credential"
            ),
            (BodyPredicate(path: "$.a"), "body $.a present"),
            (
                BodyPredicate(path: "$.c", oneOf: [.string("EUR"), .string("USD")], ignoreCase: true),
                #"body $.c in ["EUR", "USD"] (ignoring case)"#
            ),
        ]
        for (predicate, label) in cases { #expect(predicate.label == label) }
    }

    // MARK: - Capture

    @Test("Capture records the media type, and stores a body with nothing to redact byte for byte")
    func captureRecordsContentType() {
        let body = CapturedBody.capture(
            Data(#"{ "a" : 1 }"#.utf8), limit: 100, contentType: "Application/JSON; charset=utf-8")
        #expect(body.contentType == "application/json")
        #expect(body.value == #"{ "a" : 1 }"#)
        #expect(body.redactions == nil)
        #expect(CapturedBody.capture(Data("x".utf8), limit: 10, contentType: " ").contentType == nil)
    }

    @Test("Form bodies redact credential parameters by name")
    func formRedaction() {
        let body = CapturedBody.capture(
            Data("grant_type=refresh_token&refresh_token=rt%201&client_id=app".utf8), limit: 1000,
            contentType: "application/x-www-form-urlencoded")
        #expect(body.value == "grant_type=refresh_token&refresh_token=[redacted]&client_id=app")
        #expect(
            body.redactions == [
                BodyRedaction(name: "refresh_token", fingerprint: CapturedHeader.fingerprint(of: "rt 1"))
            ])
    }

    @Test("Redaction happens before truncation and keeps the size as sent")
    func redactionBeforeTruncation() {
        let body = CapturedBody.capture(Data(#"{"password":"a-long-secret-value","x":1}"#.utf8), limit: 20)
        #expect(body.value == #"{"password":"[redact"#)
        #expect(body.size == 40)
        #expect(body.truncated)
        #expect(body.redactions?.count == 1)
    }

    // MARK: - Review hardening

    @Test("A query is read as JSON whatever its Content-Type, and a repeated field is refused")
    func queryParsing() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"type":"view"}"#)
        var status: HTTPResponse.Status = .ok
        var result: RequestQueryResult?
        try await app.test(
            .post, "/_admin/requests/query", headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: Data(string: #"{"endpoint":"POST /v1/events","body":[{"path":"$.type","equals":"purchase"}]}"#)
        ) { res async in
            status = res.status
            result = try? res.content.decode(RequestQueryResult.self)
        }
        #expect(status == .ok)
        #expect(result?.ok == false)
        #expect(
            try await refusal(app, #"{"times":0,"body":[{"path":"$.a","equal":1}],"body":[]}"#)
                == "A request query must not repeat a field")
        let deep = String(repeating: "[", count: 70) + String(repeating: "]", count: 70)
        #expect(
            try await refusal(app, #"{"times":0,"bogus":\#(deep)}"#).hasPrefix("A request query must be a JSON object"))
    }

    @Test(
        "Mistyped operands are refused with the documented message",
        arguments: [
            (
                #"{"path":"$.a","type":"int"}"#,
                "body[0].type must be string, number, integer, boolean, null, object or array"
            ),
            (#"{"path":"$.a","length":1.5}"#, "body[0].length must be 0 or more"),
            (#"{"path":"$.a","in":"x"}"#, "body[0].in must be a non-empty array"),
            (#"{"path":"$.a","quantifier":"some"}"#, "body[0].quantifier must be any, all or none"),
            (#"{"path":1}"#, "body[0].path must be a string"),
            (#"{"path":"$.a","ignoreCase":"yes"}"#, "body[0].ignoreCase must be true or false"),
        ])
    func operandTypes(condition: String, message: String) async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(try await refusal(app, #"{"body":[\#(condition)]}"#) == message)
    }

    @Test("Short unknown names get no far-fetched suggestion")
    func shortSuggestions() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(try await refusal(app, #"{"body":[{"path":"$.a","ne":1}]}"#) == "body[0]: unknown field 'ne'")
        #expect(try await refusal(app, #"{"body":[{"path":"$.a","not":1}]}"#) == "body[0]: unknown field 'not'")
    }

    @Test("A catastrophic regex stops at the time limit instead of stalling the server")
    func regexTimeLimit() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"s":"\#(String(repeating: "a", count: 40))!"}"#)
        let started = ContinuousClock.now
        let answer = try await ask(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.s","matchesRegex":"^(a|aa)+$"}]}"#)
        #expect(ContinuousClock.now - started < .seconds(BodyConditionEvaluator.regexTimeLimit * 3))

        #if os(Linux)
        // Foundation's regex engine on Linux abandons a long backtracking search and reports no
        // match, without an error, so the query is answered wrongly instead of refused.
        let silentNoMatch =
            answer.status == .ok && answer.result?.ok == false && answer.result?.count == 0
            && answer.result?.undecided.isEmpty == true
        #else
        let silentNoMatch = false
        #endif
        if silentNoMatch {
            withKnownIssue("Linux abandons catastrophic regex searches silently") {
                Issue.record("The search reported no match instead of stopping at the time limit")
            }
        } else {
            #expect(answer.status == .badRequest)
            #expect(
                answer.error
                    == "body[0].matchesRegex '^(a|aa)+$' took longer than the server allows on the recorded bodies; use a simpler pattern"
            )
        }
    }

    @Test("A pattern that repeats an ambiguous group is refused before any body is searched")
    func ambiguousRepetitionRefused() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        #expect(
            try await refusal(app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.s","matchesRegex":"^(a+)+$"}]}"#)
                == "body[0].matchesRegex '^(a+)+$': (a+)+ repeats a group that can match the same text in many ways, "
                + "so the search can take exponential time; give each pass a part the rest of it cannot match, such as "
                + "a separator, or make the inner quantifier possessive (a++)"
        )
    }

    @Test("JSON over the server's limits is withheld at capture and undecided in queries")
    func withheldBodies() async throws {
        let (app, store) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        let deep = String(repeating: "[", count: 70) + String(repeating: "]", count: 70)
        try await send(app, #"{"password":"hunter2","type":"purchase","d":\#(deep)}"#)
        let row = try #require(await store.recentRequests().first?.requestBody)
        #expect(row.value.isEmpty)
        #expect(row.withheld == "JSON this server cannot read: nesting deeper than 64 levels")
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":0,"body":[{"path":"$.type","equals":"purchase"}]}"#)
        #expect(!result.ok)
        #expect(
            result.undecided.map(\.reason) == [
                "body not stored: JSON this server cannot read: nesting deeper than 64 levels"
            ])
        #expect(!result.message.contains("raise serve --capture-request-bodies"))
    }

    @Test("A repeated member name cannot hide a credential from redaction")
    func duplicateNamesAtCapture() {
        let body = CapturedBody.capture(Data(#"{"user":{"password":"hunter2"},"user":{"name":"x"}}"#.utf8), limit: 1000)
        #expect(body.value == #"{"user":{"name":"x"}}"#)
        #expect(!body.value.contains("hunter2"))
        let jwt = CapturedBody.capture(Data(#"{"note":"\#(Self.jwt)","note":"x"}"#.utf8), limit: 1000)
        #expect(jwt.value == #"{"note":"x"}"#)
    }

    @Test("null and booleans under credential names are kept; numbers are redacted and fingerprinted")
    func scalarKinds() async throws {
        let (app, store) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"refresh_token":null,"password":false,"pin":1234}"#, path: "/v1/login")
        let row = try #require(await store.recentRequests().first?.requestBody)
        #expect(row.value == #"{"refresh_token":null,"password":false,"pin":1234}"#)
        let (pinApp, pinStore) = try await makeApp(credentialNames: CredentialNames(extraQueryParameters: ["pin"]))
        defer { await pinApp.shutdownAfterTest() }
        try await send(pinApp, #"{"pin":1234}"#, path: "/v1/login")
        #expect(await pinStore.recentRequests().first?.requestBody?.value == #"{"pin":"[redacted]"}"#)
        let pin = try await verdict(
            pinApp, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.pin","fingerprintOf":"1234"}]}"#)
        #expect(pin.ok)
        let logout = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.refresh_token","equals":null}]}"#)
        #expect(logout.ok)
    }

    @Test(
        "Text bodies that are not JSON are scrubbed by name and of JWTs",
        arguments: [
            ("token is eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ.", "text/plain", "token is [redacted]"),
            (#"{"password":"hunter2",}"#, "application/json", #"{"password":"[redacted]",}"#),
            (
                "{\"password\":\"a\"}\n{\"password\":\"b\"}", "application/x-ndjson",
                "{\"password\":\"[redacted]\"}\n{\"password\":\"[redacted]\"}"
            ),
            ("password=hunter2&a=b", "text/plain", "password=[redacted]&a=b"),
            (
                "=eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ.&a=b", "application/x-www-form-urlencoded",
                "=[redacted]&a=b"
            ),
            (
                "--x\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\nhunter2\r\n--x--",
                "multipart/form-data; boundary=x",
                "--x\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\n[redacted]\r\n--x--"
            ),
            (
                "--x\r\nContent-Disposition: form-data; name=\"page\"; filename=\"a.html\"\r\n\r\n<form>\r\n<input name=\"email\"/>\r\n</form>\r\n--x\r\nContent-Disposition: form-data; name=password\r\n\r\nline1\r\nline2-secret\r\n--x--",
                "multipart/form-data; boundary=\"x\"",
                "--x\r\nContent-Disposition: form-data; name=\"page\"; filename=\"a.html\"\r\n\r\n<form>\r\n<input name=\"email\"/>\r\n</form>\r\n--x\r\nContent-Disposition: form-data; name=password\r\n\r\n[redacted]\r\n--x--"
            ),
            (
                "token is eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ.",
                "application/x-www-form-urlencoded",
                "token is [redacted]"
            ),
            (#"{"token": { "value": "abc", "kind": "debug" },}"#, "text/plain", #"{"token": "[redacted]",}"#),
            ("{\"token\": [\"abc\", \"def\"]}\n{}", "application/x-ndjson", "{\"token\": \"[redacted]\"}\n{}"),
            (#"{"pass\u0077ord": "x",}"#, "application/json", #"{"pass\u0077ord": "[redacted]",}"#),
            (
                #"{"note":"5" screen","password":"hunter2"}"#, "application/json",
                #"{"note":"5" screen","password":"[redacted]"}"#
            ),
            (
                "{\"msg\":\"abc\n{\"password\":\"hunter2\"}", "application/x-ndjson",
                "{\"msg\":\"abc\n{\"password\":\"[redacted]\"}"
            ),
            (#"the 27" monitor: {"password":"hunter2"}"#, "text/plain", #"the 27" monitor: {"password":"[redacted]"}"#),
            (
                "--y\r\nContent-Disposition: form-data; name=\"password\"; filename=\"p.txt\"\r\n\r\nhunter2\r\n--y--",
                "multipart/form-data",
                "--y\r\nContent-Disposition: form-data; name=\"password\"; filename=\"p.txt\"\r\n\r\n[redacted]\r\n--y--"
            ),
        ])
    func textScrubbing(body: String, contentType: String, stored: String) {
        let captured = CapturedBody.capture(Data(body.utf8), limit: 10_000, contentType: contentType)
        #expect(captured.value == stored)
        #expect(captured.redactions?.isEmpty == false)
    }

    @Test("When redaction grows a body past the limit, the reason says so")
    func redactionGrowsBody() async throws {
        let (app, _) = try await makeApp(captureLimit: 32)
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"token":"a","pad":"xxxxxxxx"}"#)
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","times":0,"body":[{"path":"$.pad","present":true}]}"#)
        #expect(result.undecided.map(\.reason) == ["body truncated: 32 of 39 bytes captured after redaction"])
        #expect(result.message.contains("at least 39 bytes"))
    }

    @Test("A long media type is cut")
    func longContentType() {
        let body = CapturedBody.capture(Data("x".utf8), limit: 10, contentType: String(repeating: "a", count: 5000))
        #expect(body.contentType?.count == 100)
    }

    @Test("Scrubbing a long body is linear and does not stop early")
    func longTextScrub() {
        let blob = String(repeating: "a", count: 120_000)
        let body = #"{"token":"abc"}"# + "\n" + #"{"blob":"\#(blob)"}"# + "\n" + #"{"password":"hunter2"}"# + "\n"
        let captured = CapturedBody.capture(Data(body.utf8), limit: 1_000_000, contentType: "application/x-ndjson")
        #expect(!captured.value.contains("hunter2"))
        #expect(!captured.value.contains("abc"))
        let page =
            "--x\r\nContent-Disposition: form-data; name=\"t\"\r\n\r\n"
            + String(repeating: "name=\"a\"\r\n", count: 20_000) + "--x--"
        let start = Date()
        _ = CapturedBody.capture(Data(page.utf8), limit: 1_000_000, contentType: "multipart/form-data; boundary=x")
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test("A body that was not JSON as sent is not evaluated as JSON after scrubbing")
    func scrubbedTextIsNotJSON() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, "{\"password\": \"ab\tcd\", \"other\": \"x\"}")
        let result = try await verdict(
            app, #"{"endpoint":"POST /v1/events","body":[{"path":"$.*","equals":"[redacted]"}]}"#)
        #expect(!result.ok)
        #expect(
            result.nearMisses.first?.failed.first?.hasSuffix("(body is not JSON (Content-Type: application/json))")
                == true)
    }

    @Test("Comparisons a redacted value's type already decides are answered, not refused")
    func typeDecidesRedacted() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        try await send(app, #"{"refresh_token":null}"#, path: "/v1/login")
        try await send(app, #"{"refresh_token":"rt-1"}"#, path: "/v1/login")
        let nulls = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.refresh_token","equals":null}]}"#)
        #expect(nulls.ok)
        let types = try await verdict(
            app, #"{"endpoint":"POST /v1/login","times":1,"body":[{"path":"$.refresh_token","type":"null"}]}"#)
        #expect(types.ok)
        #expect(
            try await refusal(
                app, #"{"endpoint":"POST /v1/login","body":[{"path":"$.refresh_token","type":"string"}]}"#
            ).hasPrefix("body[0]: $.refresh_token holds a redacted credential"))
    }

    @Test("An empty query body is refused")
    func emptyQuery() async throws {
        let (app, _) = try await makeApp()
        defer { await app.shutdownAfterTest() }
        var status: HTTPResponse.Status = .ok
        try await app.test(.post, "/_admin/requests/query") { res async in status = res.status }
        #expect(status == .badRequest)
    }
}
