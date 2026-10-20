#!/usr/bin/env bash
# Runs engine-eval (a release build) over the repo's fixtures. Arguments go to
# engine-eval, and --model is required. Relative paths resolve against the
# directory you run it from:
#   scripts/eval-gemma.sh --model ~/models/gemma-4-E2B-it.litertlm --out e2b-cpu.json
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

# LiteRT-LM's repository keeps large test files in Git LFS. SwiftPM only needs
# its sources, so don't download them.
export GIT_LFS_SKIP_SMUDGE=1

# Without Xcode, SwiftPM's default build system can't start (see swift-test.sh).
native=""
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  native="--build-system native"
fi
# The build's progress goes to stderr, so stdout carries only engine-eval's report.
swift build -c release $native --package-path "$root/TranslatorEngines" --product engine-eval >&2
bin="$(swift build -c release $native --package-path "$root/TranslatorEngines" --show-bin-path)"
# --fixtures comes first, so a --fixtures later on the line overrides it.
exec "$bin/engine-eval" --fixtures "$root/Fixtures" "$@"
