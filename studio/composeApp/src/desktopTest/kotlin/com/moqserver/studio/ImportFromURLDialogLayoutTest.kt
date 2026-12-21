package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals

class ImportFromURLDialogLayoutTest {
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

	@Test
	fun `update action labels the confirm button Update`() {
		show(ImportFromURLState(url = validUrl, action = URLImportAction.UPDATE))
		compose.onNodeWithText("Update").assertIsEnabled()
	}

	@Test
	fun `auth fields follow the selected auth type`() {
		show(ImportFromURLState(url = validUrl, authType = URLAuthType.BASIC))
		compose.onNodeWithText("Username").assertExists()
		compose.onNodeWithText("Password").assertExists()
		compose.onNodeWithText("Token").assertDoesNotExist()
	}

	@Test
	fun `auth fields are disabled while loading`() {
		show(ImportFromURLState(url = validUrl, authType = URLAuthType.BASIC, loading = true))
		compose.onNodeWithText("Username").assertIsNotEnabled()
	}

	@OptIn(ExperimentalTestApi::class)
	@Test
	fun `content scrolls at a small window height and actions stay reachable`() = runDesktopComposeUiTest(
		width = 800,
		height = 260,
	) {
		val calls = Calls()
		setContent {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) {
				Dialog(
					ImportFromURLState(url = validUrl, authType = URLAuthType.BASIC, loading = true, error = "Server returned 500"),
					calls,
				)
			}
		}
		onNodeWithText("Fetching spec...").performScrollTo().assertIsDisplayed()
		onNodeWithText("Cancel").assertIsDisplayed()
		onNode(hasScrollAction()).assertExists()
		onNode(hasScrollAction()).performScrollToNode(hasText("Fetching spec..."))
		onNodeWithText("Fetching spec...").assertIsDisplayed()
	}

	@Test
	fun `url without scheme is valid`() {
		show(ImportFromURLState(url = "example.com/openapi.json"))
		compose.onNodeWithText("Enter a valid spec URL").assertDoesNotExist()
		compose.onNodeWithText("Import").assertIsEnabled()
	}

	@Test
	fun `invalid non blank url shows validation text and url without scheme is accepted`() {
		show(ImportFromURLState(url = "localhost"))
		compose.onNodeWithText("Enter a valid spec URL").assertExists()
		compose.onNodeWithText("Import").assertIsNotEnabled()
	}

	@OptIn(ExperimentalTestApi::class)
	@Test
	fun `url field and authentication card share the same edges`() = runDesktopComposeUiTest(width = 1200, height = 900) {
		setContent {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) { Dialog(ImportFromURLState(url = validUrl), Calls()) }
		}
		val field = onNode(hasSetTextAction()).getUnclippedBoundsInRoot()
		val card = onNode(hasClickAction() and hasText("Authentication")).getUnclippedBoundsInRoot()
		assertEquals(field.left, card.left)
		assertEquals(field.right, card.right)
	}

	@OptIn(ExperimentalTestApi::class)
	@Test
	fun `url field keeps its width in a large window`() = runDesktopComposeUiTest(width = 1200, height = 900) {
		setContent {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) { Dialog(ImportFromURLState(url = validUrl), Calls()) }
		}
		val field = onNode(hasSetTextAction()).getUnclippedBoundsInRoot()
		assertEquals(512.dp, field.right - field.left)
	}

	@OptIn(ExperimentalTestApi::class)
	@Test
	fun `actions and loading text stay reachable at double font scale in a short window`() = runDesktopComposeUiTest(
		width = 700,
		height = 320,
	) {
		setContent {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) {
				CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale = 2f)) {
					Dialog(ImportFromURLState(url = validUrl, authType = URLAuthType.BASIC, loading = true), Calls())
				}
			}
		}
		onNodeWithText("Import").assertIsDisplayed()
		onNodeWithText("Cancel").assertIsDisplayed()
		onNodeWithText("Fetching spec...").performScrollTo().assertIsDisplayed()
	}
}
