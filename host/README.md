# VeilHost (`host/`)

macOS host service for the [Veil](https://github.com/veil-remote/Veil) remote desktop monorepo.

- **License**: Apache License 2.0 (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE); derivative work of [PinnaceHost v0.1.4](https://github.com/hiouttime/PinnaceHost)).
- **Shared dependencies**: `../packages/PinnaceProtocol`, `../packages/PinnaceCore`, `../packages/PinnaceHostKit`, and `../core/`.

## Requirements

- macOS 15+ (Apple silicon & Intel universal build supported)
- Xcode 26+
- Rust toolchain (or run `../scripts/fetch-prebuilt-core.sh` to fetch a prebuilt XCFramework)

## Build & Test

From the monorepo root:

```sh
# 1. Build the Rust FFI XCFramework (macos-arm64_x86_64, ios-arm64, ios-arm64-simulator)
zsh core/ffi/build-apple.sh

# 2. Run unit tests (including HostUpdaterTests for host-v* tags)
xcodebuild test -project host/PinnaceHost.xcodeproj -scheme PinnaceHost -destination 'platform=macOS'

# 3. Universal Release build (arm64 + x86_64)
xcodebuild build -project host/PinnaceHost.xcodeproj -scheme PinnaceHost -configuration Release \
  -destination 'generic/platform=macOS' ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO
```

## Optional Local Configuration

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored) to configure `DEVELOPMENT_TEAM`, `PINNACE_BUNDLE_ID_PREFIX`, `PINNACE_HOST_ENTITLEMENTS`, `PINNACE_CLOUDFLARE_CLIENT_ID`, or `VEILHOST_EMBED_CAMERA`.

## Auto-Update Checks

`HostUpdater` queries `https://api.github.com/repos/veil-remote/Veil/releases?per_page=20`, filters strictly for non-draft, non-prerelease `host-v*` tags, and opens the validated GitHub release page (`canInstallInPlace = false`).

## Releases

- Upcoming macOS releases are published under `host-v*` tags at [`veil-remote/Veil/releases`](https://github.com/veil-remote/Veil/releases).
- Historical `v0.1.0` remains permanently available at [`veil-remote/VeilHost/releases/tag/v0.1.0`](https://github.com/veil-remote/VeilHost/releases/tag/v0.1.0).
