# Veil for iOS & iPadOS (`apps/ios/`)

Native iOS / iPadOS remote Mac desktop client in the [Veil](https://github.com/veil-remote/Veil) monorepo.

- **License**: MIT License (see [`LICENSE`](LICENSE)).
- **Shared dependencies**: `../../packages/PinnaceProtocol` and `../../packages/PinnaceCore` (Apache-2.0, built from `../../core/`).

## Requirements

- iOS 26+ / iPadOS 26+
- Xcode 26+ & [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Rust toolchain (or run `../../scripts/fetch-prebuilt-core.sh` once a `host-v*` prebuilt XCFramework is published)

## Build & Test

From the monorepo root:

```sh
# 1. Build the Apple XCFramework into packages/PinnaceCore/
zsh core/ffi/build-apple.sh

# 2. Generate Xcode project from apps/ios/project.yml
(cd apps/ios && xcodegen generate)

# 3. Build for iOS device (unsigned)
xcodebuild build -project apps/ios/PinnaceClient.xcodeproj -scheme PinnaceClient \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO

# 4. Run core simulator regression tests
xcodebuild test -project apps/ios/PinnaceClient.xcodeproj -scheme PinnaceClient \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:PinnaceClientTests/HighFidelityAudioAndFullDesktopTests \
  -only-testing:PinnaceClientTests/TLAFormalVerificationRegressionTests \
  -only-testing:PinnaceClientTests/GestureStateMachineTests \
  CODE_SIGNING_ALLOWED=NO
```

## Optional Local Configuration

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored) to set `PINNACE_CLOUDFLARE_CLIENT_ID` and `PINNACE_CLOUDFLARE_REDIRECT_URL` for one-click Cloudflare OAuth sign-in. Manual Cloudflare API Token entry works without it.

## Releases

- Upcoming iOS / iPadOS releases are published under `ios-v*` tags at [`veil-remote/Veil/releases`](https://github.com/veil-remote/Veil/releases).
- Historical `v0.1.0` remains permanently available at [`veil-remote/Veil/releases/tag/v0.1.0`](https://github.com/veil-remote/Veil/releases/tag/v0.1.0).
