<p align="center">
  <img src="apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/Icon-1024.png" width="128" height="128" alt="Veil" />
</p>

<h1 align="center">Veil</h1>

<p align="center">
  Native remote Mac desktop monorepo — macOS Host (<strong>VeilHost</strong>), <strong>iOS / iPadOS</strong> &amp; <strong>Android</strong> clients, and the shared Rust QUIC / ICE / Tailnet transport core.
</p>

<p align="center">
  <a href="https://github.com/veil-remote/Veil/releases?q=host-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=host-v*&label=VeilHost" alt="VeilHost Release" /></a>
  <a href="https://github.com/veil-remote/Veil/releases?q=ios-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=ios-v*&label=iOS" alt="iOS Release" /></a>
  <a href="https://github.com/veil-remote/Veil/releases?q=android-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=android-v*&label=Android" alt="Android Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%26%20Apache%202.0-blue.svg" alt="License: MIT & Apache 2.0" /></a>
</p>

<p align="center">
  English | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="#downloads">Downloads</a> •
  <a href="#features">Features</a> •
  <a href="#repository-structure">Structure</a> •
  <a href="#building-from-source">Build</a> •
  <a href="#engineering-highlights">Highlights</a> •
  <a href="#licensing">Licensing</a>
</p>

| iPhone session | iPad full screen | External display | Face ID unlock |
|---|---|---|---|
| ![iPhone](docs/images/iphone-session.png) | ![iPad](docs/images/ipad-fullscreen.png) | ![External](docs/images/external-display.png) | ![Face ID](docs/images/face-id-unlock.jpg) |

## Downloads

This repository uses platform-prefixed release tags going forward: `host-v*`, `ios-v*`, and `android-v*` (future: `harmony-v*`). Earlier `v0.1.0` releases remain permanently available at their original links:

