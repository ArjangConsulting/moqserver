# Base images are pinned by tag and digest. Dependabot refreshes digests, but the Swift version
# moves only by hand, together with every swift-version in .github/workflows (currently 6.4.4).

# Build stage
FROM swift:6.4.4-jammy@sha256:4249be9d1cdb1bd41d99d0c47c3df8f8bbeb5e89d844ccbe5875c23eb38b43f7 AS builder
WORKDIR /app
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY skills/ skills/
COPY Sources/ Sources/
# SwiftPM validates every target's path, test targets included, even when building one product.
COPY Tests/ Tests/
COPY scripts/stamp-build-info.sh scripts/
# Release images pass both; local builds leave them empty and report an unreleased build.
ARG MOQSERVER_VERSION=""
ARG MOQSERVER_COMMIT=""
RUN if [ -n "$MOQSERVER_VERSION" ]; then scripts/stamp-build-info.sh "$MOQSERVER_VERSION" "$MOQSERVER_COMMIT"; fi
RUN swift build -c release --product moqserver --static-swift-stdlib

# Runtime stage
FROM ubuntu:jammy@sha256:b000e69a50ff940390233025e7a337fb8469b509e2334fa4d018ac30f3e18cdb
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --create-home --home-dir /app moqserver

WORKDIR /app
COPY --from=builder /app/.build/release/moqserver /usr/local/bin/moqserver

USER moqserver
EXPOSE 8080
# Probes the default port over HTTP, then HTTPS (self-signed certificates accepted) for
# --tls-cert/--tls-key. A container started on another --port needs its own healthcheck.
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8080/health || curl -fsSk https://127.0.0.1:8080/health || exit 1
ENTRYPOINT ["moqserver"]
# Mount a .moqproj bundle at /app/project.moqproj (see docker-compose.yml).
CMD ["serve", "--project", "/app/project.moqproj", "--hostname", "0.0.0.0", "--port", "8080"]
