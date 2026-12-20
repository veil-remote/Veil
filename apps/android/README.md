# Veil for Android (`apps/android/`)

Native Android remote Mac desktop client in the [Veil](https://github.com/veil-remote/Veil) monorepo.

- **License**: MIT License for app source code and `:protocol` module (see [`LICENSE`](LICENSE)); the compiled `libpinnace_ffi.so` library and generated UniFFI bindings under `app/src/main/java/uniffi/pinnace_ffi/` are built from `../../core/` and remain Apache-2.0 (see [`NOTICE`](NOTICE)).

## Requirements

- Android 8.0+ (API 26+), `arm64-v8a`
- JDK 17+, Android SDK 35 (build-tools `35.0.0`)
- Optional (only when rebuilding `core/`): Rust + `cargo-ndk` + `aarch64-linux-android` + Android NDK r28+ (for 16 KB ELF page alignment)

## Build & Test

From the monorepo root:

```sh
# Optional: rebuild libpinnace_ffi.so + UniFFI Kotlin bindings from core/
bash core/ffi/build-android.sh

# Run unit tests and build Debug & Release APKs
(cd apps/android && ./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease)
```

## Optional Local Configuration

Copy `config/local.properties.example` to `config/local.properties` (gitignored) to provide `VEIL_CLOUDFLARE_CLIENT_ID` or release signing keys (`VEIL_KEYSTORE_PATH`, `VEIL_KEYSTORE_PASSWORD`, `VEIL_KEY_ALIAS`, `VEIL_KEY_PASSWORD`). Equivalent environment variables are also supported for CI.

## Releases

- Upcoming Android releases are published under `android-v*` tags at [`veil-remote/Veil/releases`](https://github.com/veil-remote/Veil/releases).
- Historical `v0.1.0` remains permanently available at [`veil-remote/Veil-Android/releases/tag/v0.1.0`](https://github.com/veil-remote/Veil-Android/releases/tag/v0.1.0).
