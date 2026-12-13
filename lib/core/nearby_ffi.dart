import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'models.dart';

/// Abstract backend implemented by [NearbyCoreFfi] (real Rust cdylib)
/// and [MockNearbyCoreBackend] (used in widget tests or when native library is absent).
abstract class NearbyCoreBackend {
  bool get isNativeLoaded;
  String? get loadError;

  void init({String? dataDir});
  void close();
  List<CoreEvent> pollEvents();

  AppSettings getSettings();
  AppSettings updateSettings(AppSettings settings);
  AppSettings setDeviceName(String name);
  AppSettings setSavePath(String path);
  AppSettings setVisibility(VisibilityMode mode, {int temporarySeconds = 0});

  RadioStatus getRadioStatus();
  SystemHealth getSystemHealth();

  void registerSendSurface();
  void unregisterSendSurface();
  void registerReceiveSurface();
  void unregisterReceiveSurface();
  List<ShareTarget> getDiscoveredTargets();

  void sendAttachments(SendRequestPayload request);
  void accept(int targetId);
  void reject(int targetId);
  void cancel(int targetId);

  String getQrCodeUrl();
  int sendToQrUrl(String qrUrl, SendRequestPayload request);

  AccountInfo? getAccount();
  String startLogin();
  void logout();
  String syncCloud();

  BackupSettings getBackupSettings();
  BackupSettings saveBackupSettings(BackupSettings settings);
  void startPairingClient();
  void stopPairingClient();
  SyncBinding initiatePairing(int targetId);
  void deleteBackupBinding(String bindingId);
  void updateBackupSavePath(String bindingId, String savePath);

  List<TransferHistoryItem> getHistory();
  void clearHistory();
  String dumpDiagnostics();
}

typedef _FreeStrNative = Void Function(Pointer<Utf8>);
typedef _FreeStrDart = void Function(Pointer<Utf8>);

typedef _NoArgNative = Pointer<Utf8> Function();
typedef _NoArgDart = Pointer<Utf8> Function();

typedef _StrArgNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _StrArgDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef _TwoStrArgNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _TwoStrArgDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _I64ArgNative = Pointer<Utf8> Function(Int64);
typedef _I64ArgDart = Pointer<Utf8> Function(int);

typedef _VisNative = Pointer<Utf8> Function(Int32, Int64);
typedef _VisDart = Pointer<Utf8> Function(int, int);

