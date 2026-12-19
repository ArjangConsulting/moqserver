package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.moqserver.studio.domain.ImportEndpointEntry
import com.moqserver.studio.domain.ParsedEndpoint
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ImportReviewAIDialogsTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	@Test
	fun `single endpoint dialog shows the endpoint and prefills the stored hint`() {
		compose.setContent { SingleEndpointAIDialog(entry(path = "/items", hint = "Return XML"), {}, {}) }
		compose.onNodeWithText(TITLE).assertExists()
		compose.onNodeWithText("GET").assertExists()
		compose.onNodeWithText("/items").assertExists()
		compose.onNode(hasSetTextAction() and hasText("Return XML")).assertExists()
	}

	@Test
	fun `single endpoint dialog generates with the edited hint`() {
		var generated: String? = null
		var dismissed = false
		compose.setContent {
			SingleEndpointAIDialog(
				entry = entry(path = "/items", hint = "Return XML"),
				onDismiss = { dismissed = true },
				onGenerate = { generated = it },
			)
		}
		compose.onNode(hasSetTextAction()).performTextReplacement("Include pagination")
		compose.onNode(hasText(GENERATE) and hasClickAction()).performClick()
		compose.runOnIdle {
			assertEquals("Include pagination", generated)
			assertEquals(false, dismissed)
		}
	}

	@Test
	fun `single endpoint dialog cancel dismisses without generating`() {
		var generated: String? = null
		var dismissed = false
		compose.setContent { SingleEndpointAIDialog(entry(), { dismissed = true }, { generated = it }) }
		compose.onNode(hasText(CANCEL) and hasClickAction()).performClick()
		compose.runOnIdle {
			assertTrue(dismissed)
			assertNull(generated)
		}
	}

	@Test
	fun `single endpoint dialog outside click dismisses without generating`() {
		var generated: String? = null
		var dismissed = false
		compose.setContent { SingleEndpointAIDialog(entry(), { dismissed = true }, { generated = it }) }
		compose.onAllNodes(isRoot()).onFirst().performTouchInput { click(Offset(2f, 2f)) }
		compose.runOnIdle {
			assertTrue(dismissed)
			assertNull(generated)
		}
	}

	@Test
	fun `bulk dialog lists only accepted entries and returns hints keyed by original index`() {
		var generated: Map<Int, String>? = null
		val entries = listOf(
			entry(path = "/first", hint = "First hint"),
			entry(path = "/skipped", accepted = false),
			entry(path = "/third"),
		)
		compose.setContent { BulkAIDialog(entries, {}, { generated = it }) }
		compose.onNodeWithText("/first").assertExists()
		compose.onNodeWithText("/third").assertExists()
		compose.onNodeWithText("/skipped").assertDoesNotExist()
		compose.onAllNodes(hasSetTextAction())[1].performTextReplacement("Third hint")
		compose.onNode(hasText(TITLE) and hasClickAction()).performClick()
		compose.runOnIdle { assertEquals(mapOf(0 to "First hint", 2 to "Third hint"), generated) }
	}

	@Test
	fun `bulk dialog cancel and outside click dismiss without generating`() {
		var generated: Map<Int, String>? = null
		var dismissals = 0
		compose.setContent { BulkAIDialog(listOf(entry()), { dismissals++ }, { generated = it }) }
		compose.onNode(hasText(CANCEL) and hasClickAction()).performClick()
		compose.onAllNodes(isRoot()).onFirst().performTouchInput { click(Offset(2f, 2f)) }
		compose.runOnIdle {
			assertEquals(2, dismissals)
			assertNull(generated)
		}
		compose.onAllNodesWithText(TITLE).onFirst().assertExists()
	}

	private fun entry(path: String = "/items", hint: String = "", accepted: Boolean = true) = ImportEndpointEntry(
		endpoint = ParsedEndpoint(method = "GET", path = path, responses = emptyList()),
		accepted = accepted,
		aiContextHint = hint,
	)

	private companion object {
		const val TITLE = "Generate AI Mocks"
		const val GENERATE = "Generate"
		const val CANCEL = "Cancel"
	}
}
