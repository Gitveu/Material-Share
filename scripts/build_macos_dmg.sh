#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> 1/4 Building Rust native core (libnearby_core.dylib)..."
cargo build --release --manifest-path "$ROOT_DIR/rust/Cargo.toml"

echo "==> 2/4 Building Flutter macOS Release (--no-tree-shake-icons)..."
flutter build macos --release --no-tree-shake-icons

APP_BUNDLE="$ROOT_DIR/build/macos/Build/Products/Release/nearby_share.app"
FRAMEWORKS_DIR="$APP_BUNDLE/Contents/Frameworks"
mkdir -p "$FRAMEWORKS_DIR"

echo "==> 3/4 Embedding libnearby_core.dylib inside app bundle..."
cp "$ROOT_DIR/rust/target/release/libnearby_core.dylib" "$FRAMEWORKS_DIR/libnearby_core.dylib"
install_name_tool -id "@rpath/libnearby_core.dylib" "$FRAMEWORKS_DIR/libnearby_core.dylib"

# Ad-hoc sign so macOS Gatekeeper / local execution works cleanly
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> 4/4 Creating macOS DMG installer..."
DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGING_DIR/Quick Share.app"
ln -s /Applications "$STAGING_DIR/Applications"

DMG_OUT="$DIST_DIR/QuickShare-macOS.dmg"
rm -f "$DMG_OUT"
hdiutil create \
  -volname "Quick Share" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_OUT"

echo ""
echo "Done! DMG created at: $DMG_OUT"