class NearbyCoreFfi implements NearbyCoreBackend {
  NearbyCoreFfi._(this._lib) {
    _freeStr = _lib.lookupFunction<_FreeStrNative, _FreeStrDart>(
      'nearby_core_free_string',
    );
    _init = _lib.lookupFunction<_StrArgNative, _StrArgDart>('nearby_core_init');
    _close = _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_close');
    _pollEvents =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_poll_events');
    _getSettings = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_settings',
    );
    _updateSettings = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_update_settings',
    );
    _setDeviceName = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_set_device_name',
    );
    _setSavePath = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_set_save_path',
    );
    _setVisibility = _lib.lookupFunction<_VisNative, _VisDart>(
      'nearby_core_set_visibility',
    );
    _getRadioStatus = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_radio_status',
    );
    _getSystemHealth = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_system_health',
    );
    _registerSend = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_register_send_surface',
    );
    _unregisterSend = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_unregister_send_surface',
    );
    _registerReceive = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_register_receive_surface',
    );
    _unregisterReceive = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_unregister_receive_surface',
    );
    _getDiscovered = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_discovered_targets',
    );
    _sendAttachments = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_send_attachments',
    );
    _accept =
        _lib.lookupFunction<_I64ArgNative, _I64ArgDart>('nearby_core_accept');
    _reject =
        _lib.lookupFunction<_I64ArgNative, _I64ArgDart>('nearby_core_reject');
    _cancel =
        _lib.lookupFunction<_I64ArgNative, _I64ArgDart>('nearby_core_cancel');
    _getQrUrl = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_qr_code_url',
    );
    _sendToQr = _lib.lookupFunction<_TwoStrArgNative, _TwoStrArgDart>(
      'nearby_core_send_to_qr_url',
    );
    _getAccount =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_get_account');
    _startLogin =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_start_login');
    _logout =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_logout');
    _syncCloud =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_sync_cloud');
    _getBackup = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_get_backup_settings',
    );
    _saveBackup = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_save_backup_settings',
    );
    _startPairing = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_start_pairing_client',
    );
    _stopPairing = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_stop_pairing_client',
    );
    _initiatePairing = _lib.lookupFunction<_I64ArgNative, _I64ArgDart>(
      'nearby_core_initiate_pairing',
    );
    _deleteBinding = _lib.lookupFunction<_StrArgNative, _StrArgDart>(
      'nearby_core_delete_backup_binding',
    );
    _updateBackupPath = _lib.lookupFunction<_TwoStrArgNative, _TwoStrArgDart>(
      'nearby_core_update_backup_save_path',
    );
    _getHistory =
        _lib.lookupFunction<_NoArgNative, _NoArgDart>('nearby_core_get_history');
    _clearHistory = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_clear_history',
    );
    _dump = _lib.lookupFunction<_NoArgNative, _NoArgDart>(
      'nearby_core_dump_diagnostics',
    );
  }

  final DynamicLibrary _lib;
  late final _FreeStrDart _freeStr;
  late final _StrArgDart _init;
  late final _NoArgDart _close;
  late final _NoArgDart _pollEvents;
  late final _NoArgDart _getSettings;
  late final _StrArgDart _updateSettings;
  late final _StrArgDart _setDeviceName;
  late final _StrArgDart _setSavePath;
  late final _VisDart _setVisibility;
  late final _NoArgDart _getRadioStatus;
  late final _NoArgDart _getSystemHealth;
  late final _NoArgDart _registerSend;
  late final _NoArgDart _unregisterSend;
  late final _NoArgDart _registerReceive;
  late final _NoArgDart _unregisterReceive;
  late final _NoArgDart _getDiscovered;
  late final _StrArgDart _sendAttachments;
  late final _I64ArgDart _accept;
  late final _I64ArgDart _reject;
  late final _I64ArgDart _cancel;
  late final _NoArgDart _getQrUrl;
  late final _TwoStrArgDart _sendToQr;
  late final _NoArgDart _getAccount;
  late final _NoArgDart _startLogin;
  late final _NoArgDart _logout;
  late final _NoArgDart _syncCloud;
  late final _NoArgDart _getBackup;
  late final _StrArgDart _saveBackup;
  late final _NoArgDart _startPairing;
  late final _NoArgDart _stopPairing;
  late final _I64ArgDart _initiatePairing;
  late final _StrArgDart _deleteBinding;
  late final _TwoStrArgDart _updateBackupPath;
  late final _NoArgDart _getHistory;
  late final _NoArgDart _clearHistory;
  late final _NoArgDart _dump;

  @override
  bool get isNativeLoaded => true;

  @override
  String? get loadError => null;

  static String _libraryFileName() {
    if (Platform.isWindows) return 'nearby_core.dll';
    if (Platform.isMacOS) return 'libnearby_core.dylib';
    return 'libnearby_core.so';
  }

  static NearbyCoreBackend tryLoad() {
    final libName = _libraryFileName();
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final cwd = Directory.current.path;

    final candidates = <String>[
      p.join(exeDir, libName),
      p.join(exeDir, 'lib', libName),
      p.join(exeDir, '..', 'Frameworks', libName),
      p.join(cwd, 'rust', 'target', 'release', libName),
      p.join(cwd, 'rust', 'target', 'debug', libName),
      libName,
    ];

    Object? lastErr;
    for (final path in candidates) {
      try {
        final lib = DynamicLibrary.open(path);
        return NearbyCoreFfi._(lib);
      } catch (e) {
        lastErr = e;
      }
    }
    return MockNearbyCoreBackend(
      loadError: 'Не удалось загрузить $libName ($lastErr)',
    );
  }

  dynamic _consume(Pointer<Utf8> ptr) {
    try {
      final raw = ptr.toDartString();
      final map = jsonDecode(raw) as Map<String, dynamic>;
      if (map['ok'] != true) {
        throw StateError(map['error']?.toString() ?? 'Unknown Rust core error');
      }
      return map['data'];
    } finally {
      _freeStr(ptr);
    }
  }

  dynamic _callWithStr(_StrArgDart fn, String arg) {
    final cArg = arg.toNativeUtf8();
    try {
      return _consume(fn(cArg));
    } finally {
      malloc.free(cArg);
    }
  }

  dynamic _callWithTwoStr(_TwoStrArgDart fn, String a, String b) {
    final cA = a.toNativeUtf8();
    final cB = b.toNativeUtf8();
    try {
      return _consume(fn(cA, cB));
    } finally {
      malloc.free(cA);
      malloc.free(cB);
    }
  }

  @override
  void init({String? dataDir}) {
    final ptr = dataDir == null ? nullptr : dataDir.toNativeUtf8();
    try {
      _consume(_init(ptr));
    } finally {
      if (ptr != nullptr) malloc.free(ptr);
    }
  }

  @override
  void close() => _consume(_close());

  @override
  List<CoreEvent> pollEvents() {
    final list = _consume(_pollEvents()) as List<dynamic>? ?? const [];
    return [
      for (final item in list) CoreEvent.fromJson(item as Map<String, dynamic>),
    ];
  }

  @override
  AppSettings getSettings() =>
      AppSettings.fromJson(_consume(_getSettings()) as Map<String, dynamic>);

  @override
  AppSettings updateSettings(AppSettings settings) => AppSettings.fromJson(
        _callWithStr(_updateSettings, jsonEncode(settings.toJson()))
            as Map<String, dynamic>,
      );

  @override
  AppSettings setDeviceName(String name) => AppSettings.fromJson(
        _callWithStr(_setDeviceName, name) as Map<String, dynamic>,
      );

  @override
  AppSettings setSavePath(String path) => AppSettings.fromJson(
        _callWithStr(_setSavePath, path) as Map<String, dynamic>,
      );

  @override
  AppSettings setVisibility(VisibilityMode mode, {int temporarySeconds = 0}) =>
      AppSettings.fromJson(
        _consume(_setVisibility(mode.code, temporarySeconds))
            as Map<String, dynamic>,
      );

  @override
  RadioStatus getRadioStatus() =>
      RadioStatus.fromJson(_consume(_getRadioStatus()) as Map<String, dynamic>);

  @override
  SystemHealth getSystemHealth() => SystemHealth.fromJson(
        _consume(_getSystemHealth()) as Map<String, dynamic>,
      );

  @override
  void registerSendSurface() => _consume(_registerSend());

  @override
  void unregisterSendSurface() => _consume(_unregisterSend());

  @override
  void registerReceiveSurface() => _consume(_registerReceive());

  @override
  void unregisterReceiveSurface() => _consume(_unregisterReceive());

  @override
  List<ShareTarget> getDiscoveredTargets() {
    final list = _consume(_getDiscovered()) as List<dynamic>? ?? const [];
    return [
      for (final item in list)
        ShareTarget.fromJson(item as Map<String, dynamic>),
    ];
  }

  @override
  void sendAttachments(SendRequestPayload request) =>
      _callWithStr(_sendAttachments, request.toJsonString());

  @override
  void accept(int targetId) => _consume(_accept(targetId));

  @override
  void reject(int targetId) => _consume(_reject(targetId));

  @override
  void cancel(int targetId) => _consume(_cancel(targetId));

  @override
  String getQrCodeUrl() => _consume(_getQrUrl()) as String;

  @override
  int sendToQrUrl(String qrUrl, SendRequestPayload request) =>
      (_callWithTwoStr(_sendToQr, qrUrl, request.toJsonString()) as num).toInt();

  @override
  AccountInfo? getAccount() {
    final raw = _consume(_getAccount());
    return raw == null ? null : AccountInfo.fromJson(raw as Map<String, dynamic>);
  }

  @override
  String startLogin() => _consume(_startLogin()) as String;

  @override
  void logout() => _consume(_logout());

  @override
  String syncCloud() => _consume(_syncCloud()) as String;

  @override
  BackupSettings getBackupSettings() =>
      BackupSettings.fromJson(_consume(_getBackup()) as Map<String, dynamic>);

  @override
  BackupSettings saveBackupSettings(BackupSettings settings) =>
      BackupSettings.fromJson(
        _callWithStr(_saveBackup, jsonEncode(settings.toJson()))
            as Map<String, dynamic>,
      );

  @override
  void startPairingClient() => _consume(_startPairing());

  @override
  void stopPairingClient() => _consume(_stopPairing());

  @override
  SyncBinding initiatePairing(int targetId) => SyncBinding.fromJson(
        _consume(_initiatePairing(targetId)) as Map<String, dynamic>,
      );

  @override
  void deleteBackupBinding(String bindingId) =>
      _callWithStr(_deleteBinding, bindingId);

  @override
  void updateBackupSavePath(String bindingId, String savePath) =>
      _callWithTwoStr(_updateBackupPath, bindingId, savePath);

  @override
  List<TransferHistoryItem> getHistory() {
    final list = _consume(_getHistory()) as List<dynamic>? ?? const [];
    return [
      for (final item in list)
        TransferHistoryItem.fromJson(item as Map<String, dynamic>),
    ];
  }

  @override
  void clearHistory() => _consume(_clearHistory());

  @override
  String dumpDiagnostics() => _consume(_dump()) as String;
}

