package com.moqserver.testsupport

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

class MoqTestSessionTest {
    private data class Call(val route: String, val session: String?, val body: String)

    private lateinit var server: HttpServer
    private val calls = CopyOnWriteArrayList<Call>()
    private val failChecks = mutableSetOf<String>()
    private val erroringChecks = mutableSetOf<String>()
    private var failOpen = false
    private var failClose = false
    private val baseUrl get() = "http://127.0.0.1:${server.address.port}"
    private val admin get() = MoqClient(baseUrl)

    private val unknownRow = """{"id":"7","timestamp":7,"method":"GET","path":"/v1/unknown","status":404,"reason":"no endpoint"}"""
    private val rejectedRow =
        """
        {"id":"8","timestamp":8,"method":"GET","path":"/v1/me","endpoint":"GET /v1/me","status":400,
         "reason":"missing_required_header",
         "rejection":{"kind":"request_rule","code":"missing_required_header","message":"Header 'Authorization' is required"}}
        """.trimIndent()
    private val sessionlessRow =
        """
        {"id":"9","timestamp":9,"method":"GET","path":"/v1/anon","status":428,"reason":"missing session",
         "rejection":{"kind":"session","code":"session_required","message":"Missing X-Mock-Session header"}}
        """.trimIndent()

    private fun result(ok: Boolean, message: String, matched: List<String> = emptyList()): String =
        """{"ok":$ok,"count":${matched.size},"expected":0,"message":"$message","nearMisses":[],"unattributed":[],""" +
            """"matched":[${matched.joinToString(",")}]}"""

    private fun checkName(body: String): String {
        val fields = Json.parseToJsonElement(body).jsonObject
        return when {
            "unmatched" in fields -> "unmatched"
            "rejected" in fields -> "rejected"
            else -> "sessionless"
        }
    }

    private fun respond(method: String, path: String, body: String): Pair<Int, String> =
        when {
            method == "POST" && path == "/_admin/sessions" -> if (failOpen) 503 to "unavailable" else 200 to """{"id":"s1"}"""
            method == "DELETE" -> if (failClose) 500 to "close failed" else 200 to ""
            else -> {
                val name = checkName(body)
                when {
                    name in erroringChecks -> 500 to "query failed"
                    name !in failChecks -> 200 to result(true, "ok")
                    name == "unmatched" -> 200 to result(true, "1 unmatched", listOf(unknownRow))
                    name == "rejected" ->
                        200 to result(false, "Expected 0 rejected, found 1: missing_required_header", listOf(rejectedRow))
                    else -> 200 to result(false, "Expected 0 session-less, found 1: session_required", listOf(sessionlessRow))
                }
            }
        }

