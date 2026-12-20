# Vendored Dependencies

This directory contains self-contained local Swift packages required to build **Veil** without external filesystem dependencies:

- `Vendor/PinnaceProtocol` — Pure Swift wire protocol, CBOR control codec, passkey exchange, media framing, and optional `PinnaceCloudflare` module derived from **hiouttime/PinnaceHost** v0.1.4 (Apache-2.0).
- `Vendor/PinnaceCore` — Rust FFI transport core (`pinnace_ffiFFI.xcframework` supporting `ios-arm64`, `ios-arm64-simulator`, and `macos-arm64`) + Swift UniFFI bindings maintained with **veil-remote/VeilHost** (Apache-2.0, derived from **hiouttime/PinnaceHost**).

Both packages are licensed under the Apache License, Version 2.0 (see root `NOTICE` and `LICENSE` inside each subdirectory).
