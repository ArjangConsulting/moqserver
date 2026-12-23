package com.moqserver.studio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.rememberWindowState
import com.moqserver.studio.domain.RuntimeHeader
import com.moqserver.studio.domain.RuntimeInspectionState
import com.moqserver.studio.domain.RuntimeQueryParameter
import com.moqserver.studio.domain.RuntimeRequest
import com.moqserver.studio.domain.RuntimeServerInfo
import com.moqserver.studio.domain.RuntimeServerSettings
import io.github.maniramezan.kmpcomponents.ContentRow
import io.github.maniramezan.kmpcomponents.EmptyState
import io.github.maniramezan.kmpcomponents.FlowLayout
import io.github.maniramezan.kmpcomponents.FormTextField
import io.github.maniramezan.kmpcomponents.InlineProgressIndicator
import io.github.maniramezan.kmpcomponents.NoticeCard
import io.github.maniramezan.kmpcomponents.PrimaryButton
import io.github.maniramezan.kmpcomponents.SecondaryButton
import io.github.maniramezan.kmpcomponents.SecretTextField
import io.github.maniramezan.kmpcomponents.StatusTone
import io.github.maniramezan.kmpcomponents.ThemeTabRow

private object RuntimeStrings {
	const val TITLE = "Runtime Inspector"
	const val URL = "Server URL"
	const val TOKEN = "Admin bearer token (optional)"
	const val REFRESH = "Refresh"
	const val RESET = "Reset overrides and counters"
	const val NEW_SESSION = "New isolated session"
	const val RELEASE = "Release session"
	const val SESSION = "Send X-Mock-Session with this ID from your test app: "
	const val GLOBAL = "Global server state"
	const val NAME = "Scenario name"
	const val OVERRIDES = "Endpoint variants (JSON: method and template path → variant)"
	const val SAVE = "Save scenario"
	const val ACTIVATE = "Activate "
	const val EDIT = "Edit"
	const val DELETE = "Delete"
	const val CLEAR = "Clear history"
	const val LOADING = "Contacting server..."
	const val HISTORY = "History and scenarios"
	const val REQUEST_QUERY = "Request query"
	const val SHOW = "Show"
	const val HIDE = "Hide"
	const val RETRY = "Retry"
	const val EMPTY = "No requests recorded. Make a request to the server, then refresh."
	const val SERVER = "Server "
	const val UNRELEASED = "unreleased build"
	const val NO_VERSION = "Server predates /_admin/version; newer runtime features may be missing."
	const val CAPABILITIES = " · capabilities: "
	const val NONE = "none"
	const val SETTINGS = "Settings: "
	const val SESSION_REQUIRED = "session required"
	const val SESSION_OPTIONAL = "session optional"
	const val CAPTURES = " · captures: "
	const val CAPTURE_HEADERS = "headers"
	const val CAPTURE_QUERY = "query"
	const val CAPTURE_BODIES = "bodies up to "
	const val BODY_LIMIT = " · request body limit: "
	const val BYTES = " bytes"
	const val REJECTED = "Rejected "
	const val UNMATCHED = "Unmatched: no endpoint serves this path"
	const val HEADERS = "Headers: "
	const val QUERY = "Query: "
	const val CLAIMS = "Claims: "
	const val REDACTED = "redacted"
	const val FINGERPRINT = "fingerprint "
	const val COOKIES = "cookies "
}

private const val HISTORY_TAB = 0
private const val QUERY_TAB = 1

/** The server's release and capabilities, then its launch settings when it reports them. */
internal fun serverSummary(info: RuntimeServerInfo): String {
	if (!info.available) return RuntimeStrings.NO_VERSION
	val release = info.version?.let { version -> info.commit?.let { "$version (${it.take(12)})" } ?: version }
		?: RuntimeStrings.UNRELEASED
	val capabilities = info.capabilities.ifEmpty { listOf(RuntimeStrings.NONE) }.joinToString(", ")
	val server = RuntimeStrings.SERVER + release + RuntimeStrings.CAPABILITIES + capabilities
	return listOfNotNull(server, info.settings?.let(::settingsSummary)).joinToString("\n")
}

/** One line describing how the server was started. */
private fun settingsSummary(settings: RuntimeServerSettings): String {
	val session = if (settings.requireSession) RuntimeStrings.SESSION_REQUIRED else RuntimeStrings.SESSION_OPTIONAL
	val captures = listOfNotNull(
		RuntimeStrings.CAPTURE_HEADERS.takeIf { settings.captureRequestHeaders },
		RuntimeStrings.CAPTURE_QUERY.takeIf { settings.captureRequestQuery },
		(RuntimeStrings.CAPTURE_BODIES + settings.captureRequestBodies + RuntimeStrings.BYTES)
			.takeIf { settings.captureRequestBodies > 0 },
	).ifEmpty { listOf(RuntimeStrings.NONE) }.joinToString(", ")
	return RuntimeStrings.SETTINGS + session + RuntimeStrings.CAPTURES + captures +
		RuntimeStrings.BODY_LIMIT + settings.maxBodySize + RuntimeStrings.BYTES
}

