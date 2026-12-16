import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:material_ui/material_ui.dart';

import 'models.dart';

/// Bilingual (Russian / English) localization with System locale auto-detection.
///
/// Controlled via `AppSettings.localeMode`:
/// - `'system'` — follows OS locale (`ru` -> Russian, any other -> English)
/// - `'ru'` — Russian
/// - `'en'` — English
class AppStrings {
  const AppStrings._(this.isRu);

  static const AppStrings ru = AppStrings._(true);
  static const AppStrings en = AppStrings._(false);

  final bool isRu;

  String get languageCode => isRu ? 'ru' : 'en';

  static Locale? localeForMode(String localeMode) => switch (localeMode) {
        'ru' => const Locale('ru'),
        'en' => const Locale('en'),
        _ => null,
      };

  static bool resolveIsRu(String localeMode) {
    if (localeMode == 'ru') return true;
    if (localeMode == 'en') return false;
    return PlatformDispatcher.instance.locale.languageCode.toLowerCase() ==
        'ru';
  }

  static AppStrings forMode(String localeMode) =>
      resolveIsRu(localeMode) ? ru : en;

  static AppStrings of(BuildContext context) {
    final locale = Localizations.maybeLocaleOf(context) ??
        PlatformDispatcher.instance.locale;
    return locale.languageCode.toLowerCase() == 'ru' ? ru : en;
  }

  String _t(String ruText, String enText) => isRu ? ruText : enText;

  // ---- Common ----
  String get appName => 'Material Share';
  String get cancel => _t('Отмена', 'Cancel');
  String get close => _t('Закрыть', 'Close');
  String get save => _t('Сохранить', 'Save');
  String get done => _t('Готово', 'Done');
  String get ok => _t('ОК', 'OK');
  String get copy => _t('Копировать', 'Copy');
  String get copied => _t('Скопировано', 'Copied');
  String get openFolder => _t('Открыть папку', 'Open folder');
  String get openLink => _t('Открыть ссылку', 'Open link');
  String get showAction => _t('Показать', 'Show');
  String get open => _t('Открыть', 'Open');
  String get retry => _t('Повторить', 'Retry');
  String get clear => _t('Очистить', 'Clear');
  String get accept => _t('Принять', 'Accept');
  String get reject => _t('Отклонить', 'Reject');
  String get send => _t('Отправить', 'Send');
  String get settings => _t('Настройки', 'Settings');
  String get signIn => _t('Войти', 'Sign in');
  String get signOut => _t('Выйти', 'Sign out');
  String get remove => _t('Удалить', 'Remove');
  String get back => _t('Назад', 'Back');

  // ---- Visibility modes ----
  String visibilityLabel(VisibilityMode mode) => switch (mode) {
        VisibilityMode.everyone => _t('Все рядом', 'Everyone'),
        VisibilityMode.allContacts => _t('Все контакты', 'Contacts'),
        VisibilityMode.selectedContacts =>
          _t('Выбранные контакты', 'Selected contacts'),
        VisibilityMode.yourDevices => _t('Ваши устройства', 'Your devices'),
        VisibilityMode.noOne => _t('Скрыто', 'Hidden'),
      };

  String visibilitySubtitle(VisibilityMode mode) => switch (mode) {
        VisibilityMode.everyone => _t(
            'Любое устройство поблизости может делиться с вами',
            'Anyone nearby can share with you',
          ),
        VisibilityMode.allContacts => _t(
            'Только контакты из вашего аккаунта Google',
            'Only contacts from your Google account',
          ),
        VisibilityMode.selectedContacts => _t(
            'Только выбранные контакты',
            'Only chosen contacts',
          ),
        VisibilityMode.yourDevices => _t(
            'Устройства с тем же аккаунтом Google',
            'Devices signed in to the same Google account',
          ),
        VisibilityMode.noOne => _t(
            'Никто не может найти это устройство',
            'No one can discover this device',
          ),
      };

  String wifiSecurityLabel(WifiSecurityType sec) => switch (sec) {
        WifiSecurityType.open => _t('Открытая (Open)', 'Open'),
        WifiSecurityType.psk => 'WPA / WPA2 (PSK)',
        WifiSecurityType.sae => 'WPA3 (SAE)',
        WifiSecurityType.wep => 'WEP',
        WifiSecurityType.unknown => _t('Авто', 'Auto'),
      };

