#!/bin/zsh
set -euo pipefail
FRAMEWORKS="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ -d "$FRAMEWORKS/Testing.framework" ]]; then
    exec "${0:A:h}/swiftpm.sh" test "$@" \
        -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
        -Xlinker -F -Xlinker "$FRAMEWORKS" \
        -Xlinker -rpath -Xlinker "$FRAMEWORKS"
fi
exec "${0:A:h}/swiftpm.sh" test "$@"
