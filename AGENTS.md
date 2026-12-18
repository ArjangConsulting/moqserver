# AGENTS.md

This file is the repo-level operating guide for coding agents working in `moqserver`.

Read this first, then follow the product-specific guide:
- Server: `server/AGENTS.md`
- Studio: `studio/AGENTS.md`

Do not duplicate those product guides in new files unless the repo structure changes. Keep this file focused on cross-repo workflow, command discovery, and shared expectations.

## Repo Shape
- This is a mono-repo with two separate products.
- `server/` is the Swift/Vapor mock server that loads and serves `.moqproj` bundles.
- `studio/` is the Kotlin/Compose desktop app for authoring `.moqproj` projects.
- `clients/kotlin/` is the Kotlin/JVM test-support client (Android/JVM counterpart of `server/MoqTestSupport`), a standalone Gradle build distributed via JitPack (`jitpack.yml`). Test with `cd clients/kotlin && ./gradlew test`.
- Shared artifact: `.moqproj` directory bundles consumed by both products.
- If a user request is ambiguous, confirm whether the change belongs to `server/` or `studio/` before editing code.

## Instruction Sources
- Root guidance: this file.
- Server details: `server/AGENTS.md`.
- Studio details: `studio/AGENTS.md`.
- Each product's `CLAUDE.md` (`server/CLAUDE.md`, `studio/CLAUDE.md`) and the root `CLAUDE.md` are stubs that point back to the matching `AGENTS.md`.
- Cursor rules: none found in `.cursor/rules/` or `.cursorrules`.
- Copilot rules: none found in `.github/copilot-instructions.md`.

## Local Skills
- Prefer repo-local skills over third-party skills for `studio/` work.
- Human-readable local skill index: `LOCAL_SKILLS.md`.
- Primary Studio entrypoint skill: `moqserver-studio-master`.
- Local skills live under `~/.agents/skills/` and are intended to capture repo-specific architecture, theming, AI, import, persistence, and testing guidance.
- If a newly added local skill is not yet visible to the runtime skill registry in the current session, consult `LOCAL_SKILLS.md` and continue, or restart the session to refresh skill discovery.
- The above is for agents working *on* Studio. A separate, repo-committed set at `server/skills/` (see `server/AGENTS.md`) is for agents *consuming* moqserver — authoring and driving a `.moqproj` bundle from another repo via `moq-author` (`moq-mcp` also publishes them as MCP skills). Don't conflate the two: `server/skills/` ships with the repo and travels with it; `~/.agents/skills/` is local to this machine.

## General Workflow
- Start by reading the relevant product guide before making non-trivial changes.
- Prefer the smallest correct change.
- Preserve module boundaries and existing architecture.
- Do not move logic across products.
- Add or update tests with behavior changes unless the change is truly trivial.
- If skipping tests, say why in the final summary.
- Shared format CI is defined in `.github/workflows/format.yml`; security automation is in `.github/workflows/security.yml` and `.github/dependabot.yml`.
- Pull request CI is coordinated by `.github/workflows/ci.yml`; its `Required CI` check waits for the affected product workflows. Keep path filters there when adding or changing product checks.
- Dependabot auto-merge is defined in `.github/workflows/dependabot-auto-merge.yml` and includes major updates. It relies on the required checks in `.github/branch-protection.json`.
- Apply the tracked branch protection settings with `gh api --method PUT repos/ArjangConsulting/moqserver/branches/main/protection --input .github/branch-protection.json`. Older PRs must update their branches to receive the `Required CI` check.

## Common Commands
- Run all commands from the repo root unless noted otherwise.
- Shared clean: `make clean`
- Server build: `make build`
- Server test: `make test`
- Server lint (swift-format, strict): `make lint-server`; format: `make format-server`
- Server smoke tests: `make smoke`
- Server end-to-end tests: `make e2e`
- Server run sample project: `make run`
- Server release build: `make release`
- Docker image: `make docker-build`
- Docker compose run: `make docker-run`
- Studio build: `make studio-build`
- Studio run: `make studio-run`
- Studio test: `make studio-test`
- Studio lint: `make studio-lint`
- Studio package current OS: `make studio-package`
- Studio DMG: `make studio-dmg`
- Studio DEB: `make studio-deb`
- Studio MSI: `make studio-msi`

