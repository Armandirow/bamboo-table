#!/usr/bin/env bash
# Runs the debug build without showing it, on a workspace of its own.
#   BAMBOO_WORKSPACE=/path/workspace.json scripts/run-hidden.sh [probe.dylib]
set -euo pipefail

: "${BAMBOO_WORKSPACE:?Set it to a test workspace, so that yours is left alone}"
root="$(cd "$(dirname "$0")/.." && pwd)"
library="$root/build/hidden.dylib"
mkdir -p "$root/build"
clang -dynamiclib -fobjc-arc -framework AppKit "$root/scripts/hidden.m" -o "$library"
DYLD_INSERT_LIBRARIES="$library${1:+:$1}" exec "$root/app/.build/debug/BambooTable"