  String transferStatusLabel(TransferStatus status) => switch (status) {
        TransferStatus.connecting => _t('Подключение…', 'Connecting…'),
        TransferStatus.awaitingLocalConfirmation =>
          _t('Ожидает вашего подтверждения', 'Waiting for your confirmation'),
        TransferStatus.awaitingRemoteAcceptance =>
          _t('Ожидает принятия на устройстве…', 'Waiting for recipient…'),
        TransferStatus.inProgress => _t('Передача…', 'Transferring…'),
        TransferStatus.complete => _t('Завершено', 'Completed'),
        TransferStatus.failed => _t('Ошибка передачи', 'Transfer failed'),
        TransferStatus.rejected => _t('Отклонено', 'Declined'),
        TransferStatus.cancelled => _t('Отменено', 'Cancelled'),
        TransferStatus.timedOut => _t('Истекло время ожидания', 'Timed out'),
        TransferStatus.connectionResponseFailed =>
          _t('Ошибка ответа соединения', 'Connection response failed'),
        TransferStatus.mediaUnavailable =>
          _t('Файл недоступен', 'Media unavailable'),
        TransferStatus.notEnoughSpace =>
          _t('Недостаточно места на диске', 'Not enough storage space'),
        TransferStatus.unsupportedAttachmentType =>
          _t('Неподдерживаемый тип вложения', 'Unsupported attachment type'),
        TransferStatus.deviceAuthenticationFailed =>
          _t('Ошибка проверки устройства', 'Device verification failed'),
        TransferStatus.incompletePayloads =>
          _t('Переданы не все файлы', 'Incomplete payloads'),
        TransferStatus.unknown => _t('Неизвестно', 'Unknown'),
      };

  // ---- Tray menu ----
  String get trayOpen => _t('Открыть Material Share', 'Open Material Share');
  String get trayTemp10 => _t('Всем на 10 минут', 'Everyone for 10 minutes');
  String get trayQuit => _t('Выход', 'Quit');

  // ---- Share page ----
  String get readyToReceive => _t('Готов к приёму', 'Ready to receive');
  String get receivingDisabled => _t('Приём отключён', 'Receiving disabled');
  String get dropFilesHint => _t(
        'Перетащите файлы, папки или текст сюда',
        'Drop files, folders, or text here',
      );
  String get dropHereNow => _t('Отпустите, чтобы добавить', 'Drop to attach');
  String get selectFiles => _t('Выбрать файлы', 'Select files');
  String get selectFolder => _t('Выбрать папку', 'Select folder');
  String get shareText => _t('Текст / ссылка', 'Text / link');
  String get shareWifi => _t('Сеть Wi-Fi', 'Wi-Fi network');
  String get qrCode => _t('QR-код', 'QR code');
  String get stopQr => _t('Скрыть QR', 'Hide QR');
  String get nearbyDevices => _t('Устройства рядом', 'Nearby devices');
  String get searchingDevices =>
      _t('Поиск устройств поблизости…', 'Looking for nearby devices…');
  String get noDevicesHint => _t(
        'Убедитесь, что на другом устройстве включён Quick Share и оно находится в той же сети Wi-Fi',
        'Make sure Quick Share is turned on and both devices are on the same Wi-Fi network',
      );
  String get qrScanHint => _t(
        'Наведите камеру телефона на QR-код для мгновенной передачи',
        'Scan this QR code with your phone camera to transfer immediately',
      );
  String get copyQrLink => _t('Копировать ссылку QR', 'Copy QR link');
  String get qrLinkCopied => _t('Ссылка QR скопирована', 'QR link copied');
  String get stagingTitle => _t('Готово к отправке', 'Ready to send');
  String get clearSelection => _t('Очистить', 'Clear');
  String get sendTo => _t('Отправить', 'Send');
  String get receivedFrom => _t('Получено от', 'Received from');
  String get sentTo => _t('Отправлено на', 'Sent to');
  String get visibilityDropdownHint => _t('Кто может отправлять вам', 'Who can share with you');
  String get everyoneFor10Min => _t('Всем на 10 мин', 'Everyone for 10 min');
  String tempEveryoneRemaining(int mins, int secs) => isRu
      ? 'Всем ещё $mins:${secs.toString().padLeft(2, '0')}'
      : 'Everyone · $mins:${secs.toString().padLeft(2, '0')} left';
  String filesCount(int count) => isRu ? '$count файл.' : '$count file(s)';
  String attachmentsCount(int count) => isRu ? '$count влож.' : '$count item(s)';
  String get accountTooltip => _t('Аккаунт Google', 'Google account');
  String get settingsTooltip => _t('Настройки', 'Settings');
  String get historyTooltip => _t('История передач', 'Transfer history');
  String get lanDisabledBanner => _t(
        'Локальная сеть недоступна — подключитесь к Wi-Fi или Ethernet',
        'Local network unavailable — connect to Wi-Fi or Ethernet',
      );
  String get firewallBanner => _t(
        'Брандмауэр может блокировать входящие подключения Quick Share',
        'Firewall may block incoming Quick Share connections',
      );
  String get noAccountForVisibility => _t(
        'Для режима «Ваши устройства» и «Контакты» войдите в аккаунт Google',
        'Sign in to a Google account to use Your devices or Contacts',
      );
  String get yourDeviceBadge => _t('Ваше устройство', 'Your device');
  String get knownContactBadge => _t('Контакт', 'Contact');

