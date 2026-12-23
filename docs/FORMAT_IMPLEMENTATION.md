# Format Implementation

## Purpose

This document defines how `.moqproj` should be represented, loaded, validated, and written by both Studio and moqserver.

## Core Rule

The project format is the contract.

- Studio authors it
- moqserver executes it
- AI may propose edits to it
- neither runtime nor Studio should rely on hidden side channels to understand project behavior

## Directory Structure

Canonical structure:

```text
project-name.moqproj/
├── project.yml
├── endpoints/
│   └── *.yml
└── fixtures/
    └── *
```

Rules:

- `project.yml` is required
- `endpoints/` is required
- `fixtures/` is optional but expected in most real projects
- endpoint files should be independent and readable in isolation

## Domain Model

The format should be represented in code as explicit domain types, not loose maps.

Required top-level types (Swift names in `MoqCore/Project/`):

- `ProjectManifest` — top-level project metadata
- `ProjectDefaults` — default auth, delay, network config applied to all endpoints
- `EndpointDocument` — a single endpoint file with method, path, variants, etc.
- `EndpointOperation` — GraphQL operation matching config (type, name, document)
- `RequestRules` — required headers, query params, cookie verification config, `requires_body`,
  and `accepted_content_types`
- `ProjectVariant` — a response variant (name, optional description/reference_name, status, string headers, request_match, body/body_file, delay_ms)
- `ProjectAuthConfig` — per-endpoint auth config (type, verify, header_name)
- `NetworkBehavior` — network simulation settings (latency_ms, jitter_ms, packet_loss_percent)

Note: `body_file` references within `ProjectVariant` are plain `String` fields (relative paths into `fixtures/`); there is no separate `FixtureReference` type. The runtime auth domain type `AuthRequirement` is distinct from `ProjectAuthConfig` — the former is the internal representation after conversion, the latter is the on-disk format model.

## Serialization Rules

`reference_name` is optional on endpoint and variant documents. Both products derive the same code-friendly default when it is absent. Response `headers` and `request_match.query`/`request_match.headers` values are strings; quote values that YAML could otherwise parse as numbers or booleans.

The server never sees a request's `Host` header: Vapor 5's HTTP server moves it into the request authority, which it does not pass on. A rule that reads request headers therefore cannot use `Host`. A required `Host` entry in `request_rules.headers` or `global_rules.required_headers` rejects every request with `missing_required_header`, and a `request_match.headers` key of `Host` never selects its variant. Match on another header the client sends, such as `X-Forwarded-Host`.

