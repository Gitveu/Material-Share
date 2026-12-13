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

### 3. Настройка Google OAuth 2.0 (опционально)

Локальный обмен (файлы, папки, текст, Wi-Fi, QR, mDNS) работает сразу без аккаунта Google.
Для входа в аккаунт Google и облачной синхронизации сертификатов/привязок укажите Desktop OAuth Client ID в разделе **Настройки → Аккаунт Google и облако → Настройки OAuth 2.0 Client** или через переменные окружения:

```bash
NEARBY_OAUTH_CLIENT_ID=<your-desktop-client-id>
NEARBY_OAUTH_CLIENT_SECRET=<optional-client-secret>
```

## Лицензия

Проект распространяется под лицензией **GNU AGPLv3** (см. [LICENSE](LICENSE)), в соответствии с лицензией включённого пакета `packages/kequi`.
