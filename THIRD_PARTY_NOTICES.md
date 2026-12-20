# Third-Party Notices

This file lists third-party open-source dependencies statically linked or integrated by **VeilHost** (a derivative work of PinnaceHost v0.1.4, licensed under the Apache License, Version 2.0) and shared by Veil clients using the same `Core/` Rust library.

All third-party components remain subject to their respective licenses and copyright notices.

## Vendored & Modified Rust Crates (`Core/vendor/`)

| Crate | Version | License | Notes |
| --- | --- | --- | --- |
| `nix` | `0.26.4` | MIT | Patched in `Core/vendor/nix` for Apple iOS `sockaddr_ctl` compatibility (see `Core/vendor/nix/LICENSE`). |
| `webrtc-ice` | `0.17.3` | Apache-2.0 OR MIT | Patched in `Core/vendor/webrtc-ice` for TURN permission / candidate pairing / probing behavior (see `LICENSE-APACHE` and `LICENSE-MIT`). |

## Key Statically Linked Cryptography & Networking Crates

The following crates are highlighted because they provide core cryptography, TLS/QUIC transport, ICE/STUN/TURN, HTTP/2, compression, or FFI binding functionality:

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
| `x25519-dalek` | `2.0.1` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek/tree/main/x25519-dalek |
| `uniffi` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `webrtc-ice` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/ice |
| `webrtc-util` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/util |
| `stun` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/stun |
| `turn` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/turn |
| `h2` | `0.4.21` | MIT | https://github.com/hyperium/h2 |
| `flate2` | `1.1.11` | MIT OR Apache-2.0 | https://github.com/rust-lang/flate2-rs |
| `webpki-roots` | `0.26.11` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |
| `webpki-roots` | `1.0.12` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |

> **Note on `ring`**: `ring` is distributed under a combination of ISC-style, OpenSSL, and BoringSSL licenses (derived from OpenSSL/BoringSSL). Please consult the `LICENSE` file in the `ring` crate distribution for the complete license texts.

## Swift Package Dependencies (Host)

| Package | Version | License | Repository |
| --- | --- | --- | --- |
| `PermissionFlow` | `2.9.1+` (resolved `2.11.4`) | MIT | https://github.com/jaywcjlove/PermissionFlow |

## Complete Rust Crate Inventory (273 crates from `Core/Cargo.lock`)

Runtime and build dependencies resolved for `pinnace-core` and `pinnace-ffi` (excluding dev-only dependencies and workspace crates):

