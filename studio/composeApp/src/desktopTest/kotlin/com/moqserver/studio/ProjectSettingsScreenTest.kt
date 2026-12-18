package com.moqserver.studio

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.moqserver.studio.projectformat.AuthType
import com.moqserver.studio.projectformat.EndpointDocument
import com.moqserver.studio.projectformat.GlobalRules
import com.moqserver.studio.projectformat.MatchType
import com.moqserver.studio.projectformat.NetworkBehavior
import com.moqserver.studio.projectformat.ProjectAuthConfig
import com.moqserver.studio.projectformat.ProjectDefaults
import com.moqserver.studio.projectformat.ProjectManifest
import com.moqserver.studio.projectformat.ProjectRedaction
import com.moqserver.studio.projectformat.ProjectScenario
import com.moqserver.studio.projectformat.ProjectVariant
import com.moqserver.studio.projectformat.RedactionNames
import com.moqserver.studio.projectformat.RuleMatcher
import com.moqserver.studio.projectformat.YamlValue
import com.moqserver.studio.projectsettings.ADDONS_MUST_BE_OBJECT
import com.moqserver.studio.projectsettings.ProjectSettingsScreen
import io.github.maniramezan.testcommons.compose.ThemedComposeRule
import io.github.maniramezan.testcommons.compose.captureToPng
import io.github.maniramezan.testcommons.compose.replaceTextVerified
import org.junit.Rule
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

class ProjectSettingsScreenTest {
	@get:Rule
	val compose = ThemedComposeRule(theme = { content ->
		StudioTheme(themeMode = StudioThemeMode.LIGHT) { Surface(Modifier.fillMaxSize(), content = content) }
	})

	private val endpoints = listOf(
		EndpointDocument(
			id = "get-profile",
			alias = "Profile",
			method = "GET",
			path = "/profile",
			variants = listOf(
				ProjectVariant(name = "ok", status = 200, isDefault = true),
				ProjectVariant(name = "unauthorized", status = 401),
			),
		),
		EndpointDocument(
			id = "get-orders",
			alias = "Orders",
			method = "GET",
			path = "/orders",
			variants = listOf(ProjectVariant(name = "ok", status = 200)),
		),
	)

	private var manifest by mutableStateOf(
		ProjectManifest(
			name = "Shop",
			defaults = ProjectDefaults(
				auth = ProjectAuthConfig(type = AuthType.NONE, verify = false),
				network = NetworkBehavior(),
			),
		),
	)

	private fun show() {
		compose.setContent {
			ProjectSettingsScreen(manifest = manifest, endpoints = endpoints, onUpdateManifest = { manifest = it })
		}
	}

	@Test
	fun `scenarios are created, renamed, extended and guarded against duplicate names`() {
		show()
		compose.onNodeWithText("Add scenario").performScrollTo().performClick()
		compose.runOnIdle {
			assertEquals(mapOf("scenario-1" to ProjectScenario(variants = mapOf("get-profile" to "ok"))), manifest.scenarios)
		}
		field("Scenario name").performScrollTo().replaceTextVerified("logged-out")
		compose.onNodeWithText("Add endpoint").performScrollTo().performClick()
		compose.runOnIdle {
			assertEquals(
				mapOf("logged-out" to ProjectScenario(variants = mapOf("get-profile" to "ok", "get-orders" to "ok"))),
				manifest.scenarios,
			)
		}

		compose.onNodeWithText("Add scenario").performScrollTo().performClick()
		val secondName = compose.onAllNodes(hasSetTextAction() and hasText("Scenario name"))[1]
		secondName.performScrollTo().replaceTextVerified("logged-out")
		compose.onNodeWithText("Another scenario already has this name").assertExists()
		compose.runOnIdle { assertEquals(listOf("logged-out", "scenario-1"), manifest.scenarios?.keys?.toList()) }
		captureEvidence("project-settings-scenarios")
	}

	@Test
	fun `variables are added, edited, sorted by name, guarded against bad names and deleted`() {
		show()
		compose.onNodeWithText("Add variable").performScrollTo().performClick()
		compose.runOnIdle { assertEquals(mapOf("variable_1" to ""), manifest.variables) }
		field("Variable name").performScrollTo().replaceTextVerified("host")
		field("Default value").performScrollTo().replaceTextVerified("api.example.test")
		compose.onNodeWithText("Add variable").performScrollTo().performClick()
		val names = { compose.onAllNodes(hasSetTextAction() and hasText("Variable name")) }
		names()[1].performScrollTo().replaceTextVerified("zone")
		compose.runOnIdle { assertEquals(listOf("host", "zone"), manifest.variables?.keys?.toList()) }

		// A row stays where it is while its name is typed, even when the new name sorts elsewhere.
		names()[1].performScrollTo().replaceTextVerified("ExampleApp")
		names()[0].assertTextContains("host")
		compose.runOnIdle { assertEquals(listOf("ExampleApp", "host"), manifest.variables?.keys?.toList()) }

		val declared = mapOf("ExampleApp" to "", "host" to "api.example.test")
		names()[0].performScrollTo().replaceTextVerified("ExampleApp")
		compose.onNodeWithText("Another variable already has this name").assertExists()
		compose.runOnIdle { assertEquals(declared, manifest.variables) }

		names()[0].performScrollTo().replaceTextVerified("1bad")
		compose.onNodeWithText("Use letters, digits and underscores, and do not start with a digit").assertExists()
		compose.runOnIdle { assertEquals(declared, manifest.variables) }
		names()[0].performScrollTo().replaceTextVerified("")
		compose.onNodeWithText("Variable name is required").assertExists()
		compose.runOnIdle { assertEquals(declared, manifest.variables) }
		captureEvidence("project-settings-variables")

		names()[0].performScrollTo().replaceTextVerified("alpha")
		compose.runOnIdle { assertEquals(mapOf("ExampleApp" to "", "alpha" to "api.example.test"), manifest.variables) }

		compose.onAllNodesWithText("Delete variable")[0].performScrollTo().performClick()
		compose.onAllNodesWithText("Delete variable")[0].performScrollTo().performClick()
		compose.runOnIdle { assertEquals(null, manifest.variables) }
		compose.onNodeWithText("No variables.").assertExists()
	}

