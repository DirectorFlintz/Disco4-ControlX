#!/bin/sh
# Copies shared data and test vectors into the Swift package and firmware test folders.
# Run after editing anything in data/ or after `python -m dcxlab vectors`.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/ios/Packages/DCXKit"
cp "$ROOT"/data/*.json "$PKG/Sources/DCXCore/Resources/"
cp "$ROOT"/spec/test-vectors/*.json "$PKG/Tests/DCXCoreTests/Resources/"
(cd "$ROOT/lab" && python3 -m dcxlab vectors >/dev/null)
echo "synkronisert: data/ -> DCXCore/Resources, spec/test-vectors -> DCXCoreTests/Resources"
