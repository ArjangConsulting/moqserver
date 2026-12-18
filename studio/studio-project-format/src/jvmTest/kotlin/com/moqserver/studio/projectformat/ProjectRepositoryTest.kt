package com.moqserver.studio.projectformat

import com.moqserver.studio.projectformat.format.FormatBinaryLocator
import com.moqserver.studio.projectformat.format.FormatClient
import com.moqserver.studio.projectformat.format.FormatProcess
import com.moqserver.studio.projectformat.format.FormatServiceException
import com.moqserver.studio.projectformat.format.RemoteProjectValidator
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.util.Base64
import java.util.UUID
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * `ProjectRepository` is now a thin client over `moq-format` — the format's own load/write
 * correctness (YAML encoding edge cases, header quoting, multiline bodies, GraphQL, cookies,
 * request-match rules, endpoint-id safety, ...) lives in and is tested by the Swift core
 * (`ProjectWriterTests`/`ProjectLoaderTests`/`WriteProjectTests`). Re-asserting all of that here
 * through IPC would test Swift a second time, more slowly, from a different client — this file's
 * job is narrower: does the Kotlin client correctly drive the real process through the
 * load/save/readFixture calls Studio actually makes.
 *
 * Requires a built moq-format binary (`MOQSERVER_FORMAT_BINARY`, or on PATH); skips gracefully
 * when none is found, matching `FormatClientIntegrationTest`.
 */
class ProjectRepositoryTest {
    private val sampleProjectPath = findSampleProject()
    private var process: FormatProcess? = null
    private var repo: ProjectRepository? = null

    private fun findSampleProject(): String {
        var current: File? = File(System.getProperty("user.dir")).canonicalFile
        while (current != null) {
            val sample = File(current, "server/Tests/MoqFormatTests/Fixtures/sample-app.moqproj")
            if (sample.isDirectory) {
                return sample.canonicalPath
            }
            current = current.parentFile
        }
        error("Cannot find sample-app.moqproj from ${System.getProperty("user.dir")}")
    }

    @BeforeTest
    fun setUp() {
        val binaryPath = try {
            FormatBinaryLocator.locate()
        } catch (e: FormatBinaryLocator.NotFoundException) {
            println("Skipping: ${e.message}")
            return
        }
        val proc = FormatProcess(locateBinary = { binaryPath }).apply { start() }
        process = proc
        repo = ProjectRepository(FormatClient(proc))
    }

    @AfterTest
    fun tearDown() {
        process?.stop()
    }

    private fun test(block: suspend (ProjectRepository) -> Unit) {
        val repo = repo ?: return
        runBlocking { withTimeout(15_000) { block(repo) } }
    }

    private fun tempProjectPath(label: String) =
        (System.getProperty("java.io.tmpdir") as String) + "/moqproj-$label-${UUID.randomUUID()}"

    @Test
    fun `restart restores a session without losing local edits`() = test { repo ->
        val path = tempProjectPath("restart")
        try {
            val project = MoqProject(manifest("Restart"), listOf(endpoint("get-a", "/a")), path)
            repo.save(project, path)
            process?.restart()
            repo.save(project.copy(manifest = manifest("Edited")), path)
            assertEquals("Edited", repo.load(path).manifest.name)
        } finally {
            File(path).deleteRecursively()
        }
    }

    @Test
    fun `restart refuses to adopt an external edit as the save baseline`() = test { repo ->
        val path = tempProjectPath("restart-conflict")
        try {
            val project = MoqProject(manifest("Restart"), listOf(endpoint("get-a", "/a")), path)
            repo.save(project, path)
            File(path, "project.yml").appendText("\n# external edit\n")
            process?.restart()
            val error = assertFailsWith<FormatServiceException> { repo.save(project, path) }
            assertEquals("E_PROJECT_CHANGED", error.code)
            assertTrue(File(path, "project.yml").readText().contains("# external edit"))
            val savedCopy = "$path-copy"
            try {
                repo.save(project.copy(manifest = manifest("Local edits")), savedCopy)
                assertEquals("Local edits", repo.load(savedCopy).manifest.name)
                assertTrue(File(path, "project.yml").readText().contains("# external edit"))
            } finally {
                File(savedCopy).deleteRecursively()
            }
            // Explicit reload adopts the new baseline and makes saving possible again.
            val reloaded = repo.load(path)
            repo.save(reloaded, path)
        } finally {
            File(path).deleteRecursively()
        }
    }

