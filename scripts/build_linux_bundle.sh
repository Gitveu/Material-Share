#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> 1/3 Building Rust native core (libnearby_core.so)..."
cargo build --release --manifest-path "$ROOT_DIR/rust/Cargo.toml"

echo "==> 2/3 Building Flutter Linux Release (--no-tree-shake-icons)..."
flutter build linux --release --no-tree-shake-icons

BUNDLE_DIR="$ROOT_DIR/build/linux/x64/release/bundle"
cp "$ROOT_DIR/rust/target/release/libnearby_core.so" "$BUNDLE_DIR/lib/libnearby_core.so"

DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

PKG_DIR="$STAGING_DIR/quick-share"
mkdir -p "$PKG_DIR"
cp -R "$BUNDLE_DIR"/* "$PKG_DIR/"
cp "$ROOT_DIR/linux/assets/app_icon.png" "$PKG_DIR/app_icon.png"

cat > "$PKG_DIR/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${HOME}/.local/share/quick-share"
BIN_DIR="${HOME}/.local/bin"
APP_DIR="${HOME}/.local/share/applications"
ICON_DIR="${HOME}/.local/share/icons/hicolor/512x512/apps"

mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$APP_DIR" "$ICON_DIR"
cp -R "$SRC_DIR"/* "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/nearby_share"
ln -sf "$INSTALL_DIR/nearby_share" "$BIN_DIR/quick-share"
cp "$INSTALL_DIR/app_icon.png" "$ICON_DIR/quick-share.png"

cat > "$APP_DIR/quick-share.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Quick Share
Comment=Cross-platform Google Quick Share client
Exec=${INSTALL_DIR}/nearby_share %F
Icon=quick-share
Terminal=false
Categories=Network;Utility;FileTransfer;
DESKTOP

echo "Quick Share installed to $INSTALL_DIR"
EOF
chmod +x "$PKG_DIR/install.sh"

echo "==> 3/3 Creating Linux tarball..."
OUT_TAR="$DIST_DIR/QuickShare-Linux-x64.tar.gz"
tar -czf "$OUT_TAR" -C "$STAGING_DIR" quick-share

echo ""
echo "Done! Linux archive created at: $OUT_TAR"