## Server Commands
- Build: `cd server && swift build`
- Full test suite: `cd server && swift test`
- Single test target: `cd server && swift test --filter MoqRuntimeTests`
- Single test case: `cd server && swift test --filter "testAdminAPI"`
- Run server: `cd server && swift run moqserver serve --project Tests/MoqFormatTests/Fixtures/sample-app.moqproj --port 8080`
- Validate project bundle: `cd server && swift run moqserver validate --project path/to/project.moqproj`
- Override a project variable for one run: `--variable name=value` (repeatable) or `MOQ_VAR_<name>` on `serve` and `validate`; the argument wins over the environment, which wins over the default in `project.yml`
- The server package needs Swift 6.4.4 and, on a Mac, macOS 27 (Vapor 5.0.0-beta.7); Linux and Docker are the main deployment path

## Server Test Targets
- `MoqCoreTests`
- `MoqFormatTests`
- `MoqImportTests`
- `MoqServiceTests`
- `MoqRuntimeTests`
- `MoqAddonsTests`
- `MoqIntegrationTests`
- `MoqCLITests` (including the `--variable` and `MOQ_VAR_` override tests)
- `MoqAuthorCLITests`
- `MoqMCPTests`
- `server/MoqTestSupport` is a separate package whose manifest is the repo-root `Package.swift`, so apps can depend on it by repository URL: `swift test` from the repo root

## Server Testing Notes
- `swift test --filter` accepts a target name or a test name substring.
- Prefer filtering by target while iterating on a module.
- Use a specific case filter when narrowing down one failure.
- Runtime and integration changes usually need tests because they affect request handling or end-to-end behavior.

## Studio Commands
- Build desktop target: `cd studio && ./gradlew :composeApp:compileKotlinDesktop`
- Run desktop app: `cd studio && ./gradlew :composeApp:run`
- Full test suite: `cd studio && ./gradlew test`
- Full lint suite: `cd studio && ./gradlew detektAll`
- Package current OS: `cd studio && ./gradlew :composeApp:packageDistributionForCurrentOS`
- Package release current OS: `cd studio && ./gradlew :composeApp:packageReleaseForCurrentOS`
- Register macOS app bundle: `cd studio && ./gradlew :composeApp:registerMacApp`
- Package uber jar: `cd studio && ./gradlew :composeApp:packageUberJarForCurrentOS`

## Studio Single-Test Commands
- Desktop tests module: `cd studio && ./gradlew :composeApp:desktopTest`
- Domain tests module: `cd studio && ./gradlew :studio-domain:jvmTest`
- Project format tests module: `cd studio && ./gradlew :studio-project-format:jvmTest`
- Data module tests: `cd studio && ./gradlew :studio-data:test`
- Single JVM test class: `cd studio && ./gradlew :studio-domain:jvmTest --tests "com.moqserver.studio.domain.StudioRootViewModelTest"`
- Single JVM test method: `cd studio && ./gradlew :studio-domain:jvmTest --tests "com.moqserver.studio.domain.StudioRootViewModelTest.someMethod"`
- Single desktop test class: `cd studio && ./gradlew :composeApp:desktopTest --tests "com.moqserver.studio.ProjectOperationsTest"`

## Studio Lint Notes
- Detekt config: `studio/config/detekt/detekt.yml`
- Root lint task aggregates module-specific detekt tasks.
- KMP modules may expose source-set-specific detekt tasks such as `:composeApp:detektDesktopMain`.
- Kotlin compilation warnings are treated as errors in all Studio subprojects.

