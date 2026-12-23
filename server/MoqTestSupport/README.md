# MoqTestSupport

`MoqControl` drives a running `moqserver` instance from an iOS/macOS app's own UI or integration
tests — select a variant, reset one, or reset a call counter — via moqserver's admin API
(`docs/ADMIN_API.md`). It exists because the app under test sends its own headers, so
`X-Mock-Variant` can't select a scenario from the test side; only the admin API can reach in from
outside.

See `server/skills/moqserver-scenario-design` for when to reach for this versus a bundle's own
`call_count`.

## Adding it to an app

The package manifest is at the repository root, so add the repository URL (Xcode: File > Add
Package Dependencies...) and link the `MoqTestSupport` product to your UI test target. It brings in
only this library, not the server. It needs Swift 6.4.4 or newer (Xcode 27.3) and supports iOS 15+
and macOS 12+. In your own `Package.swift`:

```swift
.package(url: "https://github.com/ArjangConsulting/moqserver.git", revision: "<commit>"),
// ...
.product(name: "MoqTestSupport", package: "moqserver")
```

No release is tagged yet, so pin a commit; switch to `from: "<version>"` once releases exist. For
a local checkout, use `.package(path: "../moqserver")` with the same product.

## Usage

```swift
import MoqTestSupport
import XCTest

final class ItemDetailsUITests: XCTestCase {
    override func tearDown() {
        MoqControl.resetAll(for: "GET", path: "/v1/items/42/")
        super.tearDown()
    }

    func testRetryAfterServerError() throws {
        try MoqControl.selectVariant("serverError", for: "GET", path: "/v1/items/42/")
        // …launch the app, navigate to the screen, assert the error state…

        try MoqControl.resetVariant(for: "GET", path: "/v1/items/42/")
        // …tap Retry, assert the content loaded…
    }
}
```

`MoqControl.baseURL` defaults to `http://127.0.0.1:8080`, matching a locally launched
`moqserver serve` on its default port — set it in test-plan setup if your suite uses a different
port. `MoqControl.adminAuth` attaches admin credentials (`.bearer` / `.apiKey`) if the target
server's config requires them; leave it `nil` for the common unauthenticated-loopback setup.
`MoqControl.waitUntilReady(timeout:)` polls until the server responds, for a test plan that
launches `moqserver` itself rather than assuming it's already up.

**Reset what you set.** Overrides live in the running server process, not in the bundle — a test
that sets one and doesn't clear it leaks the override into whatever test runs next. Prefer
`resetAll(for:path:)` in `tearDown`.

## Instance clients and parallel suites

Prefer an immutable `MoqClient` for new tests. It throws `MoqControlError` on timeouts, transport
failures and non-success responses. Timeouts cancel the URLSession task; cancellation does not
undo a mutation the server has already accepted.

```swift
let client = MoqClient(baseURL: URL(string: "http://127.0.0.1:8080")!, auth: .bearer("admin-token"))
let isolated = try client.createSession()
// Configure the app to send X-Mock-Session: isolated.sessionID on its mock requests.
try isolated.selectVariant("error", for: "GET", path: "/users")
try isolated.resetAll() // overrides and counters together
// ... drive the app ...
try isolated.assertNoUnmatchedRequests() // fails on any path the bundle doesn't mock
try isolated.closeSession() // always release in teardown
```

`requests()` returns the session's request history (newest first) as `MoqRequestRecord`s, with the
matched endpoint, variant, selection reason, and add-on annotations such as the `jwt-claims` `sub`.
`unmatchedRequests()` returns the requests no endpoint served, and `clearRequests()` resets the
history. When the server runs with `--capture-request-bodies`, `requestBody` holds what the app sent,
with credentials redacted; check it with body expectations (below) rather than parsing it.

### Checking the server supports what a suite needs