/// Pure-Dart fallback backend used in widget tests or when native binary isn't built yet.
class MockNearbyCoreBackend implements NearbyCoreBackend {
  MockNearbyCoreBackend({this.loadError});

  @override
  bool get isNativeLoaded => false;

  @override
  final String? loadError;

  AppSettings _settings = AppSettings.defaults();
  BackupSettings _backup = BackupSettings.defaults();
  final List<TransferHistoryItem> _history = [];

  @override
  void init({String? dataDir}) {}

  @override
  void close() {}

  @override
  List<CoreEvent> pollEvents() => const [];

  @override
  AppSettings getSettings() => _settings;

  @override
  AppSettings updateSettings(AppSettings settings) => _settings = settings;

  @override
  AppSettings setDeviceName(String name) =>
      _settings = _settings.copyWith(deviceName: name);

  @override
  AppSettings setSavePath(String path) =>
      _settings = _settings.copyWith(customSavePath: path);

  @override
  AppSettings setVisibility(VisibilityMode mode, {int temporarySeconds = 0}) =>
      _settings = _settings.copyWith(
        visibility: mode,
        highVisibilityExpirationMs: temporarySeconds > 0
            ? DateTime.now().millisecondsSinceEpoch + temporarySeconds * 1000
            : null,
        clearExpiration: temporarySeconds <= 0,
      );

