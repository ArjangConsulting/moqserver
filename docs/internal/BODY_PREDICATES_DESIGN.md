# Body predicates for request queries: design

Status: approved 2026-11-29, being built. Written against `main` at 5d9ac0c on 2026-11-29.
Library versions and dates below were checked online on that day.

Decisions taken after this design was written, which override the text below where they differ:

- Phases 1 to 3 ship together: filters, stored-body redaction and strict query fields are all in
  the first release. Form-body predicates (phase 4) stay deferred.
- Filter selectors ship with the rest, so there is no `request-body-path-filters` capability.
  `request-body-predicates` covers RFC 9535 paths with filters; function extensions are refused,
  and would get their own capability if they are ever added.
- The engine has its own `JSONValue` (`MoqCore/JSONPath/JSONValue.swift`) instead of
  `AnyCodableValue`: object members in document order, numbers kept as their text and compared
  exactly at any size (spellings up to 1024 characters), a strict RFC 8259 parser (a leading BOM is
  skipped, unpaired surrogate escapes become U+FFFD), nesting limited to 64 levels.
- Evaluation has a work budget (`JSONPathEvaluationOptions.maximumWork`, default 4,000,000; a
  request query spends at most 20,000,000 over all rows) that charges nodes, filter terms and the
  length of compared strings and numbers, and a recursion limit of 96 levels so a hostile path
  cannot exhaust a 512 KB thread stack. Either limit makes the query a `400`.
- Stored-body redaction replaces scalar values only: every scalar below a credential-named member,
  and every string holding a JWT under a name that is not exempt. Objects and arrays keep their
  structure, and each redacted scalar gets its own `redactions` entry. A query that stops at a
  placeholder would therefore have stopped at the original value too, so paths may go through a
  credential member (the "goes through" refusal in section 7 is dropped).
- Comparing a redacted value is refused with `400`: a value operator on a redacted node, `equals`
  or `in` on a node that contains one, a filter comparison with a redacted operand (or one that
  contains a redacted node, against an array or object), and, statically, a value operator on a
  credential name in the path's last segment or a credential name a filter compares
  (`JSONPath.comparedMemberNames`, which includes names leading into a comparing filter).
  `present`, `fingerprintOf` and existence tests stay allowed. Failing such a node instead would
  let `times: 0` or `quantifier: none` pass without the value ever being checked.
- Body operands are read from the raw request JSON, so numbers in `equals`, `in` and the ordering
  operators keep their exact value.
- Capture also scrubs bodies that are not JSON: credential fields of form-urlencoded (declared or
  form-shaped) and multipart bodies, the whole value of `"name": value` pairs under a credential name
  (malformed JSON, JSON lines), and every JWT. Such a body is never evaluated as JSON. A body
  that repeats a member name is stored re-serialized; JSON beyond the parser's limits, or a body with
  more than 256 credentials, is `withheld` (not stored) and its rows are undecided.
- The admin query is read as JSON whatever its `Content-Type`; an empty body, a repeated field, an
  unknown field or a mistyped operand is a `400`.

## 1. Summary

`POST /_admin/requests/query` gains a `body` field: a list of conditions on the captured request
body. Each condition is a **path** that selects nodes in the JSON body plus **operators** that the
selected nodes must satisfy.

```json
{
  "endpoint": "POST /v1/events",
  "times": 1,
  "body": [{ "path": "$.type", "equals": "purchase" }]
}
```

Key decisions:

| Topic | Decision |
|---|---|
| Path language | RFC 9535 JSONPath, a strict subset: everything accepted means exactly what the RFC says, everything else is a `400` naming the unsupported construct |
| Implementation | Own parser and evaluator in `MoqCore`, tested against the official compliance test suite. No dependency |
| Conditions | Structured operators next to the path (`equals`, `in`, `contains`, `matchesRegex`, `gt`, ...), not conditions embedded in one expression string |
| Arrays and wildcards | A path selects a list of nodes; `quantifier` is `any` (default), `all` or `none` |
| Composition | `body` conditions are ANDed with each other and with every other predicate. No OR tree in the first release |
| Body formats | JSON only for path conditions. Any complete UTF-8 body that parses as JSON qualifies, whatever its `Content-Type` |
| Truncated rows | Never a match, and not a plain near miss either: they are **undecided**, and an exact `times` check fails while any exist |
| Credentials | Credential-named members are never compared by value or echoed; `fingerprintOf` compares them |
| Evaluation | Server only. Swift and Kotlin clients encode the query and pass it through; Studio displays bodies |
| Capabilities | `request-bodies` (capture), `request-body-predicates` (queries, filters included), `request-body-redaction`, `request-query-strict-fields` |

## 2. What exists today

- `serve --capture-request-bodies <bytes>` stores `requestBody {value, encoding, size, truncated}` on
  each history row (`CapturedBody` in `server/Sources/MoqRuntime/Storage/RuntimeScenario.swift`).
  The content type is not stored, and nothing in the body is redacted.
- `RequestQuery` (`server/Sources/MoqRuntime/Routing/RequestQuery.swift`) narrows rows to candidates
  by `scope`, `since`, `endpoint`, `method`, `path`, then checks `rejected`, `unmatched`, `headers`,
  `query`, `claims`. Failing candidates become near misses with the labels they failed.
- A predicate the server cannot answer is refused: `409` when the capture flag is off, `400` for a
  filter that could never match. The reason given in the docs is that a silent non-match makes a
  `times: 0` check pass. This design applies the same rule to bodies.
- Unknown JSON keys in a query are ignored by `Codable`. An older server therefore ignores `body`
  and counts every row. Section 9 deals with this.