| Platform | Artifact | Current `v0.1.0` Download | Upcoming Monorepo Tag |
| --- | --- | --- | --- |
| **macOS Host (VeilHost)** | `VeilHost-*.zip` (macOS 15+, Apple silicon & Intel universal for new builds) | [VeilHost v0.1.0](https://github.com/veil-remote/VeilHost/releases/tag/v0.1.0) *(archived)* | `host-v*` in [Veil Releases](https://github.com/veil-remote/Veil/releases) |
| **iOS / iPadOS (Veil)** | `Veil-*-unsigned.ipa` (iOS 26+ / iPadOS 26+) | [Veil v0.1.0](https://github.com/veil-remote/Veil/releases/tag/v0.1.0) | `ios-v*` in [Veil Releases](https://github.com/veil-remote/Veil/releases) |
| **Android (Veil)** | `Veil-Android-*-arm64-v8a.apk` (Android 8.0+) | [Veil-Android v0.1.0](https://github.com/veil-remote/Veil-Android/releases/tag/v0.1.0) *(archived)* | `android-v*` in [Veil Releases](https://github.com/veil-remote/Veil/releases) |

> **Legacy repos archived:** [`veil-remote/VeilHost`](https://github.com/veil-remote/VeilHost) and [`veil-remote/Veil-Android`](https://github.com/veil-remote/Veil-Android) are archived read-only so all existing `v0.1.0` download URLs stay valid forever. Active development happens here in `veil-remote/Veil`.

## Features

- **Full desktop & single-window modes** — stream your complete Mac desktop safely via Tier 2 `CGMainDisplayID` capture (avoiding macOS hardware-mirroring deadlocks), drive an external display while your phone acts as a trackpad, or launch individual windows straight from the app library.
- **48 kHz Hi-Fi audio** — tap-only 48 kHz capture with lossless PCM16 on LAN, adaptive Opus over the internet, a reliable QUIC quality-first mode, host mute during remote playback, and automatic media pause on disconnect.
- **Native multi-platform input** — Apple Pencil pressure sensitivity, 120 Hz cursor shape sync, touchscreen and relative trackpad modes, Android `1×–4×` local viewport zoom with cursor edge follow, two-way image clipboard, and chunked file transfer.
- **Multi-path racing & remote access** — LAN, Tailscale, and Cloudflare TURN-over-TLS race to pick the fastest route, with `utun` proxy bypass (`IP_BOUND_IF` / `IPV6_BOUND_IF`), automatic reconnect, and Face ID / biometric approval for remote Mac authorization prompts.

## Repository Structure

```text
veil-remote/Veil/
├── core/               # [Apache-2.0] Shared Rust transport core (QUIC, ICE, Tailnet, DERP, UniFFI)
│   └── ffi/            # build-apple.sh (macOS universal + iOS) & build-android.sh (NDK r28+ 16 KB)
├── packages/           # [Apache-2.0] Shared Swift packages (single source of truth for macOS & iOS)
│   ├── PinnaceProtocol/
│   ├── PinnaceCore/    # Generated PinnaceFFI.swift tracked; .xcframework gitignored
│   └── PinnaceHostKit/
├── host/               # [Apache-2.0] macOS VeilHost app, camera extension, Protocol/v1.md & vectors
├── apps/
│   ├── ios/            # [MIT] iOS / iPadOS client (XcodeGen, links ../../packages/*)
│   ├── android/        # [MIT] Android client & Kotlin :protocol module (Gradle)
│   └── harmony/        # [MIT] Reserved for future HarmonyOS Next client
├── docs/               # Shared architecture docs, design spec, formal verification & screenshots
├── scripts/            # fetch-prebuilt-core.sh (download prebuilt XCFramework from host-v* releases)
└── .github/workflows/  # Path-filtered CI and tag-prefix Release workflows
```

## Quick Start & Building from Source

### Prerequisites

- **Apple builds (`host/`, `apps/ios/`)**: macOS 15+, Xcode 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen` for iOS), and Rust with targets:
  ```sh
  rustup target add aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
  ```
  *(Without Rust, once a `host-v*` release publishes an XCFramework archive, run `./scripts/fetch-prebuilt-core.sh`.)*
- **Android builds (`apps/android/`)**: JDK 17+ and Android SDK 35. Only needed when rebuilding `core/`: Rust + `cargo-ndk` + `aarch64-linux-android` + NDK r28+.

### 1. Build Shared Rust Core

```sh
# Apple XCFramework -> packages/PinnaceCore/pinnace_ffiFFI.xcframework (gitignored)
zsh core/ffi/build-apple.sh

# Android .so + Kotlin UniFFI bindings -> apps/android/app/src/main/{jniLibs,java}
bash core/ffi/build-android.sh

# Run Rust tests (against host/Protocol/vectors/v1.json)
(cd core && cargo test)
```

### 2. macOS Host (`host/`)

```sh
(cd packages/PinnaceProtocol && swift test)
(cd packages/PinnaceCore && swift test)
xcodebuild test -project host/PinnaceHost.xcodeproj -scheme PinnaceHost -destination 'platform=macOS'
```

Optional signing & Cloudflare OAuth config: copy `host/Config/Local.xcconfig.example` to `host/Config/Local.xcconfig`. See [`host/README.md`](host/README.md).

### 3. iOS / iPadOS Client (`apps/ios/`)

```sh
(cd apps/ios && xcodegen generate)
xcodebuild build -project apps/ios/PinnaceClient.xcodeproj -scheme PinnaceClient \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

Optional Cloudflare OAuth config: copy `apps/ios/Config/Local.xcconfig.example` to `apps/ios/Config/Local.xcconfig`. See [`apps/ios/README.md`](apps/ios/README.md).

### 4. Android Client (`apps/android/`)

```sh
(cd apps/android && ./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease)
```

Optional Cloudflare OAuth & signing config: copy `apps/android/config/local.properties.example` to `apps/android/config/local.properties`. See [`apps/android/README.md`](apps/android/README.md).

## Engineering Highlights

- **Formal verification (TLA+/TLC)** — core concurrency and session/audio/reconnect state machines are verified with TLA+ specifications and backed by automated regression tests; see [`docs/formal-verification.md`](docs/formal-verification.md).
- **Single protocol source of truth** — `packages/PinnaceProtocol/` eliminates drift between macOS and iOS, and both Rust (`core/tests/vectors.rs`) and Swift (`VectorsTests.swift`) validate against `host/Protocol/vectors/v1.json`.
- **Multi-path racing with proxy bypass** — simultaneous LAN, Tailscale, and Cloudflare TURN-over-TLS (`turn_tls`) connection racing with `socket2` interface binding to bypass userspace `utun` proxies.
- **High-fidelity audio & safe full-desktop capture** — tap-only 48 kHz capture with reliable QUIC transport mode and Tier 2 `CGMainDisplayID` capture.
- **Architecture & design docs** — see [`docs/design-spec.md`](docs/design-spec.md) and [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Relationship to PinnaceHost

`core/`, `packages/`, and `host/` are derivative works of the open-source [PinnaceHost](https://github.com/hiouttime/PinnaceHost) (v0.1.4, Apache License 2.0). They remain wire-compatible with baseline v0.1.4 while negotiating Veil enhancements via the `veil-ext/1` capability handshake.

## Licensing

| Directory | License | Notes |
| --- | --- | --- |
| `apps/ios/` | [MIT](apps/ios/LICENSE) | Native iOS / iPadOS client |
| `apps/android/` | [MIT](apps/android/LICENSE) | App source & Kotlin `:protocol` module (`libpinnace_ffi.so` & UniFFI bindings are Apache-2.0, see [`apps/android/NOTICE`](apps/android/NOTICE)) |
| `apps/harmony/` | [MIT](apps/harmony/LICENSE) | Reserved for future HarmonyOS Next client |
| `core/` | [Apache-2.0](core/LICENSE) | Shared Rust transport core (fork of PinnaceHost v0.1.4) |
| `packages/` | [Apache-2.0](packages/LICENSE) | Shared Swift packages (`PinnaceProtocol`, `PinnaceCore`, `PinnaceHostKit`) |
| `host/` | [Apache-2.0](host/LICENSE) | macOS VeilHost application (fork of PinnaceHost v0.1.4) |

See [`LICENSE`](LICENSE), [`LICENSE-MIT`](LICENSE-MIT), [`LICENSE-APACHE`](LICENSE-APACHE), [`NOTICE`](NOTICE), and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
