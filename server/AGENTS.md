# AGENTS.md

Canonical guide for AI agents working in `server/` (the Swift/Vapor mock server).
This is the single source of truth for server architecture, commands, and conventions.
`server/CLAUDE.md` is a stub that points here.

For cross-repo workflow and shared expectations, see the root `AGENTS.md`.

## Tech Stack

- **Language**: Swift 6.4.4+ (package `swift-tools-version:6.4.4`); CI, releases and the Docker image use Swift 6.4.4
- **Framework**: Vapor 5.0.0-beta.7 with routing-kit 5.0.0-beta.3, both pinned `exact:` (Vapor with `traits: []`). Dependabot ignores both while they are betas, so move the pins by hand; see "Vapor 5 notes" below
- **Project Format**: `.moqproj` directory bundles (YAML manifest + endpoint files, parsed with Yams)
- **CLI**: ArgumentParser (decoupled from Vapor lifecycle)
- **Runtime**: Linux (the main deployment path, including the Docker image), and macOS 27+ for all four binaries (`moqserver`, `moq-author`, `moq-format`, `moq-mcp`), since the package's platform floor is `.macOS(.v27)`, which Vapor 5 needs. Studio bundles `moq-format`, so it needs macOS 27 too. `server/MoqTestSupport` is a separate package and keeps iOS 15 and macOS 12
- **macOS CI**: hosted `macos-latest` runners are older than macOS 27, so the macOS jobs that build this package run on the runner label in the `MACOS_27_RUNNER` repository variable and are skipped with a notice while it is empty; a release fails its preflight until it is set

## Build & Test

```bash
# From repo root
make build && make test

# Or directly from server/
swift build
swift test
swift test --filter MoqRuntimeTests   # single test target
swift test --filter "testAdminAPI"     # single test case
swift run moqserver serve --project Tests/MoqFormatTests/Fixtures/sample-app.moqproj --port 8080
swift run moqserver validate --project path/to/project.moqproj
```

Makefile shortcuts (run from repo root): `make smoke` (`SmokeTests` filter) and
`make e2e` (`MoqIntegrationTests` filter).

## Module Structure

The server is split into focused Swift package targets (see `Package.swift`):

| Target | Responsibility |
|--------|---------------|
| `MoqCore` | Framework-agnostic domain types, protocols, validation |
| `MoqFormat` | `.moqproj` file loading, writing, validation, runtime conversion, `ProjectStore` (mutating actor) |
| `MoqImport` | OpenAPI 3.x / HAR spec parsing and conversion into `MoqProject` |
| `MoqService` | Transport-neutral authoring sessions, mutations, validation |
| `MoqFormatServiceRun` | `moq-format`: Content-Length-framed JSON-RPC for Studio |
| `MoqAuthorCLI` / `MoqAuthorRun` | `moq-author`: one-shot scripted authoring |
| `MoqAddonKit` | Add-on API: `MoqAddon` protocol, Codable hook payloads, `AddonCatalog`/`ActiveAddons` |
| `MoqAddons` | Built-in add-ons (`AddonCatalog.builtIn`), e.g. `jwt-claims` — see `../docs/ADDONS.md` |
| `MoqRuntime` | Vapor app, routing, mock storage, admin API, auth |
| `MoqCLI` | ArgumentParser subcommands wiring everything together |
| `Run` | `@main` entry point for the `moqserver` binary |
| `MoqMCP` | MCP server: tools/resources for agent-driven `.moqproj` authoring |
| `MoqMCPRun` | `@main` entry point for the standalone `moq-mcp` binary |
| `MoqRuntimeTestSupport` | Test-only request helper over `VaporTesting` for the runtime and integration tests (`app.test`, `app.liveTest`, `TestHeaders`, `shutdownAfterTest()`); no product links it |

Dependency direction: `Run → MoqCLI → MoqRuntime → MoqFormat → MoqCore`, and separately
`MoqMCPRun → MoqMCP → MoqImport → MoqFormat → MoqCore`. `MoqCLI` does **not** depend on `MoqMCP` —
`moq-mcp` ships only as its own binary, so the MCP SDK and OpenAPIKit never enter the `moqserver`
binary's dependency graph.

> **Note:** AI provider calls live in Studio (`studio-ai`), not in a server-side
> companion process. The server is intentionally AI-free at runtime so that mocks
> serve deterministically. `moq-mcp` makes no LLM calls either — its tools are deterministic;
> the calling agent (Claude Code, etc.) generates bodies/headers/cookies itself.

