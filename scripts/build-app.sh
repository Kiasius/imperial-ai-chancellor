#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Imperial AI Chancellor"
EXECUTABLE_NAME="ImperialAIChancellor"
BUNDLE_ID="com.imperial.aichancellor"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

CACHE_DIR="/tmp/imperial-ai-chancellor-cache"
mkdir -p "$CACHE_DIR/module-cache" "$CACHE_DIR/tmp" "$CACHE_DIR/swiftpm"
export CLANG_MODULE_CACHE_PATH="$CACHE_DIR/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_DIR/module-cache"
export TMPDIR="$CACHE_DIR/tmp"
export XDG_CACHE_HOME="$CACHE_DIR/swiftpm"

echo "==> Building $EXECUTABLE_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release --disable-sandbox --cache-path "$CACHE_DIR/swiftpm" -Xswiftc -module-cache-path -Xswiftc "$CACHE_DIR/module-cache"

BIN_PATH="$(swift build -c release --disable-sandbox --cache-path "$CACHE_DIR/swiftpm" --show-bin-path)/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

STAGE_BUNDLE="$CACHE_DIR/stage/$APP_NAME.app"
STAGE_CONTENTS="$STAGE_BUNDLE/Contents"
STAGE_MACOS="$STAGE_CONTENTS/MacOS"
STAGE_RESOURCES="$STAGE_CONTENTS/Resources"

DEFAULT_CERT_NAME="Imperial AI Chancellor Local Dev"
SIGN_ID="${SIGNING_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$DEFAULT_CERT_NAME\""; then
    SIGN_ID="$DEFAULT_CERT_NAME"
  elif [[ -d "$APP_BUNDLE" ]] && codesign -d -r - "$APP_BUNDLE" 2>&1 | grep -Eq '^designated =>.*(anchor|certificate)'; then
    echo "Error: the signing identity is unavailable. Keeping the existing signed app." >&2
    exit 1
  else
    SIGN_ID="-"
  fi
fi

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$STAGE_BUNDLE"
mkdir -p "$STAGE_MACOS" "$STAGE_RESOURCES" "$BUILD_DIR"

COPYFILE_DISABLE=1 cp -X "$BIN_PATH" "$STAGE_MACOS/$EXECUTABLE_NAME"
chmod +x "$STAGE_MACOS/$EXECUTABLE_NAME"

if [[ -f "$ROOT_DIR/config/providers.json" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/config/providers.json" "$STAGE_RESOURCES/providers.json"
fi

if [[ -f "$ROOT_DIR/config/usage.json" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/config/usage.json" "$STAGE_RESOURCES/usage.json"
elif [[ -f "$ROOT_DIR/config/usage.example.json" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/config/usage.example.json" "$STAGE_RESOURCES/usage.json"
fi

if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/assets/AppIcon.icns" "$STAGE_RESOURCES/AppIcon.icns"
fi

if [[ -f "$ROOT_DIR/assets/BrandLogo.png" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/assets/BrandLogo.png" "$STAGE_RESOURCES/BrandLogo.png"
fi

cat > "$STAGE_CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>$EXECUTABLE_NAME</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.6.0</string>
  <key>CFBundleVersion</key>
  <string>6</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Keping Ruan (阮柯平). All rights reserved.</string>
</dict>
</plist>
EOF

# Local development builds point back to the repo workspace config safely via plutil XML escaping.
# Do NOT redistribute build/Imperial AI Chancellor.app publicly; use scripts/package-release.sh instead.
plutil -insert ImperialWorkspacePath -string "$ROOT_DIR" "$STAGE_CONTENTS/Info.plist"

xattr -cr "$STAGE_BUNDLE" 2>/dev/null || true
if [[ "$SIGN_ID" == "-" ]]; then
  echo "==> Ad-hoc code signing app bundle (tip: run ./scripts/setup-signing-cert.sh once to keep Accessibility permission across rebuilds)..."
  codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$STAGE_BUNDLE"
else
  echo "==> Code signing app bundle with persistent identity: $SIGN_ID..."
  codesign --force --deep --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$STAGE_BUNDLE"
fi
codesign --verify --deep --strict "$STAGE_BUNDLE"

replacement_dir="$(mktemp -d "$BUILD_DIR/.replace.XXXXXXXX")"
backup_bundle="$replacement_dir/previous.app"
cleanup_replacement() {
  if [[ -d "$backup_bundle" && ! -e "$APP_BUNDLE" ]]; then
    if ! mv "$backup_bundle" "$APP_BUNDLE"; then
      echo "Error: the previous signed app is at $backup_bundle" >&2
      return
    fi
  fi
  rm -rf "$replacement_dir"
}
trap cleanup_replacement EXIT
ditto --norsrc "$STAGE_BUNDLE" "$replacement_dir/$APP_NAME.app"
if [[ -e "$APP_BUNDLE" ]]; then
  mv "$APP_BUNDLE" "$backup_bundle"
fi
mv "$replacement_dir/$APP_NAME.app" "$APP_BUNDLE"
touch "$APP_BUNDLE"

echo ""
echo "✅ Built & verified successfully:"
echo "   $APP_BUNDLE"
echo ""
echo "Run it with:"
echo "   open \"$APP_BUNDLE\""
