# Comparing matched rows in request queries (`distinct`, `increasing`): design

Status: approved 2026-12-02, against `main` at d191f6f.

User decisions:
- Ship `increasing` together with `distinct`. The first draft recommended deferring it.
- Keep the proposed names.
- Apply the two-row rule.
- Apply the one-value rule.
- A redacted value met by `increasing` fails the check rather than refusing the query.

Candidate, near miss and undecided mean what they mean in `BODY_PREDICATES_DESIGN.md`.

## 1. Summary

`POST /_admin/requests/query` gains two checks across the matched rows:
- `distinct` passes when the rows all differ on each named key;
- `increasing` passes when each key's value is greater on every row than on the row before.

The driving case: an endpoint answers 401 once, the app refreshes its token and retries, and the test proves that the retry carried another credential.

```json
{ "endpoint": "GET /v1/me", "times": 2, "distinct": ["header:Authorization"] }
```

| Topic | Decision |
|---|---|
| Keys | Strings split at the first colon: `header:<name>`, `query:<name>`, `claim:<name>`, `body:<singular JSONPath>` |
| Value | The stored value, or the recorded fingerprint when it was redacted. Exactly one per row |
| Row without one comparable value | The check fails and names the row. The row is never skipped |
| `distinct` | All different: no two matched rows share a value. Each key is checked on its own |
| `increasing` | Each value is strictly greater than the one before, in the order the rows were recorded. Numbers only, except body strings |
| Fewer than 2 rows | Not ok. `times` omitted means at least 2; `times` 0 or 1 is a `400` |
| Result | `ok` also needs every key to hold. `matched`, `count` and `nearMisses` are unchanged. New `failedComparisons` |
| Capabilities | `request-query-distinct`, `request-query-increasing` |
| Who evaluates | The server. Clients and bridges pass keys through. Studio needs nothing |

## 2. Keys

| Key | Reads | Name | Needs (else `409`) |
|---|---|---|---|
| `header:Authorization` | `requestHeaders` | case-insensitive, trimmed, printed lowercased | `--capture-request-headers` |
| `query:page` | `requestQuery` | case-sensitive | `--capture-request-query` |
| `claim:jti` | `addons["jwt-claims"]` | case-sensitive | nothing; see section 3 |
| `body:$.user.id` | `requestBody` | names and indexes only | `--capture-request-bodies` |

Rules for keys:
- **Strings, not objects.** A key has no operators, a flow step can write it as is, and the normalized key is its label in messages.
- **Source words.** The source is one of the four lowercase words. A key is at most 1024 characters, and one list holds at most 8 keys.
- **Body paths must be singular:** no wildcard, slice, descendant or filter. Validation refuses any other path, so "the path selected several nodes" cannot happen. `JSONPath` gains a public `isSingular`.
- **`header:Cookie` is refused.** Cookie values are never stored; only the cookie names are.
- **No `method`, `path`, `variant` or `status` keys.** Nothing asks for them, and bare words stay free.
- **`null` means absent.** `distinct: null` and `increasing: null` mean the field is absent, as `body: null` does. An empty list is a `400`.

## 3. The value of a key on a row

Every matched row must yield exactly one comparable value. Otherwise the check fails, naming the row and the reason. Skipping such rows would pass with nothing compared (for example `claim:iat` when the add-on does not trace `iat`), the vacuous pass this API refuses everywhere else.

| Row | Value, or failure reason |
|---|---|
| Header or parameter stored with its value | the value |
| Credential header or parameter | its `fingerprint`. For `Authorization`, of the credential after the scheme |
| Claim | the recorded string |
| Body path selecting a string, number, boolean or `null` | the JSON value; `equals` compares it, so `1` is `1.0` |
| Body path selecting a redacted leaf | the fingerprint in `requestBody.redactions` |
| Nothing there: not sent, no body, body not JSON, path selects nothing | e.g. `sent no authorization header`, `body selected nothing at $.id` |
| Claim not recorded | `recorded no jti claim: enable the jwt-claims add-on and list jti under trace_claims` |
| Sent more than once | `sent query parameter id 2 times` |
| Body path selecting an object or array | `$.user is an object` |
| Not readable: value cut at 256 characters, redacted with no fingerprint, body truncated or withheld | e.g. `cannot be compared: body truncated: 4096 of 18234 bytes captured` |

Comparing values:
- **Mixed forms.** Credential names can change at runtime (a project reload), so one key can yield a stored value on one row and a fingerprint on another. Values of different forms are compared by fingerprint: the stored value is fingerprinted the way capture would.
  - Headers apply the scheme rule.
  - Body values use `CapturedBody.fingerprint(of:)`.
  - The same token sent once as stored text and once redacted is therefore the same value.
