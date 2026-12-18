package com.moqserver.studio.projectsettings

/**
 * One row of the Variables editor. [id] is the row's identity while its name is edited, so a name
 * that is blank, invalid or taken stays on the row without being written to the manifest.
 */
internal data class VariableRow(val id: Int, val name: String, val value: String)

/** Rows for [variables], sorted by name, numbered from zero. */
internal fun variableRows(variables: Map<String, String>): List<VariableRow> =
	variables.entries.sortedBy { it.key }.mapIndexed { index, (name, value) -> VariableRow(index, name, value) }

/**
 * Why [row] cannot keep its name, or `null`. Rows are kept in the order their names were last edited,
 * so of two rows that share a name the one edited most recently is the duplicate.
 */
internal fun List<VariableRow>.nameProblem(row: VariableRow): VariableNameProblem? =
	when {
		row.name.isBlank() -> VariableNameProblem.BLANK
		!isValidVariableName(row.name) -> VariableNameProblem.INVALID
		first { it.name == row.name }.id != row.id -> VariableNameProblem.DUPLICATE
		else -> null
	}

/** The rows in display order: by name, with equal names in the order they were edited. */
internal fun List<VariableRow>.sortedByName(): List<VariableRow> = sortedBy { it.name }

/** The variables the manifest holds for these rows: every row with a usable name, sorted by name. */
internal fun List<VariableRow>.committedVariables(): Map<String, String> =
	filter { nameProblem(it) == null }.sortedByName().associate { it.name to it.value }

/** The rows with a new row appended, named with the first free `variable_N`. */
internal fun List<VariableRow>.addingVariable(): List<VariableRow> =
	this + VariableRow(id = (maxOfOrNull { it.id } ?: -1) + 1, name = nextVariableName(map { it.name }), value = "")

/** The rows with [id] renamed; the row moves last, so an edited name never displaces a committed one. */
internal fun List<VariableRow>.renamingVariable(id: Int, name: String): List<VariableRow> {
	val row = firstOrNull { it.id == id } ?: return this
	return filterNot { it.id == id } + row.copy(name = name)
}

internal fun List<VariableRow>.settingVariableValue(id: Int, value: String): List<VariableRow> =
	map { if (it.id == id) it.copy(value = value) else it }

internal fun List<VariableRow>.removingVariable(id: Int): List<VariableRow> = filterNot { it.id == id }

/** The first free `variable_N` name. */
internal fun nextVariableName(existingNames: Collection<String>): String =
	generateSequence(1) { it + 1 }.map { "variable_$it" }.first { it !in existingNames }
