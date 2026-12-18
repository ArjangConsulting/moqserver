package com.moqserver.studio

import com.moqserver.studio.projectformat.AuthType
import com.moqserver.studio.projectformat.NetworkBehavior
import com.moqserver.studio.projectformat.ProjectAuthConfig
import com.moqserver.studio.projectformat.ProjectDefaults
import com.moqserver.studio.projectformat.ProjectManifest
import com.moqserver.studio.projectsettings.VariableNameProblem
import com.moqserver.studio.projectsettings.VariableRow
import com.moqserver.studio.projectsettings.addingVariable
import com.moqserver.studio.projectsettings.committedVariables
import com.moqserver.studio.projectsettings.isValidVariableName
import com.moqserver.studio.projectsettings.nameProblem
import com.moqserver.studio.projectsettings.nextVariableName
import com.moqserver.studio.projectsettings.removingVariable
import com.moqserver.studio.projectsettings.renamingVariable
import com.moqserver.studio.projectsettings.settingVariableValue
import com.moqserver.studio.projectsettings.variableRows
import com.moqserver.studio.projectsettings.withVariables
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ProjectVariablesModelsTest {
	@Test
	fun `names follow the format pattern and are case sensitive`() {
		listOf("baseURL", "_private", "a1", "A", "__").forEach { assertTrue(isValidVariableName(it), it) }
		val invalid = listOf("", " ", "1abc", "a-b", "a b", "a.b", "name\n", "caf\u00e9", "{{x}}")
		invalid.forEach { assertFalse(isValidVariableName(it), it) }
	}

	@Test
	fun `rows start sorted by name`() {
		val rows = variableRows(mapOf("zeta" to "1", "Alpha" to "2", "beta" to "3"))

		assertEquals(listOf("Alpha", "beta", "zeta"), rows.map { it.name })
		assertEquals(mapOf("Alpha" to "2", "beta" to "3", "zeta" to "1"), rows.committedVariables())
	}

	@Test
	fun `a blank, invalid or taken name is reported and the variable keeps its last usable name and value`() {
		val rows = variableRows(mapOf("host" to "a", "port" to "b", "zone" to "c"))

		val blank = rows.renamingVariable(0, " ")
		assertEquals(VariableNameProblem.BLANK, blank[0].nameProblem())
		assertEquals(mapOf("host" to "a", "port" to "b", "zone" to "c"), blank.committedVariables())

		val invalid = rows.renamingVariable(1, "1st")
		assertEquals(VariableNameProblem.INVALID, invalid[1].nameProblem())
		assertEquals(mapOf("host" to "a", "port" to "b", "zone" to "c"), invalid.committedVariables())

		val taken = rows.renamingVariable(2, "host")
		assertEquals(VariableNameProblem.DUPLICATE, taken[2].nameProblem())
		assertNull(taken[0].nameProblem())
		assertEquals(mapOf("host" to "a", "port" to "b", "zone" to "c"), taken.committedVariables())
	}

	@Test
	fun `editing a name through invalid states and back keeps the value`() {
		var rows = variableRows(mapOf("host" to "api.example.test"))

		rows = rows.renamingVariable(0, "")
		rows = rows.settingVariableValue(0, "changed.example.test")
		rows = rows.renamingVariable(0, "1x")
		rows = rows.renamingVariable(0, "hos")

		assertEquals(mapOf("hos" to "changed.example.test"), rows.committedVariables())
		assertNull(rows[0].nameProblem())
	}

	@Test
	fun `a name that is invalid in the project survives edits to other rows`() {
		var rows = variableRows(mapOf("1bad" to "keep", "good" to "x"))

		assertEquals(VariableNameProblem.INVALID, rows[0].nameProblem())
		rows = rows.settingVariableValue(1, "y").renamingVariable(1, "better")

		assertEquals(mapOf("1bad" to "keep", "better" to "y"), rows.committedVariables())
	}

	@Test
	fun `a row waiting on a taken name takes it once the other row lets go`() {
		var rows = variableRows(mapOf("a" to "1", "b" to "2")).renamingVariable(1, "a")
		assertEquals(VariableNameProblem.DUPLICATE, rows[1].nameProblem())

		rows = rows.renamingVariable(0, "c")

		assertNull(rows[1].nameProblem())
		assertEquals(mapOf("c" to "1", "a" to "2"), rows.committedVariables())
	}

	@Test
	fun `committed variables are sorted by name and keep empty values`() {
		val rows = listOf(VariableRow(0, "zone", "z"), VariableRow(1, "alpha", ""))

		assertEquals(listOf("alpha", "zone"), rows.committedVariables().keys.toList())
		assertEquals("", rows.committedVariables().getValue("alpha"))
	}

	@Test
	fun `adding names the next free variable_N and an empty value`() {
		assertEquals("variable_1", nextVariableName(emptyList()))
		assertEquals("variable_2", nextVariableName(listOf("variable_1")))
		val rows = variableRows(mapOf("variable_1" to "x")).addingVariable()

		assertEquals(VariableRow(1, "variable_2", ""), rows.last())
		assertEquals(mapOf("variable_1" to "x", "variable_2" to ""), rows.committedVariables())
	}

	@Test
	fun `value edits and removal leave the other rows alone`() {
		val rows = variableRows(mapOf("a" to "1", "b" to "2"))

		assertEquals(mapOf("a" to "9", "b" to "2"), rows.settingVariableValue(0, "9").committedVariables())
		assertEquals(mapOf("b" to "2"), rows.removingVariable(0).committedVariables())
	}

	@Test
	fun `the manifest writes no variables key when none are left`() {
		val manifest = ProjectManifest(
			name = "Shop",
			defaults = ProjectDefaults(
				auth = ProjectAuthConfig(type = AuthType.NONE, verify = false),
				network = NetworkBehavior(),
			),
		)

		assertEquals(mapOf("a" to "1"), manifest.withVariables(mapOf("a" to "1")).variables)
		assertNull(manifest.withVariables(mapOf("a" to "1")).withVariables(emptyMap()).variables)
	}
}
