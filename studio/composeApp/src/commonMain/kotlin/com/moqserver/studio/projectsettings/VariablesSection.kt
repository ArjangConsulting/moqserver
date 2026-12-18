package com.moqserver.studio.projectsettings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import com.moqserver.studio.designsystem.StudioDimens
import io.github.maniramezan.kmpcomponents.FormTextField
import io.github.maniramezan.kmpcomponents.SectionCard
import io.github.maniramezan.kmpcomponents.ThemeTextButton

private object VariablesStrings {
	const val TITLE = "Project variables"
	const val DESCRIPTION =
		"A response body or header value that contains exactly {{name}} is served with that variable's value. " +
			"The value here is the default; moqserver can override it when it starts, and an override is never saved " +
			"to the project. There is no escape syntax, and an undeclared name is served as written."
	const val ADD_VARIABLE = "Add variable"
	const val NO_VARIABLES = "No variables."
	const val NAME = "Variable name"
	const val VALUE = "Default value"
	const val DELETE_VARIABLE = "Delete variable"
	const val NAME_BLANK = "Variable name is required"
	const val NAME_INVALID = "Use letters, digits and underscores, and do not start with a digit"
	const val NAME_DUPLICATE = "Another variable already has this name"
}

/**
 * Edits the `variables:` mapping of `project.yml`: one row per variable, sorted by name when the
 * section loads or a row is added, and left in place while a name is typed. A row whose name is blank,
 * invalid or already taken keeps its text and shows the problem, while the manifest keeps the variable
 * and its value under the last usable name.
 */
@Composable
internal fun VariablesSection(variables: Map<String, String>, onUpdate: (Map<String, String>) -> Unit) {
	var rows by remember { mutableStateOf(variableRows(variables)) }
	// The manifest can change underneath the editor, for example when another project is opened.
	LaunchedEffect(variables) {
		if (rows.committedVariables() != variables) rows = variableRows(variables)
	}
	val apply = { updated: List<VariableRow> ->
		rows = updated
		val committed = updated.committedVariables()
		if (committed != variables) onUpdate(committed)
	}
	SectionCard(
		title = VariablesStrings.TITLE,
		description = VariablesStrings.DESCRIPTION,
		action = { ThemeTextButton(text = VariablesStrings.ADD_VARIABLE, onClick = { apply(rows.addingVariable()) }) },
	) {
		if (rows.isEmpty()) {
			Text(
				VariablesStrings.NO_VARIABLES,
				style = MaterialTheme.typography.bodyMedium,
				color = MaterialTheme.colorScheme.onSurfaceVariant,
			)
		}
		rows.forEach { row ->
			key(row.id) {
				VariableRowEditor(
					row = row,
					problem = row.nameProblem(),
					onRename = { apply(rows.renamingVariable(row.id, it)) },
					onValueChange = { apply(rows.settingVariableValue(row.id, it)) },
					onDelete = { apply(rows.removingVariable(row.id)) },
				)
			}
		}
	}
}

@Composable
private fun VariableRowEditor(
	row: VariableRow,
	problem: VariableNameProblem?,
	onRename: (String) -> Unit,
	onValueChange: (String) -> Unit,
	onDelete: () -> Unit,
) {
	Row(
		modifier = Modifier.fillMaxWidth(),
		horizontalArrangement = Arrangement.spacedBy(StudioDimens.m),
		verticalAlignment = Alignment.Top,
	) {
		FormTextField(
			value = row.name,
			onValueChange = onRename,
			label = VariablesStrings.NAME,
			errorText = problem?.message(),
			modifier = Modifier.weight(1f),
		)
		FormTextField(
			value = row.value,
			onValueChange = onValueChange,
			label = VariablesStrings.VALUE,
			modifier = Modifier.weight(1f),
		)
		ThemeTextButton(text = VariablesStrings.DELETE_VARIABLE, onClick = onDelete, destructive = true)
	}
}

private fun VariableNameProblem.message(): String = when (this) {
	VariableNameProblem.BLANK -> VariablesStrings.NAME_BLANK
	VariableNameProblem.INVALID -> VariablesStrings.NAME_INVALID
	VariableNameProblem.DUPLICATE -> VariablesStrings.NAME_DUPLICATE
}
