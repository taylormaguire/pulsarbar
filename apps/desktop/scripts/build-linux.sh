#!/usr/bin/env bash
set -euo pipefail
DESKTOP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf -- "$STAGE"' EXIT
docker build --platform linux/amd64 -t ai-bar-tauri-linux -f "$DESKTOP_DIR/scripts/Dockerfile.linux" "$DESKTOP_DIR/scripts"
docker run --rm --platform linux/amd64 \
  --cap-drop=ALL --security-opt=no-new-privileges \
  -e PULSARBAR_GITHUB_OWNER="${PULSARBAR_GITHUB_OWNER:-}" \
  -v "$DESKTOP_DIR:/source:ro" -v "$STAGE:/out" \
  -v ai-bar-tauri-linux-work:/work \
  -v ai-bar-tauri-linux-cargo-registry:/usr/local/cargo/registry \
  -v ai-bar-tauri-linux-cargo-git:/usr/local/cargo/git \
  ai-bar-tauri-linux bash -euo pipefail -c '
    # Keep only the Cargo build cache. Removed permissions and sources must not survive a rebuild.
    rm -rf /work/app /work/provider-core
    mkdir -p /work/src-tauri
    find /work/src-tauri -mindepth 1 -maxdepth 1 ! -name target -exec rm -rf -- {} +
    tar -c --exclude=target --exclude=gen -C /source src-tauri provider-core app | tar -x -C /work
    /usr/local/cargo/bin/cargo build --manifest-path /work/src-tauri/Cargo.toml --release --locked
    cp /work/src-tauri/target/release/ai-bar-desktop /out/ai-bar-linux-x64
  '
AI_BAR_LINUX_BINARY="$STAGE/ai-bar-linux-x64" node "$DESKTOP_DIR/scripts/packages.mjs"
