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
import com.moqserver.studio.projectsettings.sortedByName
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
		assertEquals(listOf("Alpha", "beta", "zeta"), rows.sortedByName().map { it.name })
	}

	@Test
	fun `blank, invalid and duplicate names are reported and the first holder keeps a shared name`() {
		val rows = listOf(
			VariableRow(0, "host", "a"),
			VariableRow(1, " ", "b"),
			VariableRow(2, "1st", "c"),
			VariableRow(3, "host", "d"),
		)

		assertNull(rows.nameProblem(rows[0]))
		assertEquals(VariableNameProblem.BLANK, rows.nameProblem(rows[1]))
		assertEquals(VariableNameProblem.INVALID, rows.nameProblem(rows[2]))
		assertEquals(VariableNameProblem.DUPLICATE, rows.nameProblem(rows[3]))
		assertEquals(mapOf("host" to "a"), rows.committedVariables())
	}

	@Test
	fun `renaming onto a taken name flags the edited row and keeps the other variable`() {
		val rows = variableRows(mapOf("a" to "1", "b" to "2")).renamingVariable(id = 0, name = "b")

		assertEquals(mapOf("b" to "2"), rows.committedVariables())
		val edited = rows.first { it.id == 0 }
		assertEquals(VariableNameProblem.DUPLICATE, rows.nameProblem(edited))
		assertNull(rows.nameProblem(rows.first { it.id == 1 }))

		val fixed = rows.renamingVariable(id = 0, name = "c")
		assertEquals(mapOf("b" to "2", "c" to "1"), fixed.committedVariables())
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
