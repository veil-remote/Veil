#!/usr/bin/env bash
# Modified by Veil Contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
# Builds pinnace-ffi for Android: cdylib (.so) per ABI via cargo-ndk (16 KB ELF aligned on NDK r28+),
# and UniFFI Kotlin bindings (with idempotent UniFFI 0.33.0 duplicate close() patch).
#
# Run from anywhere:
#   bash core/ffi/build-android.sh [release|debug]
#   bash core/ffi/build-android.sh -t arm64-v8a -t x86_64 --jni-libs <dir> --kotlin-out <dir> [release|debug]
# Or configure via env: OUT_JNILIBS, OUT_KOTLIN, ANDROID_ABIS (space-separated), ANDROID_API (default 26).
set -euo pipefail

if [[ -z "${ANDROID_HOME:-}" ]]; then
  if [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then
    export ANDROID_HOME="$ANDROID_SDK_ROOT"
  elif [[ "$(uname -s)" == "Darwin" ]]; then
    export ANDROID_HOME="$HOME/Library/Android/sdk"
  else
    export ANDROID_HOME="$HOME/Android/Sdk"
  fi
fi

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  ndk_root="$ANDROID_HOME/ndk"
  if [[ -d "$ndk_root" ]]; then
    latest_ndk="$(find "$ndk_root" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1 || true)"
    if [[ -n "$latest_ndk" ]]; then
      export ANDROID_NDK_HOME="$latest_ndk"
    fi
  fi
  if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
    echo "Error: ANDROID_NDK_HOME is not set and no NDK was found under $ANDROID_HOME/ndk" >&2
    exit 1
  fi
fi

export PATH="$HOME/.cargo/bin:$ANDROID_HOME/platform-tools:$PATH"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
core="$(cd "$script_dir/.." && pwd -P)"
repo_root="$(cd "$core/.." && pwd -P)"
cargo_home="${CARGO_HOME:-$HOME/.cargo}"

out_jnilibs="${OUT_JNILIBS:-${repo_root}/apps/android/app/src/main/jniLibs}"
out_kotlin="${OUT_KOTLIN:-${repo_root}/apps/android/app/src/main/java}"
android_api="${ANDROID_API:-26}"
profile="release"

abis=()
if [[ -n "${ANDROID_ABIS:-}" ]]; then
  read -r -a abis <<< "$ANDROID_ABIS"
fi

while (( $# > 0 )); do
  case "$1" in
    -t|--target)
      abis+=("$2")
      shift 2
      ;;
    -P|--platform)
      android_api="$2"
      shift 2
      ;;
    --jni-libs)
      out_jnilibs="$2"
      shift 2
      ;;
    --kotlin-out)
      out_kotlin="$2"
      shift 2
      ;;
    release|debug)
      profile="$1"
      shift
      ;;
    *)
      echo "Usage: $0 [-t <abi>]... [-P|--platform <api>] [--jni-libs <dir>] [--kotlin-out <dir>] [release|debug]" >&2
      exit 2
      ;;
  esac
done

if (( ${#abis[@]} == 0 )); then
  abis=(arm64-v8a)
fi

target_args=()
for abi in "${abis[@]}"; do
  target_args+=(-t "$abi")
done

cargo_flags=()
build_env=()
if [[ "$profile" == "release" ]]; then
  cargo_flags=(--release)
  sep=$'\x1f'
  encoded_rustflags="--remap-path-prefix=${HOME}=~${sep}--remap-path-prefix=${cargo_home}=~/.cargo${sep}--remap-path-prefix=${repo_root}=.${sep}-C${sep}debuginfo=0"
  c_prefix_flags="-ffile-prefix-map=${HOME}=~ -ffile-prefix-map=${cargo_home}=~/.cargo -ffile-prefix-map=${repo_root}=. -g0"
  build_env=(
    "CARGO_ENCODED_RUSTFLAGS=${encoded_rustflags}"
    "CFLAGS=${CFLAGS:-} ${c_prefix_flags}"
    "CXXFLAGS=${CXXFLAGS:-} ${c_prefix_flags}"
  )
fi

mkdir -p "$out_jnilibs" "$out_kotlin"
# Remove previously copied (and possibly stripped) .so so cargo-ndk always copies the fresh unstripped
# artifact for the selected profile, keeping uniffi-bindgen working on repeat runs.
for abi in "${abis[@]}"; do
  rm -f "$out_jnilibs/$abi/libpinnace_ffi.so"
done

cd "$core"

# Build cdylib alone (without rlib) so Cargo applies [profile.release] fat LTO cleanly.
env "${build_env[@]}" \
  cargo ndk "${target_args[@]}" --platform "$android_api" -o "$out_jnilibs" \
    rustc -p pinnace-ffi --lib --crate-type cdylib "${cargo_flags[@]}"

# Extract UniFFI metadata before stripping (.symtab is read by uniffi-bindgen).
primary_abi="${abis[0]}"
cargo run -q -p pinnace-ffi --features bindgen --bin uniffi-bindgen -- generate \
  --library "$out_jnilibs/$primary_abi/libpinnace_ffi.so" \
  --language kotlin \
  --no-format \
  --out-dir "$out_kotlin"

# Patch UniFFI 0.33.0 duplicate AutoCloseable.close() on classes that expose a Rust close() method.
kotlin_file="$out_kotlin/uniffi/pinnace_ffi/pinnace_ffi.kt"
if [[ -f "$kotlin_file" ]]; then
  python3 - "$kotlin_file" <<'PY'
import re
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

target_classes = {"Connection", "Listener", "Tailnet"}
auto_close_block = (
    "    @Synchronized\n"
    "    override fun close() {\n"
    "        this.destroy()\n"
    "    }"
)
replacement = (
    "    // Patched for UniFFI 0.33.0: Rust method `close()` below satisfies both AutoCloseable "
    "and the interface; call `destroy()` explicitly to release the handle immediately."
)

# Split on top-level `open class <Name>:` definitions so we only patch classes that also define override fun `close`().
parts = re.split(r"(?m)^(open class (\w+):)", text)
out = [parts[0]]
patched = []
for i in range(1, len(parts), 3):
    header, name, body = parts[i], parts[i + 1], parts[i + 2]
    if name in target_classes and "override fun `close`()" in body and auto_close_block in body:
        body = body.replace(auto_close_block, replacement, 1)
        patched.append(name)
    out.extend([header, body])

new_text = "".join(out)
if new_text != text:
    with open(path, "w", encoding="utf-8") as f:
        f.write(new_text)
    print(f"Patched duplicate close() in {path}: {', '.join(patched)}")
else:
    print(f"No duplicate close() patch needed in {path}.")
PY
fi

if [[ "$profile" == "release" ]]; then
  llvm_strip="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -path '*/bin/llvm-strip' -type f 2>/dev/null | head -n 1 || true)"
  if [[ -n "$llvm_strip" && -x "$llvm_strip" ]]; then
    for abi in "${abis[@]}"; do
      "$llvm_strip" --strip-unneeded "$out_jnilibs/$abi/libpinnace_ffi.so"
    done
  fi
fi

echo "Built Android FFI ($profile, ABIs: ${abis[*]}, API $android_api):"
echo "  jniLibs: $out_jnilibs"
echo "  Kotlin:  $out_kotlin"
