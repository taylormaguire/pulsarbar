#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

# Some Command Line Tools installs retain private interfaces from an older Swift.
# Use the current public interfaces in a local copy; leave the system install alone.
TOOLCHAIN_ROOT="$(dirname "$(dirname "$(xcrun --find swift)")")"
MANIFEST_SOURCE="$TOOLCHAIN_ROOT/lib/swift/pm/ManifestAPI"
MANIFEST_LOCAL="$PWD/.build/manifest-libs/ManifestAPI"
if [[ -d "$MANIFEST_SOURCE" ]]; then
    rm -rf "$MANIFEST_LOCAL"
    mkdir -p "$MANIFEST_LOCAL"
    cp -R "$MANIFEST_SOURCE/" "$MANIFEST_LOCAL/"
    for interface in "$MANIFEST_LOCAL"/**/*.private.swiftinterface(N); do
        rm "$interface"
    done
    export SWIFTPM_CUSTOM_LIBS_DIR="$PWD/.build/manifest-libs"
fi
exec swift "$@" --build-system native