## MCP Server (maintenance only)

`moq-author` (next section) is the primary authoring surface for scripts, CI and AI agents.
`moq-mcp` stays for MCP clients that cannot run a command. It takes bug fixes and the protocol
features of the MCP Swift SDK (skills, tasks, progress), but no new `moq_*` tools: land new
authoring capability in `MoqService` plus `moq-author`. The reasons are
practical. It needs a built binary registered per client and machine, and its long-lived
in-memory session is the source of the stale-state bugs the one-shot CLI cannot have.

`moq-mcp` is a standalone binary (built from `MoqMCPRun`/`MoqMCP`) that lets an AI agent author
`.moqproj` bundles directly over the [Model Context Protocol](https://modelcontextprotocol.io),
using stdio transport. Build and run it locally with:

```bash
swift build --product moq-mcp
.build/debug/moq-mcp   # speaks JSON-RPC over stdin/stdout; register it with an MCP client
```

Tools cover project lifecycle (`moq_create_project`, `moq_open_project`, `moq_describe_project`,
`moq_save_project`), endpoint/variant authoring (`moq_upsert_endpoint`, `moq_remove_endpoint`,
`moq_upsert_variant`, `moq_remove_variant`, `moq_suggest_endpoint_id`), reading
(`moq_list_endpoints`, `moq_get_endpoint`), validation (`moq_validate_project`), and import
(`moq_import_har`, `moq_import_openapi`). Resources expose the format contract:
`moq://schema/moqproj.json`, `moq://docs/authoring-rules`, `moq://project/current`.

URL-based OpenAPI import is disabled unless the server process has `MOQ_MCP_ALLOW_NETWORK=1` set
— `moq_import_openapi` with a local file path always works.

It also publishes the four `server/skills/*/SKILL.md` files as MCP skills (`skills/list` and the
`skill://` entries in `resources/list`). They are compiled in through the symlinks in
`Sources/MoqMCP/Skills/`, so edit the files under `server/skills/`; a test checks that the
published copies match them. `moq_import_har` and `moq_import_openapi` may run as MCP tasks and
report progress per stage. A process runs its requests one at a time (`ProjectQueue`): a call
made during an import waits rather than failing. Requests sent back to back may reach the queue
in either order, so clients await a response before a call that depends on it. `serverInfo.version` is
the release stamped by `scripts/stamp-build-info.sh`, or `unreleased` for a source build.

## Authoring CLI

`moq-author` is a standalone binary (built from `MoqAuthorRun`/`MoqAuthorCLI`) and the primary way
to author a bundle, for a shell script, a CI step or an AI agent alike. `moq-mcp` and `moq-format`
both assume a long-lived client speaking a stateful protocol; `moq-author` instead runs one atomic
operation per invocation: open (or create) the project, read or apply exactly one mutation, save,
exit. Build and run it with:

```bash
swift build --product moq-author
.build/debug/moq-author project create --path ./my-api.moqproj --name "My API"
.build/debug/moq-author endpoint upsert --project ./my-api.moqproj --json endpoint.json
.build/debug/moq-author variant upsert --project ./my-api.moqproj --json variant.json
.build/debug/moq-author endpoint list --project ./my-api.moqproj
.build/debug/moq-author addon enable --project ./my-api.moqproj --id jwt-claims --config addon.json
.build/debug/moq-author variable set --project ./my-api.moqproj --name baseURL --value http://api.example.test
.build/debug/moq-author project validate --project ./my-api.moqproj --strict
```

Read commands (`project describe`/`validate`, `endpoint list`/`get`/`suggest-id`, `addon list`,
`variable list`, `scenario list`) never save. `variable list|set|remove` edit only the defaults under `variables:` in
`project.yml`; they ignore `MOQ_VAR_` and `--variable`, which are serve-time inputs.
`schema` and `rules` print the format contract from `MoqService.AuthoringReference`, the same
source the `moq-mcp` resources read. `format/schema.json` is compiled into `MoqService` with
`.embedInCode` (as `Sources/MoqService/Resources/schema.json`, kept byte-identical by test), so
no binary needs a resource bundle beside it.

Structured arguments (an endpoint, a variant, an import request) are passed as a JSON file or via
stdin (`--json -`) rather than as a bespoke flag per nested field — the same `Decodable` payload
shapes `moq-mcp` tool calls and `moq-format` JSON-RPC requests already decode, so a script authors
the identical shape regardless of entry point. Every failure prints `{"code", "message"}` on
stderr with a non-zero exit — the same error catalog (`E_...`) all three entry points share.

Kept as a separate target/binary rather than added to `moqserver`'s own `serve`/`validate`
subcommands so the `moqserver` binary's dependency graph stays free of `MoqImport`/OpenAPIKit, per
the note on `MoqCLI` above.

## Test Support for Consuming Apps

`server/MoqTestSupport/` holds the sources of a **separate** Swift package (iOS/macOS) providing
`MoqClient` and `MoqControl`, which drive a running `moqserver`'s admin API from an app's own UI
tests. Its manifest is the repository-root `Package.swift`, so an app adds it by repository URL and
gets only this library. It is not a target of this directory's `Package.swift`, since it links
XCTest and targets Apple platforms only; run its `swift build`/`swift test` from the repo root.
`scripts/test_support_consumer.py` checks that a fresh package can consume it. See its README for
how a consuming app adds it.

## AI Skills for `.moqproj` authors

`server/skills/` ships repo-local skills for any agent authoring a bundle with `moq-author` or
driving a served one — not for working on moqserver's own source (that's this file and the
sections below).
They encode traps that have cost real debugging time in downstream consumers:

