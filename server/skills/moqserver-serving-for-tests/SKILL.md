---
name: moqserver-serving-for-tests
description: Run a .moqproj bundle locally and in CI, point an app or UI test at it, and drive per-test scenarios through the admin API instead of X-Mock-Variant.
---

# Serving a bundle for tests

## Running it

```bash
swift run moqserver serve --project path/to/api.moqproj --port 8080
```

On a Mac, the `moqserver` binary (built or released) needs macOS 27 or later. On an older Mac, or
on a CI host without Swift, run the container image (published as linux/amd64, so it is emulated on Apple Silicon); its default command serves
`/app/project.moqproj` on `0.0.0.0:8080`:

```bash
docker run --rm -p 8080:8080 -v "$PWD/path/to/api.moqproj:/app/project.moqproj:ro" \
  ghcr.io/arjangconsulting/moqserver/server:<version>
```

`serve` validates the project before binding the port — it aborts with the diagnostic list on any
validation error, so a broken bundle fails at startup, not on the first request. Add
`--hostname 0.0.0.0` to expose the server to a device or simulator on the same network (moqserver
prints a warning if you do this without configuring admin credentials — take it seriously if the
host is reachable by anything other than your own test runner).

At the default `--log-level info`, every matched request logs one access-log line —
`METHOD path → status (endpoint=... variant=...)` — so "did the app actually call this endpoint,
and which variant did it get?" is answerable from the server's own output without adding anything
to the bundle. An unmatched request logs at `warning`. `--log-level debug` adds per-request
routing and variant-selection detail on top of that.

If the bundle declares `variables:` (for example `baseURL`, written as `{{baseURL}}` in bodies and
header values), set them per run: `--variable baseURL=http://10.0.2.2:8080` (repeatable) or the
environment variable `MOQ_VAR_baseURL`; the argument wins, then the environment, then the bundle's
default. The server never derives a variable from the request's `Host`, so a device or emulator
that reaches the host at another address needs the override (`10.0.2.2` for an Android emulator;
`-e MOQ_VAR_baseURL=...` with `docker run`). An override for an undeclared name stops startup, and
`validate` takes the same option. Overrides are not saved to the bundle. One server gives every
client the same values: for a simulator and an emulator together, run
`adb reverse tcp:8080 tcp:8080` so both use `127.0.0.1`, or run one server per address.

For CI, `moqserver validate --project path/to/api.moqproj` (add `--strict` to fail on warnings)
runs the same structural + semantic validation `serve` runs at startup, without binding a port — use
it as a fast pre-flight check in a pipeline, separate from actually serving traffic.

`GET /_admin/settings` reports how a running server was started (`--require-session`, the
`--capture-request-*` options, `--max-body-size`), so check it instead of sending a probe request. `GET /_admin/variables` lists the declared project
variables and whether each value comes from the project, the environment or an argument, never the value.

## Driving scenarios from a test

Use the admin API (`docs/ADMIN_API.md`), **not** the `X-Mock-Variant` header, to select a variant
or reset call-count state for one test. The header only works when the code sending the request
controls its own headers — but in a UI test, the *app under test* sends the request, not the test
code, so the header is not something the test can set. The admin API lets the test process reach
in from the outside:

- Select the active variant for an endpoint (`PUT`/`POST` on `/_admin/...`).
- Reset a variant override, or reset call-count state, back to the bundle's defaults between
  tests.
- List currently-registered endpoints to confirm what the running server actually loaded.

Admin paths tolerate a trailing slash either way — match whatever your app's real paths look like.
For an iOS/macOS app, add `server/MoqTestSupport` (see its README) as a local Swift Package
dependency of your test target instead of hand-rolling these HTTP calls — `MoqControl.selectVariant`
/ `resetVariant` / `resetCallCount` / `resetAll` cover the admin API with error messages that name
the likely cause (wrong port, server not started, no such endpoint) rather than raw HTTP failures.
See `moqserver-scenario-design` for when to reach for this versus `call_count`.

To assert what the app sent, prefer a request query the server evaluates over reading history
yourself. To check a request body, start the server with `serve --capture-request-bodies 65536` (any
limit above the largest body you check) and add `body` conditions. For example, two kinds of call
share `POST /v1/events` and only purchases should be counted:

```sh
curl -s -X POST http://127.0.0.1:8080/_admin/requests/query -H "X-Mock-Session: $SESSION" \
  -d '{"endpoint":"POST /v1/events","times":1,"body":[{"path":"$.type","equals":"purchase"}]}'
```

A server older than body conditions ignores `body` and counts every row, so check that
`GET /_admin/version` lists `request-body-predicates` before relying on it (the Swift and Kotlin
clients do). Credentials in bodies are stored redacted: compare them with `fingerprintOf`, never
`equals`.
`docs/ADMIN_API.md` ("Body conditions") lists the operators.

To prove a retry sent a different token than the call it retried, compare the matched requests
instead of reading history: `{"endpoint":"GET /v1/me","times":2,"distinct":["header:Authorization"]}`
(needs `--capture-request-headers`; credentials compare by fingerprint). `increasing` checks that a
value went up from each request to the next, for sequential requests only. Check
`request-query-distinct` or `request-query-increasing` in `GET /_admin/version` first. See "Comparing matched requests" in
`docs/ADMIN_API.md`.

## Authoring from a script or CI

`moqserver` itself only `serve`s and `validate`s — it has no authoring subcommands, by design (see
`server/AGENTS.md`'s note on `MoqCLI`'s dependency graph). To create, inspect or edit a bundle, use
the separate `moq-author` binary: each subcommand (`project create`, `project validate`,
`endpoint list`, `endpoint upsert`, `variant upsert`, `import har`, ...) is one atomic operation,
taking structured arguments as a JSON file (or stdin), and printing `{"code", "message"}` on
stderr with a non-zero exit on failure. See the `moqserver-authoring` skill. Prefer a bundle
that's already committed and validated for most CI runs — reach for `moq-author` when a pipeline
genuinely needs to generate or adjust one.

## See also

- `moqserver-authoring` — building the bundle you're about to serve.
- `moqserver-scenario-design` — `call_count` vs runtime variant selection, in more depth.