`project.yml` may declare `variables:`, a map of names (`^[A-Za-z_][A-Za-z0-9_]*$`, case-sensitive) to string values without control characters. The loader reads an unquoted scalar under `variables:` as its text (`port: 8080` is `"8080"`, `x: null` is `"null"`, `x: ~` is `"~"`, `x:` is `""`); the writer always quotes values. A response refers to a variable as exactly `{{name}}`; anything else, such as `{{ name }}` or a lone `{{`, is literal text. There is no escape syntax and no nesting: a value that itself holds `{{other}}` is inserted as written. References are rendered once, when the bundle is converted for serving (at startup and on each reload), never per request, so the response does not depend on the request's `Host` or `X-Forwarded-*` headers. Every response header value is rendered, and a rendered value that contains CR, LF or NUL stops conversion. A body (inline `body`, `body_file`, streamed or not) is rendered unless the variant's `Content-Type` names a type that is not text; a variant without a `Content-Type` is rendered, and `body_encoding` plays no part. Under a JSON type (`application/json`, any `+json` type, `application/x-ndjson`, `application/jsonl`) each value is inserted JSON-string-escaped, so a quote or backslash in a value keeps the document valid; under any other type it is inserted as is. A reference to an undeclared name is the warning `W_UNDECLARED_VARIABLE` and is served as written; a declared name written with spaces, `{{ name }}`, is also served as written, with the warning `W_VARIABLE_REFERENCE_SPACING`; and a declared name that nothing refers to is the warning `W_UNUSED_VARIABLE`. `{{{name}}}` renders as `{value}`: the first brace is literal. Because there is no escape, the literal text `{{name}}` of a declared name cannot appear in a response. `moqserver serve` and `validate` take overrides as `--variable name=value` or `MOQ_VAR_<name>` (an argument wins over the environment, which wins over the default); an override for an undeclared name stops startup, and overrides are never written to the bundle ([API guide](API_GUIDE.md#project-variables)).

`project.yml` may declare `scenarios:`: named variant selections keyed by scenario name, each with an optional `description` and `variants` (endpoint id → variant name or reference_name). See [runtime workflows](RUNTIME_WORKFLOWS.md#scenarios-in-the-bundle).

`project.yml` may declare `addons:` (keyed by add-on id) and a variant's `request_match` may declare `addons:` (predicates keyed by add-on id). Both values are opaque to the core format and validated by the named add-on; see [ADDONS.md](ADDONS.md). `/_addons` is a reserved path.

`project.yml` may declare `redact:` with `headers`, `query_parameters` and `except: {headers, query_parameters}`, each a list of non-blank names compared ignoring case, `-` and `_`. They add to or exempt from the built-in credential names ([RUNTIME_WORKFLOWS.md](RUNTIME_WORKFLOWS.md#credential-names)). `except.headers` may not name `Authorization`, `Proxy-Authorization`, `Cookie` or `Set-Cookie` (`E_PROTECTED_REDACT_EXCEPTION`); a blank name is `E_BLANK_REDACT_NAME`.

### YAML loading

- parse YAML into raw structures
- convert raw structures into typed domain objects
- reject ambiguous or invalid shapes with explicit diagnostics

### YAML writing

- write from typed domain objects only
- do not attempt comment-preserving round-trips in v1
- output should be stable across repeated saves when domain state is unchanged

## Deterministic Export Rules

Export must be deterministic.

That means:

- consistent file naming
- consistent key ordering
- consistent list ordering where ordering is semantically unimportant
- normalized scalar styles where practical

Recommended ordering:

1. `project.yml`
2. endpoint files sorted by endpoint id
3. fixtures sorted by relative path

Recommended key ordering in endpoint files:

1. `id`
2. `alias`
3. `description`
4. `method`
5. `path`
6. `tags`
7. `auth`
8. `reference_name`
9. `request_rules`
10. `operation`
11. `network`
12. `variants`

## Fixtures

Fixture rules:

- large JSON bodies may be externalized
- externalized bodies must use relative paths rooted inside `fixtures/`
- runtime and Studio must reject fixture paths that escape the project directory
- a body may be inline or external, but not both in the same variant

## Validation Split

Validation is split into two layers.

### Schema or shape validation

Used for:

- required fields
- field types
- enums
- obvious structural constraints

### Semantic validation

Used for:

- duplicate endpoint ids
- duplicate default variants
- missing fixture files
- invalid fixture references
- contradictory operation matching
- project-wide naming conflicts

## GraphQL Matching Rules

GraphQL endpoints are matched by:

1. operation name when provided
2. normalized operation document when operation name is absent

Normalization must ignore insignificant formatting differences.

## Load/Save Ownership

Studio and runtime should not each invent their own interpretation of the format.

Preferred ownership model:

- Swift runtime owns authoritative execution semantics
- shared documentation defines the contract
- Studio implements the same contract using equivalent domain rules
- cross-language golden tests verify both sides agree

The `Project Format` workflow validates every canonical YAML document against `format/schema.json`, then loads the canonical bundle through both products. Changes under `format/` also trigger the normal Server and Studio workflows.

## Acceptance Criteria

The format implementation is ready when:

1. sample projects round-trip cleanly
2. deterministic save tests pass
3. runtime behavior matches exported content without hidden defaults
4. validation errors identify exact file and field context