    @BeforeTest
    fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            val method = exchange.requestMethod
            val path = exchange.requestURI.rawPath
            val body = exchange.requestBody.readBytes().decodeToString()
            calls += Call("$method $path", exchange.requestHeaders.getFirst("X-Mock-Session"), body)
            val (status, text) = respond(method, path, body)
            val bytes = text.toByteArray()
            exchange.sendResponseHeaders(status, if (bytes.isEmpty()) -1 else bytes.size.toLong())
            exchange.responseBody.use { if (bytes.isNotEmpty()) it.write(bytes) }
        }
        server.start()
    }

    @AfterTest
    fun stop() {
        server.stop(0)
    }

    private fun note(event: String) {
        calls += Call(event, null, "")
    }

    private fun queryBodies(): List<JsonObject> =
        calls.filter { it.route == "POST /_admin/requests/query" }.map { Json.parseToJsonElement(it.body).jsonObject }

    @Test
    fun `open creates a session and scopes the client`() {
        val session = MoqTestSession(admin)
        assertEquals("s1", session.id)
        assertEquals("s1", session.client.sessionId)
        assertEquals(listOf("POST /_admin/sessions"), calls.map { it.route })
        assertNull(calls.single().session)
    }

    @Test
    fun `finish runs the hook then every check then closes`() {
        val session = MoqTestSession(admin)
        calls.clear()
        session.finish { note("hook") }

        assertEquals(
            listOf(
                "hook", "POST /_admin/requests/query", "POST /_admin/requests/query", "POST /_admin/requests/query",
                "DELETE /_admin/sessions/s1",
            ),
            calls.map { it.route },
        )
        val bodies = queryBodies()
        assertEquals(Json.parseToJsonElement("""{"unmatched":true}"""), bodies[0])
        assertEquals(Json.parseToJsonElement("""{"rejected":true,"times":0}"""), bodies[1])
        assertEquals(Json.parseToJsonElement("""{"times":0,"scope":"sessionless"}"""), bodies[2])
        assertTrue(calls.drop(1).all { it.session == "s1" })
    }

    @Test
    fun `claims set after open reach the session check`() {
        val session = MoqTestSession(admin)
        session.checks = session.checks.copy(claims = mapOf("sub" to "u1"), includeUnattributed = true)
        session.finish()
        val carriesSession = queryBodies().last()
        assertEquals(Json.parseToJsonElement("""{"sub":"u1"}"""), carriesSession["claims"])
        assertEquals("true", carriesSession["includeUnattributed"].toString())
    }

    @Test
    fun `disabled checks send no query`() {
        val session =
            MoqTestSession(
                admin,
                MoqTestSession.Checks(unmatchedRequests = false, rejectedRequests = false, requestsCarrySession = false),
            )
        calls.clear()
        session.finish()
        assertEquals(listOf("DELETE /_admin/sessions/s1"), calls.map { it.route })

        val partial = MoqTestSession(admin, MoqTestSession.Checks(unmatchedRequests = false))
        calls.clear()
        partial.finish()
        assertEquals(listOf("rejected", "sessionless"), queryBodies().map { checkName(it.toString()) })
    }

    @Test
    fun `every failing check is reported and the session still closes`() {
        failChecks += listOf("unmatched", "rejected", "sessionless")
        val session = MoqTestSession(admin)
        val error = assertFailsWith<MoqTestSessionException> { session.finish() }

        assertEquals(
            listOf(
                MoqTestSessionException.Step.UNMATCHED_REQUESTS, MoqTestSessionException.Step.REJECTED_REQUESTS,
                MoqTestSessionException.Step.REQUESTS_CARRY_SESSION,
            ),
            error.failures.map { it.step },
        )
        assertIs<MoqUnmatchedRequestsException>(error.failures[0].error)
        assertIs<MoqRequestAssertionException>(error.failures[1].error)
        assertEquals(error.failures.map { it.error }, error.suppressed.toList())
        val message = error.message.orEmpty()
        assertTrue("GET /v1/unknown" in message)
        assertTrue("missing_required_header" in message)
        assertTrue("session_required" in message)
        assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
    }

    @Test
    fun `a failing hook is reported first and the checks still run`() {
        val session = MoqTestSession(admin)
        calls.clear()
        val error = assertFailsWith<MoqTestSessionException> { session.finish { error("app did not stop") } }
        assertEquals(listOf(MoqTestSessionException.Step.BEFORE_CHECKS), error.failures.map { it.step })
        assertEquals(4, calls.size)
        assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
    }

    @Test
    fun `a failed close is reported with the check failures`() {
        failChecks += "rejected"
        failClose = true
        val session = MoqTestSession(admin)
        val error = assertFailsWith<MoqTestSessionException> { session.finish() }
        assertEquals(
            listOf(MoqTestSessionException.Step.REJECTED_REQUESTS, MoqTestSessionException.Step.CLOSE_SESSION),
            error.failures.map { it.step },
        )
        val closing = assertIs<MoqControlException.Rejected>(error.failures.last().error)
        assertEquals(500, closing.status)
    }

    @Test
    fun `a failed query is recorded and later steps still run`() {
        erroringChecks += "unmatched"
        val session = MoqTestSession(admin)
        calls.clear()
        val error = assertFailsWith<MoqTestSessionException> { session.finish() }
        assertEquals(listOf(MoqTestSessionException.Step.UNMATCHED_REQUESTS), error.failures.map { it.step })
        assertIs<MoqControlException>(error.failures.single().error)
        assertEquals(4, calls.size)
    }

    @Test
    fun `finishing twice does nothing the second time`() {
        val clean = MoqTestSession(admin)
        clean.finish()
        failChecks += "unmatched"
        val failed = MoqTestSession(admin)
        assertFailsWith<MoqTestSessionException> { failed.finish() }
        calls.clear()

        clean.finish()
        failed.finish { note("hook") }
        assertTrue(calls.isEmpty())
    }

    @Test
    fun `message lists each failure under its step`() {
        val error =
            MoqTestSessionException(
                "s1",
                listOf(
                    MoqTestSessionException.Failure(MoqTestSessionException.Step.BEFORE_CHECKS, IllegalStateException("app did not stop")),
                    MoqTestSessionException.Failure(
                        MoqTestSessionException.Step.UNMATCHED_REQUESTS,
                        MoqUnmatchedRequestsException(
                            listOf(Json.decodeFromString(MoqRequestRecord.serializer(), unknownRow)),
                        ),
                    ),
                ),
            )
        assertEquals(
            """
            moqserver session s1: 2 failure(s)
            [before checks] app did not stop
            [unmatched requests] App made 1 request(s) with no matching mock endpoint:
                GET /v1/unknown
            """.trimIndent(),
            error.message,
        )
    }

    @Test
    fun `scoped form returns the body value and closes afterwards`() {
        val id =
            admin.withTestSession(beforeChecks = { note("hook") }) { session ->
                note("body")
                session.id
            }
        assertEquals("s1", id)
        val routes = calls.map { it.route }
        assertTrue(routes.indexOf("body") < routes.indexOf("hook"))
        assertEquals("DELETE /_admin/sessions/s1", routes.last())
    }

    @Test
    fun `scoped form rethrows the body failure unchanged when closing is clean`() {
        val failure = IllegalStateException("body failed")
        val thrown = assertFailsWith<IllegalStateException> { admin.withTestSession { throw failure } }
        assertSame(failure, thrown)
        assertTrue(thrown.suppressed.isEmpty())
        assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
    }

    @Test
    fun `scoped form attaches closing failures to the body failure`() {
        failChecks += "rejected"
        val failure = IllegalStateException("body failed")
        val thrown = assertFailsWith<IllegalStateException> { admin.withTestSession { throw failure } }
        assertSame(failure, thrown)
        val closing = assertIs<MoqTestSessionException>(thrown.suppressed.single())
        assertEquals(listOf(MoqTestSessionException.Step.REJECTED_REQUESTS), closing.failures.map { it.step })
    }

    @Test
    fun `scoped form does not run the body when opening fails`() {
        failOpen = true
        var ran = false
        assertFailsWith<MoqControlException.Rejected> { admin.withTestSession { ran = true } }
        assertFalse(ran)
        assertEquals(listOf("POST /_admin/sessions"), calls.map { it.route })
    }

    private fun leaveEarly(early: Boolean): String {
        admin.withTestSession { if (early) return "early" }
        return "late"
    }

    @Test
    fun `scoped form still finishes when the body returns from the enclosing function`() {
        assertEquals("early", leaveEarly(true))
        assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
        assertEquals(3, queryBodies().size)
    }

    @Test
    fun `an error that is not an assertion is recorded and the session still closes`() {
        val session = MoqTestSession(admin)
        val error = assertFailsWith<MoqTestSessionException> { session.finish { TODO("stop the app") } }
        assertIs<NotImplementedError>(error.failures.single().error)
        assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
    }

    @Test
    fun `scoped form body may suspend`() =
        runBlocking {
            val id =
                admin.withTestSession { session ->
                    delay(1)
                    session.id
                }
            assertEquals("s1", id)
            assertEquals("DELETE /_admin/sessions/s1", calls.last().route)
        }
}