## Server Style
- Follow `server/AGENTS.md` for architecture and module responsibilities.
- Sort imports alphabetically when editing Swift files.
- Remove unused imports.
- Group imports as: system frameworks, third-party packages, internal modules.
- Separate import groups with a single blank line.
- Prefer `async/await`; the server is already structured around async APIs.
- Preserve actor-based concurrency boundaries such as `InMemoryMockStore`.
- Use value types and protocol abstractions already present in the package.
- Keep parsing, format, runtime, and CLI concerns in their existing targets.
- Prefer explicit, typed domain models over ad hoc dictionaries except at format or boundary layers.
- Avoid force unwraps.
- Prefer throwing functions or explicit validation results over silent fallback.
- Build HTTP error responses with structured payloads, not plain strings, when following runtime patterns.
- Match existing naming: `TypeName` for types, `camelCase` for functions and properties, descriptive test names.
- Tests currently use Swift Testing annotations like `@Suite` and `@Test`; follow that style where already used.

## Studio Style
- Follow `studio/AGENTS.md` for module boundaries and UI workflow constraints.
- Respect `studio/.editorconfig`.
- Kotlin uses tabs, visual width 4, and max line length 140.
- Trailing commas are enabled for Kotlin declarations and call sites.
- Keep user-facing strings centralized in a file-local object such as `AppStrings` in common UI files.
- Reuse shared design tokens such as `StudioDimens` and `StudioColors` where available.
- Keep composable files focused; move pure logic into helper files when the UI file becomes dense.
- Preserve `StudioRootViewModel` as the main state owner rather than pushing workflow state into composables.
- Prefer immutable data classes and copy-based state updates.
- Avoid wildcard imports except where Detekt explicitly allows them.
- Follow naming rules from Detekt: functions in `camelCase`, constants in `UPPER_SNAKE_CASE`, private properties in lower camel or leading underscore.
- Prefer explicit validation and diagnostics over hidden correction of invalid project data.
- Keep `studio-domain` free of desktop/Compose/IO concerns.

## Formatting and Comments
- Follow existing file formatting rather than rewrapping unrelated code.
- Keep comments sparse and useful.
- Add comments to explain non-obvious behavior, not to narrate straightforward code.
- Preserve existing section markers like `// MARK:` in Swift where they are already used.

## Naming and Types
 - Use domain terms already established in the repo: endpoint, variant, manifest, project, provider.
- Prefer clear names that encode behavior instead of abbreviations.
- Do not introduce alternate names for existing concepts without a concrete reason.
- Prefer small helper functions over deeply nested control flow when it clarifies intent.
- Avoid generic `Any`/untyped maps unless working at serialization or interop boundaries.

## Error Handling
- Fail explicitly on invalid input, invalid config, or invalid persisted data.
- Preserve validation-first behavior in both products.
- Surface actionable diagnostics with enough context to locate the failing endpoint, field, or file.
- Do not swallow exceptions just to keep execution moving.
- When catching broad exceptions in Studio, ensure the catch is justified and consistent with the existing Detekt config.

## Testing Expectations
- New logic should usually ship with tests in the same change.
- Add unit tests for validation, parsing, naming, conversion, and state transitions.
- Add runtime or integration tests when request routing, auth, persistence, or end-to-end behavior changes.
- Keep tests near the module that owns the behavior.
- Prefer focused tests over broad incidental coverage.

## Safe Change Rules
- Never assume a request applies to both products.
- Do not collapse product-specific guidance into this file; reference the deeper guide instead.
- Do not remove or rewrite existing agent docs unless the user asks.
- Do not add new `@Suppress` or `@file:Suppress` annotations just to get a build, lint run, hook, or commit to pass. Fix the underlying issue instead, and only keep or add a suppression when the user explicitly approves it or the limitation is genuinely unavoidable and documented in the final summary.
- If you add new repo-wide tooling or rules later, update this file and point to the authoritative config path.