  // ---- Settings page ----
  String get settingsTitle => _t('Настройки', 'Settings');
  String get deviceNameTitle => _t('Имя устройства', 'Device name');
  String get deviceNameDialogTitle => _t('Имя устройства', 'Device name');
  String get deviceNameHint =>
      _t('Как это устройство увидят другие', 'How nearby devices see you');
  String get visibilityTitle => _t('Доступность устройства', 'Device visibility');
  String get savePathTitle =>
      _t('Сохранять полученные файлы в', 'Save received files to');
  String get defaultDownloads =>
      _t('Загрузки по умолчанию', 'Default Downloads folder');
  String get launchOnStartupTitle =>
      _t('Запускать автоматически при входе', 'Launch automatically at sign-in');
  String get launchOnStartupSubtitle => _t(
        'Быть готовым к приёму файлов после запуска компьютера',
        'Stay ready to receive files after your computer starts',
      );
  String get autoAcceptTitle =>
      _t('Автоприём с ваших устройств', 'Auto-accept from your devices');
  String get autoAcceptSubtitle => _t(
        'Принимать файлы с устройств того же аккаунта без подтверждения',
        'Automatically accept files from devices on the same account',
      );
  String get autoCopyTextTitle =>
      _t('Автокопирование входящего текста', 'Auto-copy received text');
  String get autoCopyTextSubtitle => _t(
        'Копировать полученный текст и ссылки в буфер обмена автоматически',
        'Copy received text and links to the clipboard automatically',
      );
  String get autoOpenUrlsTitle =>
      _t('Автооткрытие входящих ссылок', 'Auto-open received links');
  String get autoOpenUrlsSubtitle => _t(
        'Сразу открывать полученные URL в браузере по умолчанию',
        'Open received URLs in your default browser immediately',
      );
  String get organizeByDeviceTitle => _t(
        'Сортировать входящие по устройствам',
        'Organize received files by device',
      );
  String get organizeByDeviceSubtitle => _t(
        'Сохранять файлы в подпапки с именем отправителя (например, Downloads/OnePlus 13)',
        'Save incoming files into sender subfolders (e.g., Downloads/OnePlus 13)',
      );
  String get playSoundsTitle => _t('Звуковые уведомления', 'Sound notifications');
  String get playSoundsSubtitle => _t(
        'Воспроизводить системный звук при входящем запросе и завершении передачи',
        'Play a system sound on incoming requests and completed transfers',
      );
  String get macosContextMenuTitle =>
      _t('Быстрое действие в Finder', 'Finder Quick Action');
  String get macosContextMenuSubtitle => _t(
        'Добавляет «Send with Material Share» в меню ПКМ → Быстрые действия в Finder',
        'Adds "Send with Material Share" to Finder right-click → Quick Actions',
      );
  String get directWifiTitle =>
      _t('Прямой Wi-Fi (без роутера)', 'Direct Wi-Fi (no router)');
  String get directWifiSubtitle => _t(
        'Создаёт локальную точку доступа Wi-Fi на этом ПК. Отсканируйте QR-код камерой телефона — Quick Share сразу найдёт ПК напрямую.',
        'Creates a local Wi-Fi hotspot on this PC. Scan the QR code with your phone camera so Quick Share connects directly without a router.',
      );
  String get directWifiStart => _t('Включить точку доступа', 'Start hotspot');
  String get directWifiStop => _t('Остановить точку доступа', 'Stop hotspot');
  String get directWifiStarting => _t('Запуск точки доступа…', 'Starting hotspot…');
  String get directWifiActiveHint => _t(
        'Точка доступа активна. Подключите телефон по QR-коду выше — затем отправляйте файлы через Quick Share как обычно.',
        'Hotspot active. Connect your phone using the QR code above, then share via Quick Share as usual.',
      );
  String get directWifiSsidLabel => _t('Сеть Wi-Fi', 'Wi-Fi network');
  String get directWifiPasswordLabel => _t('Пароль', 'Password');
  String get linuxContextMenuTitle => _t(
        'Пункт в файловом менеджере',
        'File manager context menu',
      );
  String linuxContextMenuSubtitle(String deName) => isRu
      ? 'Добавляет «Отправить через Material Share» в меню ПКМ ($deName)'
      : 'Adds "Send with Material Share" to the right-click menu ($deName)';
  String get clipboardEmptyOrUnsupported => _t(
        'В буфере обмена нет текста, файлов или изображений',
        'Clipboard has no text, files, or image',
      );
  String clipboardPastedScreenshot(String fileName) => isRu
      ? 'Изображение из буфера добавлено: $fileName'
      : 'Pasted clipboard image: $fileName';
  String clipboardPastedFiles(int count) => isRu
      ? 'Добавлено файлов из буфера: $count'
      : 'Pasted $count file(s) from clipboard';
  String get clipboardPastedText => _t(
        'Текст из буфера обмена добавлен',
        'Pasted text from clipboard',
      );
  String get updatesTitle => _t('Обновления', 'Updates');
  String get checkingUpdates =>
      _t('Проверка обновлений на GitHub…', 'Checking GitHub for updates…');
  String updateAvailableSubtitle(String ver) =>
      isRu ? 'Доступна версия $ver' : 'Version $ver available';
  String checkUpdatesSubtitle(String ver) => isRu
      ? 'Проверить наличие новой версии ($ver)'
      : 'Check for a new version ($ver)';
  String get latestVersionInstalled =>
      _t('Установлена последняя версия', 'You are on the latest version');
  String get noReleasesYet =>
      _t('Релизы на GitHub ещё не опубликованы', 'No GitHub releases published yet');
  String get updateCheckFailed =>
      _t('Не удалось проверить обновления', 'Failed to check for updates');
  String get aboutAppTitle =>
      _t('О приложении Material Share', 'About Material Share');
  String versionLabel(String v) => isRu ? 'Версия $v' : 'Version $v';
  String get signInGoogleTitle =>
      _t('Войти в аккаунт Google', 'Sign in with Google');
  String get signInGoogleSubtitle => _t(
        'Для «Ваших устройств» и синхронизации сертификатов контактов',
        'Enables Your devices and contact certificate sync',
      );
  String get syncCertsTitle =>
      _t('Синхронизировать сертификаты', 'Sync certificates');
  String get bleNotifTitle => _t(
        'Уведомления о быстрой передаче рядом',
        'Nearby share notifications',
      );
  String get bleNotifSubtitle => _t(
        'Реагировать на BLE Fast Initiation поблизости',
        'Show a notification when a nearby device wants to share',
      );
  String get minimizeToTrayTitle =>
      _t('Сворачивать в системный трей', 'Minimize to system tray');
  String get minimizeToTraySubtitle => _t(
        'Не завершать приём при закрытии окна',
        'Keep receiving files when closing the window',
      );
  String get contextMenuTitle =>
      _t('Контекстное меню Проводника', 'Explorer context menu');
  String get contextMenuSubtitle => _t(
        'Добавляет «Отправить через Material Share» в меню ПКМ для файлов и папок',
        'Adds "Send with Material Share" to the right-click menu for files and folders',
      );
  String get languageTitle => _t('Язык интерфейса', 'Interface language');
  String get languageSystem => _t('Системный', 'System');
  String get languageRussian => 'Русский';
  String get languageEnglish => 'English';
  String get themeTitle => _t('Тема интерфейса', 'Appearance');
  String get themeSystem => _t('Системная', 'System');
  String get themeLight => _t('Светлая', 'Light');
  String get themeDark => _t('Тёмная', 'Dark');
  String get dynamicColorTitle =>
      _t('Динамический цвет системы', 'Dynamic system color');
  String get dynamicColorSubtitle => _t(
        'Использовать системный акцент Material You вместо стандартной палитры Material Share',
        'Use the OS Material You accent instead of Material Share palette',
      );
  String get paletteAccentTitle => _t('Акцент палитры', 'Palette accent');
  String get historyTitle => _t('История передач', 'Transfer history');
  String get historySubtitle => _t(
        'Полученные и отправленные файлы, ссылки и Wi-Fi',
        'Received and sent files, links, and Wi-Fi networks',
      );
  String get diagnosticsTitle =>
      _t('Экспорт диагностического дампа', 'Export diagnostics dump');
  String get diagnosticsSubtitle => _t(
        'Состояние радио, локальной сети, сертификатов и сессий',
        'Radio, local network, certificates, and session state',
      );
  String get osNetworkSettingsTitle =>
      _t('Открыть настройки сети ОС', 'Open OS network settings');
  String get osNetworkSettingsSubtitle =>
      _t('Проверить Wi-Fi и брандмауэр', 'Check Wi-Fi and firewall');
  String get authorTitle => _t('Автор', 'Author');
  String get repositoryTitle => _t('Репозиторий', 'Repository');
  String get designSystemTitle => _t('Дизайн-система', 'Design system');
  String get autostartEnabled =>
      _t('Автозапуск при входе включён', 'Autostart enabled');
  String get autostartDisabled =>
      _t('Автозапуск при входе отключён', 'Autostart disabled');
  String get contextMenuAdded => _t(
        'Пункт «Отправить через Material Share» добавлен в Проводник',
        'Added "Send with Material Share" to Explorer',
      );
  String get contextMenuRemoved => _t(
        'Пункт удалён из контекстного меню Проводника',
        'Removed from Explorer context menu',
      );
  String get selectSaveFolderTitle =>
      _t('Выберите папку для сохранения файлов', 'Choose folder for saved files');