  @override
  RadioStatus getRadioStatus() => const RadioStatus(
        bluetoothPresent: true,
        bluetoothEnabled: true,
        wifiLanEnabled: true,
        bleExtendedAdvertising: true,
        localIps: ['127.0.0.1'],
        listeningPort: 0,
      );

  @override
  SystemHealth getSystemHealth() => SystemHealth(
        bluetoothPresent: true,
        bluetoothDisabled: false,
        lanDisabled: false,
        firewallWarning: false,
        notificationsDisabled: false,
        focusAssistActive: false,
        adminMode: false,
        osName: Platform.operatingSystem,
        osVersion: Platform.operatingSystemVersion,
        appVersion: '1.0.2757',
      );

  @override
  void registerSendSurface() {}

  @override
  void unregisterSendSurface() {}

  @override
  void registerReceiveSurface() {}

  @override
  void unregisterReceiveSurface() {}

  @override
  List<ShareTarget> getDiscoveredTargets() => const [];

  @override
  void sendAttachments(SendRequestPayload request) {}

  @override
  void accept(int targetId) {}

  @override
  void reject(int targetId) {}

  @override
  void cancel(int targetId) {}

  @override
  String getQrCodeUrl() =>
      'https://quickshare.google/qrcode#key=AAACDEMO_OFFLINE_KEY_PLACEHOLDER_35B';

  @override
  int sendToQrUrl(String qrUrl, SendRequestPayload request) => 1;

  @override
  AccountInfo? getAccount() => null;

  @override
  String startLogin() => throw StateError(
        'OAuth client_id is not configured. Set NEARBY_OAUTH_CLIENT_ID or configure it in Account settings.',
      );

  @override
  void logout() {}

  @override
  String syncCloud() => 'Rust-ядро не загружено';

  @override
  BackupSettings getBackupSettings() => _backup;

  @override
  BackupSettings saveBackupSettings(BackupSettings settings) =>
      _backup = settings;

  @override
  void startPairingClient() {}

  @override
  void stopPairingClient() {}

  @override
  SyncBinding initiatePairing(int targetId) => SyncBinding(
        bindingId: 'demo_$targetId',
        remoteDeviceId: 'dev_$targetId',
        remoteDeviceName: 'Устройство #$targetId',
        remoteDeviceType: DeviceType.phone,
        savePath: _backup.savePath,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  @override
  void deleteBackupBinding(String bindingId) {
    _backup = _backup.copyWith(
      bindings: [
        for (final b in _backup.bindings)
          if (b.bindingId != bindingId) b,
      ],
    );
  }

  @override
  void updateBackupSavePath(String bindingId, String savePath) {}

  @override
  List<TransferHistoryItem> getHistory() => List.unmodifiable(_history);

  @override
  void clearHistory() => _history.clear();

  @override
  String dumpDiagnostics() => 'Nearby Share (offline UI mode)\n$loadError';
}
