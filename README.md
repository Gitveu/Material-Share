# Quick Share (Multiplatform)

Кроссплатформенный (Windows, Linux, macOS) клиент **Quick Share / Nearby Sharing**, реализующий протокол и функциональность Google Quick Share `1.0.2757` на **Rust FFI** (`rust/`) с интерфейсом на **Flutter** и дизайн-системой **`packages/kequi`** (из `Lemonochka/keqdroid`).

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
  - `dist/QuickShare-Setup-Windows-x64.exe` — стандартный мастер установки **Inno Setup 6** (`windows/installer/quick_share.iss`, `WizardStyle=modern dynamic`, сжатие LZMA2, выбор языка/папки/задач, опциональная установка для текущего пользователя или всех пользователей, ярлыки, автозапуск в трей, пункт ПКМ в Проводнике и штатный деинсталлятор). Требует установленный Inno Setup 6 (`winget install --id JRSoftware.InnoSetup --scope user`).
  - `dist/QuickShare-Portable-Windows-x64.zip` — портативный `.zip`-архив (распаковать в любую папку и запускать `nearby_share.exe`).
- **macOS (`.dmg`):**
  ```bash
  ./scripts/build_macos_dmg.sh
  ```
  Встраивает `libnearby_core.dylib` в `Quick Share.app/Contents/Frameworks/`, выполняет ad-hoc `codesign` и создаёт `dist/QuickShare-macOS.dmg`.
- **Linux (`.tar.gz` + `.desktop`):**
  ```bash
  ./scripts/build_linux_bundle.sh
  ```
  Создаёт `dist/QuickShare-Linux-x64.tar.gz` с `libnearby_core.so`, иконкой и `install.sh`.
- **GitHub Actions (автосборка релизов):** [release.yml](.github/workflows/release.yml) собирает Windows `.exe` + `.zip`, macOS `.dmg` и Linux `.tar.gz` по тегу `v*` или вручную (`workflow_dispatch`). Для встраивания входа в Google в релизные библиотеки (`.dll`/`.dylib`/`.so`) достаточно добавить в `Settings → Secrets and variables → Actions` секреты `NEARBY_OAUTH_CLIENT_ID` и `NEARBY_OAUTH_CLIENT_SECRET` (при сборке без секретов всё компилируется штатно, локальный обмен работает полностью).

## Лицензия

Проект распространяется под лицензией **GNU AGPLv3** (см. [LICENSE](LICENSE)), в соответствии с лицензией включённого пакета `packages/kequi`.
