# moqserver - High Level Overview

## What Problem Does This Solve?

When developing APIs, you often need a mock server for:
- Local development without hitting real backends
- Testing different scenarios (errors, timeouts, edge cases)
- CI pipelines that need a stable test environment
- Team collaboration with a shared mock API

moqserver automates this by reading your API definition or recorded traffic and serving mock responses. The broader product direction is to make mock authoring AI-assisted through a desktop Studio app so teams can generate stronger error coverage, cleaner mock structure, and more realistic scenarios with less manual work.

## Key Features

- **`.moqproj` Project Format** - Portable directory bundle containing all endpoints, variants, and fixtures
- **AI-First Authoring Direction** - Use AI in Studio to analyze APIs, fill gaps, and generate better mocks
- **Desktop Studio App** - Compose Multiplatform app for authoring and managing `.moqproj` projects
- **Multiple Responses** - Serve success/error/timeout variants per endpoint
- **Project Variables** - Declare `variables:` once, refer to them as `{{name}}` in response bodies and header values, and override them per run with `--variable name=value` or `MOQ_VAR_<name>`
- **Authentication Mocking** - Simulate bearer, basic, API key, OAuth2 auth without real tokens
- **Simple to Deploy** - Docker container or standalone binary

## AI Provider Strategy

The planned AI layer is provider-agnostic and supports multiple operating modes:

- local models through `ollama`
- direct hosted APIs such as OpenAI and Claude
- generic OpenAI-compatible endpoints for self-hosted or gateway-based deployments
- future enterprise-managed providers such as Azure OpenAI and Claude on Vertex AI

The planned authoring surface is a desktop Studio app. Provider settings live in Studio and are used for bounded authoring tasks such as generating mock data, variants, and error cases.

## Architecture at 10,000 Feet

1. User authors endpoints in a `.moqproj` directory bundle (or imports via Studio from OpenAPI/HAR)
2. Server loads the project: reads `project.yml`, `endpoints/*.yml`, and `fixtures/`
3. Project variables are resolved (default, then `MOQ_VAR_<name>`, then `--variable`) and `{{name}}` references in bodies and header values are rendered once; endpoints are stored in memory for fast lookup. A reload repeats this with the same overrides
4. HTTP server starts listening
5. For each incoming request:
   - Validate auth if required
   - Validate required headers/query params/body
   - Find matching endpoint (exact path, then path-param regex)
   - Pick response variant (header → admin override → config → request match → default)
   - Return mock response

## Technology Stack

- **Language**: Swift 6.4.4+ (server)
- **Framework**: Vapor 5.0.0-beta.7 (async/await HTTP framework)
- **Format**: `.moqproj` directory bundle (YAML manifests + fixture files)
- **Studio**: Kotlin + Compose Multiplatform desktop app
- **Runtime**: Linux, Docker, macOS 27+

## What It's NOT

- Not a full OpenAPI compliance validator
- Not a real authentication system
- Not a performance testing tool
- Not a request/response recorder or proxy (record elsewhere and import the HAR)

[`docs/NON_GOALS.md`](docs/NON_GOALS.md) lists every deliberate non-goal, why, and what to do instead.

## Typical Use Cases

1. **Local Development**
   ```bash
   swift run moqserver serve --project ./my-api.moqproj --port 8080
   # Now you have a local mock API running
   ```

2. **Testing Different Scenarios**
   ```bash
   curl -H "X-Mock-Variant: error-500" http://localhost:8080/api/users
   # Get error response instead of success
   ```

3. **CI Pipeline**
   ```bash
   docker run -p 8080:8080 \
     -v "$PWD/my-api.moqproj:/app/project.moqproj:ro" \
     moqserver serve --project /app/project.moqproj --hostname 0.0.0.0
   # Run integration tests against mock API
   ```

4. **Per-Platform URLs in Responses**
   ```bash
   swift run moqserver serve --project ./my-api.moqproj --hostname 0.0.0.0 \
     --variable baseURL=http://10.0.2.2:8080
   # An Android emulator reaches the host at 10.0.2.2; {{baseURL}} in the bundle becomes that address
   ```

## Response Templating

Templating is limited to project variables: a flat map of names to strings in `project.yml`, and
the exact form `{{name}}` in a response body or header value. Values are fixed when the project
loads, so a response never depends on the request, its `Host` header included. A body served as
JSON gets values inserted JSON-string-escaped; any other textual body gets them as written. There
is no escape syntax, no nesting, and no conditionals or generated values such as random emails. A
reference to an undeclared name is a validation warning and is served as written.

## Future Directions

- AI-assisted mock generation and API analysis (active direction in Studio)
- gRPC support (in addition to REST)
- Webhook simulation
- Advanced request matching

---

This is a pragmatic tool. It's not trying to be perfect - it's trying to be useful for local development and testing.
