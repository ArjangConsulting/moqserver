# Mobile Showcase Samples

This directory contains end-to-end examples for using `moqserver` from mobile apps.

## Included samples

- [`server/`](./server): shared `.moqproj` project and server config used by both apps
- [`ios/`](./ios): SwiftUI sample app with a checked-in Xcode project
- [`android/`](./android): Android Studio project (Jetpack Compose)

## Start the sample server

Run this from the repository root:

```bash
cd server
swift run moqserver serve \
  --project ../samples/server/showcase.moqproj \
  --config ../samples/server/config.yaml \
  --port 8080
```

Running the server natively on a Mac needs macOS 27 or later. On an older Mac, or without a Swift toolchain, run the container image from the repository root instead (build it with `make docker-build`, or use a release image from `ghcr.io/arjangconsulting/moqserver/server`; the image is `linux/amd64`, so it is emulated on Apple Silicon):

```bash
docker run --rm -p 8080:8080 \
  -v "$PWD/samples/server/showcase.moqproj:/app/project.moqproj:ro" \
  -v "$PWD/samples/server/config.yaml:/app/config.yaml:ro" \
  moqserver serve --project /app/project.moqproj --config /app/config.yaml --hostname 0.0.0.0 --port 8080
```

## Demo scenarios

1. Call `GET /public/health` (basic request).
2. Call `GET /pets` with `X-Mock-Variant: error-500` or `error-503`.
3. Request a token from `POST /_auth/token`.
4. Use the token for `GET /pets/favorites`.

## Default sample credentials

- Client ID: `sample-client`
- Client Secret: `sample-secret`
- Token returned by server config: `sample-oauth-token`
