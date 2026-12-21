package com.moqserver.studio

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.requestFocus
import com.moqserver.studio.domain.VariantReferenceSyncPreference
import com.moqserver.studio.endpointdetail.VariantSummaryTab
import com.moqserver.studio.projectformat.EndpointDocument
import com.moqserver.studio.projectformat.ProjectVariant
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.waitForText
import org.junit.Rule
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class VariantReferenceSyncPromptTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	private val persistedPreferences = mutableListOf<Pair<String, VariantReferenceSyncPreference?>>()
	private var endpointId by mutableStateOf("widgets")
	private var variantIndex by mutableStateOf(0)
	private var variant by mutableStateOf(
		ProjectVariant(name = "Server Error", status = 500, referenceName = "serverError"),
	)

	@Test
	fun `reference sync opens after a rename loses focus and update applies the pending reference name`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		compose.waitForText(SYNC_TITLE)
		inDialog("Update Reference").performClick()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertEquals("Client Error", variant.name)
			assertEquals("clientError", variant.referenceName)
			assertTrue(persistedPreferences.isEmpty())
		}
	}

	@Test
	fun `reference sync keep leaves the reference name unchanged`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		compose.waitForText(SYNC_TITLE)
		inDialog("Keep Current").performClick()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertEquals("Client Error", variant.name)
			assertEquals("serverError", variant.referenceName)
			assertTrue(persistedPreferences.isEmpty())
		}
	}

	@Test
	fun `remembered update persists always update for the project`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		inDialog(REMEMBER).performClick()
		inDialog("Update Reference").performClick()
		compose.runOnIdle {
			assertEquals(persisted(VariantReferenceSyncPreference.ALWAYS_UPDATE), persistedPreferences)
			assertEquals("clientError", variant.referenceName)
		}
	}

	@Test
	fun `remembered keep persists never update for the project`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		inDialog(REMEMBER).performClick()
		inDialog("Keep Current").performClick()
		compose.runOnIdle {
			assertEquals(persisted(VariantReferenceSyncPreference.NEVER_UPDATE), persistedPreferences)
			assertEquals("serverError", variant.referenceName)
		}
	}

	@Test
	fun `remembered decision is not persisted without a project path`() {
		showSummaryTab(projectPath = "")
		renameVariant("Client Error")
		inDialog(REMEMBER).performClick()
		inDialog("Update Reference").performClick()
		compose.runOnIdle {
			assertTrue(persistedPreferences.isEmpty())
			assertEquals("clientError", variant.referenceName)
		}
	}

	@Test
	fun `outside dismiss closes reference sync without persisting or renaming the reference`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		inDialog(REMEMBER).performClick()
		clickOutsideDialog()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertTrue(persistedPreferences.isEmpty())
			assertEquals("Client Error", variant.name)
			assertEquals("serverError", variant.referenceName)
		}
	}

	@Test
	fun `reference sync reopens unticked when the name field loses focus again after an outside dismiss`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		renameVariant("Client Error")
		inDialog(REMEMBER).performClick()
		clickOutsideDialog()
		compose.onNode(isDialog()).assertDoesNotExist()
		nameField().requestFocus()
		blurNameField()
		compose.waitForText(SYNC_TITLE)
		compose.onNode(hasText(REMEMBER) and isToggleable() and insideDialog).assertIsOff()
		compose.runOnIdle { assertTrue(persistedPreferences.isEmpty()) }
	}

	@Test
	fun `typing the original name back cancels the pending reference sync`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		typeName("Client Error")
		nameField().performTextReplacement("Server Error")
		blurNameField()
		compose.waitForIdle()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertEquals("Server Error", variant.name)
			assertEquals("serverError", variant.referenceName)
		}
	}

	@Test
	fun `a customised reference name is never offered for sync`() {
		variant = variant.copy(referenceName = "customFailure")
		showSummaryTab(projectPath = PROJECT_PATH)
		typeName("Client Error")
		blurNameField()
		compose.waitForIdle()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertEquals("Client Error", variant.name)
			assertEquals("customFailure", variant.referenceName)
		}
	}

	@Test
	fun `pending reference sync does not follow the editor to another endpoint`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		typeName("Client Error")
		val renamed = variant
		compose.runOnIdle {
			endpointId = "other"
			variant = renamed.copy(status = 404)
		}
		compose.waitForIdle()
		blurNameField()
		compose.waitForIdle()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle {
			assertEquals("Client Error", variant.name)
			assertEquals("serverError", variant.referenceName)
		}
	}

	@Test
	fun `always update keeps syncing after the name is emptied`() {
		showSummaryTab(projectPath = PROJECT_PATH, preference = VariantReferenceSyncPreference.ALWAYS_UPDATE)
		nameField().requestFocus()
		nameField().performTextReplacement("")
		nameField().performTextReplacement("Not Found")
		compose.runOnIdle {
			assertEquals("Not Found", variant.name)
			assertEquals("notFound", variant.referenceName)
		}
	}

	@Test
	fun `an emptied name does not open the reference sync prompt`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		nameField().requestFocus()
		nameField().performTextReplacement("")
		blurNameField()
		compose.waitForIdle()
		compose.onNode(isDialog()).assertDoesNotExist()
		nameField().requestFocus()
		nameField().performTextReplacement("Client Error")
		blurNameField()
		compose.waitForText(SYNC_TITLE)
	}

	@Test
	fun `pending reference sync does not follow the editor to a sibling variant`() {
		showSummaryTab(projectPath = PROJECT_PATH)
		typeName("Client Error")
		val renamed = variant
		compose.runOnIdle {
			variantIndex = 1
			variant = renamed.copy(status = 404)
		}
		compose.waitForIdle()
		blurNameField()
		compose.waitForIdle()
		compose.onNode(isDialog()).assertDoesNotExist()
		compose.runOnIdle { assertEquals("serverError", variant.referenceName) }
	}

	private fun showSummaryTab(projectPath: String, preference: VariantReferenceSyncPreference? = null) {
		compose.setContent {
			Column {
				VariantSummaryTab(
					endpoint = EndpointDocument(id = endpointId, method = "GET", path = "/$endpointId", variants = listOf(variant)),
					variant = variant,
					variantIndex = variantIndex,
					projectPath = projectPath,
					variantReferenceSyncPreference = preference,
					onUpdate = { variant = it },
					onVariantReferenceSyncPreferenceChange = { path, preference -> persistedPreferences += path to preference },
					onRemove = {},
					canRemove = false,
				)
			}
		}
	}

	private fun nameField(): SemanticsNodeInteraction = compose.onNode(hasSetTextAction() and hasText("Variant Name"))

	private fun typeName(name: String) {
		val field = nameField()
		field.requestFocus()
		field.performTextReplacement(name.take(1))
		field.performTextReplacement(name)
	}

	private fun blurNameField() {
		compose.onNode(hasSetTextAction() and hasText("Description")).requestFocus()
	}

	private fun renameVariant(name: String) {
		typeName(name)
		blurNameField()
		compose.waitForText(SYNC_TITLE)
	}

	private fun clickOutsideDialog() {
		compose.onAllNodes(isRoot())[1].performTouchInput { click(Offset(1f, 1f)) }
		compose.waitForIdle()
	}

	private fun persisted(preference: VariantReferenceSyncPreference): List<Pair<String, VariantReferenceSyncPreference?>> =
		listOf(PROJECT_PATH to preference)

	private fun inDialog(text: String): SemanticsNodeInteraction = compose.onNode(hasText(text) and insideDialog)

	private companion object {
		const val PROJECT_PATH = "/tmp/example.moqproj"
		const val SYNC_TITLE = "Update reference name?"
		const val REMEMBER = "Remember for this project"
		val insideDialog: SemanticsMatcher = hasAnyAncestor(isDialog())
	}
}
