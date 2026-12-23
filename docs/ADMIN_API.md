# Admin API Reference

The `moqserver` admin API is available under `/_admin/*` at runtime. Use it to inspect loaded endpoints, examine variant details, and switch the active variant for any endpoint without restarting the server.

## Authentication

Admin routes are **open by default**. To require authentication, set the `admin` block in your config file:

```yaml
admin:
  bearerToken: "admin-secret"      # optional — requires Authorization: Bearer <token>
  apiKeyHeader: "X-Admin-Key"      # optional — custom header name (defaults to X-Admin-Key)
  apiKey: "admin-key-value"        # optional — requires <apiKeyHeader>: <apiKey>
```

Either or both of `bearerToken` and `apiKey` may be configured. A request is authenticated if it satisfies **any** configured mechanism. If neither is configured, all admin requests are allowed without credentials.

When auth is required and fails, the server responds:

```
HTTP/1.1 401 Unauthorized
WWW-Authenticate: Bearer realm="mock-server-admin"
```

```json
{
  "error": "Unauthorized",
  "reason": "Admin authorization required"
}
```

---

## Endpoints

### GET `/_admin/endpoints`

Returns all loaded mock endpoints, sorted by method + path.

**Request**

```bash
curl http://127.0.0.1:8080/_admin/endpoints
```

With auth:

```bash
# Bearer token
curl -H "Authorization: Bearer admin-secret" http://127.0.0.1:8080/_admin/endpoints

# API key
curl -H "X-Admin-Key: admin-key-value" http://127.0.0.1:8080/_admin/endpoints
```

**Response** — `200 OK` — array of `EndpointListItem`

```json
[
  {
    "method": "GET",
    "path": "/api/v1/users",
    "key": "GET /api/v1/users",
    "variants": ["success", "empty", "unauthorized", "server-error"],
    "activeVariant": null,
    "currentCallCount": 2
  },
  {
    "method": "POST",
    "path": "/graphql",
    "key": "POST /graphql#GetUser",
    "operation": "GetUser",
    "variants": ["success", "not-found"],
    "activeVariant": "not-found",
    "currentCallCount": 0
  }
]
```

**`EndpointListItem` schema**

| Field | Type | Description |
|-------|------|-------------|
| `method` | `string` | HTTP method in uppercase (`GET`, `POST`, etc.) |
| `path` | `string` | API path as defined in the endpoint file, including `{param}` templates |
| `key` | `string` | The key overrides, call counts, scenarios and config `variantOverrides`/`delayOverrides` use |
| `operation` | `string \| null` | GraphQL operation selector (its name, or `query:<hash>` for an anonymous one); `null` for REST |
| `variants` | `string[]` | All variant names available for this endpoint |
| `activeVariant` | `string \| null` | Currently active runtime override, or `null` if none is set |
| `currentCallCount` | `integer` | Calls since the last reset |

GraphQL operations that share a route are addressed by every per-endpoint route below with an
`operation` query parameter, for example
`PUT /_admin/endpoints/POST/graphql/variant?operation=GetUser`. Without it, a GraphQL route answers
`404` and the hint lists the selectors.

---

### GET `/_admin/endpoints/:method/**`

Returns full detail for a single endpoint including per-variant status codes, delays, and auth requirement.

`:method` is the HTTP method (case-insensitive). The remainder of the path is the API path.

**Request**

```bash
# GET /api/v1/users
curl http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users

# GET /api/v1/users/{id}
curl http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/%7Bid%7D

# POST /api/v1/items
curl http://127.0.0.1:8080/_admin/endpoints/POST/api/v1/items
```

**Response** — `200 OK` — `EndpointDetail`

```json
{
  "method": "GET",
  "path": "/api/v1/users",
  "authRequirement": "bearer",
  "variants": [
    {
      "name": "success",
      "statusCode": 200,
      "hasBody": true,
      "delay": 0.05
    },
    {
      "name": "empty",
      "statusCode": 200,
      "hasBody": true,
      "delay": null
    },
    {
      "name": "unauthorized",
      "statusCode": 401,
      "hasBody": true,
      "delay": null
    },
    {
      "name": "server-error",
      "statusCode": 500,
      "hasBody": true,
      "delay": null
    }
  ],
  "activeVariant": null
}
```

**`EndpointDetail` schema**

| Field | Type | Description |
|-------|------|-------------|
| `method` | `string` | HTTP method in uppercase |
| `path` | `string` | API path including `{param}` templates |
| `authRequirement` | `string` | Auth requirement string (see below) |
| `key` | `string` | Runtime state key (see `EndpointListItem.key`) |
| `operation` | `string \| null` | GraphQL operation selector, or `null` for REST |
| `variants` | `VariantDetail[]` | Full detail for each variant |
| `activeVariant` | `string \| null` | Currently active runtime override, or `null` |
| `currentCallCount` | `integer` | Calls since the last reset |
| `strictCallCount` | `boolean` | Whether an uncovered call number is rejected with `409` |