- **Repeated headers or parameters** fail rather than compare as a list, the same rule as singular body paths.
- **Rows that should lack the key.** A caller who expects some rows to lack the key narrows the rows first with a predicate.
- **Values in reasons.** One function echoes values: a fingerprint as `fingerprint <hex>`, any other value cut to 64 characters with `…`. A credential value is never echoed.

## 4. Semantics and verdict

**`distinct`:**
- All values differ, per key, whatever the order. "No two consecutive rows equal" is another check (A, B, A passes it) and can get its own name if a case appears.
- Keys are independent. A list such as `["header:Authorization", "claim:sub"]` would fail a refresh, since the user stays the same. A refresh uses the header, or `claim:jti`.
- The Authorization value is the credential after the scheme, so the same token under another scheme is the same value.

**`increasing`:**
- **Order.** The order is that of `matched`, the order the server finished answering. A variant delay can reorder concurrent requests, so the check is meaningful for sequential requests such as a retry.
- **Pass rule.** A step passes only when the comparison is ascending. A tie or a decrease fails.
- **Header, parameter and claim text** must parse as exactly one JSON number: no trimming, no leading zeros (`007`), no `+5`, no quotes. It compares numerically, so `10` comes after `9`. Anything else fails with `is not a number`, an ISO date in a header included.
- **Body values** must be all numbers (compared exactly) or all strings (compared by Unicode scalar, so `"10"` sorts before `"9"`).
  - A boolean or `null` fails with `#1 … sent true, a boolean, which has no order` (or `sent null, which has no order`).
  - A mix of numbers and strings fails with `values mix numbers and strings: #1 … sent a number, #2 … a string`.
- **Credential keys.** A key that is a credential by name is a `400`: a credential header or parameter, or a body path whose literal member names include a credential name. A fingerprint has no order.
- **Redacted values.** A value redacted for another reason (a JWT under an unlisted name) fails the check, naming the row: `#2 … holds a redacted value, which has no order`.
- **`claim:iat` warning.** `iat` has one-second resolution and often comes from a fixture, so a correct refresh can tie and fail. Prefer `distinct` on `header:Authorization` or `claim:jti`.

**Common to both:**
- Applied after matching, over every matched row (at most 500), not the capped lists. Unattributed rows counted through `includeUnattributed` are matched rows; they have no claims, so a `claim:` key fails on them by name.
- **Two rows at least.** One row compares nothing, so a retry that never happened would pass. `times: 0` or `1` with either check could only pass vacuously and is refused.
- **Undecided rows** (from body conditions) block the verdict, with or without `times`.
- **Prefer `times`.** With `times` omitted, a later duplicate can arrive after the check passed.

```text
ok = count meets times (count >= 2 when omitted) && no undecided rows && every key of both lists holds
```

Colliding rows did match, so they stay in `matched`. Keys that did not hold are listed in `failedComparisons`, and `message` gains the same lines (`#n` is the position in `matched`):

```json
"failedComparisons": [{ "check": "distinct", "key": "header:authorization",
  "reason": "#1 GET /v1/me → 401 and #2 GET /v1/me → 200 sent the same value (fingerprint 9f86d081884c7d65)",
  "requests": ["5B0C...", "7D21..."] }]
```

```text
Expected exactly 2 request(s) to GET /v1/me matching [distinct header:authorization], found 2, but header:authorization is not distinct.
Not distinct:
  header:authorization: #1 GET /v1/me → 401 and #2 GET /v1/me → 200 sent the same value (fingerprint 9f86d081884c7d65)
```

Reporting:
- `requests` holds up to 10 row ids.
- For `distinct`, the first repeated value is reported with every row sharing it, plus a count of further repeated values.
- For `increasing`, the first pair that is not increasing is reported.
- For rows without a comparable value, the first is reported, plus a count.

## 5. Errors

| Status | When | Message |
|---|---|---|
| `400` | not an array of strings, or empty | `distinct must be a non-empty array of keys such as "header:Authorization"` (`increasing` the same) |
| `400` | no colon, unknown source, empty name | `distinct[1]: 'Authorization' is not a key; use header:<name>, query:<name>, claim:<name> or body:<path>` |
| `400` | body path not singular | `distinct[0]: body path '$.items[*].id' can select several values; use names and indexes only` |
| `400` | body path invalid | `distinct[0]: body path '$.a[': <parser message> at column N` |
| `400` | key too long | `distinct[0]: a key is limited to 1024 characters` |
| `400` | a key twice in one list, or more than 8 keys | `distinct[2] repeats distinct[0]`, `distinct takes at most 8 keys` |
| `400` | `header:Cookie` | `distinct[0]: the cookie header keeps only cookie names, so it cannot be compared` |
| `400` | `increasing` on a credential key | `increasing[0]: header:authorization is a credential and keeps only a fingerprint, which has no order` |
| `400` | `times` is 0 or 1 | `distinct compares matched requests with each other; times must be 2 or more, or omitted` (`increasing` the same) |
| `400` | a body key needs more work or recursion than the server allows | `body:$.a: body path '$.a' needs more work than the server allows on the recorded bodies` |
| `409` | the key's capture flag is off | the existing header, query and body capture messages, unchanged |