`serverInfo()` returns the server's release, commit and capabilities (`GET /_admin/version`).
`requireCapabilities("request-query", "limited-overrides")` throws `MoqMissingCapabilitiesError`
naming whatever the running server lacks, so a suite can fail fast on an outdated server instead of
failing later on a missing route. The capability names are listed in
[ADMIN_API.md](../../docs/ADMIN_API.md#get-_adminversion).

`serverSettings()` returns how the server was started (`GET /_admin/settings`): whether it requires a
session, what it captures and its body limit. Use it to check a shared server before a suite relies on
those options. `variables()` lists the project variables the bundle declares and where each value
comes from (`GET /_admin/variables`), never the value. Both check the server's capabilities first and
throw `MoqMissingCapabilitiesError` on a server that lacks the route, without sending it the request.

### Asserting what the app sent

The server evaluates these checks (`POST /_admin/requests/query`), so Swift, Kotlin and scripts
agree on what they mean. A failed check throws `MoqRequestAssertionError`, whose description lists
the near misses or the offending requests. Header expectations need
`serve --capture-request-headers`, query expectations need `serve --capture-request-query`, body
expectations need `serve --capture-request-bodies <bytes>`, and claims come from the `jwt-claims`
add-on. Without `endpoint`, `assertRequest` counts requests to any path.

```swift
// GET /v1/me was called twice with this user's Bearer token, and the retry sent a different token.
try isolated.assertRequest(
    endpoint: "GET /v1/me", times: 2, headers: [.scheme("Authorization", "Bearer")],
    distinct: [.header("Authorization")], claims: ["sub": uid])

// No Authorization header on the content call.
try isolated.assertRequest(endpoint: "GET /content/{id}", headers: [.absent("Authorization")])

// The list was fetched with the filter the screen shows, not just any legal one.
let fetches = try isolated.assertRequest(endpoint: "GET /v1/items", query: [.equals("status", "done")])
XCTAssertEqual(fetches.last?.queryValues("page"), ["1"])

// The app reached this session at all (any path), waiting up to 5 seconds.
try isolated.assertRequest(timeout: 5)

// Nothing after sign-out carried a token.
let signedOut = try isolated.mark()
// ... sign out and browse ...
try isolated.assertRequest(endpoint: "GET /v1/me", times: 0, headers: [.present("Authorization")], since: signedOut)

// Exactly one purchase event, however many other events shared the endpoint.
try isolated.assertRequest(endpoint: "POST /v1/events", times: 1, body: [.equals("$.type", "purchase")])

// Every line had a positive quantity, no coupon was sent, and the refresh token was the expected one.
try isolated.assertRequest(
    endpoint: "POST /v1/orders",
    body: [.greaterThan("$.items[*].qty", 0).all(), .absent("$.coupon"), .fingerprint("$.refresh_token", of: token)])

// After the test: no request was rejected, and none from this test's user skipped the session.
// MoqTestSession (below) runs these closing checks for you.
try isolated.assertNoRejectedRequests()
try isolated.assertAllRequestsCarrySession(claims: ["sub": uid])
```

Body paths are RFC 9535 JSONPath (`$.type`, `$.items[*].qty`, `$..id`, `$.items[?@.sku == 'A1']`).
Values are written as Swift literals (`"purchase"`, `2`, `true`, `nil`, `["a": 1]`), or wrapped
when they are variables (`.string(uid)`, `.int(Int64(count))`), and compared without type
conversion, so `"5"` is not `5`. `.all()` and `.none()` change how many selected nodes
must match. Credential members are redacted by the server, so compare them with `.fingerprint`. The
client checks once per client that the server supports body expectations (`request-body-predicates`)
and throws `MoqMissingCapabilitiesError` otherwise. A request whose body could not be checked (it was
truncated or withheld, or is JSON beyond the server's limits) is listed in `undecided`, and a check
with `times` fails; for truncated bodies, raise `--capture-request-bodies`.

`times: nil` means at least once. `timeout:` re-checks until the app has made the call. Matched
requests come back oldest first with `claims` and captured headers. `.fingerprint("Authorization",
of: token)` compares a known token without the server storing it, and `.equals(name, value)` works
only for headers that aren't credentials.

`distinct:` and `increasing:` compare the matched requests with each other: `distinct:
[.header("Authorization")]` proves no two requests sent the same token (compared by fingerprint), and
`increasing: [.body("$.sequence")]` that a value went up from each request to the next. Keys are
`.header`, `.query`, `.claim` (listed under the add-on's `trace_claims`) and `.body("$.user.id")`.
Every matched request must carry exactly one value for each key, at least two requests must match,
and `times:` 0 or 1 is refused; prefer giving `times:`, since without it a later duplicate can
arrive after the check passed. `increasing` follows the order the server finished answering, so use
it for sequential requests, and prefer `distinct` over `increasing` on `iat`, whose one-second
resolution can tie. A failed comparison throws at once instead of waiting for `timeout:`; the
client checks the `request-query-distinct` and `request-query-increasing` capabilities once.

To test a retry, fail only the next call in this session:

```swift
try isolated.selectVariant("unauthorized", for: "GET", path: "/v1/me", times: 1)
```

Inspect and drive server state without hand-written HTTP:

```swift
let endpoints = try client.endpoints()             // keys, variants, active overrides, call counts
let calls = try client.callCount(for: "POST", path: "/checkout")
try client.defineScenario("checkout-down", overrides: ["POST /checkout": "error"])
try client.activateScenario("checkout-down")
try client.selectVariant("error", for: "POST", path: "/graphql", operation: "GetUser")
// Re-read the bundle from disk; the result lists the state it dropped and the bundle's warnings.
try client.reload()
```

`async` tests use `client.asyncClient`, which offers every call without blocking a thread;
cancelling the calling task cancels the request:

```swift
let isolated = try await client.asyncClient.createSession()
try await isolated.asyncClient.activateScenario("checkout-down")
#expect(try await isolated.asyncClient.callCount(for: "POST", path: "/checkout") == 0)
```

Use a separate server per suite if the app cannot attach the session header. `activateScenario`
selects a previously defined scenario. The static `MoqControl` facade remains source-compatible
for existing serial XCTest suites and records an assertion before propagating a failed call.

## Per-test session lifecycle

`MoqTestSession` gives each test its own session and runs the usual closing checks in the right
order, so a suite doesn't copy its teardown from test to test. Open it in setup and hand `session.id`
to the app the way the app reads it. In teardown, `finish(beforeChecks:)`:

1. runs `beforeChecks`, where the test stops the app, so no late request reaches a released session;
2. runs the enabled checks: no unmatched requests, no rejected requests, and no request without a
   valid session since this one opened (`assertAllRequestsCarrySession`);
3. closes the session, even when a step before it failed.

It throws one `MoqTestSessionError` that lists every failure under its step. Only the first
`finish` call does anything. A session that is never finished stays open until the server's idle
timeout.

```swift
@MainActor
final class CheckoutUITests: XCTestCase {
    private let admin = MoqClient(baseURL: URL(string: "http://127.0.0.1:8080")!)
    private let app = XCUIApplication()
    private var session: MoqTestSession?

    override func setUpWithError() throws {
        let session = try MoqTestSession(on: admin)
        self.session = session
        // Hand session.id to the app the way the app reads it, then launch.
        app.launch()
    }

    override func tearDownWithError() throws {
        try session?.finish { app.terminate() }
    }

    func testCheckoutFailsThenRetries() throws {
        let client = try XCTUnwrap(session).client
        try client.selectVariant("error", for: "POST", path: "/v1/checkout", times: 1)
        // ...
    }
}
```

Swift Testing has no throwing teardown, so async tests use the scoped form. Its closures run in the
caller's isolation, so a `@MainActor` test can stop a main-actor app:

```swift
@MainActor
@Test func checkoutFailsThenRetries() async throws {
    try await admin.asyncClient.withTestSession(beforeChecks: { app.terminate() }) { session in
        // Hand session.id to the app the way the app reads it, then launch.
        app.launch()
        try await session.client.asyncClient.selectVariant("error", for: "POST", path: "/v1/checkout", times: 1)
        // ...
    }
}
```

`MoqClient.withTestSession` is the blocking equivalent. When the body throws and closing succeeds,
the body's error is rethrown unchanged; when closing also fails, the body's error comes first in the
`MoqTestSessionError`.

Choose checks with `MoqTestSession.Checks`; all three are on by default. On a server shared by
parallel workers, set `claims` so the session check counts only this test's user's session-less
requests. Without claims, another worker's session-less traffic fails this test too; the
failure lists each such request's arrival time, recorded claims and `User-Agent` to help find its
sender. `checks` can change during the test, for example once it knows its user:

```swift
session.checks.claims = ["sub": uid]
```

To add closing assertions of your own, make them in `beforeChecks` after stopping the app; their
failures are reported with the rest.

CI tests this package independently on macOS and compiles a fresh downstream consumer package.
