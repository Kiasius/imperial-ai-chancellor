#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_DIR="/tmp/imperial-ai-chancellor-test-cache"
mkdir -p "$CACHE_DIR/module-cache" "$CACHE_DIR/tmp" "$CACHE_DIR/swiftpm"

export CLANG_MODULE_CACHE_PATH="$CACHE_DIR/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_DIR/module-cache"
export TMPDIR="$CACHE_DIR/tmp"
export XDG_CACHE_HOME="$CACHE_DIR/swiftpm"

cd "$ROOT_DIR"
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"

if [[ "$DEV_DIR" == "/Library/Developer/CommandLineTools" ]]; then
  CLT_FRAMEWORKS="$DEV_DIR/Library/Developer/Frameworks"
  exec swift test \
    --enable-swift-testing \
    --disable-xctest \
    --disable-sandbox \
    --cache-path "$CACHE_DIR/swiftpm" \
    -Xswiftc -module-cache-path -Xswiftc "$CACHE_DIR/module-cache" \
    -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS" \
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
    -Xlinker -F -Xlinker "$CLT_FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
    "$@"
else
  exec swift test \
    --disable-sandbox \
    --cache-path "$CACHE_DIR/swiftpm" \
    -Xswiftc -module-cache-path -Xswiftc "$CACHE_DIR/module-cache" \
    "$@"
fi
