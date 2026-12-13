#!/usr/bin/env bash
# Build and package separate arm64 (Apple Silicon) and x86_64 (Intel) macOS DMGs
# modeled after keqdroid's styled Finder DMG layout:
#   dist/MaterialShare-macOS-arm64.dmg
#   dist/MaterialShare-macOS-x86_64.dmg
#
# Usage:
#   bash scripts/build_macos_dmg.sh [all|native|arm64|x86_64] [--skip-flutter]

set -euo pipefail
umask 022

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

TARGET="all"
SKIP_FLUTTER=0

for arg in "$@"; do
  case "$arg" in
    all|native|arm64|x86_64) TARGET="$arg" ;;
    --skip-flutter) SKIP_FLUTTER=1 ;;
    *)
      echo "Usage: $0 [all|native|arm64|x86_64] [--skip-flutter]" >&2
      exit 1
      ;;
  esac
done

case "$TARGET" in
  all) ARCHS=(arm64 x86_64) ;;
  native) ARCHS=("$(uname -m)") ;;
  arm64) ARCHS=(arm64) ;;
  x86_64) ARCHS=(x86_64) ;;
esac

rust_target_for() {
  case "$1" in
    arm64) echo "aarch64-apple-darwin" ;;
    x86_64) echo "x86_64-apple-darwin" ;;
    *) echo "Unsupported arch: $1" >&2; exit 1 ;;
  esac
}

VERSION="$(awk '/^version:/ {sub(/\+.*/, "", $2); print $2; exit}' "$ROOT_DIR/pubspec.yaml")"
SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:--}"
DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"

echo "==> 1/4 Building Rust native core (libnearby_core.dylib) for: ${ARCHS[*]}..."
for arch in "${ARCHS[@]}"; do
  triple="$(rust_target_for "$arch")"
  rustup target add "$triple" >/dev/null 2>&1 || true
  cargo build --release --target "$triple" --manifest-path "$ROOT_DIR/rust/Cargo.toml"
done

if [ "$SKIP_FLUTTER" -eq 0 ]; then
  echo "==> 2/4 Building Flutter macOS Release (--tree-shake-icons)..."
  rm -rf "$ROOT_DIR/build/flutter_assets"
  flutter pub get
  flutter build macos --release --tree-shake-icons
fi

PRODUCTS_DIR="$ROOT_DIR/build/macos/Build/Products/Release"
APP_SRC="$PRODUCTS_DIR/Material Share.app"
if [ ! -d "$APP_SRC" ]; then
  APP_SRC="$(find "$PRODUCTS_DIR" -maxdepth 1 -name '*.app' | head -n 1)"
fi
if [ ! -d "$APP_SRC" ]; then
  echo "Built macOS .app bundle not found in $PRODUCTS_DIR" >&2
  exit 1
fi

thin_bundle_to_arch() {
  local app_dir="$1"
  local arch="$2"
  while IFS= read -r -d '' file; do
    [ -L "$file" ] && continue
    local info
    info="$(lipo -info "$file" 2>/dev/null || true)"
    case "$info" in
      "Architectures in the fat file:"*)
        local tmp="${file}.thin.${arch}"
        lipo -thin "$arch" "$file" -output "$tmp"
        mv -f "$tmp" "$file"
        ;;
      "Non-fat file:"*)
        if [[ "$info" != *"is architecture: $arch" ]]; then
          echo "Unexpected single-arch binary for $arch build: $info" >&2
          exit 1
        fi
        ;;
    esac
  done < <(find "$app_dir" -type f -print0)
}

STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/material-share-dmg.XXXXXX")"
ATTACHED_DEV=""
cleanup() {
  if [ -n "$ATTACHED_DEV" ]; then
    hdiutil detach "$ATTACHED_DEV" -force >/dev/null 2>&1 || true
    ATTACHED_DEV=""
  fi
  rm -rf "$STAGE_ROOT"
}
trap cleanup EXIT

