# moq-test-support (Kotlin/JVM)

Drives a running `moqserver` from JVM or Android instrumentation tests. It's the Kotlin counterpart
of the Swift [`MoqTestSupport`](../../server/MoqTestSupport) package, with the same operations:
sessions, variant selection, scenarios, and request history.

## Adding it

Distributed through [JitPack](https://jitpack.io), pinned by commit SHA. JitPack names the artifact
after the repository, so the coordinates are `com.github.ArjangConsulting:moqserver:<sha>`. Use the
short 10-character SHA, e.g. `05ec58b4d3`.

```kotlin
// settings.gradle.kts
dependencyResolutionManagement {
    repositories {
        maven("https://jitpack.io")
    }
}

// app/build.gradle.kts
dependencies {
    androidTestImplementation("com.github.ArjangConsulting:moqserver:<commit-sha>")
}
```

It depends only on `kotlinx-serialization-json` and targets Java 17 bytecode. HTTP goes through
`java.net.HttpURLConnection`, which is available on Android.

## Usage

Calls on `MoqClient` block the calling thread, so never make them from Android's main thread
(instrumentation tests already run on a background thread); use `client.suspending` from coroutines.

```kotlin
// From an Android emulator the host's loopback is 10.0.2.2.
val admin = MoqClient("http://10.0.2.2:8080", auth = MoqClient.Auth.Bearer("admin-token"))
check(admin.waitUntilReady())

val session = admin.createSession()
// Configure the app to send `X-Mock-Session: ${session.sessionId}` on its mock requests.
session.activateScenario("checkout-fails")          // declared under scenarios: in project.yml
session.selectVariant("error", "GET", "/users/{id}")

// ... drive the app ...

// Fails on any path the bundle doesn't mock.
session.assertNoUnmatchedRequests()
session.closeSession()
```

### Checking the server supports what a suite needs

`serverInfo()` returns the server's release, commit and capabilities (`GET /_admin/version`).
`requireCapabilities("request-query", "limited-overrides")` throws `MoqMissingCapabilitiesException`
naming whatever the running server lacks, so a suite can fail fast on an outdated server instead of
failing later on a missing route. The capability names are listed in
[ADMIN_API.md](../../docs/ADMIN_API.md#get-_adminversion).

`serverSettings()` returns how the server was started (`GET /_admin/settings`): whether it requires a
session, what it captures and its body limit. Use it to check a shared server before a suite relies on
those options. `variables()` lists the project variables the bundle declares and where each value
comes from (`GET /_admin/variables`), never the value. Both check the server's capabilities first and
throw `MoqMissingCapabilitiesException` on a server that lacks the route, without sending it the request.

### Asserting what the app sent

The server evaluates these checks (`POST /_admin/requests/query`), so Kotlin, Swift and scripts
agree on what they mean. A failed check throws `MoqRequestAssertionException` (an
`AssertionError`), whose message lists the near misses or the offending requests. Header
expectations need `serve --capture-request-headers`, query expectations need
`serve --capture-request-query`, body expectations need `serve --capture-request-bodies <bytes>`, and
claims come from the `jwt-claims` add-on. Without an endpoint, `assertRequest` counts requests to any
path.

```kotlin
// GET /v1/me was called twice with this user's Bearer token, and the retry sent a different token.
session.assertRequest(
    "GET /v1/me", times = 2,
    headers = listOf(MoqHeaderExpectation.Scheme("Authorization", "Bearer")),
    claims = mapOf("sub" to uid),
    distinct = listOf(MoqRequestKey.Header("Authorization")),
)

// No Authorization header on the content call.
session.assertRequest("GET /content/{id}", headers = listOf(MoqHeaderExpectation.Absent("Authorization")))

// The list was fetched with the filter the screen shows, not just any legal one.
val fetches = session.assertRequest("GET /v1/items", query = listOf(MoqQueryExpectation.Equals("status", "done")))
assertEquals(listOf("1"), fetches.last().queryValues("page"))

// The app reached this session at all (any path), waiting up to 5 seconds.
session.assertRequest(timeoutMillis = 5_000)

// Nothing after sign-out carried a token.
val signedOut = session.mark()
session.assertRequest(
    "GET /v1/me", times = 0, headers = listOf(MoqHeaderExpectation.Present("Authorization")), since = signedOut,
)

// Exactly one purchase event, however many other events shared the endpoint.
session.assertRequest("POST /v1/events", times = 1, body = listOf(MoqBodyExpectation.equalTo("$.type", "purchase")))

// Every line had a positive quantity, and no coupon was sent.
session.assertRequest(
    "POST /v1/orders",
    body = listOf(MoqBodyExpectation.greaterThan("$.items[*].qty", 0).all(), MoqBodyExpectation.absent("$.coupon")),
)

// After the test: no request was rejected, and none from this test's user skipped the session.
// MoqTestSession (below) runs these closing checks for you.
session.assertNoRejectedRequests()
session.assertAllRequestsCarrySession(claims = mapOf("sub" to uid))
```

Body paths are RFC 9535 JSONPath (`$.type`, `$.items[*].qty`, `$..id`, `$.items[?@.sku == 'A1']`).
Comparisons never convert types, so `"5"` is not `5`; `all()` and `none()` change how many selected
nodes must match, and `MoqBodyExpectation.fingerprint` compares a credential the server redacted. The
client checks once per client that the server supports body expectations (`request-body-predicates`)
and throws `MoqMissingCapabilitiesException` otherwise. A request whose body could not be checked (it
was truncated or withheld, or is JSON beyond the server's limits) is listed in `undecided`, and a
check with `times` fails; for truncated bodies, raise `--capture-request-bodies`.

`times = null` means at least once. `timeoutMillis` re-checks until the app has made the call.
Without `--require-session`, the session check covers global requests recorded after the session
was created, so app start-up traffic before `createSession()` doesn't count.

`distinct` and `increasing` compare the matched requests with each other:
`distinct = listOf(MoqRequestKey.Header("Authorization"))` proves no two requests sent the same token
(compared by fingerprint), and `increasing = listOf(MoqRequestKey.Body("$.sequence"))` that a value
went up from each request to the next. Keys are `Header`, `Query`, `Claim` (listed under the
add-on's `trace_claims`) and `Body` (a path of names and indexes). Every matched request must carry
exactly one value for each key, at least two requests must match, and `times` 0 or 1 is refused;
prefer giving `times`, since without it a later duplicate can arrive after the check passed.
`increasing` follows the order the server finished answering, so use it for sequential requests,
and prefer `distinct` over `increasing` on `iat`, whose one-second resolution can tie. A failed
comparison throws at once instead of waiting for `timeoutMillis`; the client checks the
`request-query-distinct` and `request-query-increasing` capabilities once.

To test a retry, fail only the next call in this session:

```kotlin
session.selectVariant("unauthorized", "GET", "/v1/me", times = 1)
```

Inspect and drive server state without hand-written HTTP:

```kotlin
val endpoints = admin.endpoints()                    // keys, variants, active overrides, call counts
val calls = admin.callCount("POST", "/checkout")
admin.defineScenario("checkout-down", mapOf("POST /checkout" to "error"))
admin.selectVariant("error", "POST", "/graphql", operation = "GetUser")
// Re-read the bundle from disk; the result lists the state it dropped and the bundle's warnings.
admin.reload()
```

Coroutine tests use `client.suspending`, which offers every call as a `suspend` function run on
`Dispatchers.IO` (this adds `kotlinx-coroutines-core` to the dependency):

```kotlin
runTest {
    val session = admin.suspending.createSession()
    session.suspending.activateScenario("checkout-fails")
    assertEquals(0, session.suspending.callCount("POST", "/checkout"))
}
```

Failures throw `MoqControlException` (`TimedOut`, `Transport`, or `Rejected` with the status and
body). `assertNoUnmatchedRequests()` throws `MoqUnmatchedRequestsException`, an `AssertionError`,
so it reads as a test failure.

## Per-test session lifecycle

`MoqTestSession` gives each test its own session and runs the usual closing checks in the right
order, so a suite doesn't copy its teardown from test to test. Constructing it opens a session; hand
`session.id` to the app the way the app reads it. `finish(beforeChecks)`:

1. runs `beforeChecks`, where the test stops the app, so no late request reaches a released session;
2. runs the enabled checks: no unmatched requests, no rejected requests, and no request without a
   valid session since this one opened (`assertAllRequestsCarrySession`);
3. closes the session, even when a step before it failed.

It throws one `MoqTestSessionException` (an `AssertionError`) that lists every failure under its
step and carries each one as a suppressed exception. Only the first `finish` call does anything. A
session that is never finished stays open until the server's idle timeout. Calls block, so on
Android's main thread wrap `finish` in `withContext(Dispatchers.IO)`.

The library has no JUnit dependency. Copy whichever adapter your suite uses.

JUnit 4:

```kotlin
class MoqSessionRule(private val admin: MoqClient, private val stopApp: () -> Unit = {}) : TestRule {
    lateinit var session: MoqTestSession
        private set

    override fun apply(base: Statement, description: Description): Statement =
        object : Statement() {
            override fun evaluate() {
                admin.withTestSession(beforeChecks = stopApp) {
                    session = it
                    base.evaluate()
                }
            }
        }
}

class CheckoutTest {
    @get:Rule val moq = MoqSessionRule(admin) { scenario.close() }
}
```

JUnit 5:

```kotlin
class MoqSessionExtension(private val admin: MoqClient, private val stopApp: () -> Unit = {}) :
    BeforeEachCallback, AfterEachCallback {
    private var current: MoqTestSession? = null
    val session: MoqTestSession get() = checkNotNull(current) { "No open moqserver session" }

    override fun beforeEach(context: ExtensionContext) {
        current = MoqTestSession(admin)
    }

    override fun afterEach(context: ExtensionContext) {
        current?.finish(stopApp)
    }
}

class CheckoutTest {
    @JvmField @RegisterExtension val moq = MoqSessionExtension(admin) { scenario.close() }
}
```

Both run around `@Before`/`@After` (`@BeforeEach`/`@AfterEach`). Without a test framework, use the
scoped form directly. Its body is inlined, so it may call suspend functions, and a `return` out of it
still finishes the session:

```kotlin
admin.withTestSession(beforeChecks = { scenario.close() }) { session ->
    // Hand session.id to the app the way the app reads it, then launch.
    launchApp()
    session.client.selectVariant("error", "POST", "/v1/checkout", times = 1)
}
```

Opening and finishing still block the calling thread. From a coroutine on Android's main dispatcher,
use the owned form and wrap the constructor and `finish` in `withContext(Dispatchers.IO)`.

When the body throws, its exception is rethrown unchanged, with any closing failure attached as a
suppressed `MoqTestSessionException`.

Choose checks with `MoqTestSession.Checks`; all three are on by default. On a server shared by
parallel workers, set `claims` so the session check counts only this test's user's session-less
requests. Without claims, another worker's session-less traffic fails this test too; the
failure lists each such request's arrival time, recorded claims and `User-Agent` to help find its
sender. `checks` can change during the test, for example once it knows its user:

```kotlin
session.checks = session.checks.copy(claims = mapOf("sub" to uid))
```

To add closing assertions of your own, make them in `beforeChecks` after stopping the app; their
failures are reported with the rest.

## Developing

```bash
cd clients/kotlin
./gradlew test
```
