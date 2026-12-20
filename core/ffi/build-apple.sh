#!/bin/zsh
# Modified by VeilHost contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
# Builds pinnace-ffi for the Apple apps into packages/PinnaceCore: a static library per platform (Mac, iPhone,
# iPhone simulator) in pinnace_ffiFFI.xcframework, and the Swift that calls it. The xcframework is build output
# (not in git): run this after changing core/, and before the first Xcode build of a fresh checkout.
# Run from anywhere: zsh core/ffi/build-apple.sh [debug]
set -euo pipefail
export PATH="$HOME/.cargo/bin:$PATH"
# xcode-select may point at the Command Line Tools, which have no iOS SDK.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# The packages' own minimums, so the C in ring is built for them too.
export MACOSX_DEPLOYMENT_TARGET=15.0 IPHONEOS_DEPLOYMENT_TARGET=26.0

core=${0:A:h:h}
repo_root=${core:h}
cargo_home=${CARGO_HOME:-$HOME/.cargo}
package=${repo_root}/packages/PinnaceCore
profile=${1:-release}
flags=()
if [[ $profile == release ]]; then
  flags=(--release)
  sep=$'\x1f'
  export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${HOME}=~${sep}--remap-path-prefix=${cargo_home}=~/.cargo${sep}--remap-path-prefix=${repo_root}=.${sep}-C${sep}debuginfo=0"
  export CFLAGS="${CFLAGS:-} -ffile-prefix-map=${HOME}=~ -ffile-prefix-map=${cargo_home}=~/.cargo -ffile-prefix-map=${repo_root}=. -g0"
fi
generated=$(mktemp -d)
trap 'rm -rf $generated' EXIT
mkdir -p $generated/headers $generated/libs
cd $core

libraries=()
for target in aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
  # Build staticlib alone (without rlib) so Cargo applies [profile.release] LTO instead of bundling bitcode-laden rlib objects.
  cargo rustc --lib -p pinnace-ffi --crate-type staticlib --target $target $flags
  mkdir -p "$generated/libs/$target"
  staged="$generated/libs/$target/libpinnace_ffi.a"
  cp "target/$target/$profile/libpinnace_ffi.a" "$staged"
  # Rely on -C debuginfo=0 / -g0 and prefix remapping instead of Apple strip on .a archives:
  # strip (-S / -S -x) drops .llvm.<hash> suffixes on private external Rust symbols, causing duplicate symbols at link time.
done

# An xcframework takes one library per platform, so the Mac's Apple silicon and Intel libraries are one universal file.
mkdir -p "$generated/libs/macos-universal"
lipo -create -output "$generated/libs/macos-universal/libpinnace_ffi.a" \
  "$generated/libs/aarch64-apple-darwin/libpinnace_ffi.a" \
  "$generated/libs/x86_64-apple-darwin/libpinnace_ffi.a"
libraries+=(-library "$generated/libs/macos-universal/libpinnace_ffi.a" -headers $generated/headers)
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
  libraries+=(-library "$generated/libs/$target/libpinnace_ffi.a" -headers $generated/headers)
done

# The interface is read from the Mac's dynamic library; it is the same for every target.
cargo rustc --lib -p pinnace-ffi --crate-type cdylib --target aarch64-apple-darwin $flags
cargo run -q -p pinnace-ffi --features bindgen --bin uniffi-bindgen -- generate \
  --library target/aarch64-apple-darwin/$profile/libpinnace_ffi.dylib --language swift --out-dir $generated
mv $generated/pinnace_ffiFFI.h $generated/headers/
mv $generated/pinnace_ffiFFI.modulemap $generated/headers/module.modulemap

rm -rf $package/pinnace_ffiFFI.xcframework
xcodebuild -create-xcframework -output $package/pinnace_ffiFFI.xcframework $libraries >/dev/null
# The target's only source is this generated file, so a fresh checkout has no directory for it.
mkdir -p $package/Sources/PinnaceCore
mv $generated/pinnace_ffi.swift $package/Sources/PinnaceCore/PinnaceFFI.swift
echo "Built $package ($profile)."
