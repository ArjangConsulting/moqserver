# Release Checklist

Releases use bare SemVer tags such as `1.2.3` and `1.2.3-rc.1`. Do not prefix tags with `v`. Per-release notes belong in GitHub Releases; do not add a changelog file.

## Before Tagging

- [ ] Confirm the intended version and whether it is stable or an explicitly marked prerelease.
- [ ] Confirm the Server, Studio and Project Format workflows are green on the commit to tag.
- [ ] Confirm the `MACOS_27_RUNNER` repository variable names a runner with macOS 27 and its SDK (Xcode 27). The release preflight fails while it is empty, and while it is empty the Server and Studio workflows skip their macOS jobs, so check that those jobs ran on the commit to tag, or run the macOS checks below on a macOS 27 machine.
- [ ] Run `make lint-server`, `make test`, `make smoke`, `make e2e`, `make studio-test`, and `make studio-lint`.
- [ ] Run `make release`, `make docker-build`, and the applicable Studio packaging task.
- [ ] On macOS, confirm each binary's floor is 27.0: `for b in moqserver moq-author moq-format moq-mcp; do vtool -show-build "$(swift build --package-path server -c release --show-bin-path)/$b" | grep minos; done` after `swift build --package-path server -c release`.
- [ ] Validate `format/examples/sample-app.moqproj` and `samples/server/showcase.moqproj` with the server.
- [ ] Confirm the canonical format test loads the example through Studio: `cd studio && ./gradlew :studio-project-format:jvmTest --tests "com.moqserver.studio.projectformat.CanonicalFormatCompatibilityTest"`.
- [ ] Build the mobile samples or confirm the `Mobile Samples` workflow is green.
- [ ] Review dependency and container scan results.
- [ ] Draft compatibility or migration notes. The workflow publishes the release with generated notes; add yours to it once it is published. State the supported hosts: Linux x86_64 and the container image, and macOS 27 or later for the macOS archives and Studio.
- [ ] Put the breaking changes of the first release with project variables in its release notes (GitHub Release text only; never a `CHANGELOG.md`):
  - `{{baseURL}}` is no longer derived from the request's `Host`. A bundle that used it must declare `variables: {baseURL: ...}` in `project.yml` (`moq-author variable set --name baseURL --value ...`) and set the address per run with `--variable baseURL=...` or `MOQ_VAR_baseURL`, for example `http://10.0.2.2:8080` for an Android emulator. Without a declaration the text `{{baseURL}}` is served as written and validation warns with `W_UNDECLARED_VARIABLE`.
  - Variable references are the exact form `{{name}}` only, with no escape syntax; an override for a name the bundle does not declare stops startup.
  - The macOS binaries and Studio need macOS 27 or later (Vapor 5); Linux and the container image are unchanged for users. The image is `linux/amd64` only.
  - The server cannot see a request's `Host` header (Vapor 5 moves it into the request authority), so `Host` cannot be required, matched or recorded; match on `X-Forwarded-Host` or another header the client sends.

## Signing Preflight

- [ ] For a stable release, confirm every macOS certificate/notarization and Linux GPG secret in [`RELEASE_SIGNING.md`](RELEASE_SIGNING.md) is configured. Missing credentials intentionally fail the workflow before artifacts are built.
- [ ] Confirm the published Linux GPG public key is current.
- [ ] Use a prerelease tag if unsigned artifacts are intentionally required.

## Tag And Publish

```bash
git tag 1.2.3
git push origin 1.2.3
```

- [ ] Confirm the release workflow passes verification before artifact jobs start.
- [ ] Confirm the `moqserver`, `moq-author`, `moq-mcp` and `moq-format` archives each contain their executable, for both Linux x86_64 and macOS arm64 (macOS 27 or later).
- [ ] Confirm `moqserver --version` and `moq-author --version` print the tag, and that `moq-mcp` reports it as `serverInfo.version`.
- [ ] Confirm checksums, signatures where required, SBOM, and GitHub attestations exist.
- [ ] Confirm the GHCR image tag exists and the high/critical vulnerability scan passed. The publish job creates a draft release with the assets, then pushes and attests the image, then publishes the release. Re-running the publish job reuses the draft an earlier attempt left and replaces its assets, and refuses to touch a release that is already published. Re-run only the publish job within 7 days, while the scanned image artifact is kept; after that, re-run the `docker` job too.
- [ ] Confirm the GitHub Release is published only after all required jobs succeed.
- [ ] Install each artifact on a supported host and run a basic sample request.
- [ ] Verify `gh attestation verify <artifact> --repo ArjangConsulting/moqserver` for at least one artifact.

## Rollback

Do not reuse or move a published tag. If publication is incorrect, mark the release unavailable, document the reason, fix forward, and publish a new SemVer version.
