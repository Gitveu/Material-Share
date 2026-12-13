#!/usr/bin/env bash
# Build and package Material Share for Linux:
#   dist/MaterialShare-Linux-x64.tar.gz                (portable + AUR/NixOS source)
#   dist/material-share_<ver>_amd64.deb                (Debian / Ubuntu)
#   dist/material-share-<ver>-1-x86_64.pkg.tar.zst     (Arch Linux pacman -U)
#   dist/PKGBUILD + dist/.SRCINFO                      (Arch / AUR material-share-bin)

set -euo pipefail
umask 022

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_PKG="material-share"
APP_BIN="material_share"
APP_ID="dev.materialshare.app"
GH_OWNER="Gitveu"
GH_REPO="Material-Share"
MAINTAINER="Gitveu <168861277+Gitveu@users.noreply.github.com>"
PKGDESC="Material Share — cross-platform Quick Share client with Material 3 Expressive UI"

VERSION="$(awk '/^version:/ {sub(/\+.*/, "", $2); print $2; exit}' "$ROOT_DIR/pubspec.yaml")"
if [ -z "$VERSION" ]; then
  echo "Could not read version from pubspec.yaml" >&2
  exit 1
fi

echo "==> 1/5 Building Rust native core (libnearby_core.so)..."
cargo build --release --manifest-path "$ROOT_DIR/rust/Cargo.toml"

echo "==> 2/5 Building Flutter Linux Release (--tree-shake-icons)..."
rm -rf "$ROOT_DIR/build/flutter_assets"
flutter pub get
flutter build linux --release --tree-shake-icons

BUNDLE_DIR="$ROOT_DIR/build/linux/x64/release/bundle"
cp -f "$ROOT_DIR/rust/target/release/libnearby_core.so" "$BUNDLE_DIR/lib/libnearby_core.so"

DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PAYLOAD="$WORK/payload"
mkdir -p "$PAYLOAD"
cp -a "$BUNDLE_DIR/." "$PAYLOAD/"
cp -f "$ROOT_DIR/linux/assets/app_icon.png" "$PAYLOAD/app_icon.png"

normalize_modes() {
  local root="$1"
  find "$root" -type d -exec chmod 0755 {} +
  find "$root" -type f -exec chmod 0644 {} +
  shift
  for rel in "$@"; do
    [ -e "$root/$rel" ] && chmod 0755 "$root/$rel"
  done
}

write_desktop() {
  local exec_path="$1"
  local dest="$2"
  cat > "$dest" <<EOF
[Desktop Entry]
Type=Application
Name=Material Share
Comment=$PKGDESC
Exec=$exec_path %F
Icon=$APP_PKG
Categories=Network;Utility;FileTransfer;
Terminal=false
StartupWMClass=$APP_ID
EOF
}

write_window_entry() {
  local exec_path="$1"
  local dest="$2"
  cat > "$dest" <<EOF
[Desktop Entry]
Type=Application
Name=Material Share
Exec=$exec_path %F
Icon=$APP_PKG
NoDisplay=true
EOF
}

normalize_modes "$PAYLOAD" "$APP_BIN"

# ============================================================================
# 1) Portable tar.gz (also source tarball for AUR & NixOS)
# ============================================================================
echo "==> 3/5 Creating portable Linux tar.gz..."
TAR_ROOT="$WORK/$APP_PKG"
mkdir -p "$TAR_ROOT"
cp -a "$PAYLOAD/." "$TAR_ROOT/"

cat > "$TAR_ROOT/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${HOME}/.local/share/material-share"
BIN_DIR="${HOME}/.local/bin"
APP_DIR="${HOME}/.local/share/applications"
ICON_DIR="${HOME}/.local/share/icons/hicolor/512x512/apps"

mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$APP_DIR" "$ICON_DIR"
cp -R "$SRC_DIR"/* "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/material_share"
ln -sf "$INSTALL_DIR/material_share" "$BIN_DIR/material-share"
cp "$INSTALL_DIR/app_icon.png" "$ICON_DIR/material-share.png"
cp "$INSTALL_DIR/app_icon.png" "$ICON_DIR/dev.materialshare.app.png"

cat > "$APP_DIR/material-share.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Material Share
Comment=Cross-platform Quick Share client with Material 3 Expressive UI
Exec=${INSTALL_DIR}/material_share %F
Icon=material-share
Terminal=false
Categories=Network;Utility;FileTransfer;
StartupWMClass=dev.materialshare.app
DESKTOP

echo "Material Share installed to $INSTALL_DIR"
EOF
chmod 0755 "$TAR_ROOT/install.sh"

TARBALL="$DIST_DIR/MaterialShare-Linux-x64.tar.gz"
tar -czf "$TARBALL" -C "$WORK" "$APP_PKG"
TAR_SHA="$(sha256sum "$TARBALL" | cut -d' ' -f1)"
echo "  -> $(basename "$TARBALL") (sha256: $TAR_SHA)"

# ============================================================================
# 2) Debian / Ubuntu .deb
# ============================================================================
echo "==> 4/5 Creating Debian/Ubuntu .deb package..."
DEBROOT="$WORK/deb"
mkdir -p "$DEBROOT/DEBIAN" \
         "$DEBROOT/opt/$APP_PKG" \
         "$DEBROOT/usr/bin" \
         "$DEBROOT/usr/share/applications" \
         "$DEBROOT/usr/share/icons/hicolor/512x512/apps"

cp -a "$PAYLOAD/." "$DEBROOT/opt/$APP_PKG/"
ln -s "/opt/$APP_PKG/$APP_BIN" "$DEBROOT/usr/bin/$APP_PKG"
write_desktop "$APP_PKG" "$DEBROOT/usr/share/applications/$APP_PKG.desktop"
write_window_entry "$APP_PKG" "$DEBROOT/usr/share/applications/$APP_ID.desktop"
cp -f "$ROOT_DIR/linux/assets/app_icon.png" "$DEBROOT/usr/share/icons/hicolor/512x512/apps/$APP_PKG.png"
cp -f "$ROOT_DIR/linux/assets/app_icon.png" "$DEBROOT/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"

INSTALLED_KB="$(du -sk "$DEBROOT" | cut -f1)"
cat > "$DEBROOT/DEBIAN/control" <<EOF
Package: $APP_PKG
Version: $VERSION
Section: net
Priority: optional
Architecture: amd64
Maintainer: $MAINTAINER
Installed-Size: $INSTALLED_KB
Depends: libgtk-3-0t64 | libgtk-3-0, libglib2.0-0t64 | libglib2.0-0, libstdc++6, zlib1g, libx11-6, libayatana-appindicator3-1, libnotify4
Recommends: gnome-shell-extension-appindicator, xdg-desktop-portal-gtk | xdg-desktop-portal-kde | xdg-desktop-portal-gnome | zenity
Description: $PKGDESC
 Cross-platform Google Quick Share / Nearby Sharing client with Rust protocol
 core and Material 3 Expressive desktop interface.
EOF

cat > "$DEBROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  chmod -R go-w "$DPKG_ROOT/opt/material-share"
fi
EOF
normalize_modes "$DEBROOT" "opt/$APP_PKG/$APP_BIN" DEBIAN/postinst

DEB_OUT="$DIST_DIR/${APP_PKG}_${VERSION}_amd64.deb"
dpkg-deb --root-owner-group --build "$DEBROOT" "$DEB_OUT" >/dev/null
echo "  -> $(basename "$DEB_OUT")"

# ============================================================================
# 3) Arch Linux (.pkg.tar.zst + PKGBUILD + .SRCINFO)
# ============================================================================
echo "==> 5/5 Creating Arch Linux package (.pkg.tar.zst, PKGBUILD, .SRCINFO)..."
ARCHROOT="$WORK/archpkg"
mkdir -p "$ARCHROOT/opt/$APP_PKG" \
         "$ARCHROOT/usr/bin" \
         "$ARCHROOT/usr/share/applications" \
         "$ARCHROOT/usr/share/icons/hicolor/512x512/apps"

cp -a "$PAYLOAD/." "$ARCHROOT/opt/$APP_PKG/"
ln -s "/opt/$APP_PKG/$APP_BIN" "$ARCHROOT/usr/bin/$APP_PKG"
write_desktop "$APP_PKG" "$ARCHROOT/usr/share/applications/$APP_PKG.desktop"
write_window_entry "$APP_PKG" "$ARCHROOT/usr/share/applications/$APP_ID.desktop"
cp -f "$ROOT_DIR/linux/assets/app_icon.png" "$ARCHROOT/usr/share/icons/hicolor/512x512/apps/$APP_PKG.png"
cp -f "$ROOT_DIR/linux/assets/app_icon.png" "$ARCHROOT/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"
normalize_modes "$ARCHROOT" "opt/$APP_PKG/$APP_BIN"

INSTALLED_BYTES="$(du -sb "$ARCHROOT" | cut -f1)"
BUILD_DATE="$(date +%s)"
cat > "$ARCHROOT/.PKGINFO" <<EOF
pkgname = $APP_PKG
pkgbase = $APP_PKG
pkgver = ${VERSION}-1
pkgdesc = $PKGDESC
url = https://github.com/$GH_OWNER/$GH_REPO
builddate = $BUILD_DATE
packager = $MAINTAINER
size = $INSTALLED_BYTES
arch = x86_64
license = AGPL-3.0-only
depend = gtk3
depend = glibc
depend = libayatana-appindicator
depend = libnotify
optdepend = gnome-shell-extension-appindicator: tray icon on GNOME
optdepend = xdg-desktop-portal-gtk: native file dialogs
optdepend = zenity: file dialogs without an xdg-desktop-portal backend
EOF
chmod 0644 "$ARCHROOT/.PKGINFO"

ARCH_PKG_OUT="$DIST_DIR/${APP_PKG}-${VERSION}-1-x86_64.pkg.tar.zst"
(
  cd "$ARCHROOT"
  tar --zstd --owner=0 --group=0 -cf "$ARCH_PKG_OUT" .PKGINFO opt usr
)
echo "  -> $(basename "$ARCH_PKG_OUT")"

RELEASE_TAG="v${VERSION}"
if [[ "${GITHUB_REF_NAME:-}" == v* ]]; then
  RELEASE_TAG="${GITHUB_REF_NAME}"
fi
SOURCE_NAME="${APP_PKG}-bin-${VERSION}.tar.gz"
SOURCE_URL="https://github.com/$GH_OWNER/$GH_REPO/releases/download/${RELEASE_TAG}/MaterialShare-Linux-x64.tar.gz"

cat > "$DIST_DIR/PKGBUILD" <<EOF
# Maintainer: $MAINTAINER
pkgname=${APP_PKG}-bin
pkgver=${VERSION}
pkgrel=1
pkgdesc="$PKGDESC"
arch=('x86_64')
url="https://github.com/$GH_OWNER/$GH_REPO"
license=('AGPL-3.0-only')
depends=('gtk3' 'glibc' 'libayatana-appindicator' 'libnotify')
optdepends=(
  'gnome-shell-extension-appindicator: tray icon on GNOME'
  'xdg-desktop-portal-gtk: native file dialogs'
  'zenity: file dialogs without an xdg-desktop-portal backend'
)
provides=('$APP_PKG')
conflicts=('$APP_PKG')
source=("\$pkgname-\$pkgver.tar.gz::$SOURCE_URL")
sha256sums=('$TAR_SHA')

package() {
  install -dm755 "\$pkgdir/opt/$APP_PKG"
  cp -a "\$srcdir/$APP_PKG/." "\$pkgdir/opt/$APP_PKG/"
  rm -f "\$pkgdir/opt/$APP_PKG/install.sh"
  chmod 0755 "\$pkgdir/opt/$APP_PKG/$APP_BIN"
  install -dm755 "\$pkgdir/usr/bin"
  ln -s "/opt/$APP_PKG/$APP_BIN" "\$pkgdir/usr/bin/$APP_PKG"
  install -Dm644 "\$srcdir/$APP_PKG/app_icon.png" "\$pkgdir/usr/share/icons/hicolor/512x512/apps/$APP_PKG.png"
  install -Dm644 "\$srcdir/$APP_PKG/app_icon.png" "\$pkgdir/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"
  install -Dm644 /dev/stdin "\$pkgdir/usr/share/applications/$APP_PKG.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Material Share
Comment=$PKGDESC
Exec=$APP_PKG %F
Icon=$APP_PKG
Categories=Network;Utility;FileTransfer;
Terminal=false
StartupWMClass=$APP_ID
DESKTOP
  install -Dm644 /dev/stdin "\$pkgdir/usr/share/applications/$APP_ID.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Material Share
Exec=$APP_PKG %F
Icon=$APP_PKG
NoDisplay=true
DESKTOP
}
EOF

cat > "$DIST_DIR/.SRCINFO" <<EOF
pkgbase = ${APP_PKG}-bin
	pkgdesc = $PKGDESC
	pkgver = $VERSION
	pkgrel = 1
	url = https://github.com/$GH_OWNER/$GH_REPO
	arch = x86_64
	license = AGPL-3.0-only
	depends = gtk3
	depends = glibc
	depends = libayatana-appindicator
	depends = libnotify
	optdepends = gnome-shell-extension-appindicator: tray icon on GNOME
	optdepends = xdg-desktop-portal-gtk: native file dialogs
	optdepends = zenity: file dialogs without an xdg-desktop-portal backend
	provides = $APP_PKG
	conflicts = $APP_PKG
	source = $SOURCE_NAME::$SOURCE_URL
	sha256sums = $TAR_SHA

pkgname = ${APP_PKG}-bin
EOF

echo "  -> PKGBUILD, .SRCINFO"
ls -la "$DIST_DIR"