  // ---- Onboarding page ----
  String get onboardingTitle =>
      _t('Добро пожаловать в Material Share', 'Welcome to Material Share');
  String get onboardingSubtitle => _t(
        'Быстрый обмен файлами, ссылками и Wi-Fi с Android, Windows, macOS и Linux по протоколу Google Quick Share.',
        'Fast file, link, and Wi-Fi sharing across Android, Windows, macOS, and Linux via Google Quick Share.',
      );
  String get onboardingDeviceStep =>
      _t('1. Имя этого устройства', '1. Device name');
  String get onboardingVisibilityStep =>
      _t('2. Кто может отправлять вам файлы', '2. Who can share with you');
  String get onboardingAccountStep =>
      _t('3. Аккаунт Google (необязательно)', '3. Google account (optional)');
  String get onboardingAccountHint => _t(
        'Нужен только для «Ваших устройств» и «Контактов». Обмен с «Все рядом» и по QR работает без входа.',
        'Only required for Your devices and Contacts. Sharing with Everyone or via QR works without signing in.',
      );
  String get onboardingFinish => _t('Начать работу', 'Get started');

  // ---- Transfer request dialog ----
  String get incomingTransferTitle =>
      _t('Входящая передача', 'Incoming transfer');
  String incomingFrom(String name) => isRu ? 'От: $name' : 'From: $name';
  String get pinLabel => _t('Код подтверждения (PIN)', 'Verification PIN');
  String moreAttachments(int remaining, String totalSize) => isRu
      ? 'И ещё $remaining влож. · всего $totalSize'
      : 'And $remaining more item(s) · total $totalSize';