**`authRequirement` values**

| Value | Meaning |
|-------|---------|
| `"none"` | No auth required |
| `"bearer"` | Requires `Authorization: Bearer <token>` |
| `"basic"` | Requires `Authorization: Basic <base64>` |
| `"apiKey(X-API-Key)"` | Requires named API key header |
| `"oauth2"` | Requires OAuth2 bearer token, no specific scopes |
| `"oauth2(read:pets, write:pets)"` | Requires OAuth2 bearer with listed scopes |
| `"openIdConnect"` | Requires OpenID Connect bearer token |
| `"allOf(bearer, apiKey(X-Sig))"` | All listed requirements must be satisfied |
| `"anyOf(bearer, apiKey(X-Sig))"` | Any one listed requirement must be satisfied |

**`VariantDetail` schema**

| Field | Type | Description |
|-------|------|-------------|
| `name` | `string` | Variant name (e.g. `success`, `error-500`) |
| `statusCode` | `integer` | HTTP status code this variant returns |
| `hasBody` | `boolean` | Whether this variant has a response body |
| `delay` | `number \| null` | Response delay in seconds, or `null` for no delay |

**Error responses**

| Status | Condition |
|--------|-----------|
| `401 Unauthorized` | Admin auth required and credentials missing or invalid |
| `404 Not Found` | No endpoint matches the given method + path |

`404` response body:

```json
{
  "error": "Not Found",
  "reason": "Endpoint not found: GET /api/v1/unknown. Use GET /_admin/endpoints to list all available endpoints."
}
```

---

### PUT `/_admin/endpoints/:method/**/variant`

Sets a runtime variant override for the specified endpoint. Future requests to that endpoint will use this variant (highest priority after `X-Mock-Variant` header).

**Request**

```bash
curl -X PUT \
  http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/variant \
  -H "Content-Type: application/json" \
  -d '{"variant": "server-error"}'
```

**Request body** — `SetVariantRequest`

| Field | Type | Description |
|-------|------|-------------|
| `variant` | `string` | Name of the variant to activate |
| `times` | `integer`, optional | Apply the override to only the next `times` requests that reach variant selection, then clear it so normal selection resumes. Requests rejected first (auth, request rules) don't use it up. Must be 1 or more. Omit to keep the override until reset |

`{"variant": "unauthorized", "times": 1}` is how a test makes the next call fail once, for example
to check that the app refreshes its token and retries. Sent with `X-Mock-Session`, it affects only
that session. Limited overrides are never persisted.

**Response** — `200 OK` — `MessageResponse`

```json
{
  "message": "Active variant set to 'server-error' for GET /api/v1/users"
}
```

**Error responses**

| Status | Condition |
|--------|-----------|
| `400 Bad Request` | Variant name not found on the endpoint |
| `401 Unauthorized` | Admin auth required and credentials missing or invalid |
| `404 Not Found` | No endpoint matches the given method + path |

`400` response body:

```json
{
  "error": "Bad Request",
  "reason": "Variant 'does-not-exist' not found for GET /api/v1/users"
}
```

---

### DELETE `/_admin/endpoints/:method/**/variant`

Clears the runtime variant override for the specified endpoint, returning it to normal variant selection (config override → request matching → Accept negotiation → declared default → declaration order).

**Request**

```bash
curl -X DELETE http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/variant
```

**Response** — `200 OK` — `MessageResponse`

```json
{
  "message": "Variant reset to default for GET /api/v1/users"
}
```

**Error responses**

| Status | Condition |
|--------|-----------|
| `401 Unauthorized` | Admin auth required and credentials missing or invalid |
| `404 Not Found` | No endpoint matches the given method + path |

---

### DELETE `/_admin/endpoints/:method/**/call-count`

Resets the endpoint's call counter to zero, so `call_count`-scoped variants become eligible from
call 1 again. Independent of the variant override above — resetting one does not reset the other.

**Request**

```bash
curl -X DELETE http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/call-count
```

**Response** — `200 OK` — `MessageResponse`

```json
{
  "message": "Call count reset for GET /api/v1/users"
}
```

**Error responses**

| Status | Condition |
|--------|-----------|
| `401 Unauthorized` | Admin auth required and credentials missing or invalid |
| `404 Not Found` | No endpoint matches the given method + path |

---

### GET `/_admin/version`

Reports what this server binary is and which admin-API behaviours it supports, so a client can check
before relying on them instead of probing each feature.

```json
{
  "version": "1.2.3",
  "commit": "0123456789abcdef0123456789abcdef01234567",
  "capabilities": [
    "request-headers", "request-rejections", "request-query", "limited-overrides", "request-query-parameters",
    "credential-name-lists", "request-bodies", "request-body-predicates", "request-body-redaction",
    "request-query-strict-fields", "request-query-distinct", "request-query-increasing",
    "reload-diagnostics", "server-settings", "project-variables"
  ]
}
```

