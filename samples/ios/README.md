# iOS Sample App (SwiftUI)

This folder contains a minimal iOS app project that demonstrates how to call `moqserver`.

## What it demonstrates

- `GET /public/health`
- `GET /pets` with selectable `X-Mock-Variant`
- `POST /_auth/token` (`client_credentials` grant)
- `GET /pets/favorites` using `Authorization: Bearer <token>`

## 1) Start moqserver

From the repository root:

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

## 2) Open the iOS app in Xcode

1. Open `samples/ios/MoqServerShowcase.xcodeproj` in Xcode.
2. Select an iPhone simulator.
3. Build and run the `MoqServerShowcase` target.

## 3) Base URL tips

- iOS Simulator on same Mac as server: `http://127.0.0.1:8080`
- Physical iPhone on same network: `http://<your-mac-lan-ip>:8080`

The Debug configuration enables local-network transport for the sample. Release configuration keeps the normal App Transport Security policy; use HTTPS outside local development.

## Test flow

1. Tap `GET /public/health`.
2. Select variant `error-500` or `error-503`, then tap `GET /pets`.
3. Tap `Request Token (client_credentials)`.
4. Tap `GET /pets/favorites (Bearer)`.