/** The supporting lines under a request: why it was answered or refused, then headers and claims. */
internal fun requestSummary(request: RuntimeRequest): String {
	val rejection = request.rejection
	val outcome = when {
		rejection != null -> "${RuntimeStrings.REJECTED}(${rejection.kind} ${rejection.code}): ${rejection.message}"
		request.isUnmatched -> RuntimeStrings.UNMATCHED
		else -> "${request.reason} · call ${request.callNumber ?: "—"} · ${request.variant ?: "—"}"
	}
	val lines = mutableListOf(outcome)
	if (request.headers.isNotEmpty()) {
		lines += RuntimeStrings.HEADERS + request.headers.joinToString(", ", transform = ::headerSummary)
	}
	if (request.query.isNotEmpty()) {
		lines += RuntimeStrings.QUERY + request.query.joinToString("&", transform = ::queryParameterSummary)
	}
	if (request.claims.isNotEmpty()) {
		lines += RuntimeStrings.CLAIMS + request.claims.entries.joinToString(", ") { "${it.key}=${it.value}" }
	}
	return lines.joinToString("\n")
}

private fun headerSummary(header: RuntimeHeader): String {
	if (!header.redacted) return "${header.name}=${header.value.orEmpty()}"
	val details = buildList {
		header.scheme?.let(::add)
		header.fingerprint?.let { add(RuntimeStrings.FINGERPRINT + it) }
		if (header.cookieNames.isNotEmpty()) add(RuntimeStrings.COOKIES + header.cookieNames.joinToString("/"))
	}.ifEmpty { listOf(RuntimeStrings.REDACTED) }
	return "${header.name} (${details.joinToString(", ")})"
}

private fun queryParameterSummary(parameter: RuntimeQueryParameter): String =
	if (parameter.redacted) {
		"${parameter.name} (${parameter.fingerprint?.let { RuntimeStrings.FINGERPRINT + it } ?: RuntimeStrings.REDACTED})"
	} else {
		"${parameter.name}=${parameter.value.orEmpty()}"
	}

@Composable
internal fun RuntimeInspectionWindow(
	state: RuntimeInspectionState,
	onUpdate: (RuntimeInspectionState) -> Unit,
	onAction: (RuntimeAction, String?) -> Unit,
	onClose: () -> Unit,
	themeMode: StudioThemeMode = StudioThemeMode.SYSTEM,
) {
	Window(
		onCloseRequest = onClose,
		title = RuntimeStrings.TITLE,
		state = rememberWindowState(
		width = StudioDimens.runtimeInspectorWindowWidth,
		height = StudioDimens.runtimeInspectorWindowHeight,
	),
	) {
		StudioTheme(themeMode = themeMode) {
			var selectedTab by rememberSaveable { mutableIntStateOf(HISTORY_TAB) }
			val viewingQuery = selectedTab == QUERY_TAB
			Column(
				Modifier.fillMaxSize().padding(StudioDimens.xl),
				verticalArrangement = Arrangement.spacedBy(StudioDimens.xs),
			) {
				ConnectionFields(state, onUpdate)
				FlowLayout {
					ActionButton(RuntimeStrings.REFRESH, RuntimeAction.REFRESH, state, onAction)
					ActionButton(RuntimeStrings.RESET, RuntimeAction.RESET, state, onAction)
					if (state.sessionId.isBlank()) {
						ActionButton(RuntimeStrings.NEW_SESSION, RuntimeAction.CREATE_SESSION, state, onAction)
					} else {
						ActionButton(RuntimeStrings.RELEASE, RuntimeAction.RELEASE_SESSION, state, onAction)
					}
				}
				SelectionContainer {
					Text(if (state.sessionId.isBlank()) RuntimeStrings.GLOBAL else RuntimeStrings.SESSION + state.sessionId)
				}
				state.serverInfo?.let { Text(serverSummary(it), style = MaterialTheme.typography.bodySmall) }
				if (state.loading) InlineProgressIndicator(label = RuntimeStrings.LOADING)
				state.error?.let {
					NoticeCard(
						message = it,
						tone = StatusTone.ERROR,
						actionLabel = RuntimeStrings.RETRY,
						onAction = { onAction(RuntimeAction.REFRESH, null) },
					)
				}
				ThemeTabRow(listOf(RuntimeStrings.HISTORY, RuntimeStrings.REQUEST_QUERY), selectedTab, { selectedTab = it })
				if (viewingQuery) {
					RuntimeQueryPane(
						state = state,
						onDraftChange = { onUpdate(state.copy(requestQuery = it, requestQueryResult = null, requestQueryError = null)) },
						onRun = { onAction(RuntimeAction.QUERY_REQUESTS, null) },
						modifier = Modifier.weight(1f),
					)
				} else {
					RuntimeHistoryPane(state, onUpdate, onAction, Modifier.weight(1f)) { path ->
						onUpdate(state.copy(requestQuery = bodyPathQuery(path), requestQueryResult = null, requestQueryError = null))
						selectedTab = QUERY_TAB
					}
				}
			}
		}
	}
}

