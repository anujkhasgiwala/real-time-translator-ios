#!/usr/bin/env bash
# Runs the TranslatorEngines package tests. Extra arguments go to `swift test`.
# The tests that load Gemma run only when GEMMA_MODEL points at a .litertlm file:
#   GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm scripts/test-engines.sh
exec "$(dirname "$0")/swift-test.sh" TranslatorEngines "$@"
