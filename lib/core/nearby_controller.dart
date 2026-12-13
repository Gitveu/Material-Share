import 'dart:async';

import 'package:flutter/foundation.dart';

import 'desktop_shell.dart';
import 'models.dart';
import 'nearby_ffi.dart';

enum SignInTriggerResult {
  openedBrowser,
  failed,
}

class PendingIncomingRequest {
  const PendingIncomingRequest({
    required this.target,
    required this.metadata,
  });

  final ShareTarget target;
  final TransferMetadata metadata;
}

class NearbyController extends ChangeNotifier {
  NearbyController({NearbyCoreBackend? backend})
      : _backend = backend ?? NearbyCoreFfi.tryLoad();

  final NearbyCoreBackend _backend;

  bool _started = false;
  bool _windowVisible = true;
  Duration _pollInterval = const Duration(milliseconds: 120);
  Timer? _pollTimer;
  Timer? _countdownTimer;

  AppSettings _settings = AppSettings.defaults();
  BackupSettings _backup = BackupSettings.defaults();
  AccountInfo? _account;
  RadioStatus _radio = const RadioStatus(
    bluetoothPresent: true,
    bluetoothEnabled: true,
    wifiLanEnabled: true,
    bleExtendedAdvertising: true,
    localIps: [],
    listeningPort: 0,
  );
  SystemHealth? _health;

  final Map<int, ShareTarget> _targets = {};
  final Map<int, TransferMetadata> _activeTransfers = {};
  final Map<int, ShareTarget> _activeTransferTargets = {};
  final List<PendingIncomingRequest> _incomingQueue = [];
  List<TransferHistoryItem> _history = [];

  final List<String> _stagedFiles = [];
  String? _stagedTextTitle;
  String? _stagedTextBody;
  TextType _stagedTextType = TextType.text;
  String? _stagedWifiSsid;
  String? _stagedWifiPassword;
  WifiSecurityType _stagedWifiSecurity = WifiSecurityType.psk;
  bool _stagedWifiHidden = false;

  bool _pairingScanning = false;
  TransferHistoryItem? _lastCompletedTransfer;
  String? _lastError;
  String? _lastInfo;

  bool get isNativeLoaded => _backend.isNativeLoaded;
  String? get nativeLoadError => _backend.loadError;
  AppSettings get settings => _settings;
  BackupSettings get backupSettings => _backup;
  AccountInfo? get account => _account;
  RadioStatus get radio => _radio;
  SystemHealth? get health => _health;

  List<ShareTarget> get discoveredTargets =>
      _targets.values.toList()..sort((a, b) => a.deviceName.compareTo(b.deviceName));
  Map<int, TransferMetadata> get activeTransfers => Map.unmodifiable(_activeTransfers);
  ShareTarget? transferTarget(int id) => _activeTransferTargets[id] ?? _targets[id];
  PendingIncomingRequest? get currentIncomingRequest =>
      _incomingQueue.isEmpty ? null : _incomingQueue.first;
  List<TransferHistoryItem> get history => List.unmodifiable(_history);

  List<String> get stagedFiles => List.unmodifiable(_stagedFiles);
  String? get stagedTextTitle => _stagedTextTitle;
  String? get stagedTextBody => _stagedTextBody;
  TextType get stagedTextType => _stagedTextType;
  String? get stagedWifiSsid => _stagedWifiSsid;
  String? get stagedWifiPassword => _stagedWifiPassword;
  WifiSecurityType get stagedWifiSecurity => _stagedWifiSecurity;
  bool get stagedWifiHidden => _stagedWifiHidden;

  bool get hasStagedPayload =>
      _stagedFiles.isNotEmpty ||
      (_stagedTextBody != null && _stagedTextBody!.isNotEmpty) ||
      (_stagedWifiSsid != null && _stagedWifiSsid!.isNotEmpty);

  bool get pairingScanning => _pairingScanning;
  TransferHistoryItem? get lastCompletedTransfer => _lastCompletedTransfer;
  String? get lastError => _lastError;
  String? get lastInfo => _lastInfo;

  void clearLastCompletedTransfer() {
    if (_lastCompletedTransfer == null) return;
    _lastCompletedTransfer = null;
    notifyListeners();
  }

  Duration? get highVisibilityRemaining {
    final exp = _settings.highVisibilityExpirationMs;
    if (exp == null) return null;
    final rem = exp - DateTime.now().millisecondsSinceEpoch;
    if (rem <= 0) return null;
    return Duration(milliseconds: rem);
  }