@Composable
private fun RuntimeHistoryPane(
	state: RuntimeInspectionState,
	onUpdate: (RuntimeInspectionState) -> Unit,
	onAction: (RuntimeAction, String?) -> Unit,
	modifier: Modifier,
	onUsePath: (String) -> Unit,
) {
	LazyColumn(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
		item {
			Column(verticalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
				ScenarioFields(state, onUpdate, onAction)
				ActionButton(RuntimeStrings.CLEAR, RuntimeAction.CLEAR_HISTORY, state, onAction)
			}
		}
		items(state.scenarios, key = { "scenario-${it.name}" }) { scenario ->
			Row(horizontalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
				SecondaryButton(
					text = RuntimeStrings.ACTIVATE + scenario.name,
					enabled = !state.loading,
					onClick = { onAction(RuntimeAction.ACTIVATE_SCENARIO, scenario.name) },
				)
				SecondaryButton(
					text = RuntimeStrings.EDIT,
					enabled = !state.loading,
					onClick = { onUpdate(state.copy(scenarioName = scenario.name, scenarioOverrides = scenario.overridesJson)) },
				)
				SecondaryButton(
					text = RuntimeStrings.DELETE,
					enabled = !state.loading,
					onClick = { onAction(RuntimeAction.DELETE_SCENARIO, scenario.name) },
				)
			}
		}
		if (state.requests.isEmpty()) item { EmptyState(title = RuntimeStrings.EMPTY) }
		items(state.requests, key = { it.id }) { request ->
			RuntimeRequestRow(request, onUsePath = onUsePath.takeIf { !state.loading && state.requestQuery.isBlank() })
		}
	}
}

@Composable
internal fun RuntimeRequestRow(request: RuntimeRequest, note: String? = null, onUsePath: ((String) -> Unit)? = null) {
	Column(verticalArrangement = Arrangement.spacedBy(StudioDimens.xxs)) {
		ContentRow(
			title = "${request.status} ${request.method} ${request.path}",
			supportingText = listOfNotNull(note, requestSummary(request)).joinToString("\n"),
		)
		request.body?.let { RequestBodySection(it, onUsePath) }
	}
}

@Composable
private fun ConnectionFields(state: RuntimeInspectionState, onUpdate: (RuntimeInspectionState) -> Unit) {
	Row(horizontalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
		FormTextField(
			label = RuntimeStrings.URL,
			enabled = !state.loading,
			singleLine = true,
			modifier = Modifier.weight(1f),
			value = state.serverUrl,
			onValueChange = {
				onUpdate(
					state.copy(
						serverUrl = it,
						sessionId = "",
						requests = emptyList(),
						scenarios = emptyList(),
						serverInfo = null,
						requestQuery = "",
						requestQueryResult = null,
						requestQueryError = null,
						error = null,
					),
				)
			},
		)
		SecretTextField(
			value = state.bearerToken,
			onValueChange = {
				onUpdate(state.copy(bearerToken = it, requestQueryResult = null, requestQueryError = null, error = null))
			},
			label = RuntimeStrings.TOKEN,
			enabled = !state.loading,
			showLabel = RuntimeStrings.SHOW,
			hideLabel = RuntimeStrings.HIDE,
			modifier = Modifier.weight(1f),
		)
	}
}

@Composable
private fun ScenarioFields(
	state: RuntimeInspectionState,
	onUpdate: (RuntimeInspectionState) -> Unit,
	onAction: (RuntimeAction, String?) -> Unit,
) {
	FormTextField(
		label = RuntimeStrings.NAME,
		enabled = !state.loading,
		singleLine = true,
		value = state.scenarioName,
		onValueChange = { onUpdate(state.copy(scenarioName = it)) },
	)
	FormTextField(
		label = RuntimeStrings.OVERRIDES,
		enabled = !state.loading,
		modifier = Modifier.fillMaxWidth().heightIn(
			min = StudioDimens.multilineFieldMinHeight,
			max = StudioDimens.multilineFieldMaxHeight,
		),
		value = state.scenarioOverrides,
		onValueChange = { onUpdate(state.copy(scenarioOverrides = it)) },
		singleLine = false,
	)
	ActionButton(RuntimeStrings.SAVE, RuntimeAction.SAVE_SCENARIO, state, onAction)
}

@Composable
private fun ActionButton(
	label: String,
	action: RuntimeAction,
	state: RuntimeInspectionState,
	onAction: (RuntimeAction, String?) -> Unit,
) {
	PrimaryButton(
		text = label,
		enabled = !state.loading,
		onClick = { onAction(action, null) },
	)
}
