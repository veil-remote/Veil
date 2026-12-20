# Veil for HarmonyOS Next (`apps/harmony/`) — Reserved

This directory is reserved for a future native **HarmonyOS Next** client in the [Veil](https://github.com/veil-remote/Veil) monorepo.

- **License**: MIT License (see [`LICENSE`](LICENSE)).
- **Planned architecture**:
  - ArkTS / Cangjie UI client communicating with the shared Rust transport core (`../../core/`).
  - Planned FFI target: `aarch64-unknown-linux-ohos` built via a future `core/ffi/build-harmony.sh` script (N-API / UniFFI bindings).
  - Wire protocol compatibility governed by [`../../host/Protocol/v1.md`](../../host/Protocol/v1.md) and [`../../host/Protocol/vectors/v1.json`](../../host/Protocol/vectors/v1.json).
  - Release tag prefix: `harmony-v*`.

No HarmonyOS source code or build workflow is active yet. Contributions and architecture proposals are welcome in [Issues](https://github.com/veil-remote/Veil/issues).