  // ---- History page ----
  String get historyEmpty => _t('История передач пуста', 'No transfers yet');
  String get historyEmptySubtitle => _t(
        'Отправленные и полученные файлы, текст и Wi-Fi появятся здесь',
        'Sent and received files, text, and Wi-Fi shares will appear here',
      );
  String get clearHistoryTooltip => _t('Очистить историю', 'Clear history');

  // ---- Update dialog ----
  String get updateAvailableTitle =>
      _t('Доступно обновление', 'Update available');
  String get updateNow => _t('Обновить', 'Update');
  String get updateDownload => _t('Скачать', 'Download');
  String get updateLater => _t('Позже', 'Later');
  String get updateSkip => _t('Пропустить версию', 'Skip this version');
  String get updateDownloading => _t('Загрузка обновления…', 'Downloading update…');
  String get updateVerifying =>
      _t('Проверка подписи Ed25519 и SHA-256…', 'Verifying Ed25519 signature & SHA-256…');
  String get updateInstalling =>
      _t('Запуск установщика…', 'Launching installer…');
  String get updateOpenRelease =>
      _t('Открыть страницу релиза', 'Open release page');

  // ---- Dialogs (Text / Wi-Fi / Account / Diagnostics) ----
  String get shareTextDialogTitle =>
      _t('Отправить текст или ссылку', 'Share text or link');
  String get textTitleLabel => _t('Заголовок (необязательно)', 'Title (optional)');
  String get textBodyLabel => _t('Текст или URL', 'Text or URL');
  String get shareWifiDialogTitle =>
      _t('Поделиться сетью Wi-Fi', 'Share Wi-Fi network');
  String get wifiSsidLabel => _t('Имя сети (SSID)', 'Network name (SSID)');
  String get wifiPasswordLabel => _t('Пароль', 'Password');
  String get wifiSecurityTitle => _t('Защита', 'Security');
  String get wifiHiddenLabel => _t('Скрытая сеть', 'Hidden network');
  String get diagnosticsDialogTitle =>
      _t('Диагностический дамп', 'Diagnostics dump');
  String get copyDump => _t('Копировать дамп', 'Copy dump');
  String get dumpCopied => _t('Дамп скопирован', 'Dump copied');
  String get signingInHint => _t(
        'Откройте окно браузера для входа в Google…',
        'Complete Google sign-in in your browser…',
      );

