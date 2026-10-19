#!/usr/bin/env bash
# Runs one package's tests: scripts/swift-test.sh <package> [swift test arguments]
# <package> is a directory at the repo root, e.g. TranslatorCore.
#
# With only the Command Line Tools installed (no Xcode), SwiftPM's default build
# system can't start and Swift Testing isn't on the default search paths, so we
# use the native build system and point it at the CLT's Testing framework.
#
# That branch is a stopgap for machines without Xcode (`--build-system native`
# is deprecated). Once Xcode is installed and selected with `xcode-select -s`,
# the script uses plain `swift test`.
set -euo pipefail
package="${1:?usage: swift-test.sh <package> [swift test arguments], e.g. TranslatorCore}"
shift
cd "$(dirname "$0")/../$package"

# LiteRT-LM's repository keeps large test files in Git LFS. SwiftPM only needs
# its sources, so don't download them.
export GIT_LFS_SKIP_SMUDGE=1

developer_dir="$(xcode-select -p)"
if [[ "$developer_dir" == *CommandLineTools* ]]; then
  frameworks="$developer_dir/Library/Developer/Frameworks"
  libs="$developer_dir/Library/Developer/usr/lib"
  exec swift test --build-system native \
    -Xswiftc -F -Xswiftc "$frameworks" \
    -Xlinker -F -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$libs" \
    "$@"
fi
exec swift test "$@"
