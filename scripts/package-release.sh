#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Imperial AI Chancellor"
EXECUTABLE_NAME="ImperialAIChancellor"
BUNDLE_ID="com.imperial.aichancellor"
VERSION="${VERSION:-0.6.0}"
ARCH="$(uname -m)"
DIST_DIR="$ROOT_DIR/dist"
CACHE_DIR="/tmp/imperial-ai-chancellor-release-cache"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "Error: invalid VERSION '$VERSION' (expected SemVer such as 0.6.0)" >&2
  exit 1
fi

mkdir -p "$CACHE_DIR/module-cache" "$CACHE_DIR/tmp" "$CACHE_DIR/swiftpm" "$DIST_DIR"
export CLANG_MODULE_CACHE_PATH="$CACHE_DIR/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_DIR/module-cache"
export TMPDIR="$CACHE_DIR/tmp"
export XDG_CACHE_HOME="$CACHE_DIR/swiftpm"

STAGE_ROOT="$(mktemp -d "$CACHE_DIR/stage-v${VERSION}.XXXXXX")"
cleanup() {
  rm -rf "$STAGE_ROOT"
}
trap cleanup EXIT

echo "==> Building $EXECUTABLE_NAME v$VERSION ($ARCH, release)..."
cd "$ROOT_DIR"
swift build -c release --disable-sandbox \
  --cache-path "$CACHE_DIR/swiftpm" \
  -Xswiftc -module-cache-path -Xswiftc "$CACHE_DIR/module-cache" \
  -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=."

BIN_PATH="$(swift build -c release --disable-sandbox --cache-path "$CACHE_DIR/swiftpm" --show-bin-path)/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

STAGE_BUNDLE="$STAGE_ROOT/$APP_NAME.app"
STAGE_CONTENTS="$STAGE_BUNDLE/Contents"
STAGE_MACOS="$STAGE_CONTENTS/MacOS"
STAGE_RESOURCES="$STAGE_CONTENTS/Resources"

mkdir -p "$STAGE_MACOS" "$STAGE_RESOURCES"

COPYFILE_DISABLE=1 cp -X "$BIN_PATH" "$STAGE_MACOS/$EXECUTABLE_NAME"
chmod +x "$STAGE_MACOS/$EXECUTABLE_NAME"

# Strip local Mach-O debug symbol paths (N_SO / N_OSO) so zero local filesystem paths leak into public releases.
echo "==> Stripping debug symbols from release binary..."
strip "$STAGE_MACOS/$EXECUTABLE_NAME"

for asset in assets/AppIcon.icns assets/BrandLogo.png; do
  if [[ -f "$ROOT_DIR/$asset" ]]; then
    COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/$asset" "$STAGE_RESOURCES/$(basename "$asset")"
  fi
done

if [[ -f "$ROOT_DIR/config/usage.example.json" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/config/usage.example.json" "$STAGE_RESOURCES/usage.json"
fi

# Bundle license and brand-asset copyright notices inside standalone public release downloads.
for legal in LICENSE NOTICE assets/ASSETS_LICENSE.md; do
  if [[ -f "$ROOT_DIR/$legal" ]]; then
    COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/$legal" "$STAGE_RESOURCES/$(basename "$legal")"
  fi
done

# NOTE: Public release Info.plist intentionally omits ImperialWorkspacePath so zero
# local machine paths ever leak and first launch auto-discovers each user's installed AI apps.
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
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$VERSION</string>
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

SIGN_ID="${SIGNING_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
xattr -cr "$STAGE_BUNDLE" 2>/dev/null || true
if [[ "$SIGN_ID" == "-" ]]; then
  echo "==> Ad-hoc signing public release bundle..."
  codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$STAGE_BUNDLE"
else
  echo "==> Signing public release bundle with identity: $SIGN_ID..."
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$STAGE_BUNDLE"
fi
codesign --verify --deep --strict "$STAGE_BUNDLE"

ZIP_NAME="Imperial-AI-Chancellor-v${VERSION}-macOS-${ARCH}.zip"
DMG_NAME="Imperial-AI-Chancellor-v${VERSION}-macOS-${ARCH}.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"

rm -f "$ZIP_PATH" "$DMG_PATH"

if [[ "$SIGN_ID" != "-" && -n "$NOTARY_PROFILE" ]]; then
  echo "==> Submitting app bundle for Apple notarization (profile: $NOTARY_PROFILE)..."
  NOTARY_ZIP="$STAGE_ROOT/notary-submit.zip"
  ditto -c -k --norsrc --keepParent "$STAGE_BUNDLE" "$NOTARY_ZIP"
  xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$STAGE_BUNDLE"
  xcrun stapler validate "$STAGE_BUNDLE"
fi

echo "==> Creating $ZIP_NAME..."
xattr -cr "$STAGE_BUNDLE" 2>/dev/null || true
ditto -c -k --norsrc --keepParent "$STAGE_BUNDLE" "$ZIP_PATH"

echo "==> Creating $DMG_NAME..."
DMG_STAGE="$STAGE_ROOT/dmg-root"
mkdir -p "$DMG_STAGE"
ditto --norsrc "$STAGE_BUNDLE" "$DMG_STAGE/$APP_NAME.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
  -volname "$APP_NAME v$VERSION" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

if [[ "$SIGN_ID" != "-" && -n "$NOTARY_PROFILE" ]]; then
  echo "==> Signing and notarizing $DMG_NAME..."
  codesign --force --timestamp --sign "$SIGN_ID" "$DMG_PATH"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
fi

echo "==> Generating SHA256SUMS.txt..."
(
  cd "$DIST_DIR"
  shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > SHA256SUMS.txt
)

echo ""
echo "✅ Public release artifacts ready in $DIST_DIR:"
ls -lh "$ZIP_PATH" "$DMG_PATH" "$DIST_DIR/SHA256SUMS.txt"
cat "$DIST_DIR/SHA256SUMS.txt"