- `moqserver-authoring` — bundle layout, the `moq-author` command sequence, HAR/OpenAPI import
  curation, the case-insensitive-variant-name and missing-default traps.
- `moqserver-scenario-design` — `call_count` (bundle-wide, not test-scoped) vs runtime variant
  selection via the admin API (test-scoped).
- `moqserver-request-validation` — `request_rules`/`global_rules`, and why a bundle-wide auth rule
  breaks endpoints that must stay unauthenticated.
- `moqserver-serving-for-tests` — running a bundle locally/in CI and driving scenarios from a test.

## Architecture

### Request Flow

```
Incoming request
  → MockCORSMiddleware (only with --cors) → MockErrorMiddleware
  → health / add-on / admin routes, else MockRouter's catch-alls
  → MockRouteTable (swappable TrieRouter: endpoint, OPTIONS 204, 405, or nil → 404)
  → MockHandler
      → InMemoryMockStore.lookup(method, templatePath)   // actor; GraphQL uses operation-level lookup
      → Variant selection (priority order below)
  → HTTP response (body and headers already rendered with the run's project variables)
```

Runtime state (call counts, overrides, scenarios, config overrides) is keyed by `Endpoint.stateKey`:
`METHOD /path`, plus `#<operation>` for GraphQL operations sharing a route. `POST /_admin/reload`
and `serve --watch` go through `MockReloader`, which swaps the store's endpoints and the route
table together.

**Variant selection**: call-count eligibility, then named selection (`X-Mock-Variant` → runtime override → config override), request matching, Accept negotiation, declared default, declaration order. See `../ARCHITECTURE.md` for fallback details.

**Path parameter matching**: OpenAPI-style templates like `/users/{id}` become `:id` parameters in RoutingKit's `TrieRouter` (the router Vapor itself uses), held by `MockRouteTable` so reload can replace it without re-registering Vapor routes. HEAD falls back to the GET route.

### Project variables

`variables:` in `project.yml` is a flat name-to-string map (`ProjectVariables`, `MoqCore`). A
reference is exactly `{{name}}` (`ResponseTemplate`); there is no escape syntax and no recursion.
`ProjectToRuntimeConverter.convert(_:variables:)` renders header values and bodies once, at load
and at every reload, so `MockHandler` serves the rendered `Data` and nothing in the request
influences it (the old request-derived `{{baseURL}}` is gone). A body is rendered unless its
`Content-Type` names a non-text type; under a JSON type values are inserted JSON-string-escaped. An
undeclared reference is the warning `W_UNDECLARED_VARIABLE` and is served as written, as is a declared
name with spaces inside the braces (`W_VARIABLE_REFERENCE_SPACING`); a declared name nothing refers to
is `W_UNUSED_VARIABLE`; an invalid name or a control character in a value is an error.

`ServeCommand` and `ValidateCommand` build `VariableOverrides` once from `--variable name=value` and
the `MOQ_VAR_` environment (the argument wins) and pass them to `prepare(...)` for startup and for
every reload, so a reload keeps the overrides and picks up changed defaults. An override for an
undeclared name stops startup, and a reload whose bundle no longer declares an overridden variable
fails and leaves the previous snapshot serving. Logs and errors name variables and where a value
came from, never the value; so does `GET /_admin/variables` (`RuntimeVariables`). Authoring is `moq-author variable`; `moq-format` advertises the
`project-variables` capability and Studio refuses a service without it. `moq-mcp` has no variable
tool, since it takes no new tools.