create_styled_dmg() {
  local stage_dir="$1"
  local vol_name="$2"
  local dmg_path="$3"
  local rw_dmg="$STAGE_ROOT/rw.dmg"

  rm -f "$rw_dmg" "$dmg_path"

  local size_mb
  size_mb="$(( $(du -sm "$stage_dir" | awk '{print $1}') + 32 ))"

  hdiutil create \
    -volname "$vol_name" \
    -srcfolder "$stage_dir" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -size "${size_mb}m" \
    -ov \
    "$rw_dmg"

  local attach_out mount_dir disk_name
  attach_out="$(hdiutil attach -readwrite -noverify -noautoopen "$rw_dmg")"
  ATTACHED_DEV="$(printf '%s\n' "$attach_out" | awk '/\/Volumes\// {print $1; exit}')"
  mount_dir="$(printf '%s\n' "$attach_out" | awk -F '\t' '/\/Volumes\// {print $NF; exit}')"
  disk_name="$(basename "$mount_dir")"

  if [ -z "$ATTACHED_DEV" ] || [ -z "$mount_dir" ]; then
    echo "Failed to mount temporary DMG: $rw_dmg" >&2
    exit 1
  fi

  if ! osascript - "$disk_name" "$mount_dir" <<'APPLESCRIPT'
on run argv
  set diskName to item 1 of argv
  set mountDir to item 2 of argv
  set dsStore to quoted form of (mountDir & "/.DS_Store")

  tell application "Finder"
    tell disk diskName
      open
      set theX to 200
      set theY to 120
      set theW to 660
      set theH to 400

      tell container window
        set current view to icon view
        set toolbar visible to false
        set statusbar visible to false
        set bounds to {theX, theY, theX + theW, theY + theH}
      end tell

      set opts to the icon view options of container window
      tell opts
        set icon size to 128
        set text size to 14
        set arrangement to not arranged
      end tell

      set extension hidden of item "Material Share.app" to true
      set position of item "Material Share.app" to {185, 185}
      set position of item "Applications" to {475, 185}

      close
      open
      delay 1
      tell container window
        set statusbar visible to false
        set bounds to {theX, theY, theX + theW - 10, theY + theH - 10}
      end tell
      delay 1
      tell container window
        set statusbar visible to false
        set bounds to {theX, theY, theX + theW, theY + theH}
      end tell
      update without registering applications
      delay 2
      close
    end tell

    repeat 15 times
      if (do shell script "[ -s " & dsStore & " ] && echo 1 || echo 0") is "1" then exit repeat
      delay 1
    end repeat
  end tell
end run
APPLESCRIPT
  then
    echo "Warning: Finder layout styling skipped (headless or AppleScript denied)" >&2
  fi

  rm -rf "$mount_dir/.fseventsd" "$mount_dir/.Trashes" 2>/dev/null || true
  sync
  sleep 1

  hdiutil detach "$ATTACHED_DEV" >/dev/null || hdiutil detach "$ATTACHED_DEV" -force >/dev/null
  ATTACHED_DEV=""

  hdiutil convert "$rw_dmg" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    -o "$dmg_path"

  rm -f "$rw_dmg"
}

echo "==> 3/4 & 4/4 Thinning bundles, embedding Rust dylib, signing & packing styled DMGs..."
for arch in "${ARCHS[@]}"; do
  triple="$(rust_target_for "$arch")"
  STAGE_DIR="$STAGE_ROOT/$arch"
  mkdir -p "$STAGE_DIR"
  APP_DST="$STAGE_DIR/Material Share.app"
  cp -R "$APP_SRC" "$APP_DST"

  echo "  -> Thinning Material Share.app to $arch..."
  thin_bundle_to_arch "$APP_DST" "$arch"

  FRAMEWORKS_DIR="$APP_DST/Contents/Frameworks"
  mkdir -p "$FRAMEWORKS_DIR"
  DYLIB_SRC="$ROOT_DIR/rust/target/$triple/release/libnearby_core.dylib"
  cp -f "$DYLIB_SRC" "$FRAMEWORKS_DIR/libnearby_core.dylib"
  install_name_tool -id "@rpath/libnearby_core.dylib" "$FRAMEWORKS_DIR/libnearby_core.dylib"
  codesign --force --sign "$SIGN_IDENTITY" "$FRAMEWORKS_DIR/libnearby_core.dylib"

  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DST"
  codesign --verify --deep --strict "$APP_DST"

  ln -s /Applications "$STAGE_DIR/Applications"
  DMG_OUT="$DIST_DIR/MaterialShare-macOS-${arch}.dmg"
  echo "  -> Creating styled DMG: $DMG_OUT"
  create_styled_dmg "$STAGE_DIR" "Material Share $VERSION" "$DMG_OUT"
  echo "  Done: $DMG_OUT ($(wc -c < "$DMG_OUT" | tr -d ' ') bytes)"
  rm -rf "$STAGE_DIR"
done
