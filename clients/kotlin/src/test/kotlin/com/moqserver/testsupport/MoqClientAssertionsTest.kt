package com.moqserver.testsupport

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

class MoqClientAssertionsTest {
    private data class Sent(val path: String, val session: String?, val body: String)

    private lateinit var server: HttpServer
    private val sent = CopyOnWriteArrayList<Sent>()
    private val responses = ConcurrentLinkedQueue<String>()
    private val baseUrl get() = "http://127.0.0.1:${server.address.port}"

    private val passing =
        """
        {"ok":true,"count":2,"expected":2,"message":"Found 2 request(s) to GET /v1/me, expected exactly 2.",
         "nearMisses":[],
         "unattributed":[{"id":"9","timestamp":9,"method":"GET","path":"/v1/anon","status":428,"reason":"missing session",
                          "rejection":{"kind":"session","code":"session_required","message":"Missing X-Mock-Session header"}}],
         "matched":[
          {"id":"1","timestamp":1,"method":"GET","path":"/v1/me","endpoint":"GET /v1/me","status":200,"reason":"declared default",
           "addons":{"jwt-claims":{"sub":"u1","iat":"100"}},
           "requestHeaders":[{"name":"authorization","truncated":false,"redacted":true,"scheme":"Bearer","fingerprint":"aaaaaaaaaaaaaaaa"}],
           "requestQuery":[{"name":"tag","value":"a","truncated":false,"redacted":false},
                           {"name":"api_key","truncated":false,"redacted":true,"fingerprint":"bbbbbbbbbbbbbbbb"},
                           {"name":"tag","value":"b","truncated":false,"redacted":false}]},
          {"id":"2","timestamp":2,"method":"GET","path":"/v1/me","endpoint":"GET /v1/me","status":200,"reason":"declared default",
           "addons":{"jwt-claims":{"sub":"u1","iat":"200"}}}
         ]}
        """.trimIndent()

    private val failing =
        """
        {"ok":false,"count":1,"expected":0,"nearMisses":[],"unattributed":[],
         "message":"Expected exactly 0 request(s) matching [rejected], found 1.\nMatched:\n  GET /v1/me → 400 (request_rule missing_required_header: Header 'Authorization' is required)",
         "matched":[{"id":"1","timestamp":1,"method":"GET","path":"/v1/me","endpoint":"GET /v1/me","status":400,
           "reason":"missing_required_header","requestHeaders":[{"name":"authorization","truncated":false,"redacted":true}],
           "rejection":{"kind":"request_rule","code":"missing_required_header","message":"Header 'Authorization' is required"}}]}
        """.trimIndent()

