# Material Share

Кроссплатформенный (Windows, Linux, macOS) клиент **Material Share**, реализующий протокол Google Quick Share / Nearby Sharing `1.0.2757` на **Rust FFI** (`rust/`) с интерфейсом на **Flutter** и дизайн-системой **`packages/kequi`** (из `Lemonochka/keqdroid`).

## Архитектура

- **`rust/` (`nearby_core`)** — кроссплатформенное ядро протокола (собирается в `cdylib`: `nearby_core.dll`, `libnearby_core.so`, `libnearby_core.dylib`):
  - **Discovery & Advertising:** mDNS `_FC9F5ED42C8A._tcp.local.` (`NearbySharing` service hash), двоичный кодек `EndpointInfo` и `SharingAdvertisement` (тип устройства, `salt`, `encrypted_metadata_key`, имя устройства, `vendor_id`).
  - **Криптография и транспорт:** TCP-сервер/клиент с `OfflineFrame` фреймингом, полный 3-шаговый **UKEY2** (`P-256 ECDH` + `SHA-512` commitment + 4-значный PIN), шифрованный канал **D2DConnectionContextV1** (`AES-256-CBC` + `HMAC-SHA256`), **PairedKeyEncryption** / **PairedKeyResult**, приватные и публичные сертификаты (`AES-256-CTR` + `ECDSA P-256`).
  - **Обмен данными (`wire_format.proto`):** отправка и приём файлов, вложенных папок (с защитой от path traversal и дедупликацией имён), текста/URL и учётных данных Wi-Fi; подсчёт скорости, прогресса и ETA; отмена, отклонение, автоприём для «Ваших устройств» и QR.
  - **QR-код:** генерация и разбор `https://near.by/qrcode?key=...` с криптографическим подтверждением `qr_code_handshake_data`.
  - **Google-аккаунт и облачные RPC:** OAuth 2.0 PKCE с локальным loopback-сервером (`accounts.google.com` / `oauth2.googleapis.com`) и HTTP/2 gRPC клиент `google.nearby.identity.v1.NearbyService` (`nearby.googleapis.com`: `GetAccountInfo`, `PublishDevice`, `QuerySharedCredentials`, `InitiateBinding`, `JoinBinding`, `DeleteBinding`, `ListBindings`).
  - **Синхронизация и бэкап:** поиск устройств для привязки, управление привязками (`SyncBinding`) и папками сохранения.
  - **Диагностика:** статус радио/сети и генерация диагностического дампа.
- **`lib/`** — Flutter desktop UI (Windows, Linux, macOS) с FFI-мостом (`lib/core/nearby_ffi.dart`), drag-and-drop, системными уведомлениями, экранами онбординга, обмена, истории, бэкапа и настроек.
- **`packages/kequi/`** — локальная копия выразительного UI-кита Material 3 Expressive + GLSL-шейдеров (лицензия **AGPL-3.0**, источник: `https://github.com/Lemonochka/keqdroid`).

## Сборка и запуск

### 1. Сборка Rust-ядра

```bash
cd rust
cargo test
cargo build --release
```

> На Windows с установленным Visual Studio MSVC, если toolchain по умолчанию `gnu`, используйте:
> `cargo +stable-x86_64-pc-windows-msvc build --release`

### 2. Сборка и запуск Flutter-приложения

```bash
flutter pub get
flutter test
flutter run -d windows   # или linux / macos
```

При сборке под Windows и Linux CMake автоматически копирует `nearby_core.dll` / `libnearby_core.so` из `rust/target/release/` рядом с исполняемым файлом.

### 3. Сборка установщиков (`.exe` / `.dmg` / Linux)

- **Windows (Inno Setup 6 установщик `.exe` + portable `.zip`):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts/build_windows_installer.ps1
  ```
  Собирает `rust/target/release/nearby_core.dll`, Flutter Release (`--no-tree-shake-icons`) и создаёт в `dist/`:
  - `dist/MaterialShare-Setup-Windows-x64.exe` — стандартный мастер установки **Inno Setup 6** (`windows/installer/material_share.iss`, `WizardStyle=modern dynamic`, сжатие LZMA2, выбор языка/папки/задач, опциональная установка для текущего пользователя или всех пользователей, ярлыки, автозапуск в трей, пункт ПКМ в Проводнике и штатный деинсталлятор). Требует установленный Inno Setup 6 (`winget install --id JRSoftware.InnoSetup --scope user`).
  - `dist/MaterialShare-Portable-Windows-x64.zip` — портативный `.zip`-архив (распаковать в любую папку и запускать `material_share.exe`).
- **macOS (отдельные `arm64` и `x86_64` стилизованные `.dmg`):**
  ```bash
  ./scripts/build_macos_dmg.sh all
  ```
  Собирает тонкие бандлы `arm64` (Apple Silicon) и `x86_64` (Intel) с встроенным `libnearby_core.dylib`, ad-hoc `codesign` и стилизованным Finder-окном (`Material Share.app` → `Applications`) в `dist/MaterialShare-macOS-arm64.dmg` и `dist/MaterialShare-macOS-x86_64.dmg`.
- **Linux (`.deb`, Arch Linux `.pkg.tar.zst` + `PKGBUILD`, portable `.tar.gz`):**
  ```bash
  ./scripts/build_linux_bundle.sh
  ```
  Собирает в `dist/` сразу:
  - `material-share_<ver>_amd64.deb` (Debian / Ubuntu)
  - `material-share-<ver>-1-x86_64.pkg.tar.zst` + `PKGBUILD` / `.SRCINFO` (Arch Linux / AUR)
  - `MaterialShare-Linux-x64.tar.gz` (portable + источник для AUR и NixOS)
- **NixOS (`flake.nix`):**
  Подключите флейк `inputs.material-share.url = "github:Gitveu/Material-Share";` и включите модуль `programs.material-share.enable = true;` (модуль автоматически открывает mDNS UDP 5353 в firewall, управляется опцией `programs.material-share.openFirewall`).
- **GitHub Actions (автосборка подписанных релизов):** [release.yml](.github/workflows/release.yml) собирает Windows `.exe` + `.zip`, macOS `arm64` + `x86_64` `.dmg`, Linux `.deb` + Arch `.pkg.tar.zst` + `PKGBUILD` + `.tar.gz`, считает `SHA256SUMS` и подписывает `SHA256SUMS.sig` ключом Ed25519 (`RELEASE_SIGNING_KEY`).

## Лицензия

Проект распространяется под лицензией **GNU AGPLv3** (см. [LICENSE](LICENSE)), в соответствии с лицензией включённого пакета `packages/kequi`.