  // ---- Desktop environment & OS integration ----
  String get desktopEnvironmentTitle =>
      _t('Окружение рабочего стола', 'Desktop environment');
  String osSettingsUnavailable(String deName) => isRu
      ? 'Не найдена утилита настроек ОС для $deName'
      : 'No supported OS settings app found for $deName';

  // ---- Formatting ----
  String formatBytes(int bytes) {
    if (bytes < 1024) return isRu ? '$bytes Б' : '$bytes B';
    final kb = bytes / 1024.0;
    if (kb < 1024) {
      return isRu ? '${kb.toStringAsFixed(1)} КБ' : '${kb.toStringAsFixed(1)} KB';
    }
    final mb = kb / 1024.0;
    if (mb < 1024) {
      return isRu ? '${mb.toStringAsFixed(1)} МБ' : '${mb.toStringAsFixed(1)} MB';
    }
    final gb = mb / 1024.0;
    return isRu ? '${gb.toStringAsFixed(2)} ГБ' : '${gb.toStringAsFixed(2)} GB';
  }

  String formatSpeed(int bytesPerSec) {
    if (bytesPerSec <= 0) return '';
    return isRu
        ? '${formatBytes(bytesPerSec)}/с'
        : '${formatBytes(bytesPerSec)}/s';
  }

