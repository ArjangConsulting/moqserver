package com.moqserver.studio

import com.moqserver.studio.domain.RuntimeBody
import com.moqserver.studio.domain.RuntimeServerInfo
import com.moqserver.studio.projectformat.format.FormatServiceException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RuntimeInspectionTest {
	@Test
	fun `request history retains the selection explanation`() {
		val value = Json.parseToJsonElement(
			"""{"id":"1","method":"GET","path":"/users","status":500,"variant":"error","reason":"runtime override","callNumber":2}""",
		).jsonObject
		val request = decodeRuntimeRequest(value)
		assertEquals("runtime override", request.reason)
		assertEquals("error", request.variant)
		assertEquals(2, request.callNumber)
	}

	@Test
	fun `a refused request decodes its rejection, redacted headers and claims`() {
		val value = Json.parseToJsonElement(
			"""
			{"id":"2","method":"GET","path":"/v1/me","status":400,"reason":"missing_required_header",
			 "rejection":{"kind":"request_rule","code":"missing_required_header","message":"Header 'X-App-Device' is required"},
			 "requestHeaders":[
			  {"name":"authorization","truncated":false,"redacted":true,"scheme":"Bearer","fingerprint":"aaaaaaaaaaaaaaaa"},
			  {"name":"cookie","truncated":false,"redacted":true,"cookieNames":["example_session"]},
			  {"name":"accept","value":"application/json","truncated":false,"redacted":false}],
			 "addons":{"jwt-claims":{"sub":"user-1"}}}
			""".trimIndent(),
		).jsonObject
		val request = decodeRuntimeRequest(value)
		assertEquals("request_rule", request.rejection?.kind)
		assertFalse(request.isUnmatched)
		assertEquals(mapOf("sub" to "user-1"), request.claims)
		assertEquals(
			"""
			Rejected (request_rule missing_required_header): Header 'X-App-Device' is required
			Headers: authorization (Bearer, fingerprint aaaaaaaaaaaaaaaa), cookie (cookies example_session), accept=application/json
			Claims: sub=user-1
			""".trimIndent(),
			requestSummary(request),
		)
	}

	@Test
	fun `captured query parameters are listed in order with credentials fingerprinted`() {
		val value = Json.parseToJsonElement(
			"""
			{"id":"4","method":"GET","path":"/v1/items","endpoint":"GET /v1/items","status":200,"variant":"ok",
			 "reason":"declared default","callNumber":1,
			 "requestQuery":[
			  {"name":"status","value":"open","truncated":false,"redacted":false},
			  {"name":"api_key","truncated":false,"redacted":true,"fingerprint":"bbbbbbbbbbbbbbbb"}]}
			""".trimIndent(),
		).jsonObject
		assertEquals(
			"""
			declared default · call 1 · ok
			Query: status=open&api_key (fingerprint bbbbbbbbbbbbbbbb)
			""".trimIndent(),
			requestSummary(decodeRuntimeRequest(value)),
		)
	}

	@Test
	fun `a request no endpoint served is unmatched`() {
		val value = Json.parseToJsonElement(
			"""{"id":"3","method":"GET","path":"/v1/unknown","status":404,"reason":"no endpoint"}""",
		).jsonObject
		val request = decodeRuntimeRequest(value)
		assertTrue(request.isUnmatched)
		assertEquals("Unmatched: no endpoint serves this path", requestSummary(request))
	}

	@Test
	fun `server summary shows the release and capabilities`() {
		val info = decodeServerInfo(
			Json.parseToJsonElement(
				"""{"version":"1.2.3","commit":"0123456789abcdef","capabilities":["request-query","limited-overrides"]}""",
			).jsonObject,
		)
		assertEquals("Server 1.2.3 (0123456789ab) · capabilities: request-query, limited-overrides", serverSummary(info))
		val sourceJson = """{"version":null,"commit":null,"capabilities":[]}"""
		val source = decodeServerInfo(Json.parseToJsonElement(sourceJson).jsonObject)
		assertEquals("Server unreleased build · capabilities: none", serverSummary(source))
		assertTrue(serverSummary(RuntimeServerInfo(available = false)).contains("predates"))
	}

	@Test
	fun `server summary adds the launch settings a server reports`() {
		val settings = decodeServerSettings(
			Json.parseToJsonElement(
				"""{"requireSession":true,"captureRequestHeaders":true,"captureRequestQuery":false,"captureRequestBodies":1024,
				"maxBodySize":2048,"future":1}""",
			).jsonObject,
		)
		val info = RuntimeServerInfo(available = true, version = "1.2.3", settings = settings)
		assertEquals(
			"""
			Server 1.2.3 · capabilities: none
			Settings: session required · captures: headers, bodies up to 1024 bytes · request body limit: 2048 bytes
			""".trimIndent(),
			serverSummary(info),
		)
		val off = settings.copy(requireSession = false, captureRequestHeaders = false, captureRequestBodies = 0)
		assertTrue(serverSummary(info.copy(settings = off)).contains("Settings: session optional · captures: none"))
	}

	@Test
	fun `header names split on commas and whitespace without duplicates`() {
		assertEquals(listOf("X-App-Device", "X-Trace"), parseHeaderNames(" X-App-Device, x-app-device X-Trace,, "))
	}

	@Test
	fun `disk conflict recovery preserves local edits through save as`() {
		val message = requireNotNull(recoveryMessage(FormatServiceException("E_PROJECT_CHANGED", "conflict")))
		assertTrue(message.contains("Save As"))
		assertTrue(message.contains("Reload Project"))
	}

	@Test
	fun `a captured body decodes with its content type, redactions and withheld reason`() {
		val value = Json.parseToJsonElement(
			"""
			{"id":"5","method":"POST","path":"/v1/login","status":200,"reason":"declared default",
			 "requestBody":{"value":"{\"user\":\"ann\",\"password\":\"[redacted]\"}","encoding":"utf8","size":36,
			   "truncated":false,"contentType":"application/json",
			   "redactions":[{"path":"$['password']","fingerprint":"aaaaaaaaaaaaaaaa"}]}}
			""".trimIndent(),
		).jsonObject
		val body = requireNotNull(decodeRuntimeRequest(value).body)
		assertEquals("application/json", body.contentType)
		assertEquals(1, body.redactions)
		assertEquals("Body: application/json · 36 bytes · 1 redacted", bodySummary(body))
	}

	@Test
	fun `the body summary notes truncation, binary bodies, a missing content type and withheld bodies`() {
		assertEquals(
			"Body: application/json · 18234 bytes · truncated, 4 bytes kept",
			bodySummary(
				RuntimeBody(
					text = "{\"a\"",
					encoding = "utf8",
					size = 18234,
					truncated = true,
					contentType = "application/json",
					keptBytes = 4,
				),
			),
		)
		assertEquals("Body: no content type · 2048 bytes · binary", bodySummary(RuntimeBody("AAEC", "base64", 2048, false)))
		assertEquals(
			"Body: application/json · 9000 bytes · not stored: JSON this server cannot read: nesting deeper than 64 levels",
			bodySummary(
				RuntimeBody(
					text = "",
					encoding = "utf8",
					size = 9000,
					truncated = false,
					contentType = "application/json",
					withheld = "JSON this server cannot read: nesting deeper than 64 levels",
				),
			),
		)
	}

	@Test
	fun `body nodes carry the readable path the server prints`() {
		val body = RuntimeBody(
			text = """{"items":[{"qty":1}],"content-type":"x","o'k":null}""",
			encoding = "utf8",
			size = 50,
			truncated = false,
			contentType = "application/json",
		)
		assertEquals(
			listOf(
				BodyLine("$", 0, "$ {3 member(s)}"),
				BodyLine("$.items", 1, "items [1 element(s)]"),
				BodyLine("$.items[0]", 2, "[0] {1 member(s)}"),
				BodyLine("$.items[0].qty", 3, "qty: 1"),
				BodyLine("$['content-type']", 1, "content-type: \"x\""),
				BodyLine("$['o\\'k']", 1, "o'k: null"),
			),
			bodyTree(body)?.lines,
		)
		assertEquals(true, bodyTree(body)?.complete)
		assertNull(bodyTree(RuntimeBody("not json", "utf8", 8, false)))
		assertNull(bodyTree(RuntimeBody("a=1&b=2", "utf8", 7, false)))
		assertNull(bodyTree(RuntimeBody("{\"a\"", "utf8", 99, truncated = true)))
		val wide = RuntimeBody((0..600).joinToString(",", "[", "]"), "utf8", 3000, false)
		assertEquals(MAXIMUM_BODY_LINES, bodyTree(wide)?.lines?.size)
		assertEquals(false, bodyTree(wide)?.complete)
	}

	@Test
	fun `path steps escape names like RFC 9535 normalized paths`() {
		assertEquals(".qty", pathStep("qty"))
		assertEquals("._a1", pathStep("_a1"))
		assertEquals(".é", pathStep("é"))
		assertEquals("['']", pathStep(""))
		assertEquals("['1a']", pathStep("1a"))
		assertEquals("['a b']", pathStep("a b"))
		assertEquals("['\\\\']", pathStep("\\"))
		assertEquals("['\\n']", pathStep("\n"))
		assertEquals("['\\u000b']", pathStep("\u000b"))
	}

	@Test
	fun `base64 bodies report their decoded length`() {
		assertEquals(4, base64Length("AAECAw=="))
		assertEquals(3, base64Length("AAEC"))
		assertEquals(5, base64Length("AAECAwQ="))
	}
}
