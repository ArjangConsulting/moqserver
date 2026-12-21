package com.moqserver.studio

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import com.moqserver.studio.endpointdetail.BodyTab
import com.moqserver.studio.endpointdetail.VariantSummaryTab
import com.moqserver.studio.projectformat.EndpointDocument
import com.moqserver.studio.projectformat.ProjectVariant
import com.moqserver.studio.projectformat.YamlValue
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.captureToPng
import io.github.maniramezan.testcommons.compose.waitForText
import org.junit.Rule
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class EndpointDetailDialogsTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	private val generatedPrompts = mutableListOf<String>()
	private val variant = ProjectVariant(name = "Server Error", status = 500, referenceName = "serverError")

	@Test
	fun `prompt dialog keeps generate disabled until the prompt has text and sends the trimmed prompt`() {
		showBodyTab(providerLabel = "Example provider")
		openPromptDialog()
		inDialog("Generate").assertIsNotEnabled()
		promptField().performTextReplacement("   ")
		inDialog("Generate").assertIsNotEnabled()
		promptField().performTextReplacement("  a list of widgets  ")
		inDialog("Generate").assertIsEnabled().performClick()
		compose.runOnIdle { assertEquals(listOf("a list of widgets"), generatedPrompts) }
		compose.onNode(isDialog()).assertDoesNotExist()
	}

	@Test
	fun `prompt dialog closes without generating on cancel and on an outside dismiss request`() {
		showBodyTab(providerLabel = "Example provider")
		openPromptDialog()
		promptField().performTextReplacement("draft")
		inDialog("Cancel").performClick()
		compose.onNode(isDialog()).assertDoesNotExist()
		openPromptDialog()
		promptField().performTextReplacement("draft")
		clickOutsideDialog()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle { assertTrue(generatedPrompts.isEmpty()) }
	}

	@Test
	fun `prompt dialog lists the request context and shows the provider only when one is configured`() {
		var providerLabel by mutableStateOf<String?>("Example provider")
		showBodyTab(providerLabel = { providerLabel })
		openPromptDialog()
		inDialog("GET /widgets").assertExists()
		inDialog("Server Error").assertExists()
		inDialog("500").assertExists()
		inDialog("AI").assertExists()
		inDialog("Example provider").assertExists()
		inDialog("Cancel").performClick()
		compose.runOnIdle { providerLabel = null }
		openPromptDialog()
		inDialog("GET /widgets").assertExists()
		inDialog("AI").assertDoesNotExist()
	}

	@Test
	fun `prompt dialog shows the help text between the title and the request context`() {
		showBodyTab(providerLabel = "Example provider")
		openPromptDialog()
		val title = inDialog(PROMPT_TITLE).getUnclippedBoundsInRoot()
		val help = inDialog(PROMPT_HELP).getUnclippedBoundsInRoot()
		val endpoint = inDialog("Endpoint").getUnclippedBoundsInRoot()
		assertTrue(title.bottom <= help.top, "help text should sit below the title")
		assertTrue(help.bottom <= endpoint.top, "help text should sit above the Endpoint row")
		captureEvidence("endpoint-detail-body-prompt-dialog")
	}

	@Test
	fun `tab from the prompt field moves focus to cancel without inserting a tab`() {
		showBodyTab(providerLabel = "Example provider")
		openPromptDialog()
		promptField().performTextReplacement("draft")
		promptField().requestFocus().assertIsFocused()
		promptField().performKeyInput { pressKey(Key.Tab) }
		compose.waitForIdle()
		compose.onNode(hasText("Cancel") and hasClickAction() and insideDialog).assertIsFocused()
		promptField().assertTextEquals("Prompt", "draft")
	}

	@Test
	fun `reference sync dialog offers update and keep after a rename`() {
		var current by mutableStateOf(variant)
		compose.setContent {
			VariantSummaryTab(
				endpoint = EndpointDocument(id = "widgets", method = "GET", path = "/widgets", variants = listOf(current)),
				variant = current,
				variantIndex = 0,
				projectPath = "/tmp/example.moqproj",
				variantReferenceSyncPreference = null,
				onUpdate = { current = it },
				onVariantReferenceSyncPreferenceChange = { _, _ -> },
				onRemove = {},
				canRemove = false,
			)
		}
		val nameField = compose.onNode(hasSetTextAction() and hasText("Variant Name"))
		nameField.requestFocus()
		nameField.performTextReplacement("Client Error")
		compose.onNode(hasSetTextAction() and hasText("Description")).requestFocus()
		compose.waitForIdle()
		inDialog("Update Reference").assertIsDisplayed()
		inDialog("Keep Current").assertIsDisplayed()
		captureEvidence("endpoint-detail-reference-sync-dialog")
	}

	private fun showBodyTab(providerLabel: String?) = showBodyTab(providerLabel = { providerLabel })

	private fun showBodyTab(providerLabel: () -> String?) {
		compose.setContent {
			BodyTab(
				endpointMethod = "GET",
				endpointPath = "/widgets",
				variant = variant.copy(body = YamlValue.Obj(mapOf("id" to YamlValue.Str("1")))),
				aiProviderLabel = providerLabel(),
				canGenerateWithAi = true,
				isGeneratingWithAi = false,
				generationError = null,
				onGenerateBody = { generatedPrompts += it },
				onUpdate = {},
			)
		}
	}

	private fun openPromptDialog() {
		compose.waitForText("Generate body").performClick()
		compose.waitForText(PROMPT_TITLE)
	}

	private fun clickOutsideDialog() {
		compose.onAllNodes(isRoot())[1].performTouchInput { click(Offset(1f, 1f)) }
		compose.waitForIdle()
	}

	private fun promptField(): SemanticsNodeInteraction = compose.onNode(hasSetTextAction() and insideDialog)

	private fun inDialog(text: String): SemanticsNodeInteraction = compose.onNode(hasText(text) and insideDialog)

	private fun captureEvidence(name: String) {
		val destination = File("build/reports/ui-integration/$name.png")
		destination.parentFile.mkdirs()
		destination.writeBytes(compose.onNode(isDialog()).captureToPng())
	}

	private companion object {
		const val PROMPT_TITLE = "Generate response body"
		const val PROMPT_HELP = "AI can use the current status code, variant name, and API URL to generate this response body."
		val insideDialog: SemanticsMatcher = hasAnyAncestor(isDialog())
	}
}