| Crate | Version | License | Repository |
| --- | --- | --- | --- |
| `adler2` | `2.0.1` | 0BSD OR MIT OR Apache-2.0 | https://github.com/oyvindln/adler2 |
| `aho-corasick` | `1.1.5` | Unlicense OR MIT | https://github.com/BurntSushi/aho-corasick |
| `anyhow` | `1.0.105` | MIT OR Apache-2.0 | https://github.com/dtolnay/anyhow |
| `arc-swap` | `1.9.5` | MIT OR Apache-2.0 | https://github.com/vorner/arc-swap |
| `askama` | `0.16.1` | MIT OR Apache-2.0 | https://github.com/askama-rs/askama |
| `askama_derive` | `0.16.1` | MIT OR Apache-2.0 | https://github.com/askama-rs/askama |
| `askama_macros` | `0.16.1` | MIT OR Apache-2.0 | https://github.com/askama-rs/askama |
| `askama_parser` | `0.16.1` | MIT OR Apache-2.0 | https://github.com/askama-rs/askama |
| `asn1-rs` | `0.7.2` | MIT OR Apache-2.0 | https://github.com/rusticata/asn1-rs.git |
| `asn1-rs-derive` | `0.6.0` | MIT OR Apache-2.0 | https://github.com/rusticata/asn1-rs.git |
| `asn1-rs-impl` | `0.2.0` | MIT/Apache-2.0 | https://github.com/rusticata/asn1-rs.git |
| `async-trait` | `0.1.92` | MIT OR Apache-2.0 | https://github.com/dtolnay/async-trait |
| `atomic-waker` | `1.1.2` | Apache-2.0 OR MIT | https://github.com/smol-rs/atomic-waker |
| `autocfg` | `1.5.1` | Apache-2.0 OR MIT | https://github.com/cuviper/autocfg |
| `base64` | `0.22.1` | MIT OR Apache-2.0 | https://github.com/marshallpierce/rust-base64 |
| `base64` | `0.23.1` | MIT OR Apache-2.0 | https://github.com/marshallpierce/rust-base64 |
| `basic-toml` | `0.1.10` | MIT OR Apache-2.0 | https://github.com/dtolnay/basic-toml |
| `bit-vec` | `0.9.1` | Apache-2.0 OR MIT | https://github.com/contain-rs/bit-vec |
| `bitflags` | `1.3.2` | MIT/Apache-2.0 | https://github.com/bitflags/bitflags |
| `bitflags` | `2.13.2` | MIT OR Apache-2.0 | https://github.com/bitflags/bitflags |
| `blake2` | `0.10.6` | MIT OR Apache-2.0 | https://github.com/RustCrypto/hashes |
| `block-buffer` | `0.10.4` | MIT OR Apache-2.0 | https://github.com/RustCrypto/utils |
| `bumpalo` | `3.20.4` | MIT OR Apache-2.0 | https://github.com/fitzgen/bumpalo |
| `bytes` | `1.12.2` | MIT | https://github.com/tokio-rs/bytes |
| `camino` | `1.2.6` | MIT OR Apache-2.0 | https://github.com/camino-rs/camino |
| `cargo-platform` | `0.3.3` | MIT OR Apache-2.0 | https://github.com/rust-lang/cargo |
| `cargo_metadata` | `0.23.1` | MIT | https://github.com/oli-obk/cargo_metadata |
| `cc` | `1.12.0` | MIT OR Apache-2.0 | https://github.com/rust-lang/cc-rs |
| `cfg-if` | `1.0.5` | MIT OR Apache-2.0 | https://github.com/rust-lang/cfg-if |
| `cfg_aliases` | `0.2.2` | MIT | https://github.com/katharostech/cfg_aliases |
| `chacha20` | `0.10.2` | MIT OR Apache-2.0 | https://github.com/RustCrypto/stream-ciphers |
| `codespan-reporting` | `0.13.1` | Apache-2.0 | https://github.com/brendanzab/codespan |
| `cpufeatures` | `0.2.17` | MIT OR Apache-2.0 | https://github.com/RustCrypto/utils |
| `cpufeatures` | `0.3.1` | MIT OR Apache-2.0 | https://github.com/RustCrypto/utils |
| `crc` | `3.4.0` | MIT OR Apache-2.0 | https://github.com/mrhooray/crc-rs.git |
| `crc-catalog` | `2.5.0` | MIT OR Apache-2.0 | https://github.com/akhilles/crc-catalog.git |
| `crc32fast` | `1.5.6` | MIT OR Apache-2.0 | https://github.com/srijs/rust-crc32fast |
| `crypto-common` | `0.1.7` | MIT OR Apache-2.0 | https://github.com/RustCrypto/traits |
| `curve25519-dalek` | `4.1.3` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek/tree/main/curve25519-dalek |
| `curve25519-dalek-derive` | `0.1.1` | MIT/Apache-2.0 | https://github.com/dalek-cryptography/curve25519-dalek |
| `data-encoding` | `2.11.1` | MIT | https://github.com/ia0/data-encoding |
| `der-parser` | `10.0.0` | MIT OR Apache-2.0 | https://github.com/rusticata/der-parser.git |
| `deranged` | `0.5.9` | MIT OR Apache-2.0 | https://github.com/jhpratt/deranged |
| `digest` | `0.10.7` | MIT OR Apache-2.0 | https://github.com/RustCrypto/traits |
| `displaydoc` | `0.2.7` | MIT OR Apache-2.0 | https://github.com/yaahc/displaydoc |
| `equivalent` | `1.0.3` | Apache-2.0 OR MIT | https://github.com/indexmap-rs/equivalent |
| `errno` | `0.3.15` | MIT OR Apache-2.0 | https://github.com/lambda-fairy/rust-errno |
| `fastrand` | `2.5.0` | Apache-2.0 OR MIT | https://github.com/smol-rs/fastrand |
| `fiat-crypto` | `0.2.9` | MIT OR Apache-2.0 OR BSD-1-Clause | https://github.com/mit-plv/fiat-crypto |
| `find-msvc-tools` | `0.1.16` | MIT OR Apache-2.0 | https://github.com/rust-lang/cc-rs |
| `flate2` | `1.1.11` | MIT OR Apache-2.0 | https://github.com/rust-lang/flate2-rs |
| `fnv` | `1.0.7` | Apache-2.0 / MIT | https://github.com/servo/rust-fnv |
| `form_urlencoded` | `1.2.3` | MIT OR Apache-2.0 | https://github.com/servo/rust-url |
| `fs-err` | `3.3.2` | MIT OR Apache-2.0 | https://github.com/andrewhickman/fs-err |
| `futures` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-channel` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-core` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-executor` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-io` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-macro` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-sink` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-task` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `futures-util` | `0.3.34` | MIT OR Apache-2.0 | https://github.com/rust-lang/futures-rs |
| `generic-array` | `0.14.7` | MIT | https://github.com/fizyk20/generic-array.git |
| `getrandom` | `0.2.17` | MIT OR Apache-2.0 | https://github.com/rust-random/getrandom |
| `getrandom` | `0.3.4` | MIT OR Apache-2.0 | https://github.com/rust-random/getrandom |
| `getrandom` | `0.4.3` | MIT OR Apache-2.0 | https://github.com/rust-random/getrandom |
| `glob` | `0.3.4` | MIT OR Apache-2.0 | https://github.com/rust-lang/glob |
| `goblin` | `0.8.2` | MIT | https://github.com/m4b/goblin |
| `h2` | `0.4.21` | MIT | https://github.com/hyperium/h2 |
| `hashbrown` | `0.17.2` | MIT OR Apache-2.0 | https://github.com/rust-lang/hashbrown |
| `heck` | `0.5.0` | MIT OR Apache-2.0 | https://github.com/withoutboats/heck |
| `hex` | `0.4.3` | MIT OR Apache-2.0 | https://github.com/KokaKiwi/rust-hex |
| `http` | `1.6.0` | MIT OR Apache-2.0 | https://github.com/hyperium/http |
| `icu_collections` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_locale_core` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_normalizer` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_normalizer_data` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_properties` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_properties_data` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `icu_provider` | `2.4.0` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `idna` | `1.1.0` | MIT OR Apache-2.0 | https://github.com/servo/rust-url/ |
| `idna_adapter` | `1.2.2` | Apache-2.0 OR MIT | https://github.com/hsivonen/idna_adapter |
| `indexmap` | `2.14.2` | Apache-2.0 OR MIT | https://github.com/indexmap-rs/indexmap |
| `ipnet` | `2.12.3` | MIT OR Apache-2.0 | https://github.com/krisprice/ipnet |
| `itoa` | `1.0.19` | MIT OR Apache-2.0 | https://github.com/dtolnay/itoa |
| `js-sys` | `0.3.107` | MIT OR Apache-2.0 | https://github.com/wasm-bindgen/wasm-bindgen/tree/master/crates/js-sys |
| `lazy_static` | `1.5.1` | MIT OR Apache-2.0 | https://github.com/rust-lang-nursery/lazy-static.rs |
| `libc` | `0.2.191` | MIT OR Apache-2.0 | https://github.com/rust-lang/libc |
| `linux-raw-sys` | `0.12.1` | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | https://github.com/sunfishcode/linux-raw-sys |
| `litemap` | `0.8.3` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `lock_api` | `0.4.14` | MIT OR Apache-2.0 | https://github.com/Amanieu/parking_lot |
| `log` | `0.4.35` | MIT OR Apache-2.0 | https://github.com/rust-lang/log |
| `lru-slab` | `0.1.3` | MIT OR Apache-2.0 OR Zlib | https://github.com/Ralith/lru-slab |
| `md-5` | `0.10.6` | MIT OR Apache-2.0 | https://github.com/RustCrypto/hashes |
| `memchr` | `2.8.3` | Unlicense OR MIT | https://github.com/BurntSushi/memchr |
| `memoffset` | `0.7.1` | MIT | https://github.com/Gilnaa/memoffset |
| `minimal-lexical` | `0.2.1` | MIT/Apache-2.0 | https://github.com/Alexhuszagh/minimal-lexical |
| `miniz_oxide` | `0.9.1` | MIT OR Zlib OR Apache-2.0 | https://github.com/Frommi/miniz_oxide/tree/master/miniz_oxide |
| `mio` | `1.2.5` | MIT | https://github.com/tokio-rs/mio |
| `nix` | `0.26.4` | MIT | https://github.com/nix-rust/nix |
| `nom` | `7.1.3` | MIT | https://github.com/Geal/nom |
| `num-bigint` | `0.4.8` | MIT OR Apache-2.0 | https://github.com/rust-num/num-bigint |
| `num-conv` | `0.2.2` | MIT OR Apache-2.0 | https://github.com/jhpratt/num-conv |
| `num-integer` | `0.1.47` | MIT OR Apache-2.0 | https://github.com/rust-num/num-integer |
| `num-traits` | `0.2.19` | MIT OR Apache-2.0 | https://github.com/rust-num/num-traits |
| `oid-registry` | `0.8.1` | MIT OR Apache-2.0 | https://github.com/rusticata/oid-registry.git |
| `once_cell` | `1.21.4` | MIT OR Apache-2.0 | https://github.com/matklad/once_cell |
| `opaque-debug` | `0.3.1` | MIT OR Apache-2.0 | https://github.com/RustCrypto/utils |
| `parking_lot` | `0.12.5` | MIT OR Apache-2.0 | https://github.com/Amanieu/parking_lot |
| `parking_lot_core` | `0.9.12` | MIT OR Apache-2.0 | https://github.com/Amanieu/parking_lot |
| `pem` | `4.0.0` | MIT | https://github.com/jcreekmore/pem-rs.git |
| `percent-encoding` | `2.3.2` | MIT OR Apache-2.0 | https://github.com/servo/rust-url/ |
| `pin-project-lite` | `0.2.18` | Apache-2.0 OR MIT | https://github.com/taiki-e/pin-project-lite |
| `pin-utils` | `0.1.1` | MIT OR Apache-2.0 | https://github.com/rust-lang/pin-utils |
| `plain` | `0.2.3` | MIT/Apache-2.0 | https://github.com/randomites/plain |
| `poly1305` | `0.8.0` | Apache-2.0 OR MIT | https://github.com/RustCrypto/universal-hashes |
| `portable-atomic` | `1.15.0` | Apache-2.0 OR MIT | https://github.com/taiki-e/portable-atomic |
| `potential_utf` | `0.1.6` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `powerfmt` | `0.2.1` | MIT OR Apache-2.0 | https://github.com/jhpratt/powerfmt |
| `ppv-lite86` | `0.2.21` | MIT OR Apache-2.0 | https://github.com/cryptocorrosion/cryptocorrosion |
| `precis-core` | `0.1.11` | MIT/Apache-2.0 | https://github.com/sancane/precis |
| `precis-profiles` | `0.1.13` | MIT/Apache-2.0 | https://github.com/sancane/precis |
| `precis-tools` | `0.1.10` | MIT/Apache-2.0 | https://github.com/sancane/precis |
| `proc-macro2` | `1.0.107` | MIT OR Apache-2.0 | https://github.com/dtolnay/proc-macro2 |
| `quinn` | `0.11.12` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `quinn-proto` | `0.11.19` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `quinn-udp` | `0.5.16` | MIT OR Apache-2.0 | https://github.com/quinn-rs/quinn |
| `quote` | `1.0.47` | MIT OR Apache-2.0 | https://github.com/dtolnay/quote |
| `r-efi` | `5.3.0` | MIT OR Apache-2.0 OR LGPL-2.1-or-later | https://github.com/r-efi/r-efi |
| `r-efi` | `6.0.0` | MIT OR Apache-2.0 OR LGPL-2.1-or-later | https://github.com/r-efi/r-efi |
| `rand` | `0.10.4` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rand` | `0.9.5` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rand_chacha` | `0.9.0` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rand_core` | `0.10.1` | MIT OR Apache-2.0 | https://github.com/rust-random/rand_core |
| `rand_core` | `0.6.4` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rand_core` | `0.9.5` | MIT OR Apache-2.0 | https://github.com/rust-random/rand |
| `rand_pcg` | `0.10.3` | MIT OR Apache-2.0 | https://github.com/rust-random/rngs |
| `rcgen` | `0.14.10` | MIT OR Apache-2.0 | https://github.com/rustls/rcgen |
| `redox_syscall` | `0.5.18` | MIT | https://gitlab.redox-os.org/redox-os/syscall |
| `regex` | `1.13.2` | MIT OR Apache-2.0 | https://github.com/rust-lang/regex |
| `regex-automata` | `0.4.19` | MIT OR Apache-2.0 | https://github.com/rust-lang/regex |
| `regex-lite` | `0.1.9` | MIT OR Apache-2.0 | https://github.com/rust-lang/regex |
| `regex-syntax` | `0.8.12` | MIT OR Apache-2.0 | https://github.com/rust-lang/regex |
| `ring` | `0.17.14` | ISC / OpenSSL / BoringSSL (see crate LICENSE) | https://github.com/briansmith/ring |
| `rustc-hash` | `2.1.3` | Apache-2.0 OR MIT | https://github.com/rust-lang/rustc-hash |
| `rustc_version` | `0.4.1` | MIT OR Apache-2.0 | https://github.com/djc/rustc-version-rs |
| `rusticata-macros` | `4.1.0` | MIT/Apache-2.0 | https://github.com/rusticata/rusticata-macros.git |
| `rustix` | `1.1.6` | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | https://github.com/bytecodealliance/rustix |
| `rustls` | `0.23.46` | Apache-2.0 OR ISC OR MIT | https://github.com/rustls/rustls |
| `rustls-pki-types` | `1.16.0` | MIT OR Apache-2.0 | https://github.com/rustls/pki-types |
| `rustls-webpki` | `0.103.17` | ISC | https://github.com/rustls/webpki |
| `rustversion` | `1.0.23` | MIT OR Apache-2.0 | https://github.com/dtolnay/rustversion |
| `scopeguard` | `1.2.0` | MIT OR Apache-2.0 | https://github.com/bluss/scopeguard |
| `scroll` | `0.12.0` | MIT | https://github.com/m4b/scroll |
| `scroll_derive` | `0.12.1` | MIT | https://github.com/m4b/scroll |
| `semver` | `1.0.28` | MIT OR Apache-2.0 | https://github.com/dtolnay/semver |
| `serde` | `1.0.229` | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
| `serde_core` | `1.0.229` | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
| `serde_derive` | `1.0.229` | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
| `serde_json` | `1.0.154` | MIT OR Apache-2.0 | https://github.com/serde-rs/json |
| `serde_spanned` | `1.1.3` | MIT OR Apache-2.0 | https://github.com/toml-rs/toml |
| `shlex` | `2.0.1` | MIT OR Apache-2.0 | https://github.com/comex/rust-shlex |
| `signal-hook-registry` | `1.4.8` | MIT OR Apache-2.0 | https://github.com/vorner/signal-hook |
| `simd-adler32` | `0.3.10` | MIT | https://github.com/mcountryman/simd-adler32 |
| `siphasher` | `1.0.4` | MIT OR Apache-2.0 | https://github.com/jedisct1/rust-siphash |
| `slab` | `0.4.12` | MIT | https://github.com/tokio-rs/slab |
| `smallvec` | `1.16.6` | MIT OR Apache-2.0 | https://github.com/smallvec/smallvec |
| `smawk` | `0.3.3` | MIT | https://github.com/mgeisler/smawk |
| `socket2` | `0.5.10` | MIT OR Apache-2.0 | https://github.com/rust-lang/socket2 |
| `socket2` | `0.6.5` | MIT OR Apache-2.0 | https://github.com/rust-lang/socket2 |
| `stable_deref_trait` | `1.2.1` | MIT OR Apache-2.0 | https://github.com/storyyeller/stable_deref_trait |
| `static_assertions` | `1.1.0` | MIT OR Apache-2.0 | https://github.com/nvzqz/static-assertions-rs |
| `stun` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/stun |
| `subtle` | `2.6.1` | BSD-3-Clause | https://github.com/dalek-cryptography/subtle |
| `syn` | `2.0.119` | MIT OR Apache-2.0 | https://github.com/dtolnay/syn |
| `syn` | `3.0.10` | MIT OR Apache-2.0 | https://github.com/dtolnay/syn |
| `synstructure` | `0.13.2` | MIT | https://github.com/mystor/synstructure |
| `synstructure` | `0.14.0` | MIT | https://github.com/mystor/synstructure |
| `target-lexicon` | `0.13.6` | Apache-2.0 WITH LLVM-exception | https://github.com/bytecodealliance/target-lexicon |
| `tempfile` | `3.27.0` | MIT OR Apache-2.0 | https://github.com/Stebalien/tempfile |
| `termcolor` | `1.4.1` | Unlicense OR MIT | https://github.com/BurntSushi/termcolor |
| `textwrap` | `0.16.4` | MIT | https://github.com/mgeisler/textwrap |
| `thiserror` | `1.0.69` | MIT OR Apache-2.0 | https://github.com/dtolnay/thiserror |
| `thiserror` | `2.0.21` | MIT OR Apache-2.0 | https://github.com/dtolnay/thiserror |
| `thiserror-impl` | `1.0.69` | MIT OR Apache-2.0 | https://github.com/dtolnay/thiserror |
| `thiserror-impl` | `2.0.21` | MIT OR Apache-2.0 | https://github.com/dtolnay/thiserror |
| `time` | `0.3.55` | MIT OR Apache-2.0 | https://github.com/time-rs/time |
| `time-core` | `0.1.9` | MIT OR Apache-2.0 | https://github.com/time-rs/time |
| `time-macros` | `0.2.32` | MIT OR Apache-2.0 | https://github.com/time-rs/time |
| `tinystr` | `0.8.5` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `tinyvec` | `1.13.3` | Zlib OR Apache-2.0 OR MIT | https://github.com/Lokathor/tinyvec |
| `tokio` | `1.54.1` | MIT | https://github.com/tokio-rs/tokio |
| `tokio-macros` | `2.7.2` | MIT | https://github.com/tokio-rs/tokio |
| `tokio-rustls` | `0.26.6` | MIT OR Apache-2.0 | https://github.com/rustls/tokio-rustls |
| `tokio-util` | `0.7.20` | MIT | https://github.com/tokio-rs/tokio |
| `toml` | `1.2.3+spec-1.1.0` | MIT OR Apache-2.0 | https://github.com/toml-rs/toml |
| `toml_datetime` | `1.1.3+spec-1.1.0` | MIT OR Apache-2.0 | https://github.com/toml-rs/toml |
| `toml_parser` | `1.1.7+spec-1.1.0` | MIT OR Apache-2.0 | https://github.com/toml-rs/toml |
| `toml_writer` | `1.2.0+spec-1.1.0` | MIT OR Apache-2.0 | https://github.com/toml-rs/toml |
| `tracing` | `0.1.44` | MIT | https://github.com/tokio-rs/tracing |
| `tracing-core` | `0.1.36` | MIT | https://github.com/tokio-rs/tracing |
| `turn` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/turn |
| `typenum` | `1.20.1` | MIT OR Apache-2.0 | https://github.com/paholg/typenum |
| `ucd-parse` | `0.1.14` | MIT OR Apache-2.0 | https://github.com/BurntSushi/ucd-generate |
| `unicode-ident` | `1.0.27` | (MIT OR Apache-2.0) AND Unicode-3.0 | https://github.com/dtolnay/unicode-ident |
| `unicode-normalization` | `0.1.26` | (MIT OR Apache-2.0) AND Unicode-3.0 | https://github.com/unicode-rs/unicode-normalization |
| `unicode-width` | `0.2.3` | MIT OR Apache-2.0 | https://github.com/unicode-rs/unicode-width |
| `uniffi` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_bindgen` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_core` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_internal_macros` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_macros` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_meta` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_parse_rs` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_pipeline` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `uniffi_udl` | `0.33.0` | MPL-2.0 | https://github.com/mozilla/uniffi-rs |
| `universal-hash` | `0.5.1` | MIT OR Apache-2.0 | https://github.com/RustCrypto/traits |
| `untrusted` | `0.9.0` | ISC | https://github.com/briansmith/untrusted |
| `url` | `2.5.9` | MIT OR Apache-2.0 | https://github.com/servo/rust-url |
| `utf8_iter` | `1.1.0` | Apache-2.0 OR MIT | https://github.com/hsivonen/utf8_iter |
| `utf_types` | `1.0.0` | Apache-2.0 OR MIT | https://github.com/hsivonen/utf_types |
| `uuid` | `1.29.3` | Apache-2.0 OR MIT | https://github.com/uuid-rs/uuid |
| `version_check` | `0.9.5` | MIT/Apache-2.0 | https://github.com/SergioBenitez/version_check |
| `waitgroup` | `0.1.2` | Apache-2.0 | https://github.com/laizy/waitgroup-rs |
| `wasi` | `0.11.1+wasi-snapshot-preview1` | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | https://github.com/bytecodealliance/wasi |
| `wasip2` | `1.0.4+wasi-0.2.12` | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | https://github.com/bytecodealliance/wasi-rs |
| `wasm-bindgen` | `0.2.130` | MIT OR Apache-2.0 | https://github.com/wasm-bindgen/wasm-bindgen |
| `wasm-bindgen-macro` | `0.2.130` | MIT OR Apache-2.0 | https://github.com/wasm-bindgen/wasm-bindgen/tree/master/crates/macro |
| `wasm-bindgen-macro-support` | `0.2.130` | MIT OR Apache-2.0 | https://github.com/wasm-bindgen/wasm-bindgen/tree/main/crates/macro-support |
| `wasm-bindgen-shared` | `0.2.130` | MIT OR Apache-2.0 | https://github.com/wasm-bindgen/wasm-bindgen/tree/master/crates/shared |
| `web-time` | `1.1.0` | MIT OR Apache-2.0 | https://github.com/daxpedda/web-time |
| `webpki-roots` | `0.26.11` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |
| `webpki-roots` | `1.0.12` | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |
| `webrtc-ice` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/ice |
| `webrtc-mdns` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/mdns |
| `webrtc-util` | `0.17.3` | MIT/Apache-2.0 | https://github.com/webrtc-rs/webrtc/tree/master/util |
| `weedle2` | `5.0.0` | MIT | https://github.com/mozilla/uniffi-rs |
| `winapi` | `0.3.9` | MIT/Apache-2.0 | https://github.com/retep998/winapi-rs |
| `winapi-i686-pc-windows-gnu` | `0.4.0` | MIT/Apache-2.0 | https://github.com/retep998/winapi-rs |
| `winapi-util` | `0.1.11` | Unlicense OR MIT | https://github.com/BurntSushi/winapi-util |
| `winapi-x86_64-pc-windows-gnu` | `0.4.0` | MIT/Apache-2.0 | https://github.com/retep998/winapi-rs |
| `windows-link` | `0.2.1` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows-sys` | `0.52.0` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows-sys` | `0.61.2` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows-targets` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_aarch64_gnullvm` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_aarch64_msvc` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_i686_gnu` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_i686_gnullvm` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_i686_msvc` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_x86_64_gnu` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_x86_64_gnullvm` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `windows_x86_64_msvc` | `0.52.6` | MIT OR Apache-2.0 | https://github.com/microsoft/windows-rs |
| `winnow` | `1.0.5` | MIT | https://github.com/winnow-rs/winnow |
| `wit-bindgen` | `0.57.1` | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | https://github.com/bytecodealliance/wit-bindgen |
| `writeable` | `0.6.4` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `x25519-dalek` | `2.0.1` | BSD-3-Clause | https://github.com/dalek-cryptography/curve25519-dalek/tree/main/x25519-dalek |
| `x509-parser` | `0.18.1` | MIT OR Apache-2.0 | https://github.com/rusticata/x509-parser.git |
| `yasna` | `0.6.0` | MIT OR Apache-2.0 | https://github.com/qnighy/yasna.rs |
| `yoke` | `0.8.4` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `yoke-derive` | `0.8.4` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zerocopy` | `0.8.66` | BSD-2-Clause OR Apache-2.0 OR MIT | https://github.com/google/zerocopy |
| `zerocopy-derive` | `0.8.66` | BSD-2-Clause OR Apache-2.0 OR MIT | https://github.com/google/zerocopy |
| `zerofrom` | `0.1.8` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zerofrom-derive` | `0.1.8` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zeroize` | `1.9.2` | Apache-2.0 OR MIT | https://github.com/RustCrypto/utils |
| `zeroize_derive` | `1.5.0` | Apache-2.0 OR MIT | https://github.com/RustCrypto/utils |
| `zerotrie` | `0.2.5` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zerovec` | `0.11.9` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zerovec-derive` | `0.11.7` | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| `zlib-rs` | `0.6.9` | Zlib | https://github.com/trifectatechfoundation/zlib-rs |
| `zmij` | `1.0.23` | MIT | https://github.com/dtolnay/zmij |
