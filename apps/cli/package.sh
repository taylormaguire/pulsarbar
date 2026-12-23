#!/usr/bin/env bash
# Produce local test binaries from an Apple Silicon Mac. Native builds on
# all platforms can use cargo install --locked --path apps/cli instead.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)-$(uname -m)" == Darwin-arm64 ]] || {
  echo "Cross-packaging requires an Apple Silicon Mac." >&2
  exit 1
}
for target in x86_64-apple-darwin x86_64-unknown-linux-musl x86_64-pc-windows-gnu; do
  rustup target list --installed | grep -Fxq "$target" || {
    echo "Missing Rust target. Run rustup target add $target" >&2
    exit 1
  }
done
command -v x86_64-w64-mingw32-gcc >/dev/null || { echo "Install MinGW-w64 to build for Windows." >&2; exit 1; }
[[ ! -L dist && ! -L dists ]] || { echo "Unsafe build directory." >&2; exit 1; }
mkdir -p dist dists
stage="$(mktemp -d dist/.cli.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
export CARGO_TARGET_DIR="$PWD/apps/cli/target"
RUST_LLD="$(command -v rust-lld 2>/dev/null || true)"
if [[ -z "$RUST_LLD" ]]; then
  HOST_TRIPLE="$(rustc -vV | awk '/^host:/{print $2}')"
  CANDIDATE="$(rustc --print sysroot)/lib/rustlib/$HOST_TRIPLE/bin/rust-lld"
  [[ -x "$CANDIDATE" ]] && RUST_LLD="$CANDIDATE"
fi
[[ -n "$RUST_LLD" ]] || { echo "Could not find rust-lld in PATH or rustc sysroot." >&2; exit 1; }
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER="$RUST_LLD"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER="$RUST_LLD"
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc
build=(cargo build --locked --release --manifest-path apps/cli/Cargo.toml)
"${build[@]}"
for target in x86_64-apple-darwin x86_64-unknown-linux-musl x86_64-pc-windows-gnu; do
  "${build[@]}" --target "$target"
done
if rustup target list --installed | grep -Fxq aarch64-unknown-linux-musl; then
  "${build[@]}" --target aarch64-unknown-linux-musl
  cp "$CARGO_TARGET_DIR/aarch64-unknown-linux-musl/release/pulsarbar" "$stage/pulsarbar-linux-arm64"
fi
lipo -create "$CARGO_TARGET_DIR/release/pulsarbar" "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/pulsarbar" -output "$stage/pulsarbar-macos-universal"
architectures="$(lipo -archs "$stage/pulsarbar-macos-universal")"
[[ "$architectures" == "x86_64 arm64" || "$architectures" == "arm64 x86_64" ]] || {
  echo "Unexpected Mac architectures: $architectures" >&2
  exit 1
}
codesign --force --options runtime --sign - "$stage/pulsarbar-macos-universal"
codesign --verify --strict "$stage/pulsarbar-macos-universal"
cp "$CARGO_TARGET_DIR/x86_64-unknown-linux-musl/release/pulsarbar" "$stage/pulsarbar-linux-x64"
cp "$CARGO_TARGET_DIR/x86_64-pc-windows-gnu/release/pulsarbar.exe" "$stage/pulsarbar-windows-x64.exe"
"$stage/pulsarbar-macos-universal" --demo --once >/dev/null
(cd "$stage" && shasum -a 256 pulsarbar-* > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
for file in "$stage"/pulsarbar-*; do
  out="dists/$(basename "$file")"
  [[ ! -d "$out" && ! -L "$out" ]] || { echo "Unsafe output path." >&2; exit 1; }
  mv -f "$file" "$out"
done
node apps/desktop/scripts/checksums.mjs dists
echo "Packaged CLI binaries into dists/"