@OptIn(ExperimentalTestApi::class)
class EndpointDetailDialogsLayoutTest {
	@Test
	fun `prompt dialog actions and prompt stay reachable in a short window`() =
		assertPromptDialogFits(fontScale = 1f)

	@Test
	fun `prompt dialog actions and prompt stay reachable at double text size`() =
		assertPromptDialogFits(fontScale = 2f)

	@Test
	fun `reference sync actions and checkbox stay reachable in a short window`() =
		assertReferenceSyncDialogFits(fontScale = 1f)

	@Test
	fun `reference sync actions and checkbox stay reachable at double text size`() =
		assertReferenceSyncDialogFits(fontScale = 2f)

	private fun assertPromptDialogFits(fontScale: Float) = runDesktopComposeUiTest(WIDTH, HEIGHT) {
		setScaledContent(fontScale) {
			BodyTab(
				endpointMethod = "GET",
				endpointPath = "/widgets",
				variant = ProjectVariant(name = "Success", status = 200, body = YamlValue.Obj(mapOf("id" to YamlValue.Str("1")))),
				aiProviderLabel = "Example provider",
				canGenerateWithAi = true,
				isGeneratingWithAi = false,
				generationError = null,
				onGenerateBody = {},
				onUpdate = {},
			)
		}
		onNodeWithText("Generate body").performScrollTo().performClick()
		waitForIdle()
		assertActionsDisplayed(confirm = "Generate", dismiss = "Cancel")
		onNode(hasSetTextAction() and hasAnyAncestor(isDialog())).performScrollTo().assertIsDisplayed()
		assertActionsDisplayed(confirm = "Generate", dismiss = "Cancel")
	}

	private fun assertReferenceSyncDialogFits(fontScale: Float) = runDesktopComposeUiTest(WIDTH, HEIGHT) {
		var variant by mutableStateOf(ProjectVariant(name = "Server Error", status = 500, referenceName = "serverError"))
		setScaledContent(fontScale) {
			VariantSummaryTab(
				endpoint = EndpointDocument(id = "widgets", method = "GET", path = "/widgets", variants = listOf(variant)),
				variant = variant,
				variantIndex = 0,
				projectPath = "/tmp/example.moqproj",
				variantReferenceSyncPreference = null,
				onUpdate = { variant = it },
				onVariantReferenceSyncPreferenceChange = { _, _ -> },
				onRemove = {},
				canRemove = false,
			)
		}
		val nameField = onNode(hasSetTextAction() and hasText("Variant Name"))
		nameField.requestFocus()
		nameField.performTextReplacement("Client Error")
		onNode(hasSetTextAction() and hasText("Description")).requestFocus()
		waitForIdle()
		assertActionsDisplayed(confirm = "Update Reference", dismiss = "Keep Current")
		onNode(hasText("Remember for this project") and hasAnyAncestor(isDialog())).performScrollTo().assertIsDisplayed()
		assertActionsDisplayed(confirm = "Update Reference", dismiss = "Keep Current")
	}

	private fun ComposeUiTest.setScaledContent(fontScale: Float, content: @Composable () -> Unit) {
		setContent {
			CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale = fontScale)) {
				StudioTheme(themeMode = StudioThemeMode.LIGHT) {
					Surface(Modifier.fillMaxSize()) {
						Column(Modifier.verticalScroll(rememberScrollState())) { content() }
					}
				}
			}
		}
	}

	private fun ComposeUiTest.assertActionsDisplayed(confirm: String, dismiss: String) {
		onNode(hasText(confirm) and hasClickAction() and hasAnyAncestor(isDialog())).assertIsDisplayed()
		onNode(hasText(dismiss) and hasClickAction() and hasAnyAncestor(isDialog())).assertIsDisplayed()
	}

	private companion object {
		const val WIDTH = 800
		const val HEIGHT = 300
	}
}
