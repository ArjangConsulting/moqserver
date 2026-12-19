package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import com.moqserver.studio.data.AISettings
import com.moqserver.studio.data.AnthropicSettings
import com.moqserver.studio.data.OpenAISettings
import io.github.maniramezan.testcommons.CallRecorder
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.replaceTextVerified
import io.github.maniramezan.testcommons.compose.waitForText
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals

class PreferencesProviderFormTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.DARK) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	@Test
	fun `local provider has no key field and can be tested with its defaults`() {
		showAIPreferences()

		compose.onNodeWithText(BASE_URL).performScrollTo().assert(hasText("http://localhost:11434"))
		compose.onNodeWithText(API_KEY).assertDoesNotExist()
		compose.onNodeWithText(REQUIRED).assertDoesNotExist()
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsEnabled()
		compose.onNodeWithText(TEST_DISABLED_HINT).assertDoesNotExist()
	}

	@Test
	fun `hosted provider with a blank key cannot be tested until a key is entered`() {
		showAIPreferences()
		selectProvider("OpenAI")

		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsNotEnabled()
		compose.onNodeWithText(TEST_DISABLED_HINT).assertExists()

		compose.onNodeWithText(API_KEY).performScrollTo().performTextReplacement("typed-secret")
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsEnabled()
		compose.onNodeWithText(TEST_DISABLED_HINT).assertDoesNotExist()
	}

	@Test
	fun `malformed and blank base URLs show their messages and block testing`() {
		showAIPreferences()

		compose.onNodeWithText(BASE_URL).performScrollTo().replaceTextVerified("localhost:11434")
		compose.waitForText(INVALID_URL)
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsNotEnabled()

		compose.onNodeWithText(BASE_URL).performScrollTo().performTextReplacement("")
		compose.waitForText(REQUIRED)
		compose.onNodeWithText(INVALID_URL).assertDoesNotExist()
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsNotEnabled()
	}

	@Test
	fun `a revealed key is hidden again after switching provider`() {
		showAIPreferences(
			AISettings(
				openai = OpenAISettings(apiKey = "openai-saved"),
				anthropic = AnthropicSettings(apiKey = "anthropic-saved"),
			),
		)
		selectProvider("OpenAI")
		compose.onNodeWithText(SHOW).performScrollTo().performClick()
		compose.waitForText(HIDE)

		selectProvider("Anthropic (Claude)")
		compose.waitForText(SHOW)
		compose.onNodeWithText(HIDE).assertDoesNotExist()

		selectProvider("OpenAI")
		compose.waitForText(SHOW)
		compose.onNodeWithText(HIDE).assertDoesNotExist()
	}

	@Test
	fun `drafts are kept per provider and saved together`() {
		val saved = CallRecorder<AISettings>()
		showAIPreferences(onSave = saved::record)

		selectProvider("OpenAI")
		compose.onNodeWithText(DEFAULT_MODEL).performScrollTo().replaceTextVerified("openai-draft")
		compose.onNodeWithText(API_KEY).performScrollTo().performTextReplacement("openai-key")
		selectProvider("Anthropic (Claude)")
		compose.onNodeWithText(DEFAULT_MODEL).performScrollTo().assert(hasText("claude-sonnet-5-5"))
		compose.onNodeWithText(DEFAULT_MODEL).replaceTextVerified("anthropic-draft")
		selectProvider("OpenAI")
		compose.onNodeWithText(DEFAULT_MODEL).performScrollTo().assert(hasText("openai-draft"))

		compose.onNodeWithText(SAVE).performScrollTo().performClick()
		compose.runOnIdle {
			val settings = saved.lastValue()
			assertEquals("openai", settings?.selectedProviderId)
			assertEquals("openai-draft", settings?.openai?.defaultModel)
			assertEquals("openai-key", settings?.openai?.apiKey)
			assertEquals("anthropic-draft", settings?.anthropic?.defaultModel)
			assertEquals("", settings?.anthropic?.apiKey)
		}
	}

	@Test
	fun `a blank key alone shows no error but still blocks testing`() {
		showAIPreferences()
		selectProvider("OpenAI")

		compose.onNodeWithText(API_KEY).performScrollTo().assertExists()
		compose.onNodeWithText(REQUIRED).assertDoesNotExist()
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsNotEnabled()
		compose.onNodeWithText(TEST_DISABLED_HINT).assertExists()

		compose.onNodeWithText(BASE_URL).performScrollTo().replaceTextVerified("not-a-url")
		compose.waitForText(INVALID_URL)
		compose.onNodeWithText(REQUIRED).assertDoesNotExist()
		compose.onNodeWithText(TEST_CONNECTION).performScrollTo().assertIsNotEnabled()
		compose.onNodeWithText(BASE_URL).performScrollTo().replaceTextVerified("https://api.example.test")
		compose.onNodeWithText(REQUIRED).assertDoesNotExist()
	}

	@Test
	fun `a blank model flags only the model beside a blank key`() {
		showAIPreferences()
		selectProvider("OpenAI")

		compose.onNodeWithText(DEFAULT_MODEL).performScrollTo().replaceTextVerified("")
		compose.waitForText(REQUIRED)
		compose.onAllNodesWithText(REQUIRED).assertCountEquals(1)
	}

	@Test
	fun `an empty focused base URL shows no scheme placeholder`() {
		showAIPreferences()

		compose.onNodeWithText(BASE_URL).performScrollTo().performClick()
		compose.onNodeWithText(BASE_URL).performTextReplacement("")
		compose.onNodeWithText(BASE_URL).assertIsFocused()
		compose.waitForText(REQUIRED)
		compose.onNodeWithText("https://").assertDoesNotExist()
	}

	@Test
	fun `the IME action moves from the base URL to the model field`() {
		showAIPreferences()

		compose.onNodeWithText(BASE_URL).performScrollTo().performClick()
		compose.onNodeWithText(BASE_URL).performImeAction()
		compose.onNodeWithText(DEFAULT_MODEL).assertIsFocused()
	}

	private fun showAIPreferences(settings: AISettings = AISettings(), onSave: (AISettings) -> Unit = {}) {
		compose.setContent {
			PreferencesScreen(
				state = PreferencesState(StudioThemeMode.DARK, settings),
				onThemeModeChange = {},
				onSaveAISettings = onSave,
				onTestAIProvider = { _, _, _ -> },
			)
		}
		compose.waitForText("AI").performClick()
	}

	private fun selectProvider(label: String) {
		compose.onNode(hasText(label) and hasClickAction()).performClick()
	}

	private companion object {
		const val BASE_URL = "Base URL"
		const val DEFAULT_MODEL = "Default Model"
		const val API_KEY = "API Key"
		const val REQUIRED = "Required"
		const val INVALID_URL = "Enter a URL starting with http:// or https://"
		const val TEST_CONNECTION = "Test Connection"
		const val TEST_DISABLED_HINT = "Complete the required fields to test this provider."
		const val SHOW = "Show"
		const val HIDE = "Hide"
		const val SAVE = "Save AI Settings"
	}
}

