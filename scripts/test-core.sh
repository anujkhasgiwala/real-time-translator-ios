#!/usr/bin/env bash
# Runs the TranslatorCore package tests. Extra arguments go to `swift test`.
exec "$(dirname "$0")/swift-test.sh" TranslatorCore "$@"
