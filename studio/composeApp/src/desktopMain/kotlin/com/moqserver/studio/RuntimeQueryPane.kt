package com.moqserver.studio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import com.moqserver.studio.domain.RuntimeInspectionState
import com.moqserver.studio.domain.RuntimeRequestQueryResult
import io.github.maniramezan.kmpcomponents.ContentRow
import io.github.maniramezan.kmpcomponents.FormTextField
import io.github.maniramezan.kmpcomponents.NoticeCard
import io.github.maniramezan.kmpcomponents.PrimaryButton
import io.github.maniramezan.kmpcomponents.StatusTone

private object QueryStrings {
	const val JSON = "Request query (JSON)"
	const val EXAMPLE = """{"method":"GET","times":1}"""
	const val RUN = "Run request query"
	const val PASSED = "Query passed"
	const val FAILED = "Query failed"
	const val MATCHED = "Matched requests"
	const val NEAR_MISSES = "Near misses"
	const val UNDECIDED = "Undecided requests"
	const val COMPARISONS = "Failed comparisons"
	const val UNATTRIBUTED = "Unattributed requests"
}

@Composable
internal fun RuntimeQueryPane(
	state: RuntimeInspectionState,
	onDraftChange: (String) -> Unit,
	onRun: () -> Unit,
	modifier: Modifier = Modifier,
) {
	LazyColumn(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
		item {
			Column(verticalArrangement = Arrangement.spacedBy(StudioDimens.xs)) {
				FormTextField(
					value = state.requestQuery,
					onValueChange = onDraftChange,
					label = QueryStrings.JSON,
					placeholder = QueryStrings.EXAMPLE,
					singleLine = false,
					enabled = !state.loading,
					modifier = Modifier.fillMaxWidth().heightIn(
						min = StudioDimens.multilineFieldMinHeight,
						max = StudioDimens.multilineFieldMaxHeight,
					),
				)
				PrimaryButton(text = QueryStrings.RUN, enabled = !state.loading && state.requestQuery.isNotBlank(), onClick = onRun)
			}
		}
		state.requestQueryError?.let { message -> item { NoticeCard(message = message, tone = StatusTone.ERROR) } }
		state.requestQueryResult?.let { queryResultItems(it) }
	}
}

private fun LazyListScope.queryResultItems(result: RuntimeRequestQueryResult) {
	item {
		NoticeCard(
			title = if (result.ok) QueryStrings.PASSED else QueryStrings.FAILED,
			message = result.message,
			tone = if (result.ok) StatusTone.SUCCESS else StatusTone.WARNING,
		)
	}
	if (result.failedComparisons.isNotEmpty()) {
		queryHeading(QueryStrings.COMPARISONS)
		items(result.failedComparisons) { comparison ->
			SelectionContainer {
				ContentRow(title = "${comparison.check} ${comparison.key}", supportingText = comparison.reason)
			}
		}
	}
	if (result.undecided.isNotEmpty()) {
		queryHeading(QueryStrings.UNDECIDED)
		items(result.undecided) { RuntimeRequestRow(it.request, note = it.reason) }
	}
	queryHeading("${QueryStrings.MATCHED} (${result.count})")
	items(result.matched) { RuntimeRequestRow(it) }
	if (result.nearMisses.isNotEmpty()) {
		queryHeading(QueryStrings.NEAR_MISSES)
		items(result.nearMisses) { RuntimeRequestRow(it.request, note = it.reason) }
	}
	if (result.unattributed.isNotEmpty()) {
		queryHeading(QueryStrings.UNATTRIBUTED)
		items(result.unattributed) { RuntimeRequestRow(it) }
	}
}

private fun LazyListScope.queryHeading(title: String) {
	item { Text(title, style = MaterialTheme.typography.titleSmall) }
}
