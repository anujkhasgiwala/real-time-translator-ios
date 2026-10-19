#!/usr/bin/env bash
# Runs engine-eval (a release build) over the repo's fixtures. Arguments go to
# engine-eval, and --model is required:
#   scripts/eval-gemma.sh --model ~/models/gemma-4-E2B-it.litertlm --out /tmp/e2b-cpu.json
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/TranslatorEngines"

# LiteRT-LM's repository keeps large test files in Git LFS. SwiftPM only needs
# its sources, so don't download them.
export GIT_LFS_SKIP_SMUDGE=1

# Without Xcode, SwiftPM's default build system can't start (see swift-test.sh).
native=""
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  native="--build-system native"
fi
swift build -c release $native --product engine-eval
exec "$(swift build -c release $native --show-bin-path)/engine-eval" --fixtures "$root/Fixtures" "$@"