@OptIn(ExperimentalTestApi::class)
class PreferencesProviderFormReachabilityTest {
	@Test
	fun testAndSaveAreReachableInShortWindow() {
		runDesktopComposeUiTest(800, 300) {
			assertProviderActionsReachable(fontScale = 1f)
		}
	}

	@Test
	fun testAndSaveAreReachableInShortWindowAtDoubleFontScale() {
		runDesktopComposeUiTest(800, 300) {
			assertProviderActionsReachable(fontScale = 2f)
		}
	}
}

@OptIn(ExperimentalTestApi::class)
private fun ComposeUiTest.assertProviderActionsReachable(fontScale: Float) {
	var tests = 0
	var saves = 0
	setContent {
		val density = LocalDensity.current
		CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = fontScale)) {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) {
				PreferencesScreen(
					state = PreferencesState(StudioThemeMode.LIGHT, AISettings()),
					onThemeModeChange = {},
					onSaveAISettings = { saves++ },
					onTestAIProvider = { _, _, _ -> tests++ },
				)
			}
		}
	}
	onNodeWithText("AI").assertIsDisplayed().performClick()
	onNodeWithText("Test Connection").performScrollTo().assertIsDisplayed().performClick()
	onNodeWithText("Save AI Settings").performScrollTo().assertIsDisplayed().performClick()
	assertEquals(1, tests)
	assertEquals(1, saves)
}
