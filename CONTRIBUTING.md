# Contributing to Veil

Thanks for contributing! Issues and pull requests are welcome in English or Chinese (欢迎使用中文或英文).

## Reporting a bug

Open an [issue](https://github.com/veil-remote/Veil/issues) with:

- Your platform(s): macOS version & chip (Apple silicon / Intel), iOS / iPadOS version, or Android version & device;
- How the client connects: LAN, Tailscale, or Cloudflare relay;
- Steps to reproduce, expected behavior, and actual behavior;
- Relevant logs (review them first to remove device names, tokens, or network addresses).

**Security issues** — anything allowing unauthorized connection, pairing, or unlock — should be reported privately via [GitHub Security Advisories](https://github.com/veil-remote/Veil/security/advisories/new) instead of a public issue.

## Repository layout

- `core/` — Shared Rust QUIC / ICE / Tailnet / DERP / UniFFI transport core (Apache-2.0)
- `packages/` — Shared Swift packages (`PinnaceProtocol`, `PinnaceCore`, `PinnaceHostKit`) (Apache-2.0)
- `host/` — macOS VeilHost application, camera extension, protocol spec (`host/Protocol/v1.md`) (Apache-2.0)
- `apps/ios/` — Native iOS / iPadOS Veil client (MIT)
- `apps/android/` — Native Android Veil client and Kotlin `:protocol` module (MIT)
- `apps/harmony/` — Reserved HarmonyOS Next client directory (MIT)

## Local development & tests

1. Build the Apple XCFramework once (or fetch a prebuilt archive with `scripts/fetch-prebuilt-core.sh`):

   ```sh
   zsh core/ffi/build-apple.sh
   ```

2. Run tests for the components you touched:

   ```sh
   # Rust transport core (includes shared golden vectors)
   (cd core && cargo test)

   # Shared Swift packages
   (cd packages/PinnaceProtocol && swift test)
   (cd packages/PinnaceCore && swift test)

   # macOS Host
   xcodebuild test -project host/PinnaceHost.xcodeproj -scheme PinnaceHost -destination 'platform=macOS'

   # iOS client (regenerate Xcode project after editing apps/ios/project.yml)
   (cd apps/ios && xcodegen generate)
   xcodebuild build -project apps/ios/PinnaceClient.xcodeproj -scheme PinnaceClient -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO

   # Android client
   (cd apps/android && ./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug)
   ```

3. Never commit local configuration or signing secrets (`Config/Local.xcconfig`, `config/local.properties`, `*.jks`, `*.keystore`, `*.p12`, `*.mobileprovision`, or `packages/PinnaceCore/pinnace_ffiFFI.xcframework/`).

## Protocol changes

[`host/Protocol/v1.md`](host/Protocol/v1.md) is the source of truth for the wire protocol. Update in the same PR:

- The spec in `host/Protocol/v1.md`;
- Swift models/codecs in `packages/PinnaceProtocol/`;
- Golden vectors regenerated with:
  ```sh
  (cd packages/PinnaceProtocol && PINNACE_WRITE_VECTORS=1 swift test --filter vectorsFileIsWhatTheSwiftEncodersWrite)
  ```
- Rust implementation in `core/` (so `cargo test` passes against `host/Protocol/vectors/v1.json`);
- Kotlin `:protocol` module in `apps/android/protocol/` when applicable.

## Release tagging

This monorepo publishes all three platforms together under unified `vX.Y.Z` release tags:

- `VeilHost-vX.Y.Z-macOS-universal.zip` — macOS VeilHost (Universal `arm64` + `x86_64`)
- `pinnace_ffiFFI-vX.Y.Z.xcframework.zip` (+ `.sha256`) — prebuilt Apple XCFramework for `scripts/fetch-prebuilt-core.sh`
- `Veil-vX.Y.Z-iOS-unsigned.ipa` — iOS / iPadOS Veil
- `Veil-vX.Y.Z-android-arm64-signed.apk` — Android Veil (`arm64-v8a`)

Legacy platform-prefixed tags (`host-v*`, `ios-v*`, `android-v*`) remain supported by the release workflows and `HostUpdater`.

## Licensing

By contributing, you agree that your contributions are licensed under the license governing the directory they modify:

- **Apache License 2.0** (`LICENSE-APACHE`) for `core/`, `packages/`, and `host/`;
- **MIT License** (`LICENSE-MIT`) for `apps/ios/`, `apps/android/` (excluding FFI artifacts generated from `core/`), and `apps/harmony/`.
