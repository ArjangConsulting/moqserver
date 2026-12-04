package com.moqserver.studio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import com.moqserver.studio.domain.RuntimeBody
import io.github.maniramezan.kmpcomponents.CopyButton
import io.github.maniramezan.kmpcomponents.CopyButtonLabels
import io.github.maniramezan.kmpcomponents.SecondaryButton
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

private object RuntimeBodyStrings {
	const val BODY = "Body: "
	const val NO_TYPE = "no content type"
	const val BYTES = " bytes"
	const val TRUNCATED = "truncated, "
	const val KEPT = " bytes kept"
	const val BINARY = "binary"
	const val REDACTED = " redacted"
	const val WITHHELD = "not stored: "
	const val SHOW = "Show body"
	const val HIDE = "Hide body"
	const val COPY_PATH = "Copy path "
	const val PATH_COPIED = "Path copied"
	const val USE_PATH = "Use in query"
	const val MEMBERS = " member(s)"
	const val ELEMENTS = " element(s)"
	const val MORE = "… more nodes not shown"
	const val MORE_TEXT = "… more not shown"
}

/** The most body nodes the inspector lists, so a large body stays responsive. */
internal const val MAXIMUM_BODY_LINES = 500

/** The most characters of a body shown as text, and of one node's value. */
internal const val MAXIMUM_BODY_TEXT = 16_384
internal const val MAXIMUM_LINE_TEXT = 200

/** The nodes of a body, and whether more were left out. */
internal data class BodyTree(val lines: List<BodyLine>, val complete: Boolean)

/** One node of a JSON body: its readable JSONPath, its depth, and the text shown for it. */
internal data class BodyLine(val path: String, val depth: Int, val text: String)

/** `Body: application/json · 182 bytes`, with truncation, binary encoding and redactions noted. */
internal fun bodySummary(body: RuntimeBody): String {
	val parts = mutableListOf(body.contentType ?: RuntimeBodyStrings.NO_TYPE, "${body.size}${RuntimeBodyStrings.BYTES}")
	body.withheld?.let { parts += RuntimeBodyStrings.WITHHELD + it }
	if (body.truncated) parts += "${RuntimeBodyStrings.TRUNCATED}${body.keptBytes}${RuntimeBodyStrings.KEPT}"
	if (body.encoding == "base64") parts += RuntimeBodyStrings.BINARY
	if (body.redactions > 0) parts += "${body.redactions}${RuntimeBodyStrings.REDACTED}"
	return RuntimeBodyStrings.BODY + parts.joinToString(" · ")
}

/**
 * The nodes of a complete UTF-8 JSON object or array body, parents first, with the readable path the
 * server prints (`$.items[2].qty`, `$['content-type']`); `null` for any other body, which is shown as
 * text. Only objects and arrays are listed, since the parser also accepts text the server does not
 * treat as JSON, such as `a=1&b=2`.
 */
internal fun bodyTree(body: RuntimeBody): BodyTree? {
	if (body.encoding != "utf8" || body.truncated || body.withheld != null) return null
	val root = runCatching { Json.parseToJsonElement(body.text) }.getOrNull()
	if (root !is JsonObject && root !is JsonArray) return null
	val lines = mutableListOf<BodyLine>()
	val complete = appendLines(root, "$", "$", 0, lines)
	return BodyTree(lines, complete)
}

/** Lists `element` and its children until the cap; `false` when nodes were left out. */
private fun appendLines(
	element: JsonElement,
	path: String,
	key: String,
	depth: Int,
	lines: MutableList<BodyLine>,
): Boolean {
	if (lines.size >= MAXIMUM_BODY_LINES) return false
	return when (element) {
		is JsonObject -> {
			lines += BodyLine(path, depth, "$key {${element.size}${RuntimeBodyStrings.MEMBERS}}")
			element.entries.all { (name, child) -> appendLines(child, path + pathStep(name), name, depth + 1, lines) }
		}
		is JsonArray -> {
			lines += BodyLine(path, depth, "$key [${element.size}${RuntimeBodyStrings.ELEMENTS}]")
			element.withIndex().all { (index, child) ->
				appendLines(child, "$path[$index]", "[$index]", depth + 1, lines)
			}
		}
		else -> {
			lines += BodyLine(path, depth, "$key: ${element.toString().take(MAXIMUM_LINE_TEXT)}")
			true
		}
	}
}

