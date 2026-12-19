package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.moqserver.studio.endpointdetail.BodyTab
import com.moqserver.studio.projectformat.ProjectVariant
import com.moqserver.studio.projectformat.YamlValue
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.waitForText
import org.junit.Rule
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

	private companion object {
		const val PROMPT_TITLE = "Generate response body"
		val insideDialog: SemanticsMatcher = hasAnyAncestor(isDialog())
	}
}