`version` (bare SemVer) and `commit` are set only on release builds, binaries and container images;
a build from source reports both as `null`. `moqserver --version` prints the same information:
`1.2.3 (0123456789ab)`, or `unreleased build`.

Check `capabilities` rather than `version` when you need a specific behaviour: it is accurate for
source builds pinned to a commit, too. A server without this route predates all of them.

| Capability | Behaviour |
|---|---|
| `request-headers` | `serve --capture-request-headers` records redacted request headers on history rows |
| `request-rejections` | History rows carry `rejection` when the server refused a request itself |
| `request-query` | `POST /_admin/requests/query` and `/_admin/requests/mark`, including the `unmatched` filter and the `400` for an unknown `endpoint` key |
| `limited-overrides` | `PUT /_admin/endpoints/:method/**/variant` accepts `times` |
| `request-query-parameters` | `serve --capture-request-query` records query parameters on history rows (`requestQuery`), and request queries accept `query` predicates |
| `credential-name-lists` | Credentials are recognized by exact names only ([credential names](RUNTIME_WORKFLOWS.md#credential-names)): built-in lists, the bundle's `redact:`, declared auth headers and `--redact-*` flags, with `except` and `--no-redact-*` exemptions |
| `request-bodies` | `serve --capture-request-bodies <bytes>` records `requestBody {value, encoding, size, truncated, contentType}` on history rows ([body capture](#body-capture)) |
| `request-body-predicates` | Request queries accept `body` conditions: JSONPath (RFC 9535) with filters and without function extensions, the body operators and quantifiers, and the `undecided` result list |
| `request-body-redaction` | Captured bodies have credentials replaced with `[redacted]` and listed in `requestBody.redactions` with a fingerprint; JSON the server cannot read is `withheld` |
| `request-query-strict-fields` | Request queries refuse unknown fields, at the top level and inside each predicate, with `400` |
| `request-query-distinct` | Request queries accept `distinct`: keys on which the matched rows must all differ, reported in `failedComparisons` ([comparing matched requests](#comparing-matched-requests)) |
| `request-query-increasing` | Request queries accept `increasing`: keys whose value must increase from each matched row to the next |
| `reload-diagnostics` | `POST /_admin/reload` returns `diagnostics`: the validation warnings of the reloaded bundle |
| `server-settings` | `GET /_admin/settings` reports the launch options a client can depend on ([settings](#get-_adminsettings)) |
| `project-variables` | Response headers and text bodies render `{{name}}` from the bundle's `variables:`, with `--variable` and `MOQ_VAR_<name>` overrides, and `GET /_admin/variables` lists the names in effect ([variables](#get-_adminvariables)) |

Capability names are permanent. New behaviours add a name; a name disappears only with the
behaviour it describes.

---

### GET `/_admin/settings`

Reports how this server was started, so a suite can check that sessions are required or that headers
are captured before relying on it. Capabilities say what a server can do; settings say what is
switched on. Capability: `server-settings`.

```json
{
  "requireSession": true,
  "captureRequestHeaders": true,
  "captureRequestQuery": false,
  "captureRequestBodies": 65536,
  "maxBodySize": 10485760
}
```

| Field | Launch option |
|---|---|
| `requireSession` | `--require-session` |
| `captureRequestHeaders` | `--capture-request-headers` |
| `captureRequestQuery` | `--capture-request-query` |
| `captureRequestBodies` | `--capture-request-bodies`, in bytes; `0` when off |
| `maxBodySize` | `--max-body-size`, in bytes |

The values are fixed for the life of the process and the same for every session, so `X-Mock-Session`
is ignored. The response never includes credentials, config file contents, redacted names, addresses
or file paths. Like every admin route, it needs admin credentials when the config file sets them, and
is open to any caller when it doesn't.

---

### GET `/_admin/variables`

Lists the [project variables](API_GUIDE.md#project-variables) the served bundle declares, sorted by
name, and where the value in use comes from. Capability: `project-variables`.

```json
{
  "variables": [
    { "name": "baseURL", "source": "argument" },
    { "name": "region", "source": "project" }
  ]
}
```

`source` is `project` (the default in `project.yml`), `environment` (`MOQ_VAR_<name>`) or `argument`
(`--variable`). The list is empty when the bundle declares none, and follows the last successful
reload. Variables are the same for every session, so `X-Mock-Session` is ignored.

Values are never returned, since one may be a secret. To check a value, request a mock endpoint that
uses it.

---

### Runtime routes

| Route | Purpose |
|-------|---------|
| `GET /_admin/requests`, `DELETE /_admin/requests` | Request history (newest first, at most 500) |
| `GET /_admin/scenarios`, `PUT /_admin/scenarios`, `DELETE /_admin/scenarios` | List, define (`{"name","overrides"}`) or remove (`{"name"}`) scenarios |
| `PUT /_admin/scenario` | Activate a scenario: `{"name": "..."}` |
| `DELETE /_admin/state` | Clear runtime overrides and call counts |
| `POST /_admin/sessions` | Create an isolated session; returns `{"id": "..."}` |
| `GET /_admin/sessions` | Live sessions: `[{"id","createdAt","lastUsedAt","expiresAt"}]` (Unix seconds; `expiresAt` is `null` when expiry is off) |
| `DELETE /_admin/sessions/:id` | Release a session |
| `POST /_admin/reload` | Reload the bundle from disk; returns `{"endpoints","scenarios","sessions","warnings","diagnostics"}` ([fields](#reload-result)), `422` if the bundle is invalid |

Sessions expire after `serve --session-idle-timeout` seconds (default 1800) without a request or
admin call that names them. See [RUNTIME_WORKFLOWS.md](RUNTIME_WORKFLOWS.md) for scenarios,
sessions and reload semantics.

### Reload result

`POST /_admin/reload` answers with two separate lists:

- `warnings`: runtime state the new bundle could not keep, such as an override for a variant that no
  longer exists. It is empty when nothing was dropped, whatever validation says about the bundle.
- `diagnostics`: what validation warns about in the bundle now served, the same warnings `serve`
  prints at startup and `moqserver validate` reports. Errors never appear here; they give `422`.

```json
{
  "endpoints": 12, "scenarios": 2, "sessions": 0, "warnings": [],
  "diagnostics": [
    {
      "severity": "warning", "code": "W_UNDECLARED_VARIABLE",
      "message": "{{host}} refers to a variable that is not declared under variables: in project.yml, so it is served as written.",
      "file": "endpoints/get-user.yml", "field": "variants[0].body", "endpointId": "get-user", "variantName": "ok"
    }
  ]
}
```

`code`, `file`, `field`, `endpointId` and `variantName` are absent when they don't apply. Codes are
listed in [ERROR_CATALOG.md](ERROR_CATALOG.md); messages may be reworded.

---

## Test-Support Package

For an iOS/macOS app, `server/MoqTestSupport` wraps these routes as `MoqClient` (sessions, variants,
call counts, scenarios, request history, reload; blocking or `asyncClient`) and the older static
`MoqControl`. Android and JVM tests use the Kotlin `MoqClient` in `clients/kotlin` (blocking or
`suspending`). Both offer `MoqTestSession`, which opens a session per test and closes it after the
closing checks. See their READMEs rather than hand-rolling these HTTP calls per app.

---

## Variant Override Persistence

By default, runtime overrides set via `PUT /_admin/.../variant` are held in memory and lost on restart.

To persist overrides across restarts, set `overridesPersistencePath` in your config file:

```yaml
overridesPersistencePath: "./tmp/variant-overrides.json"
```

The file is created automatically on first write and loaded at startup.

---

## Integration and CI Usage

### Wait until server is ready

Poll `/_admin/endpoints` before running tests:

```bash
until curl -sf http://127.0.0.1:8080/_admin/endpoints > /dev/null; do
  echo "Waiting for moqserver..."
  sleep 1
done
echo "Server ready."
```

### Switch variants in test setup/teardown

```bash
# Force error scenario
curl -sf -X PUT \
  http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/variant \
  -H "Content-Type: application/json" \
  -d '{"variant": "server-error"}'

# Run your test...

# Reset to default after test
curl -sf -X DELETE \
  http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users/variant
```

### List all available variants for an endpoint

```bash
curl -s http://127.0.0.1:8080/_admin/endpoints/GET/api/v1/users | \
  jq '[.variants[].name]'
```

### Verify no overrides are active

```bash
curl -s http://127.0.0.1:8080/_admin/endpoints | \
  jq '[.[] | select(.activeVariant != null)]'
# Should return [] when no overrides are set
```

## Scenarios, sessions and request history

All routes below require the same admin credentials as endpoint management. Send `X-Mock-Session`
for session-local operations; omit it for global state.

| Method/path | Behavior |
|---|---|
| `GET /_admin/scenarios` | List/export named scenario definitions |
| `PUT /_admin/scenarios` | Define `{name, overrides: {"METHOD /template": "variant"}}` |
| `DELETE /_admin/scenarios` | Remove the definition named by `{name}`; active overrides remain until reset |
| `PUT /_admin/scenario` | Activate `{name}`; atomically replace overrides and reset counters |
| `DELETE /_admin/state` | Reset all overrides and counters |
| `DELETE /_admin/endpoints/:method/**/state` | Reset one endpoint's override and counter together |
| `GET /_admin/requests` | Newest-first history, at most 500 records |
| `POST /_admin/requests/query` | Evaluate a request query (below) and return the verdict |
| `POST /_admin/requests/mark` | Returns `{timestamp}`, the server's current Unix time, for a later `since` |
| `DELETE /_admin/requests` | Clear history |
| `POST /_admin/sessions` | Create isolated state; returns `{id}` |
| `DELETE /_admin/sessions/:id` | Release session (idempotent) |

History records have `id`, `timestamp` (Unix seconds), `method`, `path`, `endpoint`, `status`,
optional `variant`, `reason`, optional `callNumber`, optional `requestBody` (with
`serve --capture-request-bodies`: `{value, encoding, size, truncated, contentType, redactions, redactedSize,
withheld}`; see [body capture](#body-capture)), optional `requestHeaders` (with
`serve --capture-request-headers`: `[{name, value, truncated, redacted, scheme, fingerprint, cookieNames}]`), optional
`requestQuery` (with `serve --capture-request-query`: `[{name, value, truncated, redacted, fingerprint}]` in the order
sent, repeats included; [credential parameters](RUNTIME_WORKFLOWS.md#credential-names) keep only `fingerprint`),
optional
`rejection` (`{kind, code, message}` when the server refused the request itself; `kind` is `auth`, `request_rule`,
`session`, `call_count` or `no_variant`), and optional `addons` (add-on annotations
keyed by add-on id, e.g. `{"jwt-claims": {"sub": "user-1"}}` — see [ADDONS.md](ADDONS.md)). See [runtime workflows](RUNTIME_WORKFLOWS.md)
for limits, lifecycle, scenario examples and parallel-test setup.

### Request queries

`POST /_admin/requests/query` answers a question about request history on the server, so the Swift
and Kotlin test clients and any script evaluate the same predicates the same way. Send
`X-Mock-Session` to query that session's history. Every field is optional.

| Field | Type | Meaning |
|---|---|---|
| `endpoint` | `string` | Matched endpoint key, e.g. `GET /v1/users/{id}` (method compares case-insensitively) |
| `method`, `path` | `string` | Request method and concrete path, e.g. `/v1/users/42` |
| `since` | `number` | Only rows at or after this Unix time (from `POST /_admin/requests/mark`) |
| `rejected` | `boolean` | `true`: only rows with a `rejection`; `false`: only served rows |
| `unmatched` | `boolean` | `true`: only requests to a path no endpoint serves (no `endpoint` and no `rejection`). Both clients' `unmatchedRequests()`/`assertNoUnmatchedRequests()` use this, so a rejected request (e.g. an unknown session) counts as rejected, not unmatched |
| `headers` | `HeaderPredicate[]` | See below; needs `serve --capture-request-headers` (`409` otherwise) |
| `query` | `QueryPredicate[]` | See below; needs `serve --capture-request-query` (`409` otherwise) |
| `claims` | `{string: string}` | Each must equal the row's `addons["jwt-claims"]` value |
| `times` | `integer` | Exact number of matches expected; omitted means at least one |
| `scope` | `"session"` \| `"sessionless"` | `sessionless` (needs `X-Mock-Session`): global rows recorded since that session was created, i.e. requests that reached the server without a valid session while the test ran |
| `includeUnattributed` | `boolean` | With `sessionless` and `claims`: also count session-less rows that carry no token claims |
| `body` | `BodyPredicate[]` | Conditions on the JSON request body, see [body conditions](#body-conditions); needs `serve --capture-request-bodies <bytes>` (`409` otherwise) |
| `distinct` | `string[]` | Keys on which the matched rows must all differ, e.g. `["header:Authorization"]`; see [comparing matched requests](#comparing-matched-requests) |
| `increasing` | `string[]` | Keys whose value must increase from each matched row to the next, e.g. `["body:$.sequence"]` |

The query is read as JSON whatever its `Content-Type`. A field this server does not define, a field
sent twice, or a mistyped operand is refused with `400` naming it (`body[0]: unknown field 'equal'.
Did you mean 'equals'?`), at the top level and inside each predicate, so a misspelled condition
fails instead of being ignored (capability `request-query-strict-fields`).

A `HeaderPredicate` is `{name, present?, scheme?, fingerprint?, fingerprintOf?, equals?}`. Every
field that is set must hold for one occurrence of the header; `present: false` alone means the
header was not sent. `scheme` compares case-insensitively. `fingerprint` is the recorded 16-hex
value; `fingerprintOf` is a credential the server fingerprints for you (the token without
`Bearer `). `equals` is refused (`400`) for credential headers, which store no value.

The server never sees a request's `Host` header. Vapor 5's HTTP server moves it out of the header
fields into the request authority, which it does not pass on, so `Host` is missing from
`requestHeaders`, a `HeaderPredicate` on `Host` only ever matches `present: false`, and a
`header:Host` key in `distinct` or `increasing` finds no value on any row. `X-Forwarded-Host` and
every other header are recorded as sent.

A `QueryPredicate` is `{name, present?, equals?, fingerprint?, fingerprintOf?}`, with the same rules
applied to one occurrence of a query parameter. Names compare case-sensitively and values are
compared after percent-decoding. `equals` is refused (`400`) for
[credential parameters](RUNTIME_WORKFLOWS.md#credential-names) such as `api_key` or `access_token`,
which store only a fingerprint; ordinary names such as `keyword` accept it. Near-miss lines show the parameters the
request sent, e.g. `GET /v1/items?status=open → 200: failed query status = 'done'`.

Filters that could never match are refused (`400`) rather than silently matching nothing, which
would make a `times: 0` check pass. `endpoint` must name a loaded `METHOD /template` key; one that
differs only by a trailing slash resolves to that key, and an unknown one names the closest key
("Did you mean 'GET /v1/user/profile/'?"). GraphQL `#operation` keys are refused because history
records the route (`POST /graphql`). `method` must be an HTTP method and `path` must start with
`/`; any concrete path is otherwise accepted, since the app may call paths the bundle doesn't serve.

Rows are first narrowed by `scope`, `since`, `endpoint`, `method` and `path`; candidates that then
fail `rejected`, `unmatched`, `headers`, `query`, `claims` or `body` are reported as near misses. The
response is `{ok, count, expected, matched, nearMisses: [{request, failed}], undecided: [{request,
reason}], failedComparisons: [{check, key, reason, requests}], unattributed, message}`: `matched` is
oldest first, `nearMisses` holds up to 10 rows with the labels of the predicates they failed,
`undecided` up to 10 rows whose body conditions could not be checked (see below),
`failedComparisons` the `distinct` and `increasing` keys that did not hold, and `message` is a
readable verdict to use as an assertion failure message.

When a `sessionless` check fails, `message` lists up to 10 of the requests with what helps find
their sender: the arrival time on the server clock (ISO 8601, then the seconds `since` takes, cut to
milliseconds), the token claims the `jwt-claims` add-on recorded, and the `User-Agent` when
`serve --capture-request-headers` is on and the header is not redacted. It ends by noting that on a
server shared by parallel workers these requests may come from another worker or test. The server
still attributes requests only by `X-Mock-Session`.

```text
GET /v1/me → 428 (session session_required: Missing X-Mock-Session header) [at 2026-12-07T14:03:21.512Z (1796652201.512), claim sub="user-2", User-Agent "ExampleApp/1.0"]
```

```sh
# GET /v1/me was called exactly once with a Bearer token whose sub is u1
curl -s -X POST http://127.0.0.1:8080/_admin/requests/query -H "X-Mock-Session: $SESSION" \
  -H 'Content-Type: application/json' \
  -d '{"endpoint":"GET /v1/me","times":1,"headers":[{"name":"Authorization","scheme":"Bearer"}],"claims":{"sub":"u1"}}'

# GET /v1/items was sent with status=done (needs serve --capture-request-query)
curl -s -X POST .../_admin/requests/query -H "X-Mock-Session: $SESSION" \
  -d '{"endpoint":"GET /v1/items","query":[{"name":"status","equals":"done"}]}'

# No request was rejected, and none reached the server without this session
curl -s -X POST .../_admin/requests/query -H "X-Mock-Session: $SESSION" -d '{"rejected":true,"times":0}'
curl -s -X POST .../_admin/requests/query -H "X-Mock-Session: $SESSION" -d '{"scope":"sessionless","times":0}'

# Exactly one purchase event, however many other events shared the endpoint (needs serve --capture-request-bodies)
curl -s -X POST .../_admin/requests/query -H "X-Mock-Session: $SESSION" \
  -d '{"endpoint":"POST /v1/events","times":1,"body":[{"path":"$.type","equals":"purchase"}]}'
```

#### Body conditions

A `BodyPredicate` is a JSONPath that selects nodes in the JSON request body, plus operators the
selected nodes must satisfy. Every condition in `body` must hold for the row (AND), as with
`headers` and `query`.

A server older than this feature ignores `body` and counts every row, so an "at least one" check
would pass on any request. Scripts should check that `GET /_admin/version` lists
`request-body-predicates` first; the Swift and Kotlin clients do this automatically.

```json
{
  "endpoint": "POST /v1/orders",
  "times": 1,
  "body": [
    { "path": "$.currency", "in": ["EUR", "USD"] },
    { "path": "$.items[*].qty", "gt": 0, "quantifier": "all" },
    { "path": "$.items[?@.sku == 'A1'].qty", "equals": 2 },
    { "path": "$.coupon", "present": false },
    { "path": "$.customer.email", "endsWith": "@example.test", "ignoreCase": true },
    { "path": "$.refresh_token", "fingerprintOf": "the-expected-token" }
  ]
}
```

`path` is [RFC 9535](https://www.rfc-editor.org/rfc/rfc9535) JSONPath, exactly as the RFC defines it:

| Syntax | Meaning | Example |
|---|---|---|
| `$` | The whole body | `$` |
| `.name`, `['name']` | Member of an object (case-sensitive) | `$.user.email`, `$['content-type']` |
| `[0]`, `[-1]` | Array element; negative counts from the end | `$.items[0]` |
| `.*`, `[*]` | Every member value or element | `$.items[*].qty` |
| `[1:3]`, `[::2]` | Slice `start:end:step` | `$.items[:2]` |
| `[0,2]`, `['a','b']` | Several selectors | `$.user['first','last']` |
| `..name`, `..*` | Descendants at any depth | `$..id` |
| `[?...]` | Filter: comparisons, `&&`, `\|\|`, `!`, parentheses, existence | `$.items[?@.qty > 1 && @.gift == true]` |

Function extensions (`length()`, `match()`, ...) are refused with `400`. A filter tests the
*children* of the node it is attached to: to test a top-level field write
`{"path": "$.type", "equals": "purchase"}`, not `$[?@.type == 'purchase']`.

| Operator | Operand | Holds for a node when |
|---|---|---|
| `present` | boolean | `true`: the path selects something (a `null` member counts). `false`: it selects nothing; combines with no other operator or `quantifier` (`400`) |
| `equals` | any JSON value | the node deep-equals it; `1` equals `1.0`, objects compare without regard to member order |
| `in` | non-empty array | the node equals one of the values |
| `contains`, `startsWith`, `endsWith` | string | the node is a string that contains, starts or ends with it |
| `matchesRegex` | string | the node is a string in which the pattern is found (unanchored; use `^...$`) |
| `gt`, `gte`, `lt`, `lte` | number or string | the node has the operand's type and compares so; strings by Unicode scalar, which sorts ISO 8601 dates |
| `type` | `string`, `number`, `integer`, `boolean`, `null`, `object`, `array` | the node has that type; `integer` is a number with no fractional part, so `1.0` qualifies |
| `length` | integer | a string with that many Unicode scalars, an array with that many elements, or an object with that many members |
| `fingerprintOf` | string | the node's fingerprint (first 16 hex of SHA-256, as for headers) equals the operand's; the way to compare a credential |
| `ignoreCase` | boolean | modifier for `equals`, `in`, `contains`, `startsWith`, `endsWith`, `matchesRegex`; refused (`400`) without one of them |
| `quantifier` | `any` (default), `all`, `none` | how many selected nodes must satisfy the other operators: at least one; all, and at least one is selected; none (true when nothing is selected) |

Comparisons never convert between types: `"5"` is not `5`, and `true` is not `"true"`. Numbers
compare by exact value at any size. A condition with only a `path` means `present: true`.

Which rows can be checked:

| Row | Result |
|---|---|
| Complete UTF-8 body that parses as JSON, whatever its `Content-Type` | evaluated |
| No body, a body that is not JSON, or a binary (`base64`) body | fails every condition, including `present: false`, with the reason |
| Truncated body, withheld body, or JSON beyond this server's limits (nesting deeper than 64, numbers longer than 1024 characters) | **undecided** |

Undecided rows are listed in `undecided`. Without `times`, one definite match is enough for `ok`;
with `times`, `ok` is false while any undecided row exists, and the message says how large
`--capture-request-bodies` must be when bodies were truncated. A row that fails another predicate
is a normal near miss whatever its body.

Credentials: captured bodies are redacted (next section), and the server never compares a redacted
value. A value operator on a credential-named member (`{"path": "$.password", "equals": ...}`), a
filter that compares one, or any comparison that reaches a redacted value is refused with `400`.
Use `present` or `fingerprintOf`, or exempt the name under `redact.except`. Comparing a credential
member with `null` or a boolean, and `type`, stay allowed, since those values are not redacted.
Near-miss reasons echo the value found (at most three nodes, each cut to 64 characters; objects and
arrays are summarized, redacted values print as `<redacted>`).

Limits: at most 16 conditions per query, paths and patterns up to 1024 characters. A path that needs
more work or recursion than the server allows on the recorded bodies, or regular expressions that
take more than a second in total, make the query a `400`.

A pattern that repeats a group whose passes can split the same text in many ways, such as `(a+)+`,
`(\w+\s?)*` or `(\w\w*)+`, is refused with `400` before any body is searched, since its search can
take exponential time. Give each pass a part the rest of it cannot match, as in `(\.[a-z]+)*`,
`(\d+,)*` or `(\s+\w+)*`, or make the inner quantifier possessive (`\w++`). The check does not catch
every slow pattern, for example overlapping alternatives such as `(a|aa)+`. On macOS the time limit
stops those; on Linux, Foundation's regex engine gives up on a search that backtracks too long and
reports no match, so such a condition can fail without an error there.

#### Comparing matched requests

`distinct` and `increasing` compare the matched rows with each other, after every other filter and
predicate. The driving case: an endpoint answers 401 once, the app refreshes its token and retries,
and the test proves the retry carried another credential.

```json
{ "endpoint": "GET /v1/me", "times": 2, "distinct": ["header:Authorization"] }
```

| Key | Reads | Needs |
|---|---|---|
| `header:<name>` | the captured header (name case-insensitive) | `serve --capture-request-headers` |
| `query:<name>` | the captured query parameter | `serve --capture-request-query` |
| `claim:<name>` | the claim the `jwt-claims` add-on recorded; list it under [`trace_claims`](ADDONS.md#jwt-claims) | the add-on |
| `body:<path>` | one JSON body value, by a path of names and indexes only (`$.user.id`) | `serve --capture-request-bodies <bytes>` |

A credential header or parameter, or a redacted body value, compares by its recorded fingerprint, so
no raw credential is needed. For `Authorization` the fingerprint is of the credential after the
scheme, so the same token under another scheme is the same value. `header:Cookie` cannot be
compared (`400`: only cookie names are stored), and a key is at most 1024 characters. Numbers
redacted on one row and stored on another compare by fingerprint of their spelling, so `1234` and
`1234.0` then differ.

- **`distinct`**: no two matched rows share a value, per key and whatever their order (A, B, A fails).
  Each key is checked on its own: `["header:Authorization", "claim:sub"]` fails a token refresh by
  the same user, because `sub` repeats; use the header or `claim:jti`.
- **`increasing`**: each row's value is strictly greater than the previous row's, in the order the
  server finished answering. A variant delay can reorder concurrent requests, so use it for
  sequential requests such as a retry. Header, query and claim values must be exact JSON numbers
  (`10` comes after `9`; `007`, `+5` and dates fail); body values must be all numbers or all strings
  (strings by Unicode scalar, so `"10"` sorts before `"9"`). A key that is a credential is refused
  (`400`): a fingerprint has no order. A value redacted for another reason, such as a JWT under a
  name that is not a credential, fails the check and names the row (`#2 … holds a redacted value,
  which has no order`). `claim:iat` has one-second resolution and often comes from a
  fixture, so a correct refresh can tie and fail; prefer `distinct` on `header:Authorization` or
  `claim:jti`.
- **Every matched row must give exactly one value** per key. A row that sent no such header, sent it
  twice, has no recorded claim, or whose body path selects an object, nothing, or a truncated or
  withheld body, fails the check, named in the reason. Narrow the rows with other predicates first.
  Session-less rows counted through `includeUnattributed` carry no claims, so a `claim:` key fails
  on them.
- **At least two rows**: with `times` omitted, `ok` needs two or more matched rows; `times` 0 or 1
  with either check is refused (`400`). Prefer `times`: without it, a later duplicate can arrive after
  the check passed.
- `ok` also needs no `undecided` rows, with or without `times`.

Each key that did not hold is listed in `failedComparisons` with up to 10 row ids, and `message`
names the rows by their position in `matched`:

```text
Expected exactly 2 request(s) to GET /v1/me matching [distinct header:authorization], found 2, but header:authorization is not distinct.
Not distinct:
  header:authorization: #1 GET /v1/me → 401 and #2 GET /v1/me → 200 sent the same value (fingerprint 9f86d081884c7d65)
```

Keys are refused with `400` when malformed, when a body path can select several values, when a list
is empty, repeats a key or has more than 8, and with `409` when the key's capture flag is off. A
server without these checks refuses the fields as unknown (`400`) if it has
`request-query-strict-fields`, and ignores them if it is older, so scripts check
`GET /_admin/version` for `request-query-distinct` or `request-query-increasing` first; the Swift
and Kotlin clients do.

#### Body capture

`serve --capture-request-bodies <bytes>` records `requestBody` on every history row:

- `value`, `encoding` (`utf8` or `base64`), `size` (bytes as sent) and `truncated`; `contentType` is
  the media type, lowercased and without parameters.
- Credentials are replaced with `[redacted]` before the body is stored, using the
  [credential names](RUNTIME_WORKFLOWS.md#credential-names) for query parameters: in JSON, every
  string or number below a credential-named member and every string holding a JWT under a name that
  is not exempt (objects and arrays keep their shape; `null` and booleans are kept); in
  form-urlencoded and multipart bodies, credential fields; in other text, `"name": value` pairs under
  a credential name and every JWT. Binary bodies are stored as sent.
- `redactions` lists each replaced value as `{path, fingerprint}` (JSON, an RFC 9535 normalized path
  such as `$['user']['password']`), `{name, fingerprint}` (a field of a body that is not JSON) or
  `{fingerprint}` alone (a JWT found by its shape); `redactedSize` is the size of the
  redacted text when redaction changed the body. A body with nothing to redact is stored byte for byte.
- `withheld` says why a body was not stored at all: JSON this server cannot read, which therefore
  cannot be redacted by name, or more than 256 credentials.