  Future<void> start({String? dataDir}) async {
    if (_started) return;
    _started = true;
    try {
      _backend.init(dataDir: dataDir);
      _refreshAll();
      _backend.registerReceiveSurface();
      _backend.registerSendSurface();
    } catch (e) {
      _lastError = e.toString();
    }

    _reschedulePollTimer();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_settings.highVisibilityExpirationMs != null && _windowVisible) {
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void setWindowVisible(bool visible) {
    if (_windowVisible == visible) return;
    _windowVisible = visible;
    _reschedulePollTimer();
  }

  void _reschedulePollTimer() {
    if (!_started) return;
    final desired = (_windowVisible || _activeTransfers.isNotEmpty)
        ? const Duration(milliseconds: 120)
        : const Duration(milliseconds: 650);
    if (_pollTimer != null && _pollInterval == desired) return;
    _pollInterval = desired;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(desired, (_) => _pollEvents());
  }

  void _refreshAll() {
    _settings = _backend.getSettings();
    _backup = _backend.getBackupSettings();
    _account = _backend.getAccount();
    _radio = _backend.getRadioStatus();
    _health = _backend.getSystemHealth();
    _history = _backend.getHistory();
    for (final t in _backend.getDiscoveredTargets()) {
      _targets[t.id] = t;
    }
  }

  void refreshRadioAndHealth() {
    try {
      _radio = _backend.getRadioStatus();
      _health = _backend.getSystemHealth();
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void _pollEvents() {
    if (!_started) return;
    try {
      final events = _backend.pollEvents();
      if (events.isEmpty) return;
      for (final ev in events) {
        switch (ev.type) {
          case 'share_target_discovered':
          case 'share_target_updated':
            final t = ShareTarget.fromJson(
              ev.raw['target'] as Map<String, dynamic>,
            );
            _targets[t.id] = t;
          case 'share_target_lost':
            final id = (ev.raw['target_id'] as num).toInt();
            _targets.remove(id);
          case 'incoming_target':
            final t = ShareTarget.fromJson(
              ev.raw['target'] as Map<String, dynamic>,
            );
            final m = TransferMetadata.fromJson(
              ev.raw['metadata'] as Map<String, dynamic>,
            );
            _activeTransferTargets[t.id] = t;
            _activeTransfers[t.id] = m;
            if (m.status == TransferStatus.awaitingLocalConfirmation) {
              _incomingQueue.removeWhere((r) => r.target.id == t.id);
              _incomingQueue.add(PendingIncomingRequest(target: t, metadata: m));
              DesktopShell.notify(
                title: 'Входящий обмен от ${t.deviceName}',
                body: m.token != null
                    ? 'PIN: ${m.token} · ${m.attachments.length} влож.'
                    : '${m.attachments.length} влож.',
                onClick: DesktopShell.showAndFocus,
              );
            }
          case 'transfer_update':
            final t = ShareTarget.fromJson(
              ev.raw['target'] as Map<String, dynamic>,
            );
            final m = TransferMetadata.fromJson(
              ev.raw['metadata'] as Map<String, dynamic>,
            );
            _activeTransferTargets[t.id] = t;
            if (m.isFinalStatus) {
              _activeTransfers.remove(t.id);
              _incomingQueue.removeWhere((r) => r.target.id == t.id);
              if (m.status == TransferStatus.complete) {
                _lastInfo = t.isIncoming
                    ? 'Получено от ${t.deviceName}'
                    : 'Отправлено на ${t.deviceName}';
                _lastCompletedTransfer = TransferHistoryItem(
                  id: '${DateTime.now().millisecondsSinceEpoch}_${t.id}',
                  timestampMs: DateTime.now().millisecondsSinceEpoch,
                  isIncoming: t.isIncoming,
                  peerName: t.deviceName,
                  peerDeviceType: t.deviceType,
                  status: m.status,
                  totalBytes: m.totalBytes,
                  destinationDirectory: m.destinationDirectory,
                  attachments: m.attachments,
                );
                if (!t.isIncoming) {
                  _stagedFiles.clear();
                  _stagedTextTitle = null;
                  _stagedTextBody = null;
                  _stagedWifiSsid = null;
                  _stagedWifiPassword = null;
                }
                final destDir = m.destinationDirectory;
                final firstUrl = m.attachments
                    .where((a) =>
                        a.kind == 'text' &&
                        a.textType == TextType.url &&
                        (a.textBody?.isNotEmpty ?? false))
                    .map((a) => a.textBody!)
                    .firstOrNull;
                DesktopShell.notify(
                  title: _lastInfo!,
                  body: m.attachments.isNotEmpty
                      ? m.attachments.first.displayName
                      : formatBytes(m.totalBytes),
                  onClick: () {
                    if (t.isIncoming && destDir != null && destDir.isNotEmpty) {
                      DesktopShell.openPathInFileManager(destDir);
                    } else if (t.isIncoming && firstUrl != null) {
                      DesktopShell.openUrl(firstUrl);
                    } else {
                      DesktopShell.showAndFocus();
                    }
                  },
                );
              } else if (m.errorMessage != null) {
                _lastError = m.errorMessage;
              }
            } else {
              _activeTransfers[t.id] = m;
            }
          case 'fast_initiation_detected':
            if (_settings.fastInitiationNotification) {
              DesktopShell.notify(
                title: 'Устройство рядом хочет поделиться',
                body: 'Нажмите, чтобы открыть Material Share и стать видимым',
                onClick: DesktopShell.showAndFocus,
              );
            }
          case 'high_visibility_changed':
            final exp = (ev.raw['expiration_ms'] as num?)?.toInt();
            _settings = _settings.copyWith(
              highVisibilityExpirationMs: exp,
              clearExpiration: exp == null,
            );
          case 'radio_state_changed':
            _radio = RadioStatus.fromJson(
              ev.raw['radio'] as Map<String, dynamic>,
            );
          case 'account_changed':
            final acc = ev.raw['account'];
            _account =
                acc == null ? null : AccountInfo.fromJson(acc as Map<String, dynamic>);
          case 'credential_error':
            _lastError = ev.raw['message']?.toString();
          case 'bindings_changed':
            final list = ev.raw['bindings'] as List<dynamic>? ?? const [];
            _backup = _backup.copyWith(
              bindings: [
                for (final b in list)
                  SyncBinding.fromJson(b as Map<String, dynamic>),
              ],
            );
          case 'settings_changed':
            _settings = AppSettings.fromJson(
              ev.raw['settings'] as Map<String, dynamic>,
            );
            DesktopShell.updateTrayMenu(
              _settings.visibility,
              localeMode: _settings.localeMode,
            );
            DesktopShell.setMinimizeToTray(_settings.minimizeToTray);
          case 'history_updated':
            final item = TransferHistoryItem.fromJson(
              ev.raw['item'] as Map<String, dynamic>,
            );
            _history = [item, ..._history.take(199)];
        }
      }
      _reschedulePollTimer();
      notifyListeners();
    } catch (_) {}
  }

  void clearMessages() {
    _lastError = null;
    _lastInfo = null;
  }

  void _setError(String message) {
    _lastError = message;
    notifyListeners();
  }

  // ---- Staging payloads to send ----

  void addFiles(Iterable<String> paths) {
    var added = false;
    for (final path in paths) {
      if (path.isNotEmpty && !_stagedFiles.contains(path)) {
        _stagedFiles.add(path);
        added = true;
      }
    }
    if (added) {
      _lastCompletedTransfer = null;
    }
    notifyListeners();
  }

  void removeFile(String path) {
    _stagedFiles.remove(path);
    notifyListeners();
  }

  void setStagedText({
    required String title,
    required String body,
    TextType type = TextType.text,
  }) {
    _stagedTextTitle = title;
    _stagedTextBody = body;
    _stagedTextType = type;
    _lastCompletedTransfer = null;
    notifyListeners();
  }

  void clearStagedText() {
    _stagedTextTitle = null;
    _stagedTextBody = null;
    notifyListeners();
  }

  void setStagedWifi({
    required String ssid,
    String? password,
    WifiSecurityType security = WifiSecurityType.psk,
    bool hidden = false,
  }) {
    _stagedWifiSsid = ssid;
    _stagedWifiPassword = password;
    _stagedWifiSecurity = security;
    _stagedWifiHidden = hidden;
    _lastCompletedTransfer = null;
    notifyListeners();
  }

  void clearStagedWifi() {
    _stagedWifiSsid = null;
    _stagedWifiPassword = null;
    notifyListeners();
  }

  void clearAllStaged() {
    _stagedFiles.clear();
    _stagedTextTitle = null;
    _stagedTextBody = null;
    _stagedWifiSsid = null;
    _stagedWifiPassword = null;
    notifyListeners();
  }

  SendRequestPayload _buildSendPayload(int targetId) => SendRequestPayload(
        targetId: targetId,
        filePaths: List.of(_stagedFiles),
        textTitle: _stagedTextTitle,
        textBody: _stagedTextBody,
        textType: _stagedTextType,
        wifiSsid: _stagedWifiSsid,
        wifiPassword: _stagedWifiPassword,
        wifiSecurity: _stagedWifiSecurity,
        wifiHidden: _stagedWifiHidden,
      );

  void sendToTarget(int targetId) {
    if (!hasStagedPayload) {
      _setError('Сначала выберите файлы, текст или Wi-Fi для отправки');
      return;
    }
    try {
      _backend.sendAttachments(_buildSendPayload(targetId));
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  String? generateQrCodeUrl() {
    try {
      return _backend.getQrCodeUrl();
    } catch (e) {
      _setError(e.toString());
      return null;
    }
  }

  bool sendViaQrUrl(String qrUrl) {
    final trimmed = qrUrl.trim();
    if (trimmed.isEmpty) {
      _setError('Вставьте ссылку QR-кода (https://quickshare.google/qrcode#key=...)');
      return false;
    }
    try {
      _backend.sendToQrUrl(trimmed, _buildSendPayload(0));
      _lastInfo = 'Режим приёма по QR активирован — телефон подключится автоматически';
      notifyListeners();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    }
  }

  void acceptTransfer(int targetId) {
    try {
      _backend.accept(targetId);
      _incomingQueue.removeWhere((r) => r.target.id == targetId);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void rejectTransfer(int targetId) {
    try {
      _backend.reject(targetId);
      _incomingQueue.removeWhere((r) => r.target.id == targetId);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void cancelTransfer(int targetId) {
    try {
      _backend.cancel(targetId);
      _activeTransfers.remove(targetId);
      _incomingQueue.removeWhere((r) => r.target.id == targetId);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  // ---- Settings & Visibility ----

  void setVisibility(VisibilityMode mode, {int temporarySeconds = 0}) {
    try {
      _settings = _backend.setVisibility(mode, temporarySeconds: temporarySeconds);
      DesktopShell.updateTrayMenu(_settings.visibility);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void setDeviceName(String name) {
    try {
      _settings = _backend.setDeviceName(name);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void setSavePath(String path) {
    try {
      _settings = _backend.setSavePath(path);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void updateSettings(AppSettings updated) {
    final prevStartup = _settings.launchOnStartup;
    final prevTray = _settings.minimizeToTray;
    final prevVis = _settings.visibility;
    final prevTheme = _settings.themeMode;
    final prevLocale = _settings.localeMode;
    try {
      _settings = _backend.updateSettings(updated);
      if (_settings.launchOnStartup != prevStartup) {
        DesktopShell.applyLaunchOnStartup(_settings.launchOnStartup);
      }
      if (_settings.minimizeToTray != prevTray) {
        DesktopShell.setMinimizeToTray(_settings.minimizeToTray);
      }
      if (_settings.visibility != prevVis ||
          _settings.localeMode != prevLocale) {
        DesktopShell.updateTrayMenu(
          _settings.visibility,
          localeMode: _settings.localeMode,
        );
      }
      if (_settings.themeMode != prevTheme) {
        DesktopShell.syncThemeMode(_settings.themeMode);
      }
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void completeOnboarding() {
    updateSettings(_settings.copyWith(onboardingCompleted: true));
  }

  // ---- Google Account & Cloud RPC ----

  Future<SignInTriggerResult> signInWithGoogle() async {
    try {
      final url = _backend.startLogin();
      final launched = await DesktopShell.openUrl(url);
      if (!launched) {
        _setError('Не удалось открыть браузер для входа в Google');
        return SignInTriggerResult.failed;
      }
      _lastInfo = 'Открыт браузер для входа в аккаунт Google';
      notifyListeners();
      return SignInTriggerResult.openedBrowser;
    } catch (e) {
      _setError(e.toString());
      return SignInTriggerResult.failed;
    }
  }

  void signOut() {
    try {
      _backend.logout();
      _account = null;
      _lastInfo = 'Выход из аккаунта выполнен';
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  String? syncCloudNow() {
    try {
      final summary = _backend.syncCloud();
      _lastInfo = summary;
      notifyListeners();
      return summary;
    } catch (e) {
      _setError(e.toString());
      return null;
    }
  }

  // ---- Backup & Pairing ----

  void togglePairingScan(bool active) {
    try {
      if (active) {
        _backend.startPairingClient();
      } else {
        _backend.stopPairingClient();
      }
      _pairingScanning = active;
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void pairDevice(int targetId) {
    try {
      final binding = _backend.initiatePairing(targetId);
      _backup = _backend.getBackupSettings();
      _lastInfo = 'Устройство «${binding.remoteDeviceName}» привязано';
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void saveBackupSettings(BackupSettings updated) {
    try {
      _backup = _backend.saveBackupSettings(updated);
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void updateBindingSavePath(String bindingId, String path) {
    try {
      _backend.updateBackupSavePath(bindingId, path);
      _backup = _backend.getBackupSettings();
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  void deleteBinding(String bindingId) {
    try {
      _backend.deleteBackupBinding(bindingId);
      _backup = _backend.getBackupSettings();
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  // ---- History & Diagnostics ----

  void clearHistory() {
    try {
      _backend.clearHistory();
      _history = [];
      notifyListeners();
    } catch (e) {
      _setError(e.toString());
    }
  }

  String dumpDiagnostics() {
    try {
      return _backend.dumpDiagnostics();
    } catch (e) {
      return 'Ошибка сбора диагностики: $e';
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    try {
      _backend.close();
    } catch (_) {}
    super.dispose();
  }
}
