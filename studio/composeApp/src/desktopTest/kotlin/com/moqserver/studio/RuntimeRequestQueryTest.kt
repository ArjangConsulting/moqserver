package com.moqserver.studio

import com.moqserver.studio.domain.RuntimeInspectionState
import com.moqserver.studio.domain.StudioRootViewModel
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.net.InetSocketAddress
import java.util.concurrent.LinkedBlockingQueue
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RuntimeRequestQueryTest {
	@Test
	fun `query posts the original JSON with the selected session and shows every diagnostic`() = runBlocking {
		val draft = """{"body":[{"path":"$.sequence","gt":9007199254740993}],"distinct":["body:$.sequence"]}"""
		val row = """{"id":"1","method":"POST","path":"/events","status":200,"reason":"default"}"""
		val response = """
			{"ok":false,"count":1,"message":"Request query failed",
			 "matched":[$row],"nearMisses":[{"request":$row,"failed":["body $.sequence"]}],
			 "undecided":[{"request":$row,"reason":"body truncated"}],
			 "failedComparisons":[{"check":"distinct","key":"body:$.sequence","reason":"missing value","requests":["1"]}],
			 "unattributed":[$row]}
		""".trimIndent()
		val calls = LinkedBlockingQueue<QueryCall>()
		withQueryServer(capabilities = """["request-query-strict-fields"]""", calls = calls, response = response) { url ->
			val viewModel = queryViewModel(url, draft)
			inspectRuntime(viewModel, RuntimeAction.QUERY_REQUESTS)

			assertEquals(
				QueryCall("GET", "/_admin/version", "Bearer example-admin", "example-session", ""),
				calls.poll(),
			)
			assertEquals(
				QueryCall("POST", "/_admin/requests/query", "Bearer example-admin", "example-session", draft),
				calls.poll(),
			)
			assertTrue(calls.isEmpty())
			val runtime = viewModel.state.value.runtime
			assertNull(runtime.requestQueryError)
			assertFalse(runtime.loading)
			val result = assertNotNull(runtime.requestQueryResult)
			assertFalse(result.ok)
			assertEquals(1, result.count)
			assertEquals("Request query failed", result.message)
			assertEquals("/events", result.matched.single().path)
			assertEquals("body $.sequence", result.nearMisses.single().reason)
			assertEquals("body truncated", result.undecided.single().reason)
			assertEquals("body:$.sequence", result.failedComparisons.single().key)
			assertEquals("missing value", result.failedComparisons.single().reason)
			assertEquals("1", result.unattributed.single().id)
		}
	}

	@Test
	fun `a server without strict query validation never receives the draft`() = runBlocking {
		val calls = LinkedBlockingQueue<QueryCall>()
		withQueryServer(capabilities = """["request-query"]""", calls = calls) { url ->
			val viewModel = queryViewModel(url, """{"distinct":["query:sequence"]}""")
			inspectRuntime(viewModel, RuntimeAction.QUERY_REQUESTS)

			assertEquals(listOf("/_admin/version"), calls.map { it.path })
			val runtime = viewModel.state.value.runtime
			assertNull(runtime.requestQueryResult)
			assertTrue(runtime.requestQueryError.orEmpty().contains("strict field validation"))
			assertFalse(runtime.loading)
		}
	}

	@Test
	fun `settings are read only from a server that reports them`() = runBlocking {
		val calls = LinkedBlockingQueue<QueryCall>()
		withQueryServer(capabilities = """["server-settings"]""", calls = calls) { url ->
			val viewModel = queryViewModel(url, "{}")
			inspectRuntime(viewModel, RuntimeAction.QUERY_REQUESTS)
			assertEquals(listOf("/_admin/version", "/_admin/settings"), calls.map { it.path })
		}
	}

	@Test
	fun `server validation errors stay with the request query`() = runBlocking {
		val calls = LinkedBlockingQueue<QueryCall>()
		withQueryServer(
			capabilities = """["request-query-strict-fields"]""",
			calls = calls,
			response = """{"reason":"A request query must not repeat a field"}""",
			responseStatus = 400,
		) { url ->
			val draft = """{"times": 1, "times": 2}"""
			val viewModel = queryViewModel(url, draft)
			inspectRuntime(viewModel, RuntimeAction.QUERY_REQUESTS)

			assertEquals(draft, calls.last().body)
			val runtime = viewModel.state.value.runtime
			assertNull(runtime.error)
			assertNull(runtime.requestQueryResult)
			assertTrue(runtime.requestQueryError.orEmpty().contains("must not repeat a field"))
			assertEquals(draft, runtime.requestQuery)
		}
	}

	@Test
	fun `a body path creates a JSON presence query with the path escaped`() {
		val path = """$['a\'b"c']"""
		val body = Json.parseToJsonElement(bodyPathQuery(path)).jsonObject.getValue("body").jsonArray.single().jsonObject
		assertEquals(path, body.getValue("path").jsonPrimitive.content)
		assertTrue(body.getValue("present").jsonPrimitive.boolean)
	}

	private fun queryViewModel(url: String, draft: String) = StudioRootViewModel().apply {
		runtimeUpdated(
			RuntimeInspectionState(
				serverUrl = url,
				bearerToken = "example-admin",
				sessionId = "example-session",
				requestQuery = draft,
			),
		)
	}

	private suspend fun withQueryServer(
		capabilities: String,
		calls: LinkedBlockingQueue<QueryCall>,
		response: String = "",
		responseStatus: Int = 200,
		block: suspend (String) -> Unit,
	) {
		val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
		server.createContext("/_admin/version") {
			it.respond(calls, """{"capabilities":$capabilities}""", 200)
		}
		server.createContext("/_admin/settings") {
			it.respond(
				calls,
				"""{"requireSession":true,"captureRequestHeaders":false,"captureRequestQuery":false,"captureRequestBodies":0,""" +
					""""maxBodySize":5000000000}""",
				200,
			)
		}
		server.createContext("/_admin/requests/query") { it.respond(calls, response, responseStatus) }
		server.start()
		try {
			block("http://127.0.0.1:${server.address.port}")
		} finally {
			server.stop(0)
		}
	}

	private fun HttpExchange.respond(calls: LinkedBlockingQueue<QueryCall>, response: String, status: Int) = use { exchange ->
		calls.add(
			QueryCall(
				requestMethod,
				requestURI.path,
				requestHeaders.getFirst("Authorization"),
				requestHeaders.getFirst("X-Mock-Session"),
				requestBody.readAllBytes().decodeToString(),
			),
		)
		val bytes = response.encodeToByteArray()
		responseHeaders.set("Content-Type", "application/json")
		exchange.sendResponseHeaders(status, bytes.size.toLong())
		responseBody.use { it.write(bytes) }
	}

	private data class QueryCall(val method: String, val path: String, val token: String?, val session: String?, val body: String)
}
