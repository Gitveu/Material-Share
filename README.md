# Material Share

English | [Русский](README.ru.md)

Cross-platform Google Quick Share / Nearby Sharing desktop client for Windows, macOS, and Linux, built on a Rust protocol core and a Flutter Material 3 Expressive UI.

![Material Share](docs/screenshot.png)

## Features

- Local discovery and advertising over mDNS (`_FC9F5ED42C8A._tcp.local.`, native Avahi on Linux) and BLE (`0xFEF3` / `0xFE2C` Fast Initiation on Windows, Linux BlueZ, and macOS CoreBluetooth).
- Transports: Wi-Fi LAN TCP, Bluetooth Classic RFCOMM (`NEARBY_SHARING` UUID), automatic Bandwidth Upgrade (BWU) from Bluetooth to Wi-Fi LAN / temporary Wi-Fi Hotspot / Wi-Fi Direct with profile cleanup, plus manual Direct Wi-Fi hotspot mode.
- End-to-end encrypted transfers using UKEY2 (`P-256 ECDH`, `SHA-512`), `D2DConnectionContextV1` (`AES-256-CBC` + `HMAC-SHA256`), and Quick Share certificates (`AES-256-CTR` + `ECDSA P-256`).
- Sending and receiving files, nested folders, text/URLs, and Wi-Fi credentials, plus router-free Direct Wi-Fi hotspot mode.
- QR code pairing (`https://near.by/qrcode?key=...`) with cryptographic verification.
- Google account sign-in via OAuth 2.0 PKCE and HTTP/2 gRPC (`NearbyService`) for device publishing, shared credentials, and "Your devices" / contacts visibility.
- Desktop integration: file-manager context menus (Windows Explorer, KDE Dolphin, GNOME Nautilus, macOS Finder Quick Action), `Ctrl+V`/`Cmd+V` clipboard paste, image preview & clipboard copy, taskbar progress, wake lock during transfers, per-device download folders, history search/filters/resend, and signed in-app updates.
- Open-file lock protection: shared-read opening, automatic point-in-time snapshotting for files open in editors (e.g. Excel/Word), preflight lock detection via Windows Restart Manager / Unix `lsof` with the blocking app name, and clean remote cancel on mid-transfer lock/size changes.
- UI languages: System, English, and Russian.

## Installation

Prebuilt binaries and checksums (`SHA256SUMS`, `SHA256SUMS.sig`) are available on the [Releases](https://github.com/Gitveu/Material-Share/releases) page:

- **Windows:** `MaterialShare-Setup-Windows-x64.exe` (Inno Setup installer) or `MaterialShare-Portable-Windows-x64.zip`
- **macOS:** `MaterialShare-macOS-arm64.dmg` (Apple Silicon) or `MaterialShare-macOS-x86_64.dmg` (Intel)
- **Linux:** `material-share_*_amd64.deb`, `material-share-*-x86_64.pkg.tar.zst` (Arch Linux), `PKGBUILD`, or `MaterialShare-Linux-x64.tar.gz`

### NixOS (`flake.nix`)

```nix
inputs.material-share.url = "github:Gitveu/Material-Share";
```

Enable the module in your NixOS configuration (opens UDP port 5353 for mDNS when `openFirewall` is enabled):

```nix
programs.material-share = {
  enable = true;
  openFirewall = true;
};
```

## Architecture

- **`rust/` (`nearby_core`)**: Rust `cdylib` (`nearby_core.dll`, `libnearby_core.so`, `libnearby_core.dylib`) implementing mDNS discovery/advertising, `OfflineFrame` / `wire_format.proto` framing, UKEY2 + AES/ECDSA cryptography, QR parsing, OAuth 2.0 PKCE, and HTTP/2 gRPC client.
- **`lib/`**: Flutter desktop application with FFI bindings (`lib/core/nearby_ffi.dart`), drag-and-drop, tray/window management, and settings/history pages.
- **`packages/kequi/`**: Material 3 Expressive components and GLSL shaders adapted from [Lemonochka/keqdroid](https://github.com/Lemonochka/keqdroid) (AGPL-3.0).

## Building from source

### 1. Rust core

```bash
cd rust
cargo test
cargo build --release
```

On Windows with MSVC toolchain installed (if the default toolchain is `gnu`):

```powershell
cargo +stable-x86_64-pc-windows-msvc build --release
```

### 2. Flutter application

```bash
flutter pub get
flutter test
flutter run -d windows   # or linux / macos
```

On Windows and Linux, CMake copies `nearby_core.dll` / `libnearby_core.so` from `rust/target/release/` next to the built executable.

### 3. Packaging

- **Windows (Inno Setup 6 installer + portable ZIP):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts/build_windows_installer.ps1
  ```
- **macOS (arm64 and x86_64 DMGs):**
  ```bash
  ./scripts/build_macos_dmg.sh all
  ```
- **Linux (.deb, Arch .pkg.tar.zst, PKGBUILD, .tar.gz):**
  ```bash
  ./scripts/build_linux_bundle.sh
  ```

Automated multi-platform builds and signed releases are configured in [.github/workflows/release.yml](.github/workflows/release.yml).

## License

Licensed under **GNU AGPLv3** (see [LICENSE](LICENSE)), matching the included `packages/kequi` dependency.