Older servers:
- A server with `request-query-strict-fields` but without this feature answers `400 unknown field 'distinct'`.
- An older one ignores the field, so callers check `request-query-distinct` or `request-query-increasing` first.

## 6. Clients

Both clients:
- encode the keys as strings;
- check each capability once per client before the first query that uses it (cached, as for body expectations, with one call when both are needed);
- decode `failedComparisons`, empty by default.

A failed comparison is permanent, since rows do not change, so the polling `assert` throws as soon as `failedComparisons` is not empty instead of waiting for the timeout.

```swift
try client.assertRequest(endpoint: "GET /v1/me", times: 2, distinct: [.header("Authorization")], timeout: 5)
```

```kotlin
client.assertRequest("GET /v1/me", times = 2, distinct = listOf(MoqRequestKey.Header("Authorization")))
```

**Swift:**
- `struct MoqRequestKey: Encodable, Hashable, Sendable` with factories `.header(_:)`, `.query(_:)`, `.claim(_:)` and `.body(_:)`, encoded as its wire string.
- `MoqRequestQuery.distinct` and `.increasing` are `[MoqRequestKey]?`.
- `assertRequest(distinct: [MoqRequestKey] = [], increasing: [MoqRequestKey] = [])`, after `body:`, on both clients; each is sent only when not empty.
- No new enum has a `none` case, and no parameter is an optional enum.

**Kotlin:**
- `sealed interface MoqRequestKey` with `Header`, `Query`, `Claim` and `Body`.
- `distinct` and `increasing` are the last parameters of `assertRequest` on both clients, so `@JvmOverloads` keeps the existing overloads.

The result type is `MoqFailedComparison { check, key, reason, requests }` in both.

## 7. Server, tests, docs

**Server:**
- `RequestQuery.distinct` and `.increasing`.
- A type check beside `bodyOperandError`.
- A new `RequestQueryComparison.swift`, called from `evaluate` after the matching loop.
- Body values are read once per row for every body key of both lists, keeping only the scalars.
- `JSONPathEvaluationError` from a body key maps to a `400`.

**Tests:** a new `RequestQueryComparisonTests` covering:
- the driving case, with the same and with different fingerprints;
- each source;
- A, B, A fails `distinct`;
- a redacted body leaf;
- mixed forms after a credential-name change;
- every reason in section 3 and every error in section 5, with exact text;
- one row without `times` is not ok, and an undecided row blocks;
- unattributed rows counted with `includeUnattributed`;
- the same key in both lists;
- `Bearer X` against `Basic X`;
- `increasing` on numbers, strings, ties, booleans, text that is not a number, and a JWT-redacted value;
- no credential value in any reason.

Each client gets tests for the wire JSON, an empty list omitted, the capability checks, result decoding, and failing fast on a failed comparison.

**Docs:**
- `ADMIN_API.md`: the fields, a subsection, the result field and the capabilities;
- `RUNTIME_WORKFLOWS.md`, `ERROR_CATALOG.md`;
- `ADDONS.md`: claims used as keys must be in `trace_claims`; the default is `[sub]`;
- both client READMEs and doc comments, replacing the client-side fingerprint and `iat` comparisons;
- the serving-for-tests skill;
- `NON_GOALS.md`;
- the warnings in section 4.

**Studio:** no change. It sends no queries, rows keep their shape, and the Runtime Inspector lists whatever capabilities the server reports.

## 8. Non-goals check

- **Raw credentials:** nothing new is stored, and comparisons and messages use fingerprints.
- **Real authentication:** this proves a different credential was sent, not a valid or newer one.
- **Session attribution, recording, schema validation:** not touched.
- **Is it the server's job?** Yes, narrowly. A Swift or Kotlin test can compare fingerprints today, but a flow step cannot, and what counts as the same value is the server's knowledge.
- **A guard against growth:** add to `NON_GOALS.md`: "**A query language over request history.** Request queries filter rows and check that matched rows differ, or increase, on named keys; they do not group, aggregate, join or sort."