- Studio's Runtime Inspector does not show request bodies at all.
- Variant selection has `request_match.body_contains`, a raw substring test. It is unrelated to
  history queries and stays as it is.

## 3. Path language

### 3.1 Options considered

| Option | State (checked 2026-11-29) | Verdict |
|---|---|---|
| **JSONPath, RFC 9535** (IETF Proposed Standard, Feb 2024) | The XPath-style language for JSON: `$.items[*].qty`, `$..id`, filters `[?@.sku == 'A1']`. Official compliance test suite: 715 cases, BSD-2, last commit 20ebdcc on 2026-10-13 | **Chosen** |
| JSON Pointer, RFC 6901 | `/items/0/qty`. Addresses exactly one node; no wildcards, no descendants, no conditions | Too small: no arrays-of-things checks. Rejected as the language, and not offered as a second syntax |
| JMESPath | Mature spec; `jmespath.swift` 1.2.0 (2026-10-23, Apache-2.0) | Rejected. `type == "purchase"` compares two *fields* (double quotes are identifiers), both null, so it is true: a silent false pass in an assertion tool. No regex, no recursive descent, and an opaque expression cannot explain which node failed |
| JSONata | JavaScript reference implementation; no Swift implementation found | Rejected: a transformation language, far more than assertions need |
| JSON Schema as the predicate | Standard, good error output | Rejected: verbose for "field equals X", and it edges into the "OpenAPI compliance validation" non-goal |
| CEL, jq, JsonLogic | No maintained Swift implementation of CEL or jq; JsonLogic is not path-based | Rejected |
| Hand-rolled dot paths (`items.0.qty`) | n/a | Rejected: `$.items[0].qty` is just as easy and is a standard that tools and people already know |

JSONPath is also what comparable tools use for request-body matching, so test authors and coding
agents are most likely to know it. Their implementation is the older Jayway dialect, which differs
from the RFC in several places; moqserver follows the RFC only.

### 3.2 Libraries

The server evaluates, so only Swift (macOS and Linux) matters.

| Library | Version, date | Notes |
|---|---|---|
| `mackoj/swift-jsonpath` | 0.1.0, 2026-11-13 | RFC 9535 plus Jayway, pure Swift, no dependencies, builds on Linux, states it passes all 715 suite cases. Repository created 2026-10-22, one maintainer, 1 star, pre-1.0 |
| `KittyMac/Sextant` | 0.4.41, last push 2026-07-28 | Jayway dialect, not RFC 9535. Pulls in two more packages |
| `g-mark/SwiftPath` | 1.0.0, 2026-04-30 | Partial: no descendant segments, no function extensions, filters are a subset |
| `a-sit-plus/jsonpath4k` (Kotlin Multiplatform) | 4.0.0, 2026-07-27 | RFC 9535, ANTLR-based. Only relevant if Studio ever evaluated locally |
| `eygraber/JsonPathKt` (Kotlin Multiplatform) | 4.0.0, 2026-06-07 | Jayway dialect; would disagree with the server |
| `json-path/JsonPath` (JVM) | 3.0.0, 2026-02-22 | Jayway dialect |

**Recommendation: own implementation, no dependency.**

- The only RFC-conformant Swift library is five weeks old with a single maintainer. This repo
  auto-merges Dependabot updates, including majors. An assertion engine that can change behaviour
  through an auto-merged 0.x update is the wrong trade for about 700 lines of code.
- The compliance suite makes an own implementation checkable: vendor `cts.json` as a test fixture
  (BSD-2, keep its LICENSE next to it, record commit 20ebdcc) and run every case.
- Keep the boundary narrow (`JSONPathQuery.parse(_:)` and `evaluate(on:)`), so a mature library can
  replace the internals later without touching the wire format.
- The Kotlin and Swift **clients need no JSONPath library**. They send the path as a string.
  Studio needs none either (section 11).

### 3.3 Supported syntax

Phase 1 covers every RFC 9535 segment and selector except the filter selector:

| Syntax | Meaning | Example |
|---|---|---|
| `$` | The whole body | `$` |
| `.name`, `['name']`, `["name"]` | Member of an object. Names are case-sensitive | `$.user.email`, `$['content-type']` |
| `[0]`, `[-1]` | Array element, negative counts from the end | `$.items[0]`, `$.items[-1]` |
| `.*`, `[*]` | Every member value or element | `$.items[*].qty` |
| `[1:3]`, `[::2]` | Array slice `start:end:step` | `$.items[:2]` |
| `[0,2]`, `['a','b']` | Several selectors at once | `$.user['first','last']` |
| `..name`, `..*`, `..[0]` | Descendants at any depth | `$..id` |

Phase 2 adds the filter selector, with comparisons, `&&`, `||`, `!`, parentheses and existence
tests, exactly as the RFC defines them:

```text
$.items[?@.sku == 'A1'].qty
$.items[?@.qty > 1 && @.gift == true]
$.events[?@.props.source]
```

Not planned: the five function extensions (`length()`, `count()`, `match()`, `search()`,
`value()`). The structured operators cover the same ground for the node a path ends on. A path that
uses one is refused with `400` (`function extensions are not supported: length()`). They can be
added later without changing anything else.

One point worth a sentence in the docs because it catches people coming from the Jayway dialect: a
filter tests the **children** of the node it is attached to. To test a field of the top-level
object, write `{"path": "$.type", "equals": "purchase"}`, not `$[?@.type == 'purchase']`.

### 3.4 How a path combines with conditions

A path produces a list of nodes, S. A node *satisfies* a condition when every operator set on the
condition holds for that one node. M is the satisfying subset of S.

