# Third-Party Notices

This file lists third-party open-source dependencies used across the **Veil** monorepo (`https://github.com/veil-remote/Veil`):

- **`core/`**, **`packages/`**, **`host/`** — Apache License 2.0 (derivative work of [PinnaceHost v0.1.4](https://github.com/hiouttime/PinnaceHost)).
- **`apps/ios/`**, **`apps/android/`** (app & Kotlin `:protocol` module), **`apps/harmony/`** — MIT License.
- Compiled Android FFI binary (`apps/android/app/src/main/jniLibs/arm64-v8a/libpinnace_ffi.so`) and UniFFI bindings (`apps/android/app/src/main/java/uniffi/pinnace_ffi/pinnace_ffi.kt`) are built from `core/` (Apache License 2.0).

All third-party components remain subject to their respective licenses and copyright notices.

## Upstream Transport & Protocol Origin

| Component | Source | License | Notes |
| --- | --- | --- | --- |
| `PinnaceHost` v0.1.4 (`core/`, `packages/`, `host/`) | https://github.com/hiouttime/PinnaceHost | Apache-2.0 | Upstream base for the Rust transport core, Swift protocol/host packages, macOS host app, and protocol specification. |

## Vendored & Modified Rust Crates (`core/vendor/`)

| Crate | Version | License | Notes |
| --- | --- | --- | --- |
| `nix` | `0.26.4` | MIT | Patched in `core/vendor/nix` for Apple iOS `sockaddr_ctl` compatibility (see `core/vendor/nix/LICENSE`). |
| `webrtc-ice` | `0.17.3` | Apache-2.0 OR MIT | Patched in `core/vendor/webrtc-ice` for TURN permission / candidate pairing / probing behavior. |

## Key Statically Linked Cryptography & Networking Crates (`core/`)

| Crate | Version | License | Repository |
| --- | --- | --- | --- |
| `ring` | `0.17.14` | ISC / OpenSSL / BoringSSL (see crate LICENSE) | https://github.com/briansmith/ring |
| `quinn` | `0.11.12` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `quinn-proto` | `0.11.19` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `quinn-udp` | `0.5.16` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `rustls` | `0.23.46` | Apache-2.0 OR ISC OR MIT | https://github.com/rustls/rustls |
| `rustls-webpki` | `0.103.17` | ISC | https://github.com/rustls/webpki |
| `tokio` | `1.54.1` | MIT | https://github.com/tokio-rs/tokio |
| `tokio-rustls` | `0.26.6` | MIT OR Apache-2.0 | https://github.com/rustls/tokio-rustls |
| `rcgen` | `0.14.10` | MIT OR Apache-2.0 | https://github.com/rustls/rcgen |
| `socket2` | `0.6.5` | MIT OR Apache-2.0 | https://github.com/rust-lang/socket2 |
| `x25519-dalek` | `2.0.1` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek/tree/main/x25519-dalek |
| `uniffi` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `webrtc-ice` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/ice |
| `webrtc-util` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/util |
| `stun` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/stun |
| `turn` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/turn |
| `h2` | `0.4.21` | MIT | https://github.com/hyperium/h2 |
| `flate2` | `1.1.11` | MIT OR Apache-2.0 | https://github.com/rust-lang/flate2-rs |
| `webpki-roots` | `0.26.11` / `1.0.12` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |

> **Note on `ring`**: `ring` is distributed under a combination of ISC-style, OpenSSL, and BoringSSL licenses (derived from OpenSSL/BoringSSL). Please consult the `LICENSE` file in the `ring` crate distribution for the complete license texts.

## Swift Package Dependencies (`host/`)

| Package | Version | License | Repository |
| --- | --- | --- | --- |
| `PermissionFlow` | `2.9.1+` (resolved `2.11.4`) | MIT | https://github.com/jaywcjlove/PermissionFlow |

## Android & Kotlin Dependencies (`apps/android/`)

| Library | Version | License | Notes |
| --- | --- | --- | --- |
| Kotlin / Kotlin Compose Plugin | `2.1.0` | Apache-2.0 | Language runtime and compiler plugin |
| `org.jetbrains.kotlinx:kotlinx-coroutines-android` | `1.9.0` | Apache-2.0 | Asynchronous concurrency |
| `androidx.compose:compose-bom` (UI, Graphics, Animation, Foundation, Material 3, Material Icons Extended) | `2025.01.00` | Apache-2.0 | Declarative UI toolkit |
| `androidx.core:core-ktx` | `1.15.0` | Apache-2.0 | AndroidX core extensions |
| `androidx.activity:activity-compose` | `1.10.0` | Apache-2.0 | Edge-to-edge Activity & Compose host |
| `androidx.biometric:biometric` | `1.1.0` | Apache-2.0 | System biometric authentication prompt |
| `androidx.datastore:datastore-preferences` | `1.1.2` | Apache-2.0 | Local preferences storage |
| `dev.chrisbanes.haze:haze` | `1.5.2` | Apache-2.0 | Real-time frosted-glass blur effects |
| `net.java.dev.jna:jna` | `5.15.0` | Apache-2.0 OR LGPL-2.1 | Native library bridge used by UniFFI bindings (elected under Apache-2.0) |

### Android Test-Only Dependencies (not bundled in APK)

| Library | Version | License |
| --- | --- | --- |
| `org.junit.jupiter:junit-jupiter` | `5.11.4` | EPL-2.0 |
| `org.jetbrains.kotlinx:kotlinx-coroutines-test` | `1.9.0` | Apache-2.0 |
| `org.json:json` | `20240303` | JSON License |

## Complete Rust Crate Inventory (`core/Cargo.lock`)

Runtime and build dependencies resolved for `pinnace-core` and `pinnace-ffi` are pinned in [`core/Cargo.lock`](core/Cargo.lock); major direct and transitive crates include:

| Crate | Version | License | Repository |
| --- | --- | --- | --- |
| `adler2` | `2.0.1` | 0BSD OR MIT OR Apache-2.0 | https://github.com/oyvindln/adler2 |
| `aho-corasick` | `1.1.5` | Unlicense OR MIT | https://github.com/BurntSushi/aho-corasick |
| `anyhow` | `1.0.105` | MIT OR Apache-2.0 | https://github.com/dtolnay/anyhow |
| `arc-swap` | `1.9.5` | MIT OR Apache-2.0 | https://github.com/vorner/arc-swap |
| `askama` / `askama_derive` / `askama_macros` / `askama_parser` | `0.16.1` | MIT OR Apache-2.0 | https://github.com/askama-rs/askama |
| `asn1-rs` | `0.7.2` | MIT OR Apache-2.0 | https://github.com/rusticata/asn1-rs.git |
| `async-trait` | `0.1.92` | MIT OR Apache-2.0 | https://github.com/dtolnay/async-trait |
| `atomic-waker` | `1.1.2` | Apache-2.0 OR MIT | https://github.com/smol-rs/atomic-waker |
| `base64` | `0.22.1` / `0.23.1` | MIT OR Apache-2.0 | https://github.com/marshallpierce/rust-base64 |
| `blake2` | `0.10.6` | MIT OR Apache-2.0 | https://github.com/RustCrypto/hashes |
| `bytes` | `1.12.2` | MIT | https://github.com/tokio-rs/bytes |
| `cc` | `1.12.0` | MIT OR Apache-2.0 | https://github.com/rust-lang/cc-rs |
| `cfg-if` | `1.0.5` | MIT OR Apache-2.0 | https://github.com/rust-lang/cfg-if |
| `chacha20` | `0.10.2` | MIT OR Apache-2.0 | https://github.com/RustCrypto/stream-ciphers |
| `crc` / `crc-catalog` | `3.4.0` / `2.5.0` | MIT OR Apache-2.0 | https://github.com/mrhooray/crc-rs.git |
| `crc32fast` | `1.5.6` | MIT OR Apache-2.0 | https://github.com/srijs/rust-crc32fast |
| `curve25519-dalek` | `4.1.3` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek |
| `der-parser` | `10.0.0` | MIT OR Apache-2.0 | https://github.com/rusticata/der-parser.git |
| `digest` | `0.10.7` | MIT OR Apache-2.0 | https://github.com/RustCrypto/traits |
| `flate2` | `1.1.11` | MIT OR Apache-2.0 | https://github.com/rust-lang/flate2-rs |
| `futures` (+ `futures-*` crates) | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `getrandom` | `0.2.17` / `0.3.4` / `0.4.3` | MIT OR Apache-2.0 | https://github.com/rust-random/getrandom |
| `h2` | `0.4.21` | MIT | https://github.com/hyperium/h2 |
| `hex` | `0.4.3` | MIT OR Apache-2.0 | https://github.com/KokaKiwi/rust-hex |
| `http` | `1.6.0` | MIT OR Apache-2.0 | https://github.com/hyperium/http |
| `ipnet` | `2.12.3` | MIT OR Apache-2.0 | https://github.com/krisprice/ipnet |
| `itoa` | `1.0.19` | MIT OR Apache-2.0 | https://github.com/dtolnay/itoa |
| `libc` | `0.2.191` | MIT OR Apache-2.0 | https://github.com/rust-lang/libc |
| `log` | `0.4.35` | MIT OR Apache-2.0 | https://github.com/rust-lang/log |
| `memchr` | `2.8.3` | Unlicense OR MIT | https://github.com/BurntSushi/memchr |
| `mio` | `1.2.5` | MIT | https://github.com/tokio-rs/mio |
| `nix` | `0.26.4` | MIT | https://github.com/nix-rust/nix |
| `parking_lot` | `0.12.5` | MIT OR Apache-2.0 | https://github.com/Amanieu/parking_lot |
| `pem` | `4.0.0` | MIT | https://github.com/jcreekmore/pem-rs.git |
| `poly1305` | `0.8.0` | Apache-2.0 OR MIT | https://github.com/RustCrypto/universal-hashes |
| `quinn` (+ `quinn-proto`, `quinn-udp`) | `0.11.12` / `0.11.19` / `0.5.16` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `rand` | `0.9.5` / `0.10.4` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rcgen` | `0.14.10` | MIT OR Apache-2.0 | https://github.com/rustls/rcgen |
| `regex` (+ `regex-automata`, `regex-lite`, `regex-syntax`) | `1.13.2` | MIT OR Apache-2.0 | https://github.com/rust-lang/regex |
| `ring` | `0.17.14` | ISC / OpenSSL / BoringSSL | https://github.com/briansmith/ring |
| `rustls` | `0.23.46` | Apache-2.0 OR ISC OR MIT | https://github.com/rustls/rustls |
| `rustls-pki-types` | `1.16.0` | MIT OR Apache-2.0 | https://github.com/rustls/pki-types |
| `rustls-webpki` | `0.103.17` | ISC | https://github.com/rustls/webpki |
| `serde` (+ `serde_core`, `serde_derive`, `serde_json`) | `1.0.229` / `1.0.154` | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
| `socket2` | `0.5.10` / `0.6.5` | MIT OR Apache-2.0 | https://github.com/rust-lang/socket2 |
| `stun` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/stun |
| `subtle` | `2.6.1` | BSD-3-Clause | https://github.com/dalek-cryptography/subtle |
| `thiserror` | `1.0.69` / `2.0.21` | MIT OR Apache-2.0 | https://github.com/dtolnay/thiserror |
| `time` | `0.3.55` | MIT OR Apache-2.0 | https://github.com/time-rs/time |
| `tokio` (+ `tokio-rustls`, `tokio-util`) | `1.54.1` / `0.26.6` / `0.7.20` | MIT | https://github.com/tokio-rs/tokio |
| `turn` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/turn |
| `uniffi` (+ `uniffi_bindgen`, `uniffi_core`, `uniffi_macros`, `uniffi_meta`, `uniffi_pipeline`, `uniffi_udl`) | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `url` | `2.5.9` | MIT OR Apache-2.0 | https://github.com/servo/rust-url |
| `webpki-roots` | `0.26.11` / `1.0.12` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |
| `webrtc-ice` / `webrtc-mdns` / `webrtc-util` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc |
| `x25519-dalek` | `2.0.1` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek |
| `x509-parser` | `0.18.1` | MIT OR Apache-2.0 | https://github.com/rusticata/x509-parser.git |
| `zeroize` | `1.9.2` | Apache-2.0 OR MIT | https://github.com/RustCrypto/utils |
| `zlib-rs` | `0.6.9` | Zlib | https://github.com/trifectatechfoundation/zlib-rs |
