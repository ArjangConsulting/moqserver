package com.moqserver.studio.projectsettings

/**
 * One row of the Variables editor. [id] is the row's identity while its name is edited. [committedName]
 * is the name the variable has in the manifest: it follows [name] while that is usable and otherwise
 * stays at the last usable name, so a name that is blank, invalid or taken shows an error without
 * dropping the variable or its value. It is `null` only for a row that has never had a usable name.
 */
internal data class VariableRow(
	val id: Int,
	val name: String,
	val value: String,
	val committedName: String? = name,
)

/** Rows for [variables], sorted by name, numbered from zero. Names already in the manifest stay committed. */
internal fun variableRows(variables: Map<String, String>): List<VariableRow> =
	variables.entries.sortedBy { it.key }.mapIndexed { index, (name, value) -> VariableRow(index, name, value) }

/** Why [row] is not stored under its current name, or `null` when it is. */
internal fun VariableRow.nameProblem(): VariableNameProblem? =
	when {
		name.isBlank() -> VariableNameProblem.BLANK
		!isValidVariableName(name) -> VariableNameProblem.INVALID
		committedName != name -> VariableNameProblem.DUPLICATE
		else -> null
	}

/** The variables the manifest holds for these rows, each under its [VariableRow.committedName], sorted by name. */
internal fun List<VariableRow>.committedVariables(): Map<String, String> =
	mapNotNull { row -> row.committedName?.let { it to row.value } }.sortedBy { it.first }.toMap()

/** The rows plus a new one named with the first free `variable_N`, sorted by name. */
internal fun List<VariableRow>.addingVariable(): List<VariableRow> {
	val taken = flatMap { listOfNotNull(it.name, it.committedName) }
	val added = VariableRow(
		id = (maxOfOrNull { it.id } ?: -1) + 1,
		name = nextVariableName(taken),
		value = "",
		committedName = null,
	)
	return (this + added).settled().sortedBy { it.name }
}

/** The rows with [id] renamed. Rows keep their positions, so a row does not move while its name is typed. */
internal fun List<VariableRow>.renamingVariable(id: Int, name: String): List<VariableRow> =
	map { if (it.id == id) it.copy(name = name) else it }.settled()

internal fun List<VariableRow>.settingVariableValue(id: Int, value: String): List<VariableRow> =
	map { if (it.id == id) it.copy(value = value) else it }

/** The rows without [id]; a name it held becomes free for a row that was waiting on it. */
internal fun List<VariableRow>.removingVariable(id: Int): List<VariableRow> = filterNot { it.id == id }.settled()

/** The first free `variable_N` name. */
internal fun nextVariableName(existingNames: Collection<String>): String =
	generateSequence(1) { it + 1 }.map { "variable_$it" }.first { it !in existingNames }

/**
 * Commits every row whose name is usable and not held by another row, repeating until nothing
 * changes, so a name released by one row can be taken by another that was waiting for it.
 */
private tailrec fun List<VariableRow>.settled(): List<VariableRow> {
	var result = this
	for (row in this) {
		val canCommit = row.committedName != row.name &&
			isValidVariableName(row.name) &&
			result.none { it.id != row.id && it.committedName == row.name }
		if (canCommit) result = result.map { if (it.id == row.id) it.copy(committedName = row.name) else it }
	}
	return if (result == this) this else result.settled()
}