	@Test
	fun `variables already in the project are listed in name order`() {
		manifest = manifest.copy(variables = mapOf("zone" to "z", "alpha" to "a"))
		show()
		compose.onAllNodes(hasSetTextAction() and hasText("Variable name"))[0].assertTextContains("alpha")
		compose.onAllNodes(hasSetTextAction() and hasText("Default value"))[1].assertTextContains("z")
	}

	@Test
	fun `a variable name that is invalid in the project is flagged and kept through other edits`() {
		manifest = manifest.copy(variables = mapOf("1bad" to "keep", "good" to "x"))
		show()
		compose.onNodeWithText("Use letters, digits and underscores, and do not start with a digit").assertExists()
		compose.onAllNodes(hasSetTextAction() and hasText("Default value"))[1].performScrollTo().replaceTextVerified("y")
		compose.runOnIdle { assertEquals(mapOf("1bad" to "keep", "good" to "y"), manifest.variables) }
		compose.onAllNodes(hasSetTextAction() and hasText("Variable name"))[1].performScrollTo().replaceTextVerified("better")
		compose.runOnIdle { assertEquals(mapOf("1bad" to "keep", "better" to "y"), manifest.variables) }
	}

	@Test
	fun `credential names are written to redact and cleared when emptied`() {
		show()
		field("Also hide these headers").performScrollTo().replaceTextVerified("X-Session-Ref, x-session-ref")
		field("Keep these built-in query parameters visible").performScrollTo().replaceTextVerified("token")
		compose.runOnIdle {
			assertEquals(
				ProjectRedaction(headers = listOf("X-Session-Ref"), except = RedactionNames(queryParameters = listOf("token"))),
				manifest.redact,
			)
		}
		field("Also hide these headers").performScrollTo().replaceTextVerified("")
		field("Keep these built-in query parameters visible").performScrollTo().replaceTextVerified("")
		compose.runOnIdle { assertEquals(null, manifest.redact) }
	}

	@Test
	fun `add-ons are edited as JSON and invalid text leaves the manifest unchanged`() {
		show()
		val addonsJson = """{"jwt-claims": {"verify_signature": false}}"""
		field("Enabled add-ons (JSON)").performScrollTo().replaceTextVerified(addonsJson)
		val enabled = mapOf("jwt-claims" to YamlValue.Obj(mapOf("verify_signature" to YamlValue.Bool(false))))
		compose.runOnIdle { assertEquals(enabled, manifest.addons) }

		field("Enabled add-ons (JSON)").performScrollTo().replaceTextVerified("""["jwt-claims"]""")
		compose.onNodeWithText(ADDONS_MUST_BE_OBJECT).assertExists()
		compose.runOnIdle { assertEquals(enabled, manifest.addons) }

		field("Enabled add-ons (JSON)").performScrollTo().replaceTextVerified("{}")
		compose.runOnIdle { assertEquals(null, manifest.addons) }
	}

	@Test
	fun `project-wide header and cookie rules are written to global_rules`() {
		show()
		compose.onNode(hasText("Require at least one cookie") and isToggleable()).performScrollTo().performClick()
		compose.onAllNodesWithText("Add")[0].performScrollTo().performClick()
		field("Header Name").performScrollTo().replaceTextVerified("X-App")
		compose.runOnIdle {
			assertEquals(
				GlobalRules(
					requiredHeaders = listOf(RuleMatcher(name = "X-App", required = true, matchType = MatchType.REQUIRE)),
					verifyCookies = true,
				),
				manifest.globalRules,
			)
		}
		compose.onNodeWithText("Clear").performScrollTo().performClick()
		compose.onNode(hasText("Require at least one cookie") and isToggleable()).performScrollTo().performClick()
		compose.runOnIdle { assertEquals(null, manifest.globalRules) }
	}

	@Test
	fun `defaults edit delay and credential checking once an auth type is chosen`() {
		show()
		field("Delay (ms)").performScrollTo().replaceTextVerified("40")
		compose.onNode(hasText("Check credentials") and isToggleable()).performScrollTo().assertIsNotEnabled()
		compose.onNodeWithText("None").performScrollTo().performClick()
		compose.onNodeWithText("Bearer Token").performClick()
		compose.onNode(hasText("Check credentials") and isToggleable()).performScrollTo().performClick()
		compose.runOnIdle {
			assertEquals(40, manifest.defaults.delayMs)
			assertEquals(ProjectAuthConfig(type = AuthType.BEARER, verify = true), manifest.defaults.auth)
		}
		captureEvidence("project-settings-defaults")
	}

	private fun field(label: String) = compose.onNode(hasSetTextAction() and hasText(label))

	private fun captureEvidence(name: String) {
		val destination = File("build/reports/ui-integration/$name.png")
		destination.parentFile.mkdirs()
		destination.writeBytes(compose.onAllNodes(isRoot())[0].captureToPng())
	}
}