/** `.name` for a name JSONPath accepts in shorthand, `['name']` with escapes otherwise. */
internal fun pathStep(name: String): String {
	val shorthand = name.isNotEmpty() && isNameFirst(name.codePointAt(0)) &&
		name.codePoints().allMatch { isNameFirst(it) || it in '0'.code..'9'.code }
	if (shorthand) return ".$name"
	val escaped = buildString {
		name.codePoints().forEach { point ->
			val escape = nameEscapes[point]
			when {
				escape != null -> append(escape)
				point < CONTROL_LIMIT -> append("\\u%04x".format(point))
				else -> appendCodePoint(point)
			}
		}
	}
	return "['$escaped']"
}

/** The escapes RFC 9535 normalized paths use inside a quoted name. */
private val nameEscapes = mapOf(
	'\''.code to "\\'",
	'\\'.code to "\\\\",
	'\b'.code to "\\b",
	'\u000C'.code to "\\f",
	'\n'.code to "\\n",
	'\r'.code to "\\r",
	'\t'.code to "\\t",
)

private const val CONTROL_LIMIT = 0x20
private const val NON_ASCII = 0x80
private const val MAXIMUM_BODY_INDENT_LEVELS = 6

private fun isNameFirst(point: Int): Boolean =
	point in 'a'.code..'z'.code || point in 'A'.code..'Z'.code || point == '_'.code || point >= NON_ASCII

/** The body summary and, behind "Show body", its nodes with "Copy path", or its text. */
@Composable
internal fun RequestBodySection(body: RuntimeBody, onUsePath: ((String) -> Unit)? = null) {
	var expanded by rememberSaveable(body) { mutableStateOf(false) }
	Column(verticalArrangement = Arrangement.spacedBy(StudioDimens.xxs)) {
		Text(bodySummary(body), style = MaterialTheme.typography.bodySmall)
		if (body.withheld == null && body.text.isNotEmpty()) {
			SecondaryButton(
				text = if (expanded) RuntimeBodyStrings.HIDE else RuntimeBodyStrings.SHOW,
				onClick = { expanded = !expanded },
			)
		}
		if (expanded) BodyContent(body, onUsePath)
	}
}

@Composable
private fun BodyContent(body: RuntimeBody, onUsePath: ((String) -> Unit)?) {
	val tree = remember(body) { bodyTree(body) }
	if (tree == null) {
		val shown = body.text.take(MAXIMUM_BODY_TEXT)
		SelectionContainer { Text(shown, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall) }
		if (shown.length < body.text.length) Text(RuntimeBodyStrings.MORE_TEXT, style = MaterialTheme.typography.bodySmall)
		return
	}
	Column {
		tree.lines.forEach { BodyLineRow(it, onUsePath) }
		if (!tree.complete) Text(RuntimeBodyStrings.MORE, style = MaterialTheme.typography.bodySmall)
	}
}

@Composable
private fun BodyLineRow(line: BodyLine, onUsePath: ((String) -> Unit)?) {
	Row(
		verticalAlignment = Alignment.CenterVertically,
		horizontalArrangement = Arrangement.spacedBy(StudioDimens.xxs),
		modifier = Modifier.padding(start = StudioDimens.l * line.depth.coerceAtMost(MAXIMUM_BODY_INDENT_LEVELS)),
	) {
		SelectionContainer(modifier = Modifier.weight(1f)) {
			Text(line.text, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
		}
		CopyButton(
			text = line.path,
			labels = CopyButtonLabels(copy = RuntimeBodyStrings.COPY_PATH + line.path, copied = RuntimeBodyStrings.PATH_COPIED),
		)
		if (onUsePath != null) {
			SecondaryButton(text = RuntimeBodyStrings.USE_PATH, onClick = { onUsePath(line.path) })
		}
	}
}