    @BeforeTest
    fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            sent +=
                Sent(
                    exchange.requestURI.rawPath, exchange.requestHeaders.getFirst("X-Mock-Session"),
                    exchange.requestBody.readBytes().decodeToString(),
                )
            val bytes = (responses.poll() ?: "{}").toByteArray()
            exchange.sendResponseHeaders(200, bytes.size.toLong())
            exchange.responseBody.use { it.write(bytes) }
        }
        server.start()
    }

    @AfterTest
    fun stop() {
        server.stop(0)
    }

    private fun body(index: Int = 0): JsonObject = Json.parseToJsonElement(sent[index].body).jsonObject

    @Test
    fun `assertRequest sends predicates and returns matches oldest first`() {
        responses += passing
        val calls =
            MoqClient(baseUrl, sessionId = "s1").assertRequest(
                "GET /v1/me", times = 2,
                headers =
                    listOf(
                        MoqHeaderExpectation.Scheme("Authorization", "Bearer"),
                        MoqHeaderExpectation.Absent("Cookie"),
                        MoqHeaderExpectation.Fingerprint("Authorization", "tok"),
                    ),
                claims = mapOf("sub" to "u1"),
            )

        assertEquals(listOf("100", "200"), calls.map { it.claims["iat"] })
        assertEquals("aaaaaaaaaaaaaaaa", calls.first().header("Authorization")?.fingerprint)
        assertEquals("/_admin/requests/query", sent[0].path)
        assertEquals("s1", sent[0].session)
        val query = body()
        assertEquals("GET /v1/me", query["endpoint"]?.jsonPrimitive?.content)
        assertEquals(2, query["times"]?.jsonPrimitive?.int)
        assertEquals("u1", query["claims"]?.jsonObject?.get("sub")?.jsonPrimitive?.content)
        val headers = query["headers"]!!.jsonArray.map { it.jsonObject }
        assertEquals("Bearer", headers[0]["scheme"]?.jsonPrimitive?.content)
        assertFalse(headers[1]["present"]!!.jsonPrimitive.boolean)
        assertEquals("tok", headers[2]["fingerprintOf"]?.jsonPrimitive?.content)
        assertFalse(query.containsKey("scope"))
    }

    @Test
    fun `assertRequest sends query expectations and decodes the captured query`() {
        responses += passing
        val calls =
            MoqClient(baseUrl, sessionId = "s1").assertRequest(
                "GET /v1/me",
                query =
                    listOf(
                        MoqQueryExpectation.Equals("status", "done"),
                        MoqQueryExpectation.Absent("page"),
                        MoqQueryExpectation.Present("tag"),
                        MoqQueryExpectation.Fingerprint("api_key", "k"),
                    ),
            )

        assertEquals(listOf("a", "b"), calls.first().queryValues("tag"))
        assertEquals(emptyList(), calls.first().queryValues("api_key"))
        assertEquals("bbbbbbbbbbbbbbbb", calls.first().requestQuery?.get(1)?.fingerprint)
        val query = body()["query"]!!.jsonArray.map { it.jsonObject }
        assertEquals("done", query[0]["equals"]?.jsonPrimitive?.content)
        assertFalse(query[1]["present"]!!.jsonPrimitive.boolean)
        assertTrue(query[2]["present"]!!.jsonPrimitive.boolean)
        assertEquals("k", query[3]["fingerprintOf"]?.jsonPrimitive?.content)
        assertFalse(body().containsKey("headers"))
    }

    @Test
    fun `assertRequest without an endpoint checks that any request reached the session`() {
        responses += failing
        responses += passing
        assertEquals(2, MoqClient(baseUrl, sessionId = "s1").assertRequest(timeoutMillis = 2_000).size)
        assertEquals(emptyMap(), body(sent.size - 1))
        assertEquals(listOf("s1", "s1"), sent.map { it.session })
    }

    @Test
    fun `a failed assertion throws the server verdict`() {
        responses += failing
        val error = assertFailsWith<MoqRequestAssertionException> { MoqClient(baseUrl).assertNoRejectedRequests() }
        assertTrue(error.message.orEmpty().contains("missing_required_header"))
        assertEquals("request_rule", error.result.matched.single().rejection?.kind)
        assertTrue(body()["rejected"]!!.jsonPrimitive.boolean)
        assertEquals(0, body()["times"]?.jsonPrimitive?.int)
    }

    @Test
    fun `assertRequest polls until the timeout`() {
        responses += failing
        responses += passing
        assertEquals(2, MoqClient(baseUrl).assertRequest("GET /v1/me", timeoutMillis = 2_000).size)
        assertEquals(2, sent.size)
    }

    @Test
    fun `session check sends the sessionless scope and returns unattributed rows`() {
        responses += passing
        val unattributed = MoqClient(baseUrl, sessionId = "s1").assertAllRequestsCarrySession(mapOf("sub" to "u1"))
        assertEquals(listOf("/v1/anon"), unattributed.map { it.path })
        assertEquals("sessionless", body()["scope"]?.jsonPrimitive?.content)
        assertFalse(body().containsKey("includeUnattributed"))
    }

    @Test
    fun `limited variant selection sends times`() {
        MoqClient(baseUrl).selectVariant("unauthorized", "GET", "/v1/me", times = 1)
        assertEquals("/_admin/endpoints/GET/v1/me/variant", sent.single().path)
        assertEquals("""{"variant":"unauthorized","times":1}""", sent.single().body)
    }

    @Test
    fun `records decode headers and rejection`() {
        responses += failing
        val rejected = MoqClient(baseUrl).rejectedRequests().single()
        assertTrue(rejected.isRejected)
        assertFalse(rejected.isUnmatched)
        assertEquals(true, rejected.header("authorization")?.redacted)
    }

    @Test
    fun `reload decodes bundle diagnostics`() {
        responses +=
            """{"endpoints":2,"scenarios":0,"sessions":1,"warnings":[],"diagnostics":[{"severity":"warning",""" +
            """"code":"W_UNUSED_VARIABLE","message":"m","file":"project.yml","field":"variables.host"}]}"""
        val diagnostic = MoqClient(baseUrl).reload().diagnostics.single()
        assertEquals("W_UNUSED_VARIABLE", diagnostic.code)
        assertEquals("variables.host", diagnostic.field)
        assertNull(diagnostic.endpointId)
    }

    @Test
    fun `serverSettings decodes in both clients`() {
        val json =
            """{"requireSession":true,"captureRequestHeaders":true,"captureRequestQuery":false,""" +
                """"captureRequestBodies":1024,"maxBodySize":2048}"""
        responses += """{"capabilities":["server-settings"]}"""
        responses += json
        responses += json
        val expected = MoqServerSettings(true, true, false, captureRequestBodies = 1024, maxBodySize = 2048)
        val client = MoqClient(baseUrl)
        assertEquals(expected, client.serverSettings())
        assertEquals(expected, runBlocking { client.suspending.serverSettings() })
        assertEquals(listOf("/_admin/version", "/_admin/settings", "/_admin/settings"), sent.map { it.path })
    }

    @Test
    fun `variables decode in both clients`() {
        val json = """{"variables":[{"name":"baseURL","source":"argument"},{"name":"region","source":"project"}]}"""
        responses += """{"capabilities":["project-variables"]}"""
        responses += json
        responses += json
        val expected = listOf(MoqVariable("baseURL", "argument"), MoqVariable("region", "project"))
        val client = MoqClient(baseUrl)
        assertEquals(expected, client.variables())
        assertEquals(expected, runBlocking { client.suspending.variables() })
        assertEquals(listOf("/_admin/version", "/_admin/variables", "/_admin/variables"), sent.map { it.path })
    }

    @Test
    fun `settings and variables are not requested from a server without them`() {
        val client = MoqClient(baseUrl)
        val calls =
            listOf<Pair<String, () -> Unit>>(
                "server-settings" to { client.serverSettings() },
                "project-variables" to { client.variables() },
                "server-settings" to { runBlocking { client.suspending.serverSettings() } },
                "project-variables" to { runBlocking { client.suspending.variables() } },
            )
        for ((capability, call) in calls) {
            responses += """{"capabilities":["request-query"]}"""
            val error = assertFailsWith<MoqMissingCapabilitiesException> { call() }
            assertEquals(listOf(capability), error.missing)
        }
        assertEquals(List(calls.size) { "/_admin/version" }, sent.map { it.path })
    }

    @Test
    fun `serverInfo decodes and requireCapabilities names what is missing`() {
        responses += """{"version":"1.2.3","commit":"abc","capabilities":["request-query"]}"""
        val info = MoqClient(baseUrl).serverInfo()
        assertEquals("1.2.3", info.version)
        assertTrue(info.supports("request-query"))
        assertEquals("/_admin/version", sent.single().path)

        responses += """{"version":null,"commit":null,"capabilities":["request-query"]}"""
        val error =
            assertFailsWith<MoqMissingCapabilitiesException> {
                MoqClient(baseUrl).requireCapabilities("request-query", "limited-overrides")
            }
        assertEquals(listOf("limited-overrides"), error.missing)
        assertTrue(error.message.orEmpty().contains("unreleased build"))
    }

    private val bodyCapable = """{"version":null,"commit":null,"capabilities":["request-body-predicates"]}"""

    @Test
    fun `body expectations encode every operator with wire names`() {
        val expectations =
            listOf(
                MoqBodyExpectation.equalTo("$.type", "purchase"),
                MoqBodyExpectation.equalTo("$.gone", JsonNull),
                MoqBodyExpectation.oneOf("$.c", "EUR", "USD"),
                MoqBodyExpectation.contains("$.s", "a").ignoringCase(),
                MoqBodyExpectation.startsWith("$.s", "b"),
                MoqBodyExpectation.endsWith("$.s", "c"),
                MoqBodyExpectation.matchesRegex("$.s", "^d"),
                MoqBodyExpectation.greaterThan("$.n", 1).and(MoqBodyExpectation.lessThan("$.n", 10)),
                MoqBodyExpectation.atLeast("$.n", 1.5),
                MoqBodyExpectation.atMost("$.d", "2026-12-01"),
                MoqBodyExpectation.type("$.n", MoqBodyExpectation.JsonType.INTEGER),
                MoqBodyExpectation.length("$.l", 3),
                MoqBodyExpectation.fingerprint("$.password", "secret"),
                MoqBodyExpectation.present("$.p"),
                MoqBodyExpectation.absent("$.coupon"),
                MoqBodyExpectation.greaterThan("$.items[*].qty", 0).all(),
                MoqBodyExpectation.equalTo("$.items[*].sku", "A1").none(),
            )
        responses += bodyCapable
        responses += passing
        MoqClient(baseUrl).query(MoqRequestQuery(body = expectations))
        val wire = body(1)["body"]!!.jsonArray.map { it.jsonObject }
        assertEquals(Json.parseToJsonElement("""{"path":"$.type","equals":"purchase"}"""), wire[0])
        assertEquals(Json.parseToJsonElement("""{"path":"$.gone","equals":null}"""), wire[1])
        assertEquals(Json.parseToJsonElement("""{"path":"$.c","in":["EUR","USD"]}"""), wire[2])
        assertEquals(Json.parseToJsonElement("""{"path":"$.s","contains":"a","ignoreCase":true}"""), wire[3])
        assertEquals("b", wire[4]["startsWith"]?.jsonPrimitive?.content)
        assertEquals("c", wire[5]["endsWith"]?.jsonPrimitive?.content)
        assertEquals("^d", wire[6]["matchesRegex"]?.jsonPrimitive?.content)
        assertEquals(Json.parseToJsonElement("""{"path":"$.n","gt":1,"lt":10}"""), wire[7])
        assertEquals(1.5, wire[8]["gte"]?.jsonPrimitive?.double)
        assertEquals("2026-12-01", wire[9]["lte"]?.jsonPrimitive?.content)
        assertEquals("integer", wire[10]["type"]?.jsonPrimitive?.content)
        assertEquals(3, wire[11]["length"]?.jsonPrimitive?.int)
        assertEquals(Json.parseToJsonElement("""{"path":"$.password","fingerprintOf":"secret"}"""), wire[12])
        assertTrue(wire[13]["present"]!!.jsonPrimitive.boolean)
        assertFalse(wire[14]["present"]!!.jsonPrimitive.boolean)
        assertEquals("all", wire[15]["quantifier"]?.jsonPrimitive?.content)
        assertEquals("none", wire[16]["quantifier"]?.jsonPrimitive?.content)
    }

    @Test
    fun `body expectations check the capability once per client and its sessions`() {
        responses += bodyCapable
        responses += passing
        responses += """{"id":"s2"}"""
        responses += passing
        val client = MoqClient(baseUrl)
        client.assertRequest("GET /v1/me", times = 2, body = listOf(MoqBodyExpectation.equalTo("$.type", "purchase")))
        client.createSession().assertRequest("GET /v1/me", body = listOf(MoqBodyExpectation.present("$.id")))
        assertEquals(
            listOf("/_admin/version", "/_admin/requests/query", "/_admin/sessions", "/_admin/requests/query"),
            sent.map { it.path },
        )
    }

    @Test
    fun `body expectations fail on a server without them, and plain queries skip the check`() {
        responses += """{"version":"1.0.0","commit":"abc","capabilities":["request-query"]}"""
        val error =
            assertFailsWith<MoqMissingCapabilitiesException> {
                MoqClient(baseUrl).assertRequest(body = listOf(MoqBodyExpectation.present("$.id")))
            }
        assertEquals(listOf("request-body-predicates"), error.missing)
        assertEquals(listOf("/_admin/version"), sent.map { it.path })

        responses += passing
        MoqClient(baseUrl).assertRequest("GET /v1/me")
        assertEquals("/_admin/requests/query", sent.last().path)
        assertFalse(body(1).containsKey("body"))
    }

    @Test
    fun `results decode undecided rows and captured bodies, and default undecided for older servers`() {
        responses +=
            """
            {"ok":false,"count":0,"expected":0,"matched":[],"nearMisses":[],"unattributed":[],"message":"m",
             "undecided":[{"reason":"body truncated: 4 of 9 bytes captured",
               "request":{"id":"1","timestamp":1,"method":"POST","path":"/e","status":200,"reason":"r",
                 "requestBody":{"value":"{\"a\"","encoding":"utf8","size":9,"truncated":true,
                   "contentType":"application/json",
                   "redactions":[{"path":"$['password']","fingerprint":"aaaaaaaaaaaaaaaa"}]}}}]}
            """.trimIndent()
        val result = MoqClient(baseUrl).query(MoqRequestQuery())
        assertEquals("body truncated: 4 of 9 bytes captured", result.undecided.single().reason)
        val body = result.undecided.single().request.requestBody!!
        assertEquals("application/json", body.contentType)
        assertEquals(listOf(MoqBodyRedaction(path = "$['password']", fingerprint = "aaaaaaaaaaaaaaaa")), body.redactions)

        responses += passing
        assertEquals(emptyList(), MoqClient(baseUrl).query(MoqRequestQuery()).undecided)
    }

    @Test
    fun `suspending body assertions check the capability`() =
        runBlocking {
            responses += bodyCapable
            responses += passing
            val calls =
                MoqClient(baseUrl).suspending.assertRequest(
                    "GET /v1/me", times = 2, body = listOf(MoqBodyExpectation.equalTo("$.type", "purchase")),
                )
            assertEquals(2, calls.size)
            assertEquals(listOf("/_admin/version", "/_admin/requests/query"), sent.map { it.path })
        }

    private val comparisonCapable =
        """{"version":null,"commit":null,"capabilities":["request-query-distinct","request-query-increasing"]}"""

    @Test
    fun `comparisons encode keys as strings and check both capabilities in one call`() {
        responses += comparisonCapable
        responses += passing
        responses += passing
        val client = MoqClient(baseUrl)
        client.assertRequest(
            "GET /v1/me", times = 2,
            distinct = listOf(MoqRequestKey.Header("Authorization"), MoqRequestKey.Body("$.id")),
            increasing = listOf(MoqRequestKey.Claim("iat")),
        )
        client.assertRequest("GET /v1/me", distinct = listOf(MoqRequestKey.Query("page")))
        assertEquals(listOf("/_admin/version", "/_admin/requests/query", "/_admin/requests/query"), sent.map { it.path })
        assertEquals(Json.parseToJsonElement("""["header:Authorization","body:$.id"]"""), body(1)["distinct"])
        assertEquals(Json.parseToJsonElement("""["claim:iat"]"""), body(1)["increasing"])
        assertFalse(body(2).containsKey("increasing"))
    }

    @Test
    fun `a failed comparison throws without waiting for the timeout`() {
        responses += comparisonCapable
        responses +=
            """
            {"ok":false,"count":2,"expected":2,"message":"not distinct",
             "failedComparisons":[{"check":"distinct","key":"header:authorization","reason":"same value","requests":["1","2"]}]}
            """.trimIndent()
        responses += passing
        val error =
            assertFailsWith<MoqRequestAssertionException> {
                MoqClient(baseUrl).assertRequest(
                    "GET /v1/me", times = 2, timeoutMillis = 5_000,
                    distinct = listOf(MoqRequestKey.Header("Authorization")),
                )
            }
        assertEquals(listOf("1", "2"), error.result.failedComparisons.single().requests)
        assertEquals(listOf("/_admin/version", "/_admin/requests/query"), sent.map { it.path })
        responses += passing
        assertEquals(emptyList(), MoqClient(baseUrl).query(MoqRequestQuery()).failedComparisons)
    }

    @Test
    fun `comparisons fail on a server without them`() {
        responses += """{"version":"1.0.0","commit":"abc","capabilities":["request-query"]}"""
        val error =
            assertFailsWith<MoqMissingCapabilitiesException> {
                MoqClient(baseUrl).assertRequest(increasing = listOf(MoqRequestKey.Claim("iat")))
            }
        assertEquals(listOf("request-query-increasing"), error.missing)
    }

    @Test
    fun `suspending comparisons check the capability`() =
        runBlocking {
            responses += comparisonCapable
            responses += passing
            val calls =
                MoqClient(baseUrl).suspending.assertRequest(
                    "GET /v1/me", times = 2, distinct = listOf(MoqRequestKey.Header("Authorization")),
                )
            assertEquals(2, calls.size)
        }

    @Test
    fun `suspending assertions mirror the blocking ones`() =
        runBlocking {
            responses += failing
            responses += passing
            val calls = MoqClient(baseUrl).suspending.assertRequest("GET /v1/me", times = 2, timeoutMillis = 2_000)
            assertEquals(2, calls.size)
            responses += """{"timestamp":12.5}"""
            assertEquals(12.5, MoqClient(baseUrl).suspending.mark())
        }
}
