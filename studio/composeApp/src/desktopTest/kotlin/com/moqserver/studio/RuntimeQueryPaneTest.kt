package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.moqserver.studio.domain.RuntimeInspectionState
import com.moqserver.studio.domain.RuntimeQueryComparison
import com.moqserver.studio.domain.RuntimeRequest
import com.moqserver.studio.domain.RuntimeRequestQueryResult
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.captureToPng
import io.github.maniramezan.testcommons.compose.replaceTextVerified
import org.junit.Rule
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

class RuntimeQueryPaneTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	@Test
	fun `running a JSON draft displays the comparison failure`() {
		var state by mutableStateOf(RuntimeInspectionState())
		var submitted = ""
		compose.setContent {
			RuntimeQueryPane(
				state = state,
				onDraftChange = { state = state.copy(requestQuery = it, requestQueryResult = null) },
				onRun = {
					submitted = state.requestQuery
					state = state.copy(requestQueryResult = comparisonFailure)
				},
			)
		}

		val runQuery = compose.onNodeWithText("Run request query")
		runQuery.assertIsNotEnabled()
		val draft = """{"distinct":["query:sequence"]}"""
		compose.onNode(hasSetTextAction() and hasText("Request query (JSON)")).replaceTextVerified(draft)
		runQuery.performClick()

		compose.onNodeWithText("Query failed").assertExists()
		compose.onNodeWithText("distinct query:sequence").assertExists()
		compose.onNodeWithText("Matched requests (2)").assertExists()
		compose.runOnIdle { assertEquals(draft, submitted) }
		val screenshot = File("build/reports/ui-integration/runtime-request-query.png")
		screenshot.parentFile.mkdirs()
		screenshot.writeBytes(compose.onAllNodes(isRoot())[0].captureToPng())
	}

	private val comparisonFailure = RuntimeRequestQueryResult(
		ok = false,
		count = 2,
		message = "The rows did not satisfy distinct.",
		matched = listOf(
			RuntimeRequest("first", "GET", "/events", 200, "ok", "default", 1, endpoint = "GET /events"),
			RuntimeRequest("second", "GET", "/events", 200, "ok", "default", 2, endpoint = "GET /events"),
		),
		nearMisses = emptyList(),
		undecided = emptyList(),
		failedComparisons = listOf(RuntimeQueryComparison("distinct", "query:sequence", "The value was repeated.")),
		unattributed = emptyList(),
	)
}