| `quantifier` | Holds when | Example |
|---|---|---|
| `any` (default) | at least one node satisfies | some item has `qty` 2 |
| `all` | S is not empty and every node satisfies | every item has `qty` > 0 |
| `none` | no node satisfies (S may be empty) | no item has `qty` 0 |

- `all` on an empty selection is **false**. Vacuous truth would let a mistyped path pass.
- `present: true` is `any` with no operators. `present: false` means S is empty.
- A condition with only a `path` means `present: true`, as a header predicate with only a `name`
  does.
- This mirrors the existing rule for headers and query parameters ("every field that is set must
  hold for one occurrence"), with "selected node" in place of "occurrence".
- A count of selected nodes ("exactly two items with `qty` > 1") is not in the first release. The
  `length` operator covers "the array has three elements".

## 4. Operators

All comparisons follow RFC 9535 section 2.3.5.2.2: no conversion between types.

| Operator | Operand | Holds for a node when |
|---|---|---|
| `present` | boolean | see 3.4. `false` cannot be combined with other operators or a quantifier |
| `equals` | any JSON value | the node deep-equals the operand |
| `in` | non-empty array of JSON values | the node deep-equals one of them |
| `contains`, `startsWith`, `endsWith` | string | the node is a string containing / starting with / ending with it |
| `matchesRegex` | string | the node is a string and the pattern is found in it. Unanchored, like `matches_regex` request rules; use `^...$` for a whole-string match. Same engine as those rules (`NSRegularExpression`) |
| `gt`, `gte`, `lt`, `lte` | number or string | the node has the operand's type and compares so. Strings order by Unicode scalar value, which sorts ISO 8601 dates correctly |
| `type` | `"string"`, `"number"`, `"integer"`, `"boolean"`, `"null"`, `"object"`, `"array"` | the node has that type. `integer` is a number with no fractional part, so `1.0` qualifies |
| `length` | integer, 0 or more | the node is a string with that many Unicode scalars, an array with that many elements, or an object with that many members |
| `fingerprintOf` | string | the node is a string whose fingerprint equals the operand's (first 16 hex of SHA-256, as for headers). The way to compare a credential member |
| `ignoreCase` | boolean | modifier for `equals`/`in` on strings, `contains`, `startsWith`, `endsWith`, `matchesRegex`. Default `false` |

Equality rules:

- **Numbers** are equal when mathematically equal: `1`, `1.0` and `1e0` are the same. Integers that
  fit 64 bits compare exactly, so large numeric ids are safe; everything else compares as IEEE 754
  doubles.
- **String versus number**: never equal. `"5"` is not `5`, and `true` is not `"true"`. A near miss
  says so: `(was "5", a string)`.
- **Strings** compare by Unicode scalars with no normalization. Case-sensitive unless `ignoreCase`.
- **Arrays** are equal when they have the same elements in the same order. **Objects** are equal
  when they have the same member names with equal values, in any order.
- `null` equals only `null`. A member that is `null` is present; `present: false` means the member
  does not exist.

Left out on purpose: `notEquals` (use `quantifier: "none"`, which has one clear meaning when the
member is missing), array `contains` (use `$.tags[*]` with `equals`), and min/max length.

The JSON model is `JSONValue` in `MoqCore/JSONPath`, which keeps each number's text and compares
numbers exactly, so integers of any size compare without loss. (The first draft reused
`AnyCodableValue`; see the decisions at the top.)

## 5. Composition, other filters and `times`

- `body` is a list. Every condition must hold for the row: AND, like `headers` and `query`.
- A row is first a candidate (`scope`, `since`, `endpoint`, `method`, `path`), then must pass
  `rejected`, `unmatched`, `headers`, `query`, `claims` and `body`. `times` counts rows that pass
  all of them. Nothing about candidates changes.
- **OR across fields** is not in the first release. `in` covers "field is one of these values", and
  phase 2 filters cover OR inside an array (`[?@.a == 1 || @.b == 2]`). An assertion that accepts
  either of two different shapes is usually a test that does not know what the app should send. If
  a real case appears, add `{"anyOf": [condition, ...]}` as a condition form; the list-of-objects
  shape leaves room for it.
- The driving case: two kinds of call share an endpoint and only one kind must be counted.

```json
{
  "endpoint": "POST /v1/events",
  "since": 1764400000.5,
  "times": 1,
  "body": [{ "path": "$.type", "equals": "purchase" }]
}
```

- "The PATCH sent `done: true`":

```json
{ "endpoint": "PATCH /v1/tasks/{id}", "body": [{ "path": "$.done", "equals": true }] }
```

- GraphQL: history records the route, not the operation, so an `endpoint` with `#Operation` is
  refused today. A body condition gives the count per operation:

```json
{ "endpoint": "POST /graphql", "times": 1, "body": [{ "path": "$.operationName", "equals": "GetUser" }] }
```

## 6. Which rows can be evaluated

Path conditions need a JSON document. For each candidate row:

| Row | Result for every path condition | Reason shown |
|---|---|---|
| Complete UTF-8 body that parses as JSON | evaluated | per condition, see section 8 |
| Complete UTF-8 body that does not parse | **fails** | `body is not JSON (Content-Type: text/plain)` |
| `encoding: base64` (not UTF-8), truncated or not | **fails** | `body is binary (2048 bytes)`. JSON must be UTF-8, so no part of it can match |
| No body recorded (empty body) | **fails** | `no body` |
| `truncated: true`, UTF-8 | **undecided** | `body truncated: 4096 of 18234 bytes captured` |

Decisions and reasons:

- **Content type does not gate parsing.** Any complete UTF-8 body is tried as JSON (RFC 8259, any
  top-level value). This makes `application/json`, every `+json` type and a missing header work
  without a list of media types, and it still works when an HTTP stack labels a JSON body
  `application/x-www-form-urlencoded` by default. A test that cares about the header asserts it
  with a header predicate.
- **The content type is recorded for diagnostics.** `CapturedBody` gains an optional `contentType`:
  the media type, lowercased, without parameters. Near-miss reasons and Studio use it.
- **A row without a JSON document fails every path condition, including `present: false` and
  `none`.** "The body has no `debug` member" is a statement about a JSON document. Passing it for a
  binary upload or an unparsable body would be the same vacuous pass the server refuses elsewhere.
- **Truncated rows are undecided, which is stricter than "near miss".** A near miss means the row
  definitely did not match. A truncated row might have matched. If it were only a near miss,
  `times: 0` ("no request sent X") would pass while the one row that sent X was cut off. So:
  - Undecided rows are returned in a new `undecided` list, not in `nearMisses`.
  - Without `times` (at least one): `ok` is true as soon as one row definitely matches.
  - With `times`: `ok` is false while any undecided row exists, and the message says how many rows
    could not be checked and how large the largest body was, so the fix (`--capture-request-bodies
    <larger>`) is obvious.
  - A row that already fails another predicate (headers, query, claims) is a normal near miss; its
    body does not matter.
- Form-urlencoded and plain-text bodies get no path semantics. See phase 4 in section 13.

## 7. Credentials

Bodies carry credentials: sign-in passwords, refresh tokens, client secrets. The existing rule is
exact name lists, no guessing from name fragments, and user exemptions win. This design applies it
to JSON member names.

**Which names.** A JSON member is a credential when its name is on the query-parameter credential
list (`access_token`, `refresh_token`, `id_token`, `client_secret`, `password`, `token`, `api_key`,
..., plus the bundle's `redact.query_parameters` and `--redact-query-parameter`). Those are
parameter names, and OAuth sends the same names in bodies. Names compare normalized as today
(`refreshToken` is `refresh_token`). A string value that contains a JWT is treated as a credential
too, unless its member name is exempt (`redact.except`, `--no-redact-query-parameter`). Add
`CredentialNames.isCredentialBodyField(_:value:)` that forwards to the parameter list, so a separate
body list can be introduced later in one place.

**In queries (phase 1).**

- A credential member supports `present` and `fingerprintOf` only.
- A path whose last selector is a literal credential name combined with a value operator is refused
  with `400`: `member 'password' is a credential and its value is not compared; use present or
  fingerprintOf, or exempt the name under redact.except`.
- A path that goes *through* a credential member (`$.token.value`) is refused the same way.
- A wildcard or descendant path that happens to reach a credential member treats it as a redacted
  node: value operators fail on it with `(value is redacted)`.
- Exempting the name restores normal comparison, as it does for query parameters.

**In near-miss text.** Reasons echo the actual value at the path, because "was `"refund"`" is what
makes a failure readable, and the same response already carries the whole row. The echo is bounded
and uses the same redaction rule as the query-string echo that exists today:

- at most three nodes, each a compact JSON scalar cut to 64 characters;
- objects and arrays are summarized (`an object with 3 members`), never dumped;
- credential members and JWT-holding strings print as `<redacted>`;
- `fingerprintOf` operands are never printed.

**In stored history (phase 3, recommended).** Today `requestBody.value` holds the body verbatim,
which is the one place the server stores raw credentials (NON_GOALS says it never does). Body
predicates will make body capture routine, so the gap matters more. Recommended:

- At capture, before truncation, replace each credential member's value in a JSON body with
  `"[redacted]"` (the placeholder HAR import already writes) and record
  `requestBody.redactions: [{path, fingerprint}]`. The engine reads redacted nodes from that list.
- A body with no credential member is stored byte for byte, as now. A redacted body is
  re-serialized, so its text is no longer the bytes the app sent; `redactions` being present says
  so.
- Form-urlencoded bodies redact by parameter name the same way.

This changes what existing users of body capture read back, so it needs a decision (open question
1). Phase 1 already behaves as if the body were redacted in everything the query engine accepts and
prints, so phase 3 changes no query semantics.

## 8. Errors and near-miss reasons

### 8.1 Refused queries

Admin errors keep their shape (`{"error": "<reason>", "code": "bad_request"}`), with the reason
carrying the precise message. Each names the condition by index.

| Status | Case | Message |
|---|---|---|
| `409` | body conditions, capture off | `Body predicates need the server to run with --capture-request-bodies <bytes>` |
| `400` | unknown field in a condition | `body[0]: unknown field 'equal'. Did you mean 'equals'?` |
| `400` | missing or empty path | `body[1]: path is required, e.g. '$.type'` |
| `400` | path syntax | `body[0].path '$.items[].qty': expected an index, a quoted name, '*' or a slice at column 9` |
| `400` | path does not start at the root | `body[0].path 'type': a path starts with '$', e.g. '$.type'` |
| `400` | valid JSONPath this server does not support | `body[0].path: function extensions are not supported: length()` |
| `400` | regex does not compile | `body[2].matchesRegex '([a-z': <engine message>` |
| `400` | operand of the wrong type | `body[0].gt must be a number or a string`, `body[0].in must be a non-empty array` |
| `400` | conflicting operators | `body[0]: present false cannot be combined with equals` |
| `400` | `ignoreCase` with no string operator | `body[0]: ignoreCase needs equals, in, contains, startsWith, endsWith or matchesRegex` |
| `400` | credential member | see section 7 |
| `400` | limits | more than 16 conditions, a path or pattern over 1024 characters |

Unknown fields must be refused inside a condition. Operators are JSON keys, so a typo such as
`"equal"` would otherwise leave a bare path, which means "present", and the check would pass.

New `RequestQueryError` cases: `bodyCaptureDisabled`, `unknownBodyField(index:name:suggestion:)`,
`missingBodyPath(index:)`, `invalidBodyPath(index:path:detail:column:)`,
`unsupportedBodyPath(index:detail:)`, `invalidBodyRegex(index:detail:)`,
`invalidBodyOperand(index:detail:)`, `conflictingBodyOperators(index:detail:)`,
`valueOfCredentialMember(index:name:)`, `tooManyBodyPredicates`. `RuntimeAdmin.queryRequests` maps
`bodyCaptureDisabled` to `409` with the two existing capture cases.

`ERROR_CATALOG.md`: extend the admin `bad_request` row ("a request query with an unknown endpoint, a
malformed body path, operator or regex, or a value comparison on a credential") and the `conflict`
row ("a request query uses header, query or body predicates the server is not capturing"). The
existing header and query `409` are missing from that row today.

### 8.2 Labels and reasons

A condition's label appears in the verdict (`matching [...]`); a near miss adds what was found.

| Condition | Label | Near-miss examples |
|---|---|---|
| `{"path":"$.type","equals":"purchase"}` | `body $.type = "purchase"` | `(was "view")`, `(path selected nothing)`, `(was 5, a number)` |
| `{"path":"$.debug","present":false}` | `no body $.debug` | `(found true)` |
| `{"path":"$.items[*].qty","gt":0,"quantifier":"all"}` | `body all $.items[*].qty > 0` | `($.items[1].qty was 0)` |
| `{"path":"$.items[*].sku","equals":"A1","quantifier":"none"}` | `body no $.items[*].sku = "A1"` | `(matched at $.items[2].sku)` |
| `{"path":"$.email","matchesRegex":"@example\\.test$"}` | `body $.email matches /@example\.test$/` | `(was "a@example.com")` |
| `{"path":"$.refresh_token","fingerprintOf":"..."}` | `body $.refresh_token fingerprint of the given credential` | `(value differs)` |
| any | | `(no body)`, `(body is not JSON (Content-Type: text/plain))`, `(body is binary (2048 bytes))` |

Node locations print in a readable normalized form: `.name` when the name is a plain identifier,
`['name']` otherwise, `[n]` for indexes.

## 9. Wire shape

### 9.1 Request

`RequestQuery` gains `body: [BodyPredicate]?`.

```json
{
  "endpoint": "POST /v1/orders",
  "times": 1,
  "body": [
    { "path": "$.currency", "in": ["EUR", "USD"] },
    { "path": "$.items[*].qty", "gt": 0, "quantifier": "all" },
    { "path": "$.items[*].sku", "equals": "A1" },
    { "path": "$.coupon", "present": false },
    { "path": "$.customer.email", "endsWith": "@example.test", "ignoreCase": true },
    { "path": "$.refresh_token", "fingerprintOf": "the-expected-token" }
  ]
}
```

`BodyPredicate`:

```text
{ path, quantifier?, present?, equals?, in?, contains?, startsWith?, endsWith?, matchesRegex?,
  gt?, gte?, lt?, lte?, type?, length?, fingerprintOf?, ignoreCase? }
```

Reserved for later, refused with `400` until then: a `form` target instead of `path` (phase 4) and
`anyOf`.

### 9.2 Response

One additive field, `undecided`, next to `unattributed`:

```json
{
  "ok": false,
  "count": 0,
  "expected": 1,
  "matched": [],
  "nearMisses": [
    {
      "request": {
        "id": "5B0C...", "timestamp": 1764400012.1, "method": "POST", "path": "/v1/events",
        "endpoint": "POST /v1/events", "status": 202, "variant": "accepted", "reason": "default variant",
        "callNumber": 1,
        "requestBody": {
          "value": "{\"type\":\"view\",\"item\":\"sku-1\"}", "encoding": "utf8", "size": 32,
          "truncated": false, "contentType": "application/json"
        }
      },
      "failed": ["body $.type = \"purchase\" (was \"view\")"]
    }
  ],
  "undecided": [],
  "unattributed": [],
  "message": "Expected exactly 1 request(s) to POST /v1/events matching [body $.type = \"purchase\"], found 0.\nNear misses:\n  POST /v1/events → 202: failed body $.type = \"purchase\" (was \"view\")"
}
```

With truncated rows and `times` set:

```text
Expected exactly 0 request(s) to POST /v1/events matching [body $.type = "purchase"], found 0, but
2 candidate request(s) had a truncated body and could not be checked (largest body 18234 bytes).
Raise serve --capture-request-bodies.
Could not check:
  POST /v1/events → 202: body truncated: 4096 of 18234 bytes captured
```

### 9.3 Older servers

A server without this feature ignores `body` and answers as if it were absent, which is a wrong
verdict, not an error.

- Both clients call `requireCapabilities("request-body-predicates")` once per client instance
  (cached) before the first query that has body expectations.
- The docs tell script authors to check `GET /_admin/version` for the capability.
- Recommended in the same release: refuse unknown **top-level** query fields with `400` from now
  on, under its own capability `request-query-strict-fields`, so the next new field fails loudly on
  every server from this release on. It is a behaviour change for callers that send stray keys
  (open question 5).

## 10. Clients

Both clients only encode. No evaluation, no JSONPath dependency.

### 10.1 Swift (`server/MoqTestSupport`)

The header and query expectations are enums with one case per check. A body expectation combines
operators and a quantifier, so it is a struct with static factories. Call sites read the same, and
new operators do not break exhaustive switches.

```swift
public enum MoqJSONValue: Encodable, Equatable, Sendable,
    ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral
{
    case null, bool(Bool), int(Int64), double(Double), string(String)
    case array([MoqJSONValue]), object([String: MoqJSONValue])
}

public struct MoqBodyExpectation: Encodable, Equatable, Sendable {
    public enum Quantifier: String, Encodable, Sendable { case any, all, none }
    public enum JSONType: String, Encodable, Sendable {
        case string, number, integer, boolean, null, object, array
    }

    public var path: String
    public var quantifier: Quantifier?

    public static func present(_ path: String) -> Self
    public static func absent(_ path: String) -> Self
    public static func equals(_ path: String, _ value: MoqJSONValue) -> Self
    public static func oneOf(_ path: String, _ values: [MoqJSONValue]) -> Self
    public static func contains(_ path: String, _ text: String) -> Self
    public static func startsWith(_ path: String, _ text: String) -> Self
    public static func endsWith(_ path: String, _ text: String) -> Self
    public static func matchesRegex(_ path: String, _ pattern: String) -> Self
    public static func greaterThan(_ path: String, _ value: MoqJSONValue) -> Self
    public static func atLeast(_ path: String, _ value: MoqJSONValue) -> Self
    public static func lessThan(_ path: String, _ value: MoqJSONValue) -> Self
    public static func atMost(_ path: String, _ value: MoqJSONValue) -> Self
    public static func type(_ path: String, _ type: JSONType) -> Self
    public static func length(_ path: String, _ length: Int) -> Self
    public static func fingerprint(_ path: String, of credential: String) -> Self

    public func all() -> Self
    public func none() -> Self
    public func ignoringCase() -> Self
    public func and(_ other: Self) -> Self
}
```

`and(_:)` merges the operators of two expectations on the same path, for the rare "same node is
greater than 0 and less than 10".

```swift
// Exactly one purchase event, however many other events the endpoint received.
try isolated.assertRequest(
    endpoint: "POST /v1/events", times: 1, body: [.equals("$.type", "purchase")])

// The PATCH marked the task done.
try isolated.assertRequest(endpoint: "PATCH /v1/tasks/{id}", body: [.equals("$.done", true)])

// Every line has a positive quantity, and no coupon was sent.
try isolated.assertRequest(
    endpoint: "POST /v1/orders",
    body: [.greaterThan("$.items[*].qty", 0).all(), .absent("$.coupon")])
```

Other changes: `MoqRequestQuery.body`, `assertRequest(..., body: [MoqBodyExpectation] = [])` on
`MoqClient` and `MoqAsyncClient`, `MoqCapturedBody.contentType`, and
`MoqRequestQueryResult.undecided` decoded as `[]` when an older server omits it.

### 10.2 Kotlin (`clients/kotlin`)

A data class with companion factories, for the same reason. Operands are `JsonElement`
(kotlinx-serialization-json is already an `api` dependency), with overloads for `String`, `Number`
and `Boolean`.

```kotlin
public data class MoqBodyExpectation(
    val path: String,
    val quantifier: Quantifier? = null,
    val present: Boolean? = null,
    val equalTo: JsonElement? = null,
    val oneOf: List<JsonElement>? = null,
    val contains: String? = null,
    val startsWith: String? = null,
    val endsWith: String? = null,
    val matchesRegex: String? = null,
    val greaterThan: JsonElement? = null,
    val atLeast: JsonElement? = null,
    val lessThan: JsonElement? = null,
    val atMost: JsonElement? = null,
    val type: JsonType? = null,
    val length: Int? = null,
    val fingerprintOf: String? = null,
    val ignoreCase: Boolean? = null,
) {
    public fun all(): MoqBodyExpectation
    public fun none(): MoqBodyExpectation
    public fun ignoringCase(): MoqBodyExpectation

    public companion object {
        @JvmStatic public fun present(path: String): MoqBodyExpectation
        @JvmStatic public fun absent(path: String): MoqBodyExpectation
        @JvmStatic public fun equalTo(path: String, value: String): MoqBodyExpectation
        @JvmStatic public fun equalTo(path: String, value: Number): MoqBodyExpectation
        @JvmStatic public fun equalTo(path: String, value: Boolean): MoqBodyExpectation
        @JvmStatic public fun equalTo(path: String, value: JsonElement): MoqBodyExpectation
    }
}
```

```kotlin
session.assertRequest("POST /v1/events", times = 1, body = listOf(MoqBodyExpectation.equalTo("$.type", "purchase")))
session.assertRequest("PATCH /v1/tasks/{id}", body = listOf(MoqBodyExpectation.equalTo("$.done", true)))
```

`equalTo`, for the property and the factories, because `equals` beside the data class's own
`equals(other)` reads badly. The wire key is still `equals`. `body` is appended as the last parameter of `assertRequest` and `MoqRequestQuery`, as `query`
was, so `@JvmOverloads` callers keep working. `BodyPredicateWire` is a private `@Serializable`
class; `MoqCapturedBody.contentType` and `MoqRequestQueryResult.undecided` default to `null` and
empty.

## 11. Studio

Studio does not evaluate paths. The verdict comes from the server.

Phase 1, matching what d9ba477 did for query parameters:

- `RuntimeInspectionState.kt`: `RuntimeBody(text, encoding, size, truncated, contentType)` and
  `RuntimeRequest.body`.
- `RuntimeInspection.kt`: decode `requestBody`.
- `RuntimeInspectionWindow.kt`: a summary line per row, `Body: application/json · 182 bytes`, with
  `· truncated, 4096 bytes kept` or `· binary` when they apply, and the text collapsed behind a
  "Show body" control (pretty-printed when it parses as JSON). Collapsed by default because a body
  can hold personal data. Strings go in `RuntimeStrings`.
- The capability line already lists whatever the server reports.

Phase 2: in the expanded JSON view, "Copy path" on a node puts its path (`$.items[2].qty`) on the
clipboard. This is the feature that helps someone who has never written JSONPath, and it needs
only string building while walking the `JsonElement`, using the same readable form the server
prints.

Later, separate from this feature: a "Find requests" box that posts a query and shows the server's
verdict. Studio has no query UI for headers or query parameters either, so that is its own piece
of work (open question 8).

## 12. Docs and capability names

Capability names are permanent, so these need confirming before anything ships (open question 4).

| Capability | Behaviour | Phase |
|---|---|---|
| `request-bodies` | `serve --capture-request-bodies <bytes>` records `requestBody {value, encoding, size, truncated, contentType}` on history rows | 1 |
| `request-body-predicates` | Request queries accept `body` conditions: JSONPath (RFC 9535) with filter selectors and without function extensions, the operators and quantifiers above, the `undecided` result list, `400` for unknown condition fields | 1 |
| `request-query-strict-fields` | Request queries refuse unknown fields | 1 |
| `request-body-redaction` | Captured bodies redact credential members and report `redactions` | 1 |

Body capture gets a name because it has none and a client cannot otherwise tell whether a server
records `contentType`. As with `request-headers`, the name says the binary supports it, not that
the flag is on; the `409` reports that.

Docs to change in phase 1:

- `docs/ADMIN_API.md`: the `body` row in the query table, a "Body conditions" subsection (syntax
  table from 3.3, operators from 4, row rules from 6), `undecided` in the response, `contentType`
  in the history description, the capability table, one curl example.
- `docs/RUNTIME_WORKFLOWS.md`: replace "From Swift, use `requestBody?.jsonObject`" with the query
  form; add JSON members to "Credential names".
- `docs/API_GUIDE.md`: the `--capture-request-bodies` flag row mentions body conditions.
- `docs/ERROR_CATALOG.md`: section 8.1.
- `docs/NON_GOALS.md`: one line under "Other non-goals" (section 14).
- `server/MoqTestSupport/README.md`, `clients/kotlin/README.md`: examples.
- `server/skills/moqserver-serving-for-tests/SKILL.md`: the flag and one example.

## 13. Phases

**Phase 1: body conditions (unblocks the driving case).**

1. `MoqCore/JSONPath/`: `JSONPathQuery` (AST), parser with column-accurate errors, evaluator over
   `AnyCodableValue`. All RFC 9535 segments and selectors except filters.
2. `CapturedBody.contentType`; `MockHandler.capturedBody` records it.
3. `MoqRuntime/Routing/RequestQueryBody.swift`: `BodyPredicate`, validation, evaluation, labels,
   reasons. `RequestQuery.body`, `RequestQueryResult.undecided`, the three-way row outcome in
   `evaluate`, the verdict rule from section 6. `AdminHandler` learns whether body capture is on
   and passes the credential names to evaluation.
4. Capabilities, both clients, Studio body display, docs.

**Phase 2: filter selectors.** Parser and evaluator for `[?...]` without function extensions;
capability; Studio "Copy path".

**Phase 3: stored-body redaction**, if approved (section 7).

**Phase 4, only on demand: non-JSON bodies.**

- Form-urlencoded: conditions shaped like query predicates, since it is the same format and the
  same credential names: `{"form": "grant_type", "equals": "refresh_token"}`,
  `{"form": "refresh_token", "fingerprintOf": "..."}`. Applies only when the recorded content type
  is `application/x-www-form-urlencoded`. Mapping a form onto JSON paths was rejected: repeated
  names make a field a string or an array depending on the request.
- Whole-body text: a condition without `path` or `form` (`contains`, `matchesRegex`, `present`),
  for XML and other text. Low value for JSON, where it depends on key order and spacing.

**Not planned:** function extensions, an OR tree, JSON Schema operands, client-side evaluation.

**Related but separate:** the same engine could later let a variant's `request_match` select on a
body path instead of `body_contains`. That is a bundle-format change and needs its own proposal.
The row-comparison keys asked for alongside this feature (`distinct`) could take body paths later;
nothing here blocks that.

## 14. Non-goals check

Read against `docs/NON_GOALS.md`:

- **Recording or proxying:** not touched.
- **"Never stores a raw credential":** body capture is already the exception, documented as the
  reason it is off by default. This feature makes capture common, which is why phase 3 is
  recommended and why phase 1 never compares or prints credential members.
- **Deciding which test a request belongs to:** a body condition can be used to pick "my test's"
  rows by a user id in the body, as `claims` can today. That is filtering by what the request
  carried, not the server guessing attribution, so it stays on the right side. The docs should not
  present body conditions as a substitute for `X-Mock-Session`.
- **OpenAPI compliance validation:** `type` and `length` are the edge. Keep the operator set to
  checks on single values and refuse to grow it into schema validation. Proposed new line:
  "**Validating a request body against a schema.** Body conditions check individual values a test
  names; they do not validate structure, transform bodies or return extracted values."
- **Is this the server's job?** Yes. The alternative is each client filtering rows itself, which is
  what request queries exist to stop: flow steps, scripts and generated tests would get no verdict.
  A second alternative, a `variant` filter plus `request_match.body_contains` to split the two kinds
  of call into variants, moves assertions into the bundle and depends on how the app serializes
  JSON.

## 15. Test plan

Server (`cd server && swift test`, then `swift format lint --strict --recursive server/Sources
server/Tests` from the repo root):

- `MoqCoreTests/JSONPathComplianceTests`: the vendored suite. Every case that uses no function
  extension produces the listed result (or one of `results` where order is not fixed), every
  `invalid_selector` case is refused, and cases that use a function are refused as unsupported.
  The counts are pinned: 383 evaluated, 249 refused as invalid, 83 refused as unsupported.
- `MoqCoreTests/JSONPathParserTests`: error text and column for a table of malformed paths.
- `MoqRuntimeTests/RequestQueryBodyTests`, in the style of `RequestQueryParameterTests`:
  - the driving case: two kinds of call, `times: 1` counts one kind;
  - `equals` on boolean, string, number, null, nested object (member order ignored), array (order
    matters);
  - numbers: `1` equals `1.0`; a 19-digit integer compares exactly; `"1"` is not `1`;
  - `in`, `contains`, `startsWith`, `endsWith`, `matchesRegex`, each with and without `ignoreCase`;
  - `gt`/`lt` on numbers and on strings; a string node against a number operand fails;
  - `type` (including `integer` for `1.0`) and `length` for string, array, object;
  - quantifiers: `any`, `all` (false on an empty selection), `none` (true on an empty selection);
  - `present` true and false; a `null` member is present;
  - rows: no body, invalid JSON, base64, JSON sent with a form content type, a body with a BOM;
  - truncated: `times: 0` is not ok and the row is in `undecided`; without `times`, one definite
    match is ok; a truncated row failing a header predicate is a plain near miss;
  - credentials: `equals` on `$.password` is `400`; `fingerprintOf` matches; an exempt name
    compares normally; a JWT value under an unlisted name prints `<redacted>`; a wildcard reaching
    a credential member fails with `(value is redacted)`;
  - `409` without capture; every `400` in 8.1 with its exact message;
  - labels, reasons and the full `message` text; the ten-row near-miss cap;
  - `scope: sessionless` together with a body condition.
- `RequestBodyCaptureTests`: `contentType` is recorded and normalized.
- `ServerInfoTests`: the new capability names.
- `MoqIntegrationTests`: one end-to-end query against `serve --capture-request-bodies`.

Swift client (`swift test` at the repo root): wire JSON for every factory and modifier,
`MoqJSONValue` literals, `assertRequest(body:)` pass-through, the cached capability check, decoding
a result with and without `undecided`.

Kotlin client (`cd clients/kotlin && ./gradlew test`): the same list.

Studio (`./gradlew detektAll test allTests desktopTest` with `MOQSERVER_FORMAT_BINARY` set):
`RuntimeInspectionTest` for decoding `requestBody` and for the summary line (complete, truncated,
binary, no content type); phase 2 adds path-building vectors shared with the server's tests.

## 16. Peer constraints, evaluated

| Constraint | Verdict |
|---|---|
| A truncated row is a near miss, never a match | Half right. Never a match, but a near miss is too weak: with `times` set it must fail the check (section 6) |
| `encoding: base64` rows need defined behaviour | Defined: they fail every path condition, with a reason. Not undecided |
| No capture means `409` | Agreed |
| Should near misses echo body text? | Echo the value at the path, bounded and redaction-aware. Not the whole body |
| Credential names on JSON members | Yes, in queries and reasons from phase 1; in stored history as phase 3 pending a decision |
| A new permanent capability, and one for capture | Agreed: `request-body-predicates` and `request-bodies` |
| The verdict comes from the server | Agreed. Clients and Studio never evaluate |
| JSON Pointer with `equals`/`present` as the minimal form | Replaced by `$.field` paths, which cost the caller nothing more and extend to arrays |

## 17. Open questions

1. **Redact stored bodies (phase 3)?** It closes the "never stores a raw credential" gap but changes
   what `requestBody.value` returns for bodies with credential members. Recommended: yes. And
   should JSON members reuse the query-parameter name list (recommended, no format change) or get
   their own `redact.body_fields` list in `project.yml`?
2. **Refuse value comparison on credential-named members from phase 1**, although the value is still
   stored until phase 3? Recommended: yes, so semantics never change. `token` and `password` are
   built-in names, so `{"path": "$.token", "equals": ...}` needs `fingerprintOf` or an exemption.
3. **Filters in phase 1 or phase 2?** Recommended: phase 2, right after, so the driving case ships
   on the smaller change.
4. **Names**, all permanent once shipped: field `body`; `quantifier` with `any`/`all`/`none`;
   operator spellings (`matchesRegex`, `startsWith`, `gt`/`gte`/`lt`/`lte`, `fingerprintOf`,
   `ignoreCase`); result field `undecided`; capabilities `request-bodies`,
   `request-body-predicates`, `request-body-path-filters`.
5. **Refuse unknown top-level query fields** (`request-query-strict-fields`)? A behaviour change for
   callers that send stray keys. Recommended: yes.
6. **Truncated rows fail an exact `times` check.** Stricter than the peer asked for. Recommended.
7. **Report capture settings in `GET /_admin/version`** (for example
   `capture: {bodies: 65536, headers: true, query: true}`), so a suite can fail in setup when the
   body limit is too small? Small and useful, but outside this feature.
8. **Studio scope:** body display in phase 1 and "Copy path" in phase 2 (recommended), or also a
   query box now?
9. **Vendor the compliance suite** (`cts.json`, 237 KB, BSD-2) under `server/Tests`? Recommended
   over a git submodule.
10. **Clients check the capability automatically** before the first body query (one extra request
    per client instance). Recommended.
