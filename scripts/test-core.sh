#!/usr/bin/env bash
# Runs the TranslatorCore package tests. Extra arguments go to `swift test`.
#
# With only the Command Line Tools installed (no Xcode), SwiftPM's default build
# system can't start and Swift Testing isn't on the default search paths, so we
# use the native build system and point it at the CLT's Testing framework.
set -euo pipefail
cd "$(dirname "$0")/../TranslatorCore"

if xcode-select -p | grep -q CommandLineTools; then
  frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  libs=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  exec swift test --build-system native \
    -Xswiftc -F -Xswiftc "$frameworks" \
    -Xlinker -F -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$libs" \
    "$@"
fi
exec swift test "$@"
