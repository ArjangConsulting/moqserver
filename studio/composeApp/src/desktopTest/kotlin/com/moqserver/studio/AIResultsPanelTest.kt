package com.moqserver.studio

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import com.moqserver.studio.domain.AIAction
import com.moqserver.studio.domain.AIActionState
import com.moqserver.studio.domain.AnalyzeSpecResult
import com.moqserver.studio.domain.CompanionResponse
import com.moqserver.studio.domain.FindingSeverity
import com.moqserver.studio.domain.ProviderUsage
import com.moqserver.studio.domain.SpecFinding
import kotlin.test.Test
import kotlin.test.assertEquals

private const val ERROR_MESSAGE = "The companion could not finish the request."
private const val FINDING_COUNT = 20

@OptIn(ExperimentalTestApi::class)
class AIResultsPanelTest {
	@Test
	fun loadingShowsOnlyTheWorkingIndicator() {
		runDesktopComposeUiTest(800, 600) {
			showPanel(AIActionState(loading = true, action = AIAction.ANALYZE_SPEC), fontScale = 1f)
			onNodeWithText("Working...").assertIsDisplayed()
			onNodeWithText("Error").assertDoesNotExist()
			onNodeWithText(ERROR_MESSAGE).assertDoesNotExist()
		}
	}

	@Test
	fun errorShowsOnlyTheError() {
		runDesktopComposeUiTest(800, 600) {
			showPanel(AIActionState(action = AIAction.ANALYZE_SPEC, error = ERROR_MESSAGE), fontScale = 1f)
			onNodeWithText("Error").assertIsDisplayed()
			onNodeWithText(ERROR_MESSAGE).assertIsDisplayed()
			onNodeWithText("Working...").assertDoesNotExist()
		}
	}

	@Test
	fun closeIsReachableAtSingleFontScale() {
		runDesktopComposeUiTest(800, 300) {
			assertCloseReachable(fontScale = 1f)
		}
	}

	@Test
	fun closeIsReachableAtDoubleFontScale() {
		runDesktopComposeUiTest(800, 300) {
			assertCloseReachable(fontScale = 2f)
		}
	}

	@Test
	fun closeIsReachableAfterScrollingThroughLongFindingsAtDoubleFontScale() {
		runDesktopComposeUiTest(800, 300) {
			var dismissals = 0
			showPanel(longFindingsState(), fontScale = 2f, onDismiss = { dismissals++ })
			onNodeWithText("Finding number $FINDING_COUNT").performScrollTo().assertIsDisplayed()

			onNodeWithText("Close").assertIsNotDisplayed()
			onNodeWithText("Close").performScrollTo().assertIsDisplayed().performClick()

			assertEquals(1, dismissals)
		}
	}
}

private fun longFindingsState() = AIActionState(
	action = AIAction.ANALYZE_SPEC,
	analyzeResult = CompanionResponse(
		requestId = "request-1",
		provider = ProviderUsage(id = "example-provider", model = "example-model"),
		result = AnalyzeSpecResult(
			findings = (1..FINDING_COUNT).map {
				SpecFinding(severity = FindingSeverity.WARNING, category = "schema", message = "Finding number $it")
			},
		),
	),
)

@OptIn(ExperimentalTestApi::class)
private fun ComposeUiTest.assertCloseReachable(fontScale: Float) {
	var dismissals = 0
	showPanel(
		AIActionState(action = AIAction.ANALYZE_SPEC, error = ERROR_MESSAGE),
		fontScale = fontScale,
		onDismiss = { dismissals++ },
	)
	onNodeWithText("Close").performScrollTo().assertIsDisplayed().performClick()
	assertEquals(1, dismissals)
}

private fun ComposeUiTest.showPanel(state: AIActionState, fontScale: Float, onDismiss: () -> Unit = {}) {
	setContent {
		val density = LocalDensity.current
		CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = fontScale)) {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) {
				AIResultsPanel(
					aiAction = state,
					onDismiss = onDismiss,
					onAcceptVariant = {},
					onNavigateToEndpoint = {},
				)
			}
		}
	}
}