  String formatEta(int seconds) {
    if (seconds <= 0) return _t('меньше минуты', 'less than a minute');
    if (seconds < 60) return isRu ? '$seconds с' : '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return isRu
        ? '$m мин ${s.toString().padLeft(2, '0')} с'
        : '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  // ---- Controller / notifications / runtime ----
  String incomingShareTitle(String deviceName) =>
      isRu ? 'Входящий обмен от $deviceName' : 'Incoming share from $deviceName';
  String attachmentsCountShort(int count) =>
      isRu ? '$count влож.' : '$count item${count == 1 ? '' : 's'}';
  String receivedFromPeer(String deviceName) =>
      isRu ? 'Получено от $deviceName' : 'Received from $deviceName';
  String receivingFromPeer(String deviceName) =>
      isRu ? 'Получение от $deviceName' : 'Receiving from $deviceName';
  String transferFailedFromPeer(String deviceName) =>
      isRu ? 'Ошибка передачи ($deviceName)' : 'Transfer failed ($deviceName)';
  String sentToPeer(String deviceName) =>
      isRu ? 'Отправлено на $deviceName' : 'Sent to $deviceName';
  String get fastInitTitle =>
      _t('Устройство рядом хочет поделиться', 'A nearby device wants to share');
  String get fastInitBody => _t(
        'Нажмите, чтобы открыть Material Share и стать видимым',
        'Click to open Material Share and become visible',
      );
  String get selectPayloadFirst => _t(
        'Сначала выберите файлы, текст или Wi-Fi для отправки',
        'Select files, text, or Wi-Fi credentials first',
      );
  String get pasteQrUrlError => _t(
        'Вставьте ссылку QR-кода (https://quickshare.google/qrcode#key=...)',
        'Paste a Quick Share QR URL (https://quickshare.google/qrcode#key=...)',
      );
  String get qrReceiveActivated => _t(
        'Режим приёма по QR активирован — телефон подключится автоматически',
        'QR receive mode active — your phone will connect automatically',
      );
  String get failedToOpenBrowser => _t(
        'Не удалось открыть браузер для входа в Google',
        'Could not open browser for Google sign-in',
      );
  String get openedBrowserForGoogle => _t(
        'Открыт браузер для входа в аккаунт Google',
        'Opened browser for Google sign-in',
      );
  String get signedOutInfo => _t('Выход из аккаунта выполнен', 'Signed out');
  String diagnosticsError(Object err) =>
      isRu ? 'Ошибка сбора диагностики: $err' : 'Diagnostics error: $err';

  /// Translates structured Rust core errors (e.g. `FILE_LOCKED|report.xlsx|Microsoft Excel`)
  /// into clear localized messages for the user.
  String formatCoreError(String raw) {
    final lockedIdx = raw.indexOf('FILE_LOCKED|');
    if (lockedIdx >= 0) {
      final parts = raw.substring(lockedIdx).split('|');
      final fileName = parts.length > 1 ? parts[1].trim() : '';
      final apps = parts.length > 2 ? parts[2].trim() : '';
      if (apps.isNotEmpty) {
        return isRu
            ? 'Файл «$fileName» открыт в $apps. Закройте его и попробуйте снова.'
            : 'File "$fileName" is open in $apps. Close it and try again.';
      }
      return isRu
          ? 'Файл «$fileName» занят другой программой. Закройте его и попробуйте снова.'
          : 'File "$fileName" is locked by another app. Close it and try again.';
    }
    final changedIdx = raw.indexOf('FILE_CHANGED|');
    if (changedIdx >= 0) {
      final parts = raw.substring(changedIdx).split('|');
      final fileName = parts.length > 1 ? parts[1].trim() : '';
      return isRu
          ? 'Файл «$fileName» был изменён во время отправки. Закройте его и попробуйте снова.'
          : 'File "$fileName" was modified during transfer. Close it and try again.';
    }
    final diskIdx = raw.indexOf('DISK_FULL|');
    if (diskIdx >= 0) {
      final parts = raw.substring(diskIdx).split('|');
      final needed = int.tryParse(parts.length > 1 ? parts[1].trim() : '') ?? 0;
      final avail = int.tryParse(parts.length > 2 ? parts[2].trim() : '') ?? 0;
      return isRu
          ? 'Недостаточно места на диске: требуется ${formatBytes(needed)}, свободно ${formatBytes(avail)}.'
          : 'Not enough disk space: ${formatBytes(needed)} needed, ${formatBytes(avail)} available.';
    }
    if (raw.contains('TRANSFER_STALLED')) {
      return isRu
          ? 'Передача прервана: устройство перестало отвечать.'
          : 'Transfer interrupted: peer stopped responding.';
    }
    return raw;
  }

  // ---- Additional UI labels ----
  String get onlyFor10Minutes => _t('Только на 10 минут', 'Only for 10 minutes');
  String fallbackVisibilityHint(VisibilityMode fallback) => isRu
      ? 'Затем вернуться к режиму «${visibilityLabel(fallback)}»'
      : 'Then switch back to "${visibilityLabel(fallback)}"';
  String get googleAccountTitle => _t('Аккаунт Google', 'Google account');
  String get googleSignInHeading => _t('Вход в аккаунт Google', 'Google sign-in');
  String get googleSignInDesc => _t(
        'Для автоматического приёма с ваших устройств и обмена с контактами.',
        'Enables auto-accept from your devices and sharing with contacts.',
      );
  String get signOutAccount => _t('Выйти из аккаунта', 'Sign out');
  String get networkDiagnosticsTitle =>
      _t('Состояние сети и диагностика', 'Network status & diagnostics');
  String get networkLabel => _t('Сеть', 'Network');
  String get offlineLabel => _t('Офлайн', 'Offline');
  String get tcpPortLabel => _t('Порт TCP', 'TCP port');
  String get readyLabel => _t('Готов', 'Ready');
  String get offLabel => _t('Выкл', 'Off');
  String get osNetworkSettingsShort =>
      _t('Настройки сети ОС', 'OS network settings');
  String get dumpCopiedClipboard => _t(
        'Дамп скопирован в буфер обмена',
        'Diagnostic dump copied to clipboard',
      );
  String get copyAction => _t('Копировать', 'Copy');
  String get selfDeviceWantsToShare => _t(
        'Ваше устройство хочет отправить файлы',
        'Your device wants to share files',
      );
  String get peerWantsToShare =>
      _t('Хочет поделиться с вами', 'Wants to share with you');
  String qrScannedReady(String name, bool hasPayload) => isRu
      ? 'Телефон «$name» отсканировал QR-код и готов к приёму! ${hasPayload ? 'Начинаем отправку…' : 'Выберите файлы на главном экране и нажмите на него.'}'
      : '"$name" scanned the QR code and is ready to receive! ${hasPayload ? 'Starting transfer…' : 'Select files on the home screen and click it.'}';
  String qrScanInstruction(bool hasPayload) => isRu
      ? (hasPayload
          ? 'Отсканируйте код камерой Android — Quick Share откроется автоматически и сразу примет выбранные файлы без PIN.'
          : 'Отсканируйте код камерой Android — телефон появится в списке «Устройства рядом» для быстрой отправки файлов без PIN.')
      : (hasPayload
          ? 'Scan with your Android camera — Quick Share will open automatically and accept the selected files without a PIN.'
          : 'Scan with your Android camera — your phone will appear in Nearby devices for fast PIN-free sharing.');
  String get copyQrLinkTitle => _t('Скопировать ссылку QR', 'Copy QR link');
  String get qrUrlFieldLabel => _t(
        'Ссылка QR (https://quickshare.google/qrcode#key=...)',
        'QR link (https://quickshare.google/qrcode#key=...)',
      );
  String get qrUrlFieldHint => _t(
        'Вставьте ссылку из QR-кода, показанного на Android',
        'Paste the link from the QR code shown on Android',
      );
  String get qrReceiveHint => _t(
        'Если на телефоне включена отправка через QR-код, вставьте его ссылку сюда — ПК начнёт рекламу с QR-токеном, и телефон отправит файлы автоматически без PIN.',
        'If your phone is sharing via QR code, paste its link here — this PC will advertise the QR token and receive files automatically without a PIN.',
      );
  String get copyTextTooltip => _t('Скопировать текст', 'Copy text');
  String get textCopiedMsg => _t('Текст скопирован', 'Text copied');
  String get copyWifiPasswordTooltip =>
      _t('Скопировать пароль Wi-Fi', 'Copy Wi-Fi password');
  String get wifiPasswordCopiedMsg =>
      _t('Пароль Wi-Fi скопирован', 'Wi-Fi password copied');
  String get openFolderTooltip => _t('Открыть папку', 'Open folder');
  String wifiHistorySummary(String ssid, bool hasPassword) => isRu
      ? 'Wi-Fi: $ssid ${hasPassword ? '(пароль получен)' : '(открытая)'}'
      : 'Wi-Fi: $ssid ${hasPassword ? '(password received)' : '(open)'}';
  String get removeTooltip => _t('Убрать', 'Remove');
  String get folderLabel => _t('Папка', 'Folder');
  String get textLabel => _t('Текст', 'Text');
  String get linkLabel => _t('ссылка', 'link');
  String get textWordLower => _t('текст', 'text');
  String nearbySingle(String name) => isRu ? 'Рядом: $name' : 'Nearby: $name';
  String nearbyCount(int count) =>
      isRu ? 'Рядом устройств: $count' : 'Nearby devices: $count';
  String andMoreCount(int count) => isRu ? 'И ещё $count…' : 'And $count more…';
  String deviceNumber(int id) => isRu ? 'Устройство #$id' : 'Device #$id';
  String uiPreviewBanner(String err) => isRu
      ? 'Режим предпросмотра UI: нативное Rust-ядро не загружено ($err).'
      : 'UI preview mode: native Rust core not loaded ($err).';
  String updateErrorMsg(Object err) =>
      isRu ? 'Ошибка обновления: $err' : 'Update error: $err';
  String newVersionAvailableDesc(String version) => isRu
      ? 'Вышла новая версия Material Share ($version).'
      : 'A new version of Material Share ($version) is available.';
}
