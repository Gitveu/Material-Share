import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_strings.dart';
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

  TransferHistoryItem? _lastCompletedTransfer;
  String? _lastError;
  String? _lastInfo;

  AppStrings get _tr => AppStrings.forMode(_settings.localeMode);

  bool get isNativeLoaded => _backend.isNativeLoaded;
  String? get nativeLoadError => _backend.loadError;
  AppSettings get settings => _settings;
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
            _lastCompletedTransfer = null;
            _activeTransferTargets[t.id] = t;
            _activeTransfers[t.id] = m;
            if (m.status == TransferStatus.awaitingLocalConfirmation) {
              _incomingQueue.removeWhere((r) => r.target.id == t.id);
              _incomingQueue.add(PendingIncomingRequest(target: t, metadata: m));
              if (_settings.playSounds) {
                unawaited(DesktopShell.playSound(incoming: true));
              }
              DesktopShell.notify(
                title: _tr.incomingShareTitle(t.deviceName),
                body: m.token != null
                    ? 'PIN: ${m.token} · ${_tr.attachmentsCountShort(m.attachments.length)}'
                    : _tr.attachmentsCountShort(m.attachments.length),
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
            final wasActive = _activeTransfers.containsKey(t.id);
            _activeTransferTargets[t.id] = t;
            if (m.isFinalStatus) {
              _activeTransfers.remove(t.id);
              _incomingQueue.removeWhere((r) => r.target.id == t.id);
              if (m.status == TransferStatus.complete) {
                _lastInfo = t.isIncoming
                    ? _tr.receivedFromPeer(t.deviceName)
                    : _tr.sentToPeer(t.deviceName);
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
                final firstText = m.attachments
                    .where((a) =>
                        a.kind == 'text' && (a.textBody?.isNotEmpty ?? false))
                    .map((a) => a.textBody!)
                    .firstOrNull;
                final firstUrl = m.attachments
                    .where((a) =>
                        a.kind == 'text' &&
                        a.textType == TextType.url &&
                        (a.textBody?.isNotEmpty ?? false))
                    .map((a) => a.textBody!)
                    .firstOrNull;
                if (t.isIncoming &&
                    firstText != null &&
                    _settings.autoCopyReceivedText) {
                  unawaited(Clipboard.setData(ClipboardData(text: firstText)));
                }
                if (t.isIncoming &&
                    firstUrl != null &&
                    _settings.autoOpenReceivedUrls) {
                  unawaited(DesktopShell.openUrl(firstUrl));
                }
                if (_settings.playSounds) {
                  unawaited(DesktopShell.playSound(incoming: false));
                }
                DesktopShell.notify(
                  title: _lastInfo!,
                  body: m.attachments.isNotEmpty
                      ? m.attachments.first.displayName
                      : _tr.formatBytes(m.totalBytes),
                  actionLabel: t.isIncoming &&
                          destDir != null &&
                          destDir.isNotEmpty
                      ? _tr.openFolder
                      : (t.isIncoming && firstUrl != null
                          ? _tr.openLink
                          : _tr.showAction),
                  onAction: () {
                    if (t.isIncoming && destDir != null && destDir.isNotEmpty) {
                      DesktopShell.openPathInFileManager(destDir);
                    } else if (t.isIncoming && firstUrl != null) {
                      DesktopShell.openUrl(firstUrl);
                    } else {
                      DesktopShell.showAndFocus();
                    }
                  },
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
              } else {
                final errText = m.errorMessage != null
                    ? _tr.formatCoreError(m.errorMessage!)
                    : _tr.transferStatusLabel(m.status);
                if (m.errorMessage != null) {
                  _lastError = errText;
                }
                if (!_windowVisible) {
                  DesktopShell.notify(
                    title: _tr.transferFailedFromPeer(t.deviceName),
                    body: errText,
                    actionLabel: _tr.showAction,
                    onAction: DesktopShell.showAndFocus,
                    onClick: DesktopShell.showAndFocus,
                  );
                }
              }
            } else {
              _lastCompletedTransfer = null;
              _activeTransfers[t.id] = m;
              if (!wasActive && t.isIncoming && !_windowVisible) {
                if (_settings.playSounds) {
                  unawaited(DesktopShell.playSound(incoming: true));
                }
                final summary = m.attachments.isNotEmpty
                    ? (m.attachments.length == 1
                        ? m.attachments.first.displayName
                        : '${m.attachments.first.displayName} (+${m.attachments.length - 1})')
                    : _tr.attachmentsCountShort(m.attachments.length);
                final body = m.totalBytes > 0
                    ? '$summary · ${_tr.formatBytes(m.totalBytes)}'
                    : summary;
                DesktopShell.notify(
                  title: _tr.receivingFromPeer(t.deviceName),
                  body: body,
                  actionLabel: _tr.showAction,
                  onAction: DesktopShell.showAndFocus,
                  onClick: DesktopShell.showAndFocus,
                );
              }
            }
          case 'fast_initiation_detected':
            final silent = ev.raw['silent'] as bool? ?? false;
            if (!silent &&
                _settings.fastInitiationNotification &&
                !_windowVisible &&
                _settings.visibility == VisibilityMode.noOne &&
                _activeTransfers.isEmpty) {
              DesktopShell.notify(
                title: _tr.fastInitTitle,
                body: _tr.fastInitBody,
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
      _syncTaskbarProgress();
      notifyListeners();
    } catch (_) {}
  }

  void _syncTaskbarProgress() {
    unawaited(DesktopShell.setWakeLock(_activeTransfers.isNotEmpty));
    if (_activeTransfers.isEmpty) {
      unawaited(DesktopShell.setTaskbarProgress(progress: null));
      return;
    }
    var sum = 0.0;
    var count = 0;
    for (final m in _activeTransfers.values) {
      sum += m.progress.clamp(0.0, 1.0);
      count++;
    }
    if (count > 0) {
      unawaited(DesktopShell.setTaskbarProgress(progress: sum / count));
    }
  }

  void clearMessages() {
    _lastError = null;
    _lastInfo = null;
  }

  void _setError(String message) {
    _lastError = _tr.formatCoreError(message);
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
      _setError(_tr.selectPayloadFirst);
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
      _setError(_tr.pasteQrUrlError);
      return false;
    }
    try {
      _backend.sendToQrUrl(trimmed, _buildSendPayload(0));
      _lastInfo = _tr.qrReceiveActivated;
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
        _setError(_tr.failedToOpenBrowser);
        return SignInTriggerResult.failed;
      }
      _lastInfo = _tr.openedBrowserForGoogle;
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
      _lastInfo = _tr.signedOutInfo;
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
      return _tr.diagnosticsError(e);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    unawaited(DesktopShell.setWakeLock(false));
    try {
      _backend.close();
    } catch (_) {}
    super.dispose();
  }
}