### Vapor 5 notes

- Requests are values with no storage, so per-request facts are derived once (`RequestFacts`) and
  passed along; `buildMockServer` returns the reloader beside the app because the app has nowhere
  to keep it.
- Handlers receive an unread body. `MockRouter` and `AddonRouter` buffer it once, up to the route's
  limit.
- The HTTP server moves `Host` into the request authority and Vapor 5 does not pass it on, so no
  handler, rule or capture sees `Host` on a real socket. The in-memory transport (`app.test`) hands
  headers over untouched and hides this; test anything that depends on it with `app.liveTest` or
  `app.testing(.running)`. `RequestHeaderCaptureTests` records it as a known issue and fails once
  Vapor exposes the authority. Each `app.liveTest` starts and stops its own server, and a second one
  on the same app fails with `CancellationError`: send several requests inside one
  `app.testing(.running) { client in ... }`.
- Tests shut an app down with `defer { await app.shutdownAfterTest() }`; Vapor 5 has no
  `asyncShutdown()`.

### Key Design Decisions

- **`actor InMemoryMockStore`** — thread safety via Swift concurrency; no locks
- **Raw `Data` for response bodies** — no decode/re-encode overhead
- **ArgumentParser CLI** — not tied to Vapor's command system, so the lifecycle is controlled independently
- **Validation-first startup** — `serve` runs `ProjectValidator` before binding the port; invalid projects abort with a clear error

## Test Targets

| Target | Coverage |
|--------|---------|
| `MoqCoreTests` | AuthValidator, RequestValidator, RuleEvaluator, EndpointConverter, project variables, `ResponseTemplate` |
| `MoqFormatTests` | ProjectLoader, ProjectValidator, ProjectWriter, ProjectStore |
| `MoqImportTests` | HARImporter, OpenAPIImporter, ImportConverter, SpecFetcher |
| `MoqServiceTests` | Authoring sessions, parse-only import, write/save semantics |
| `MoqRuntimeTests` | Admin API, auth integration, content negotiation, routing, sessions, reload |
| `MoqAddonsTests` | Built-in add-ons (`jwt-claims`) and the add-on catalog |
| `MoqIntegrationTests` | End-to-end: project → serve → request → verify |
| `MoqCLITests` | CLI command wiring, serve options, variable overrides (`--variable`, `MOQ_VAR_`), reload snapshot loading |
| `MoqAuthorCLITests` | `moq-author` one-shot authoring commands |
| `MoqMCPTests` | ProjectSession, and full tool/resource calls via an in-memory MCP client/server pair |

## Code Style

### Imports
- **Always sort imports** alphabetically when modifying a file.
- **Remove unused imports** — do not leave stale imports after refactors.
- Standard Swift grouping order: `Foundation`/system frameworks → third-party packages → internal targets.
- Each group separated by a blank line; no blank lines within a group.

### General
- Prefer `async/await`; the server is already structured around async APIs.
- Preserve actor-based concurrency boundaries such as `InMemoryMockStore`.
- Avoid force unwraps; prefer throwing functions or explicit validation results over silent fallback.
- Build HTTP error responses with structured payloads, not plain strings.
- Keep parsing, format, runtime, and CLI concerns in their existing targets.
- Match existing naming: `TypeName` for types, `camelCase` for functions/properties, descriptive test names.

## Test Expectations

- New server code should usually ship with tests in the same change.
- Add focused unit tests for domain, parsing, format, and validation logic.
- Add integration or runtime tests when behavior crosses module boundaries, affects routing, auth, content negotiation, persistence, or end-to-end serving behavior.
- If a server change reasonably does not need a test, note that explicitly in the change summary.

## Related Docs

- `../ARCHITECTURE.md` — full system design and request flow
- `../docs/API_GUIDE.md` — running, config, variant switching, auth, Docker
- `../docs/ADMIN_API.md` — admin API reference
- `../docs/FORMAT_IMPLEMENTATION.md` — `.moqproj` format contract
- `../docs/ERROR_CATALOG.md` — structured error shapes

Authoring CLI contract: `../docs/AUTHORING_CLI.md`. Runtime scenarios, sessions, and diagnostics: `../docs/RUNTIME_WORKFLOWS.md`.
