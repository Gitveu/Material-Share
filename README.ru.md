# Material Share

[English](README.md) | Русский

Кроссплатформенный десктоп-клиент Google Quick Share / Nearby Sharing для Windows, macOS и Linux на базе ядра на Rust и интерфейса Flutter Material 3 Expressive.

![Material Share](docs/screenshot.png)

## Возможности

- Обнаружение и реклама через mDNS (`_FC9F5ED42C8A._tcp.local.`, нативный Avahi на Linux) и BLE (`0xFEF3` / `0xFE2C` Fast Initiation на Windows, Linux BlueZ и macOS CoreBluetooth).
- Транспорты: Wi-Fi LAN TCP, Bluetooth Classic RFCOMM (`NEARBY_SHARING` UUID), автоматический Bandwidth Upgrade (BWU) с Bluetooth на Wi-Fi LAN / временный Wi-Fi Hotspot / Wi-Fi Direct с автоочисткой профиля, а также ручной режим Direct Wi-Fi.
- Шифрование передач через UKEY2 (`P-256 ECDH`, `SHA-512`), `D2DConnectionContextV1` (`AES-256-CBC` + `HMAC-SHA256`) и сертификаты Quick Share (`AES-256-CTR` + `ECDSA P-256`).
- Отправка и приём файлов, вложенных папок, текста/ссылок и учётных данных Wi-Fi, а также режим Direct Wi-Fi (точка доступа без роутера).
- Подключение по QR-коду (`https://near.by/qrcode?key=...`) с криптографическим подтверждением.
- Вход в аккаунт Google через OAuth 2.0 PKCE и HTTP/2 gRPC (`NearbyService`) для публикации устройства, синхронизации сертификатов и режимов видимости ("Ваши устройства", "Контакты").
- Десктопная интеграция: контекстные меню проводника (Windows Explorer, KDE Dolphin, GNOME Nautilus, macOS Finder Quick Action), вставка из буфера (`Ctrl+V`/`Cmd+V`), превью и копирование принятых изображений, прогресс в панели задач, блокировка сна во время передачи, сортировка по папкам устройств, поиск/фильтры/повторная отправка в истории и подписанные обновления.
- Защита от заблокированных файлов: чтение с `FILE_SHARE_READ/WRITE/DELETE`, автоматический снимок (snapshot) для файлов, открытых в редакторах (Excel/Word), ранняя проверка блокировок через Windows Restart Manager / Unix `lsof` с указанием программы и корректная отмена на телефоне без зависаний на 1%/99%.
- Языки интерфейса: системный, русский и английский.

## Установка

Готовые сборки и контрольные суммы (`SHA256SUMS`, `SHA256SUMS.sig`) публикуются на странице [Releases](https://github.com/Gitveu/Material-Share/releases):

- **Windows:** `MaterialShare-Setup-Windows-x64.exe` (установщик Inno Setup) или `MaterialShare-Portable-Windows-x64.zip`
- **macOS:** `MaterialShare-macOS-arm64.dmg` (Apple Silicon) или `MaterialShare-macOS-x86_64.dmg` (Intel)
- **Linux:** `material-share_*_amd64.deb`, `material-share-*-x86_64.pkg.tar.zst` (Arch Linux), `PKGBUILD` или `MaterialShare-Linux-x64.tar.gz`

### NixOS (`flake.nix`)

```nix
inputs.material-share.url = "github:Gitveu/Material-Share";
```

Включите модуль в конфигурации NixOS (при `openFirewall = true` автоматически открывается UDP-порт 5353 для mDNS):

```nix
programs.material-share = {
  enable = true;
  openFirewall = true;
};
```

## Архитектура

- **`rust/` (`nearby_core`)**: библиотека `cdylib` (`nearby_core.dll`, `libnearby_core.so`, `libnearby_core.dylib`), реализующая mDNS, фрейминг `OfflineFrame` / `wire_format.proto`, криптографию UKEY2 + AES/ECDSA, разбор QR, OAuth 2.0 PKCE и HTTP/2 gRPC клиент.
- **`lib/`**: десктоп-интерфейс на Flutter с FFI-мостом (`lib/core/nearby_ffi.dart`), drag-and-drop, управлением окном/треем и экранами обмена, истории и настроек.
- **`packages/kequi/`**: компоненты Material 3 Expressive и GLSL-шейдеры из [Lemonochka/keqdroid](https://github.com/Lemonochka/keqdroid) (AGPL-3.0).

## Сборка из исходников

### 1. Rust-ядро

```bash
cd rust
cargo test
cargo build --release
```

На Windows с установленным Visual Studio MSVC (если toolchain по умолчанию `gnu`):

```powershell
cargo +stable-x86_64-pc-windows-msvc build --release
```

### 2. Flutter-приложение

```bash
flutter pub get
flutter test
flutter run -d windows   # или linux / macos
```

При сборке под Windows и Linux CMake автоматически копирует `nearby_core.dll` / `libnearby_core.so` из `rust/target/release/` рядом с исполняемым файлом.

### 3. Упаковка релизов

- **Windows (установщик Inno Setup 6 + portable ZIP):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts/build_windows_installer.ps1
  ```
- **macOS (arm64 и x86_64 DMG):**
  ```bash
  ./scripts/build_macos_dmg.sh all
  ```
- **Linux (.deb, Arch .pkg.tar.zst, PKGBUILD, .tar.gz):**
  ```bash
  ./scripts/build_linux_bundle.sh
  ```

Автоматическая сборка под все платформы и подпись релизов настроены в [.github/workflows/release.yml](.github/workflows/release.yml).

## Лицензия

Проект распространяется под лицензией **GNU AGPLv3** (см. [LICENSE](LICENSE)), в соответствии с лицензией включённого пакета `packages/kequi`.
