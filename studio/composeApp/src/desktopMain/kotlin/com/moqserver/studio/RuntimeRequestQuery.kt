package com.moqserver.studio

import com.moqserver.studio.domain.RuntimeQueryComparison
import com.moqserver.studio.domain.RuntimeQueryRowDiagnostic
import com.moqserver.studio.domain.RuntimeRequestQueryResult
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

internal fun bodyPathQuery(path: String): String = buildJsonObject {
	putJsonArray("body") {
		add(
			buildJsonObject {
				put("path", path)
				put("present", true)
			},
		)
	}
}.toString()

internal fun decodeRequestQueryResult(response: String): RuntimeRequestQueryResult {
	val result = Json.parseToJsonElement(response).jsonObject
	return RuntimeRequestQueryResult(
		ok = result.getValue("ok").jsonPrimitive.boolean,
		count = result.getValue("count").jsonPrimitive.int,
		message = result.text("message"),
		matched = result.rows("matched").map(::decodeRuntimeRequest),
		nearMisses = result.rows("nearMisses").map {
			RuntimeQueryRowDiagnostic(
				request = decodeRuntimeRequest(it.getValue("request").jsonObject),
				reason = it.getValue("failed").jsonArray.joinToString(", ") { predicate -> predicate.jsonPrimitive.content },
			)
		},
		undecided = result.rows("undecided").map {
			RuntimeQueryRowDiagnostic(decodeRuntimeRequest(it.getValue("request").jsonObject), it.text("reason"))
		},
		failedComparisons = result.rows("failedComparisons").map {
			RuntimeQueryComparison(it.text("check"), it.text("key"), it.text("reason"))
		},
		unattributed = result.rows("unattributed").map(::decodeRuntimeRequest),
	)
}

private fun JsonObject.rows(name: String): List<JsonObject> = get(name)?.jsonArray.orEmpty().map { it.jsonObject }

private fun JsonObject.text(name: String): String = getValue(name).jsonPrimitive.content
