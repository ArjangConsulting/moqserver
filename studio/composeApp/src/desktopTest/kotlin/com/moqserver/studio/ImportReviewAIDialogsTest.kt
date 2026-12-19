package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollToKeyAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import com.moqserver.studio.domain.ImportEndpointEntry
import com.moqserver.studio.domain.ParsedEndpoint
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalTestApi::class)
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
		compose.onNode(hasText(GENERATE_ALL) and hasClickAction()).performClick()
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

	@Test
	fun `bulk dialog keeps the title and both actions on screen while the list scrolls in a short window`() =
		runDesktopComposeUiTest(width = SHORT_WINDOW_WIDTH, height = SHORT_WINDOW_HEIGHT) {
			val entries = (1..ENDPOINT_COUNT).map { entry(path = "/items/$it") }
			setContent { Themed { BulkAIDialog(entries, {}, {}) } }
			onAllNodesWithText(TITLE).onFirst().assertIsDisplayed()
			onNode(hasText(GENERATE_ALL) and hasClickAction()).assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
			onNode(hasScrollToKeyAction()).performScrollToKey(ENDPOINT_COUNT - 1)
			onNodeWithText("/items/$ENDPOINT_COUNT").assertIsDisplayed()
			onAllNodesWithText(TITLE).onFirst().assertIsDisplayed()
			onNode(hasText(GENERATE_ALL) and hasClickAction()).assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
		}

	@Test
	fun `single endpoint dialog keeps every element reachable at double font scale`() =
		runDesktopComposeUiTest(width = SHORT_WINDOW_WIDTH, height = LARGE_FONT_WINDOW_HEIGHT) {
			var generated: String? = null
			setContent {
				Themed(fontScale = DOUBLE_FONT_SCALE) {
					SingleEndpointAIDialog(entry(path = "/items", hint = "Return XML"), {}, { generated = it })
				}
			}
			onNodeWithText("/items").performScrollTo().assertIsDisplayed()
			onNode(hasSetTextAction()).performScrollTo().assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
			onNode(hasText(GENERATE) and hasClickAction()).assertIsDisplayed().performClick()
			runOnIdle { assertEquals("Return XML", generated) }
		}

	@Test
	fun `bulk dialog keeps every entry and both actions reachable at double font scale`() =
		runDesktopComposeUiTest(width = SHORT_WINDOW_WIDTH, height = LARGE_FONT_WINDOW_HEIGHT) {
			var generated: Map<Int, String>? = null
			val entries = (1..ENDPOINT_COUNT).map { entry(path = "/items/$it") }
			setContent { Themed(fontScale = DOUBLE_FONT_SCALE) { BulkAIDialog(entries, {}, { generated = it }) } }
			onAllNodesWithText(TITLE).onFirst().assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
			onNode(hasScrollToKeyAction()).performScrollToKey(ENDPOINT_COUNT - 1)
			onNodeWithText("/items/$ENDPOINT_COUNT").assertIsDisplayed()
			onNode(hasText(GENERATE_ALL) and hasClickAction()).assertIsDisplayed().performClick()
			runOnIdle { assertEquals(ENDPOINT_COUNT, generated?.size) }
		}

	@Test
	fun `single endpoint dialog keeps the field and both actions reachable at double font scale in a short window`() =
		runDesktopComposeUiTest(width = SHORT_WINDOW_WIDTH, height = SHORT_WINDOW_HEIGHT) {
			var generated: String? = null
			setContent {
				Themed(fontScale = DOUBLE_FONT_SCALE) {
					SingleEndpointAIDialog(entry(path = "/items", hint = "Return XML"), {}, { generated = it })
				}
			}
			onNode(hasSetTextAction()).performScrollTo().assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
			onNode(hasText(GENERATE) and hasClickAction()).assertIsDisplayed().performClick()
			runOnIdle { assertEquals("Return XML", generated) }
		}

	@Test
	fun `bulk dialog keeps the title and both actions reachable at double font scale in a short window`() =
		runDesktopComposeUiTest(width = SHORT_WINDOW_WIDTH, height = SHORT_WINDOW_HEIGHT) {
			var generated: Map<Int, String>? = null
			val entries = (1..ENDPOINT_COUNT).map { entry(path = "/items/$it") }
			setContent { Themed(fontScale = DOUBLE_FONT_SCALE) { BulkAIDialog(entries, {}, { generated = it }) } }
			onAllNodesWithText(TITLE).onFirst().assertIsDisplayed()
			onNode(hasText(CANCEL) and hasClickAction()).assertIsDisplayed()
			onNode(hasText(GENERATE_ALL) and hasClickAction()).assertIsDisplayed().performClick()
			runOnIdle { assertEquals(ENDPOINT_COUNT, generated?.size) }
		}

	@Composable
	private fun Themed(fontScale: Float = 1f, content: @Composable () -> Unit) {
		CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale = fontScale)) {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize()) { content() } }
		}
	}

	private fun entry(path: String = "/items", hint: String = "", accepted: Boolean = true) = ImportEndpointEntry(
		endpoint = ParsedEndpoint(method = "GET", path = path, responses = emptyList()),
		accepted = accepted,
		aiContextHint = hint,
	)

	private companion object {
		const val TITLE = "Generate AI Mocks"
		const val GENERATE = "Generate"
		const val GENERATE_ALL = "Generate AI Mocks"
		const val CANCEL = "Cancel"
		const val ENDPOINT_COUNT = 8
		const val SHORT_WINDOW_WIDTH = 800
		const val SHORT_WINDOW_HEIGHT = 300
		const val LARGE_FONT_WINDOW_HEIGHT = 600
		const val DOUBLE_FONT_SCALE = 2f
	}
}
