package com.moqserver.studio

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.Density
import com.moqserver.studio.export.ExportLanguage
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalTestApi::class)
class ExportReferencesScreenTest {
	@Test
	fun exportAndCancelAreReachableInShortWindow() {
		runDesktopComposeUiTest(800, 260) {
			assertActionsReachable(fontScale = 1f)
		}
	}

	@Test
	fun exportAndCancelAreReachableAtDoubleFontScale() {
		runDesktopComposeUiTest(800, 400) {
			assertActionsReachable(fontScale = 2f)
		}
	}

	@Test
	fun exportAndCancelAreReachableInShortWindowAtDoubleFontScale() {
		runDesktopComposeUiTest(800, 260) {
			assertActionsReachable(fontScale = 2f)
		}
	}
}

@OptIn(ExperimentalTestApi::class)
private fun ComposeUiTest.assertActionsReachable(fontScale: Float) {
	var exports = 0
	var cancels = 0
	val state = ExportReferencesState(
		selectedLanguages = setOf(ExportLanguage.entries.first()),
		destinationFolder = "/tmp/export",
	)
	setContent {
		val density = LocalDensity.current
		CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = fontScale)) {
			StudioTheme(themeMode = StudioThemeMode.LIGHT) {
				ExportReferencesScreen(
					state = state,
					onStateChange = {},
					onChooseFolder = {},
					onExport = { exports++ },
					onCancel = { cancels++ },
				)
			}
		}
	}
	onNodeWithText("Export").performScrollTo().assertIsDisplayed().performClick()
	onNodeWithText("Cancel").performScrollTo().assertIsDisplayed().performClick()
	assertEquals(1, exports)
	assertEquals(1, cancels)
}
