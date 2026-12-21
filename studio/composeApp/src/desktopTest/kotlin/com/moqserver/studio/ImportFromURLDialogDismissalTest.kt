package com.moqserver.studio

import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.navigationevent.DirectNavigationEventInput
import androidx.navigationevent.compose.LocalNavigationEventDispatcherOwner
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalTestApi::class)
class ImportFromURLDialogDismissalTest {
	private val validUrl = "https://example.com/openapi.json"

	private fun dismissalsAfterEsc(state: ImportFromURLState): Int {
		var dismissals = 0
		runDesktopComposeUiTest(width = 1200, height = 900) {
			val back = DirectNavigationEventInput()
			setContent {
				val dispatcher = checkNotNull(LocalNavigationEventDispatcherOwner.current).navigationEventDispatcher
				DisposableEffect(dispatcher) {
					dispatcher.addInput(back)
					onDispose { dispatcher.removeInput(back) }
				}
				StudioTheme(themeMode = StudioThemeMode.LIGHT) {
					ImportFromURLDialog(
						state = state,
						onUrlChange = {},
						onAuthTypeChange = {},
						onBearerTokenChange = {},
						onBasicUsernameChange = {},
						onBasicPasswordChange = {},
						onConfirm = {},
						onDismiss = { dismissals++ },
					)
				}
			}
			runOnIdle { back.backCompleted() }
			waitForIdle()
		}
		return dismissals
	}

	@Test
	fun `Esc dismisses the dialog when idle`() {
		assertEquals(1, dismissalsAfterEsc(ImportFromURLState(url = validUrl)))
	}

	@Test
	fun `Esc is ignored while loading`() {
		assertEquals(0, dismissalsAfterEsc(ImportFromURLState(url = validUrl, loading = true)))
	}
}
