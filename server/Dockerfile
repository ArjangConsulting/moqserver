# Base images are pinned by tag and digest; Dependabot (docker ecosystem) bumps both together.
# The Swift version matches CI and release builds (swift-actions/setup-swift 6.2.4).

# Build stage
FROM swift:6.4.3-jammy@sha256:a76121ceda0315af40b7c15e71a8447248a318787b0d8b41b212a2812279542f AS builder
WORKDIR /app
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY skills/ skills/
COPY Sources/ Sources/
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
