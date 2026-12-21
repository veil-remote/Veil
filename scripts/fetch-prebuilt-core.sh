#!/usr/bin/env bash
# Fetches a prebuilt pinnace_ffiFFI.xcframework from veil-remote/Veil GitHub Releases (v* or host-v* tags)
# so Xcode contributors without a Rust toolchain can open and build host/ and apps/ios/.
#
# Usage:
#   scripts/fetch-prebuilt-core.sh
#   scripts/fetch-prebuilt-core.sh --tag v0.1.1
set -euo pipefail

repo="veil-remote/Veil"
tag=""

while (( $# > 0 )); do
  case "$1" in
    --tag)
      tag="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--tag vX.Y.Z]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--tag vX.Y.Z]" >&2
      exit 2
      ;;
  esac
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo_root="$(cd "$script_dir/.." && pwd -P)"
dest_dir="$repo_root/packages/PinnaceCore"
dest_xcf="$dest_dir/pinnace_ffiFFI.xcframework"

print_build_guide() {
  cat >&2 <<'EOF'

No prebuilt pinnace_ffiFFI.xcframework release asset is available yet.
Build it locally from core/ with Rust:

  rustup target add aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
  zsh core/ffi/build-apple.sh

EOF
}

if [[ -n "$tag" ]]; then
  api_url="https://api.github.com/repos/${repo}/releases/tags/${tag}"
else
  api_url="https://api.github.com/repos/${repo}/releases?per_page=20"
fi

if ! command -v curl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "Error: curl and python3 are required." >&2
  exit 1
fi

response="$(curl -fsSL -H "Accept: application/vnd.github+json" "$api_url" || true)"
if [[ -z "$response" ]]; then
  echo "Warning: failed to query ${api_url}." >&2
  print_build_guide
  exit 1
fi

asset_info="$(python3 - "$tag" <<'PY' "$response"
import json, sys

requested_tag = sys.argv[1]
raw = sys.argv[2]
data = json.loads(raw)
releases = [data] if isinstance(data, dict) else data

for rel in releases:
    if rel.get("draft") or rel.get("prerelease"):
        continue
    rel_tag = (rel.get("tag_name") or "").strip()
    if requested_tag:
        if rel_tag != requested_tag:
            continue
    elif not (rel_tag.lower().startswith("v") or rel_tag.lower().startswith("host-v")):
        continue
    assets = rel.get("assets") or []
    xcf = None
    sha = None
    for a in assets:
        name = a.get("name") or ""
        if "pinnace_ffiFFI" in name and name.endswith((".zip", ".tar.gz")):
            xcf = a
        elif name in ("SHA256SUMS.txt",) or (name.endswith(".sha256") and "pinnace_ffiFFI" in name):
            sha = a
    if xcf:
        print(f"{rel_tag}\t{xcf['name']}\t{xcf['browser_download_url']}\t{sha['browser_download_url'] if sha else ''}")
        sys.exit(0)
PY
)"

if [[ -z "$asset_info" ]]; then
  print_build_guide
  exit 1
fi

IFS=$'\t' read -r found_tag asset_name asset_url sha_url <<< "$asset_info"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "Downloading ${asset_name} from ${found_tag}..."
curl -fsSL "$asset_url" -o "$work/$asset_name"

if [[ -n "$sha_url" ]]; then
  curl -fsSL "$sha_url" -o "$work/checksum.txt"
  expected="$(grep -F "$asset_name" "$work/checksum.txt" | awk '{print $1}' | head -n 1 || true)"
  if [[ -n "$expected" ]]; then
    actual="$(shasum -a 256 "$work/$asset_name" | awk '{print $1}')"
    if [[ "$actual" != "$expected" ]]; then
      echo "Error: SHA-256 mismatch for ${asset_name} (expected ${expected}, got ${actual})" >&2
      exit 1
    fi
    echo "Verified SHA-256: ${actual}"
  fi
fi

mkdir -p "$work/unpacked"
case "$asset_name" in
  *.zip)
    ditto -x -k "$work/$asset_name" "$work/unpacked"
    ;;
  *.tar.gz)
    tar -xzf "$work/$asset_name" -C "$work/unpacked"
    ;;
esac

found_xcf="$(find "$work/unpacked" -maxdepth 3 -name 'pinnace_ffiFFI.xcframework' -type d | head -n 1 || true)"
if [[ -z "$found_xcf" ]]; then
  echo "Error: archive ${asset_name} did not contain pinnace_ffiFFI.xcframework" >&2
  exit 1
fi

mkdir -p "$dest_dir"
rm -rf "$dest_xcf"
mv "$found_xcf" "$dest_xcf"
echo "Installed ${dest_xcf} (from ${found_tag})."
