package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.click
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performMouseInput
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals

class ImportFromURLDialogTest {

	@Test
	fun `dialog copy uses import labels for OpenAPI import`() {
		val copy = importFromURLDialogCopy(
			ImportFromURLState(
				mode = URLImportMode.OPENAPI,
				action = URLImportAction.IMPORT,
			),
		)

		assertEquals("Import OpenAPI from URL", copy.title)
		assertEquals("Import", copy.submitButton)
	}

	@Test
	fun `dialog copy uses update labels for Swagger update`() {
		val copy = importFromURLDialogCopy(
			ImportFromURLState(
				mode = URLImportMode.SWAGGER,
				action = URLImportAction.UPDATE,
			),
		)

		assertEquals("Update from Swagger URL", copy.title)
		assertEquals("Update", copy.submitButton)
	}
}

class ImportFromURLDialogInteractionTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	private val validUrl = "https://example.com/openapi.json"

	private class Calls {
		var confirms = 0
		var dismisses = 0
	}

	private fun show(state: ImportFromURLState, calls: Calls = Calls()): Calls {
		compose.setContent { Dialog(state, calls) }
		return calls
	}

	@Composable
	private fun Dialog(state: ImportFromURLState, calls: Calls) {
		ImportFromURLDialog(
			state = state,
			onUrlChange = {},
			onAuthTypeChange = {},
			onBearerTokenChange = {},
			onBasicUsernameChange = {},
			onBasicPasswordChange = {},
			onConfirm = { calls.confirms++ },
			onDismiss = { calls.dismisses++ },
		)
	}

	private fun clickScrim() {
		compose.onAllNodes(isRoot()).onLast().performMouseInput { click(Offset(2f, 2f)) }
	}

	@Test
	fun `ime done on the url field submits when the url is valid`() {
		val calls = show(ImportFromURLState(url = validUrl))
		compose.onNodeWithText(validUrl).performImeAction()
		compose.runOnIdle { assertEquals(1, calls.confirms) }
	}

	@Test
	fun `ime done does not submit for an invalid url`() {
		val calls = show(ImportFromURLState(url = "not a url"))
		compose.onNodeWithText("not a url").performImeAction()
		compose.runOnIdle { assertEquals(0, calls.confirms) }
	}

	@Test
	fun `url field is disabled while loading so enter cannot submit`() {
		val calls = show(ImportFromURLState(url = validUrl, loading = true))
		compose.onNodeWithText(validUrl).assertIsNotEnabled()
		compose.runOnIdle { assertEquals(0, calls.confirms) }
	}

	@Test
	fun `ime done on the bearer token field submits when the url is valid`() {
		val calls = show(ImportFromURLState(url = validUrl, authType = URLAuthType.BEARER, bearerToken = "tok"))
		compose.onNodeWithText("Token").performImeAction()
		compose.runOnIdle { assertEquals(1, calls.confirms) }
	}

	@Test
	fun `scrim click dismisses when idle`() {
		val calls = show(ImportFromURLState(url = validUrl))
		clickScrim()
		compose.runOnIdle { assertEquals(1, calls.dismisses) }
	}

	@Test
	fun `scrim click does not dismiss while loading`() {
		val calls = show(ImportFromURLState(url = validUrl, loading = true))
		clickScrim()
		compose.runOnIdle { assertEquals(0, calls.dismisses) }
	}

	@Test
	fun `idle valid state enables both buttons and they invoke callbacks`() {
		val calls = show(ImportFromURLState(url = validUrl))
		compose.onNodeWithText("Import").assertIsEnabled().performClick()
		compose.onNodeWithText("Cancel").assertIsEnabled().performClick()
		compose.runOnIdle {
			assertEquals(1, calls.confirms)
			assertEquals(1, calls.dismisses)
		}
	}

	@Test
	fun `invalid url disables confirm but keeps cancel enabled`() {
		show(ImportFromURLState(url = "nope"))
		compose.onNodeWithText("Import").assertIsNotEnabled()
		compose.onNodeWithText("Cancel").assertIsEnabled()
	}

	@Test
	fun `blank url disables confirm without showing a validation error`() {
		show(ImportFromURLState(url = ""))
		compose.onNodeWithText("Import").assertIsNotEnabled()
		compose.onNodeWithText("Enter a valid spec URL").assertDoesNotExist()
	}

	@Test
	fun `loading disables confirm and cancel and shows progress`() {
		show(ImportFromURLState(url = validUrl, loading = true))
		compose.onNodeWithText("Import").assertIsNotEnabled()
		compose.onNodeWithText("Cancel").assertIsNotEnabled()
		compose.onNodeWithText("Fetching spec...").assertExists()
	}

	@Test
	fun `progress row is hidden when not loading`() {
		show(ImportFromURLState(url = validUrl))
		compose.onNodeWithText("Fetching spec...").assertDoesNotExist()
	}

	@Test
	fun `error row shows only when an error is present`() {
		show(ImportFromURLState(url = validUrl, error = "Server returned 500"))
		compose.onNodeWithText("Server returned 500").assertExists()
	}

	@Test
	fun `error row is absent without an error`() {
		show(ImportFromURLState(url = validUrl))
		compose.onNodeWithText("Server returned 500").assertDoesNotExist()
	}

	@Test
	fun `error and progress can show together`() {
		show(ImportFromURLState(url = validUrl, loading = true, error = "Server returned 500"))
		compose.onNodeWithText("Server returned 500").assertExists()
		compose.onNodeWithText("Fetching spec...").assertExists()
	}
}