    // MARK: - Load

    @Test
    fun `load returns the sample project's full document`() = test { repo ->
        val project = repo.load(sampleProjectPath)

        assertEquals("1", project.manifest.version)
        assertEquals("Sample App API Mock", project.manifest.name)
        assertEquals(3, project.endpoints.size)

        val listUsers = project.endpoints.single { it.id == "list-users" }
        assertEquals("List Users", listUsers.alias)
        assertEquals("GET", listUsers.method)
        assertEquals(AuthType.BEARER, listUsers.auth?.type)
        assertEquals(4, listUsers.variants.size)

        val graphqlDocument = project.endpoints.single { it.id == "current-user" }
        assertEquals(OperationType.QUERY, graphqlDocument.operation?.type)
        assertNotNull(graphqlDocument.operation?.document)

        val graphqlNamed = project.endpoints.single { it.id == "get-user-profile" }
        assertEquals("GetUserProfile", graphqlNamed.operation?.name)
    }

    @Test
    fun `load surfaces a missing project as a catchable exception`() = test { repo ->
        assertFailsWith<FormatServiceException> {
            repo.load(tempProjectPath("does-not-exist"))
        }
    }

    // MARK: - Save / round-trip

    @Test
    fun `round trip preserves manifest, endpoint metadata, and variant fields`() = test { repo ->
        val loaded = repo.load(sampleProjectPath)
        val tempDir = tempProjectPath("roundtrip")
        try {
            repo.save(loaded, tempDir)
            val reloaded = repo.load(tempDir)

            assertEquals(loaded.manifest, reloaded.manifest)
            assertEquals(loaded.endpoints.size, reloaded.endpoints.size)
            for (endpoint in loaded.endpoints) {
                val reloadedEndpoint = reloaded.endpoints.single { it.id == endpoint.id }
                assertEquals(endpoint.method, reloadedEndpoint.method)
                assertEquals(endpoint.path, reloadedEndpoint.path)
                assertEquals(endpoint.alias, reloadedEndpoint.alias)
                assertEquals(endpoint.auth, reloadedEndpoint.auth)
                assertEquals(endpoint.variants.map { it.name }, reloadedEndpoint.variants.map { it.name })
                assertEquals(
                    endpoint.variants.map { it.description },
                    reloadedEndpoint.variants.map { it.description },
                )
            }
        } finally {
            File(tempDir).deleteRecursively()
        }
    }

    @Test
    fun `save replaces the endpoint set rather than merging it`() = test { repo ->
        val tempDir = tempProjectPath("replace")
        try {
            val first = MoqProject(
                manifest = manifest("Replace"),
                endpoints = listOf(endpoint("get-a", "/a")),
                projectPath = tempDir,
            )
            repo.save(first, tempDir)

            val second = MoqProject(
                manifest = manifest("Replace"),
                endpoints = listOf(endpoint("get-b", "/b")),
                projectPath = tempDir,
            )
            repo.save(second, tempDir)

            val reloaded = repo.load(tempDir)
            assertEquals(listOf("get-b"), reloaded.endpoints.map { it.id })
        } finally {
            File(tempDir).deleteRecursively()
        }
    }

    @Test
    fun `save as copies referenced fixtures to the new project directory`() = test { repo ->
        val originalDir = tempProjectPath("save-as-original")
        val newDir = tempProjectPath("save-as-new")
        try {
            val withInlineBody = MoqProject(
                manifest = manifest("SaveAs"),
                endpoints = listOf(
                    EndpointDocument(
                        id = "get-a",
                        method = "GET",
                        path = "/a",
                        variants = listOf(
                            ProjectVariant(name = "default", status = 200, body = YamlValue.Str("hello")),
                        ),
                    ),
                ),
                projectPath = originalDir,
            )
            repo.save(withInlineBody, originalDir)
            val afterFirstSave = repo.load(originalDir)
            val bodyFile = requireNotNull(afterFirstSave.endpoints.single().variants.single().bodyFile)

            // Save As: same bodyFile reference, new destination.
            repo.save(afterFirstSave.copy(projectPath = newDir), newDir)

            assertTrue(File(newDir, bodyFile).isFile, "fixture must have been copied to the new location")
        } finally {
            File(originalDir).deleteRecursively()
            File(newDir).deleteRecursively()
        }
    }

    @Test
    fun `inline text and base64 bodies round trip to the fixture bytes they represent`() = test { repo ->
        val tempDir = tempProjectPath("body-encoding")
        try {
            val raw = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47)
            val project = MoqProject(
                manifest = manifest("BodyEncoding"),
                endpoints = listOf(
                    EndpointDocument(
                        id = "get-text",
                        method = "GET",
                        path = "/text",
                        variants = listOf(
                            ProjectVariant(name = "default", status = 200, body = YamlValue.Str("plain text")),
                        ),
                    ),
                    EndpointDocument(
                        id = "get-binary",
                        method = "GET",
                        path = "/binary",
                        variants = listOf(
                            ProjectVariant(
                                name = "default",
                                status = 200,
                                headers = mapOf("Content-Type" to "image/png"),
                                body = YamlValue.Str(Base64.getEncoder().encodeToString(raw)),
                                bodyEncoding = BodyEncoding.BASE64,
                            ),
                        ),
                    ),
                ),
                projectPath = tempDir,
            )
            repo.save(project, tempDir)
            val reloaded = repo.load(tempDir)

            val textFile = requireNotNull(reloaded.endpoints.single { it.id == "get-text" }.variants.single().bodyFile)
            assertEquals("plain text", File(tempDir, textFile).readText())

            val binaryFile =
                requireNotNull(reloaded.endpoints.single { it.id == "get-binary" }.variants.single().bodyFile)
            assertTrue(binaryFile.endsWith(".png"), "Content-Type should pick the fixture extension: $binaryFile")
            assertTrue(File(tempDir, binaryFile).readBytes().contentEquals(raw))
        } finally {
            File(tempDir).deleteRecursively()
        }
    }

    // MARK: - readFixture (pure local logic — no live process needed)

    @Test
    fun `readFixture returns contents for existing fixtures and null for missing ones`() {
        val tempDir = kotlin.io.path.createTempDirectory("moqproj-readfixture").toFile()
        try {
            File(tempDir, "fixtures").mkdirs()
            File(tempDir, "fixtures/body.json").writeText("{\"ok\":true}")
            val repo = localRepo()

            assertEquals("{\"ok\":true}", repo.readFixture(tempDir.absolutePath, "fixtures/body.json"))
            assertNull(repo.readFixture(tempDir.absolutePath, "fixtures/missing.json"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `readFixture refuses paths outside the fixtures directory`() {
        val tempDir = kotlin.io.path.createTempDirectory("moqproj-readfixture-traversal").toFile()
        val secret = File(tempDir.parentFile, "moqproj-secret-${tempDir.name}.txt").apply { writeText("secret") }
        try {
            val repo = localRepo()
            assertNull(repo.readFixture(tempDir.absolutePath, "../${secret.name}"))
            assertNull(repo.readFixture(tempDir.absolutePath, "fixtures/../../${secret.name}"))
        } finally {
            tempDir.deleteRecursively()
            secret.delete()
        }
    }

    @Test
    fun `every field Studio edits survives save and load through moq-format`() = test { repo ->
        val path = tempProjectPath("parity")
        try {
            val project = MoqProject(parityManifest(), listOf(parityEndpoint()), path)

            repo.save(project, path)
            val reloaded = repo.load(path)

            assertEquals(project.manifest, reloaded.manifest)
            assertEquals(project.endpoints.single(), reloaded.endpoints.single())
        } finally {
            File(path).deleteRecursively()
        }
    }

    @Test
    fun `project variables survive open, edit, save and reopen`() = test { repo ->
        val first = tempProjectPath("variables-first")
        val second = tempProjectPath("variables-second")
        try {
            val declared = mapOf("baseURL" to "https://api.example.test", "Empty" to "", "region_1" to "eu \"west\"")
            val project = MoqProject(
                parityManifest().copy(variables = declared),
                listOf(parityEndpoint()),
                first,
            )
            repo.save(project, first)

            val opened = repo.load(first)
            assertEquals(declared, opened.manifest.variables)
            val onDisk = File(first, "project.yml").readText()
            assertTrue("variables:" in onDisk, onDisk)
            assertTrue("baseURL" in onDisk, onDisk)

            val edited = mapOf("baseURL" to "http://10.0.2.2:8080", "added" to "x")
            repo.save(opened.copy(manifest = opened.manifest.copy(variables = edited)), second)
            val reopened = repo.load(second)
            assertEquals(edited, reopened.manifest.variables)
            assertEquals(opened.endpoints, reopened.endpoints)

            val cleared = reopened.copy(manifest = reopened.manifest.copy(variables = null))
            repo.save(cleared, second)
            val withoutVariables = repo.load(second)
            assertNull(withoutVariables.manifest.variables)
            assertTrue("variables" !in File(second, "project.yml").readText())
        } finally {
            File(first).deleteRecursively()
            File(second).deleteRecursively()
        }
    }

    @Test
    fun `the fields Studio edits validate cleanly, and blank rows are errors`() {
        val process = process ?: return
        runBlocking {
            withTimeout(15_000) {
                val validator = RemoteProjectValidator(FormatClient(process))
                val clean = MoqProject(parityManifest(), listOf(parityEndpoint()), tempProjectPath("valid"))
                assertEquals(emptyList<ValidationDiagnostic>(), validator.validate(clean))

                val blankRows = clean.copy(
                    endpoints = listOf(
                        parityEndpoint().copy(
                            requestRules = RequestRules(
                                headers = listOf(
                                    RuleMatcher(name = "", required = true, matchType = MatchType.REQUIRE),
                                ),
                                acceptedContentTypes = listOf(""),
                            ),
                        ),
                    ),
                )
                val codes = validator.validate(blankRows).map { it.code }
                assertTrue("E_BLANK_RULE_NAME" in codes, "codes: $codes")
                assertTrue("E_BLANK_ACCEPTED_CONTENT_TYPE" in codes, "codes: $codes")
            }
        }
    }

    /** A manifest using every project-level field Studio's Project Settings window edits. */
    private fun parityManifest() = ProjectManifest(
        name = "Parity",
        description = "Every editable field",
        defaults = ProjectDefaults(
            delayMs = 25,
            auth = ProjectAuthConfig(type = AuthType.API_KEY, verify = true, headerName = "X-Key"),
            network = NetworkBehavior(latencyMs = 10, jitterMs = 5, packetLossPercent = 1.5),
        ),
        globalRules = GlobalRules(
            requiredHeaders = listOf(RuleMatcher(name = "X-App", required = true, matchType = MatchType.REQUIRE)),
            verifyCookies = true,
        ),
        scenarios = mapOf(
            "logged-out" to ProjectScenario(description = "No session", variants = mapOf("post-orders" to "slow")),
        ),
    )

    /**
     * An endpoint using every request-rule and variant field the endpoint editors write. No inline
     * body: save moves those into fixture files, which the base64 round-trip test above covers.
     */
    private fun parityEndpoint() = EndpointDocument(
        id = "post-orders",
        alias = "Create order",
        method = "POST",
        path = "/orders",
        requestRules = RequestRules(
            headers = listOf(RuleMatcher(name = "X-Version", match = "2", required = false, matchType = MatchType.GTE)),
            verifyCookies = false,
            queryParams = listOf(RuleMatcher(name = "page", required = true, matchType = MatchType.REQUIRE)),
            cookies = listOf(
                RuleMatcher(name = "sid", match = "abc", required = false, matchType = MatchType.EQUAL_TO),
            ),
            requiresBody = true,
            acceptedContentTypes = listOf("application/json", "image/*"),
        ),
        variants = listOf(
            ProjectVariant(
                name = "slow",
                isDefault = true,
                status = 200,
                headers = mapOf("Content-Type" to "text/plain"),
                stream = ResponseStream(chunkBytes = 2, intervalMs = 50, disconnectAfterBytes = 4),
            ),
        ),
    )

    /** A repository whose client is never invoked — valid only for the readFixture tests above. */
    private fun localRepo(): ProjectRepository =
        ProjectRepository(FormatClient(FormatProcess(locateBinary = { error("not used by readFixture") })))

    private fun manifest(name: String) = ProjectManifest(
        name = name,
        defaults = ProjectDefaults(
            auth = ProjectAuthConfig(type = AuthType.NONE, verify = false),
            network = NetworkBehavior(),
        ),
    )

    private fun endpoint(id: String, path: String) = EndpointDocument(
        id = id,
        method = "GET",
        path = path,
        variants = listOf(ProjectVariant(name = "default", status = 200)),
    )
}
