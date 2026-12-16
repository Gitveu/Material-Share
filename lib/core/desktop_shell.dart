import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import 'app_strings.dart';
import 'models.dart';

/// Detected Linux Desktop Environment for native settings & file-manager integration.
enum LinuxDesktopEnvironment {
  kde,
  gnome,
  hyprland,
  unsupported;

  String get displayName => switch (this) {
        LinuxDesktopEnvironment.kde => 'KDE Plasma',
        LinuxDesktopEnvironment.gnome => 'GNOME',
        LinuxDesktopEnvironment.hyprland => 'Hyprland',
        LinuxDesktopEnvironment.unsupported => 'Unsupported',
      };
}

/// Cross-platform desktop shell (Windows, Linux, macOS):
/// - Window lifecycle & minimize-to-tray (`window_manager` + `tray_manager`)
/// - OS autostart (`HKCU\Run`, XDG autostart `.desktop`, macOS `LaunchAgents`)
/// - Windows Explorer context menu (`HKCU\Software\Classes\*\shell\QuickShare`)
/// - Single-instance loopback IPC forwarding CLI file arguments to running app
/// - Interactive native notifications (`flutter_local_notifications`)
class DesktopShell {
  DesktopShell._();

  static final DesktopShell instance = DesktopShell._();

  static const _windowsChannel = MethodChannel(
    'dev.materialshare/windows_shell',
  );
  static const _macosNotifChannel = MethodChannel(
    'dev.materialshare.app/notifications',
  );

  static Window? _window;
  static tray.TrayIcon? _trayIcon;
  static tray.Menu? _trayMenu;

  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  static bool _notificationsInitialized = false;
  static int _nextNotificationId = 1;
  static final Map<int, VoidCallback> _notificationCallbacks = {};
  static final Map<int, VoidCallback> _notificationActionCallbacks = {};
  static int _lastTaskbarPercent = -2;
  static DateTime _lastTaskbarUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _wakeLockActive = false;
  static Process? _wakeLockProcess;
  static final Map<String, Uint8List?> _thumbnailCache = {};

  static bool _windowInitialized = false;
  static bool _trayInitialized = false;
  static bool _minimizeToTray = true;
  static bool _quitting = false;
  static bool _directHotspotActive = false;
  static String? _directHotspotConnectionName;
  static VisibilityMode _currentVisibility = VisibilityMode.everyone;
  static String _localeMode = 'system';

  static ServerSocket? _ipcServer;
  static File? _ipcLockFile;

  static VoidCallback? _onShow;
  static ValueChanged<VisibilityMode>? _onSetVisibility;
  static VoidCallback? _onTempEveryone;
  static VoidCallback? _onQuit;
  static ValueChanged<bool>? _onWindowVisibilityChanged;

  static bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static bool get isWindowInitialized => _windowInitialized;

  /// Parses CLI arguments (`--minimized` and any existing file/directory paths).
  static ({bool minimized, List<String> paths}) parseLaunchArgs(
    List<String> args,
  ) {
    var minimized = false;
    final paths = <String>[];
    for (final raw in args) {
      final a = raw.trim();
      if (a.isEmpty) continue;
      if (a == '--minimized' || a == '-m' || a == '/minimized') {
        minimized = true;
        continue;
      }
      if (a.startsWith('-')) continue;
      if (FileSystemEntity.typeSync(a) != FileSystemEntityType.notFound) {
        paths.add(a);
      }
    }
    return (minimized: minimized, paths: paths);
  }

  /// Attempts to hand off launch arguments to an already-running instance.
  /// Returns `true` if another instance accepted the handoff (caller should exit).
  static Future<bool> tryForwardToRunningInstance({
    required List<String> filePaths,
    required bool showWindow,
  }) async {
    if (!_isDesktop) return false;
    try {
      final lockFile = await _resolveIpcLockFile();
      if (!await lockFile.exists()) return false;
      final lines = await lockFile.readAsLines();
      if (lines.length < 2) return false;
      final port = int.tryParse(lines[0].trim());
      final token = lines[1].trim();
      if (port == null || port <= 0 || token.isEmpty) return false;

      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 450),
      );
      final payload = jsonEncode({
        'token': token,
        'files': filePaths,
        'show': showWindow,
      });
      socket.writeln(payload);
      await socket.flush();
      await socket.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Starts the loopback IPC server for receiving file handoffs from secondary launches.
  static Future<void> startSingleInstanceServer({
    required void Function(List<String> files, bool showWindow) onMessage,
  }) async {
    if (!_isDesktop || _ipcServer != null) return;
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final rng = Random.secure();
      final token = List.generate(
        24,
        (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();

      final lockFile = await _resolveIpcLockFile();
      await lockFile.parent.create(recursive: true);
      await lockFile.writeAsString('${server.port}\n$token\n', flush: true);

      _ipcServer = server;
      _ipcLockFile = lockFile;

      server.listen((socket) async {
        try {
          final raw = await utf8.decoder
              .bind(socket)
              .join()
              .timeout(const Duration(seconds: 2));
          final decoded = jsonDecode(raw.trim());
          if (decoded is Map<String, dynamic> && decoded['token'] == token) {
            final files = (decoded['files'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList();
            final show = decoded['show'] as bool? ?? true;
            onMessage(files, show);
          }
        } catch (_) {
          // Ignore malformed local probes
        } finally {
          try {
            await socket.close();
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  static Future<File> _resolveIpcLockFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'materialshare_ipc.lock'));
  }

  static Future<void> initializeWindow({bool startMinimized = false}) async {
    if (_windowInitialized || !_isDesktop) return;
    _windowInitialized = true;
    unawaited(cleanupClipboardTempFiles());
    try {
      final window = WindowManager.instance.getCurrent();
      if (window != null) {
        _window = window;
        window.title = 'Material Share';
        window.setSize(const Size(1020, 700).toNative(), false);
        window.minimumSize = const Size(720, 520).toNative();
        window.center();
        window.addListener((event) {
          if (event is WindowCloseRequestedEvent && !_quitting) {
            if (_minimizeToTray) {
              event.request.cancel();
              window.hide();
              _onWindowVisibilityChanged?.call(false);
              Timer(const Duration(milliseconds: 250), () {
                unawaited(trimMemory());
              });
            } else {
              event.request.cancel();
              unawaited(quitApp());
            }
          }
        });
        if (startMinimized) {
          window.hide();
        } else {
          window.show();
          window.focus();
        }
      }
    } catch (_) {
      // Ignore in headless / widget test environments
    }

    try {
      if (Platform.isMacOS) {
        _macosNotifChannel.setMethodCallHandler((call) async {
          if (call.method != 'onAction') return;
          final args = call.arguments as Map?;
          final id = (args?['id'] as num?)?.toInt();
          final kind = args?['kind'] as String?;
          if (id == null) return;
          final clickCb = _notificationCallbacks.remove(id);
          final actionCb = _notificationActionCallbacks.remove(id);
          if (kind == 'button') {
            (actionCb ?? clickCb)?.call();
          } else {
            clickCb?.call();
          }
        });
        _notificationsInitialized = true;
        Future<void>.delayed(const Duration(seconds: 1), () async {
          try {
            await _macosNotifChannel.invokeMethod<bool>('requestPermissions');
          } catch (_) {}
        });
      } else {
        const initSettings = InitializationSettings(
          linux: LinuxInitializationSettings(
            defaultActionName: 'Open Material Share',
          ),
          windows: WindowsInitializationSettings(
            appName: 'Material Share',
            appUserModelId: 'Gitveu.MaterialShare.Desktop',
            guid: '7a1e6b24-8e6a-47f2-9d1c-4c129d3b82a4',
          ),
        );
        await _notifications.initialize(
          settings: initSettings,
          onDidReceiveNotificationResponse: (response) {
            final id = response.id;
            if (id != null) {
              final cb = _notificationCallbacks.remove(id);
              cb?.call();
            }
          },
        );
        _notificationsInitialized = true;
      }
    } catch (_) {}
  }

  static Future<void> syncThemeMode(String themeMode) async {
    if (!_windowInitialized || !Platform.isWindows) return;
    try {
      await _windowsChannel.invokeMethod<void>('setThemeMode', {
        'mode': themeMode,
      });
    } catch (_) {}
  }

  /// Updates transfer progress on the OS taskbar/dock icon (Windows ITaskbarList3,
  /// Linux KDE/GNOME Unity LauncherEntry D-Bus signal). Pass `progress == null` to clear.
  static Future<void> setTaskbarProgress({
    required double? progress,
    bool error = false,
  }) async {
    if (!_isDesktop || !_windowInitialized) return;
    final pct = progress == null
        ? -1
        : (progress.clamp(0.0, 1.0) * 100).round();
    final now = DateTime.now();
    if (!error &&
        pct == _lastTaskbarPercent &&
        now.difference(_lastTaskbarUpdate) < const Duration(milliseconds: 250)) {
      return;
    }
    _lastTaskbarPercent = pct;
    _lastTaskbarUpdate = now;

    if (Platform.isWindows) {
      try {
        final state = error
            ? 'error'
            : (progress == null ? 'none' : 'normal');
        await _windowsChannel.invokeMethod<void>('setTaskbarProgress', {
          'state': state,
          'progress': progress?.clamp(0.0, 1.0) ?? 0.0,
        });
      } catch (_) {}
    } else if (Platform.isLinux) {
      try {
        final visible = progress != null && !error;
        final clamped = (progress ?? 0.0).clamp(0.0, 1.0).toStringAsFixed(3);
        await Process.start(
          'dbus-send',
          [
            '--session',
            '--type=signal',
            '/com/canonical/unity/launcherentry/materialshare',
            'com.canonical.Unity.LauncherEntry.Update',
            'string:application://material-share.desktop',
            'dict:string:variant:progress,double:$clamped,progress-visible,boolean:${visible ? 'true' : 'false'}',
          ],
          mode: ProcessStartMode.detached,
        );
      } catch (_) {}
    }
  }

  /// Prevents the computer from sleeping while at least one transfer is active:
  /// - Windows: `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`
  /// - macOS: `caffeinate -i -w <pid>`
  /// - Linux: `systemd-inhibit --what=idle:sleep ... sleep infinity`
  static Future<void> setWakeLock(bool enabled) async {
    if (!_isDesktop || !_windowInitialized) return;
    if (enabled == _wakeLockActive) return;
    _wakeLockActive = enabled;

    if (Platform.isWindows) {
      try {
        await _windowsChannel.invokeMethod<void>('setWakeLock', {
          'enabled': enabled,
        });
      } catch (_) {}
      return;
    }

    if (!enabled) {
      try {
        _wakeLockProcess?.kill();
      } catch (_) {}
      _wakeLockProcess = null;
      return;
    }

    if (Platform.isMacOS) {
      try {
        _wakeLockProcess?.kill();
        _wakeLockProcess = await Process.start('caffeinate', [
          '-i',
          '-w',
          '$pid',
        ]);
      } catch (_) {
        _wakeLockProcess = null;
      }
    } else if (Platform.isLinux) {
      try {
        _wakeLockProcess?.kill();
        _wakeLockProcess = await Process.start('systemd-inhibit', [
          '--what=idle:sleep',
          '--who=Material Share',
          '--why=Active file transfer',
          'sleep',
          'infinity',
        ]);
      } catch (_) {
        _wakeLockProcess = null;
      }
    }
  }

  /// Requests an OS-rendered thumbnail (BMP bytes) on Windows via
  /// `IShellItemImageFactory` — handles CMYK JPEGs, HEIC, videos, PDFs, etc.
  static Future<Uint8List?> getFileThumbnail(
    String path, {
    int size = 160,
  }) async {
    if (!Platform.isWindows || !_windowInitialized) return null;
    final key = '$size:$path';
    if (_thumbnailCache.containsKey(key)) {
      return _thumbnailCache[key];
    }
    try {
      final bytes = await _windowsChannel.invokeMethod<Uint8List>(
        'getFileThumbnail',
        {'path': path, 'size': size},
      );
      if (_thumbnailCache.length >= 32) {
        _thumbnailCache.remove(_thumbnailCache.keys.first);
      }
      _thumbnailCache[key] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Removes stale temporary clipboard screenshots created by Ctrl+V paste.
  static Future<void> cleanupClipboardTempFiles() async {
    if (!_isDesktop) return;
    try {
      final tempDir = Directory(
        p.join(Directory.systemTemp.path, 'material_share_clipboard'),
      );
      if (!await tempDir.exists()) return;
      await for (final entity in tempDir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static Future<String?> _resolveSoundAssetPath(bool incoming) async {
    final fileName = incoming ? 'incoming.wav' : 'complete.wav';
    // 1. User override in `<appSupport>/sounds/{incoming,complete}.wav` (preserved across updates).
    try {
      final supportDir = await getApplicationSupportDirectory();
      final custom = File(p.join(supportDir.path, 'sounds', fileName));
      if (await custom.exists()) return custom.absolute.path;
    } catch (_) {}

    // 2. Bundled app assets.
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = <String>[
      p.join(exeDir, 'data', 'flutter_assets', 'assets', 'sounds', fileName),
      if (Platform.isMacOS)
        p.join(
          exeDir,
          '..',
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
          'assets',
          'sounds',
          fileName,
        ),
      p.join('assets', 'sounds', fileName),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return File(c).absolute.path;
    }
    return null;
  }

  /// Plays soft Quick Share-style chime WAV bundled in `assets/sounds/` (or user override).
  static Future<void> playSound({bool incoming = false}) async {
    if (!_isDesktop || !_windowInitialized) return;
    final path = await _resolveSoundAssetPath(incoming);
    if (path == null) return;
    try {
      if (Platform.isWindows) {
        await _windowsChannel.invokeMethod<void>('playSound', {
          'path': path,
        });
      } else if (Platform.isMacOS) {
        await Process.start('afplay', [path], mode: ProcessStartMode.detached);
      } else if (Platform.isLinux) {
        await _tryStartFirstAvailable([
          ['pw-play', path],
          ['paplay', path],
          ['aplay', '-q', path],
        ]);
      }
    } catch (_) {}
  }

  /// Builds a standard Wi-Fi QR payload (`WIFI:T:WPA;S:...;P:...;;`) recognized by Android/iOS cameras.
  static String buildWifiQrPayload(String ssid, String password) {
    String esc(String v) => v
        .replaceAll(r'\', r'\\')
        .replaceAll(';', r'\;')
        .replaceAll(',', r'\,')
        .replaceAll(':', r'\:');
    return 'WIFI:T:WPA;S:${esc(ssid)};P:${esc(password)};;';
  }

  /// Starts a local Wi-Fi Hotspot (SoftAP) so phones can connect directly to this PC without a router.
  static Future<({String? ssid, String? password, String? error})>
      startDirectHotspot() async {
    if (!_isDesktop) {
      return (ssid: null, password: null, error: 'Unsupported platform');
    }
    final rng = Random.secure();
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final suffix =
        List.generate(4, (_) => chars[rng.nextInt(chars.length)]).join();
    final genSsid = 'MaterialShare-$suffix';
    final genPass =
        List.generate(10, (_) => chars[rng.nextInt(chars.length)]).join();

    try {
      if (Platform.isWindows) {
        final psScript = r'''
$ErrorActionPreference = 'Stop'
[Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime] | Out-Null
[Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime] | Out-Null
[Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime] | Out-Null
$profile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
if ($null -eq $profile) {
  $profiles = [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles()
  if ($profiles.Count -gt 0) { $profile = $profiles[0] }
}
if ($null -eq $profile) { throw 'No network adapter profile found for Mobile Hotspot.' }
$mgr = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($profile)
$cfg = $mgr.GetCurrentAccessPointConfiguration()
if ([string]::IsNullOrWhiteSpace($cfg.Ssid)) { $cfg.Ssid = "''' +
            genSsid +
            r'''" }
if ([string]::IsNullOrWhiteSpace($cfg.Passphrase) -or $cfg.Passphrase.Length -lt 8) { $cfg.Passphrase = "''' +
            genPass +
            r'''" }
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
$asAction = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' })[0]
if ($mgr.TetheringOperationalState -ne 'On') {
  $tCfg = $asAction.Invoke($null, @($mgr.ConfigureAccessPointAsync($cfg)))
  $tCfg.Wait()
  $startOp = $mgr.StartTetheringAsync()
  $tStart = $asTask.MakeGenericMethod([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult]).Invoke($null, @($startOp))
  $res = $tStart.GetAwaiter().GetResult()
  if ($res.Status -ne 'Success') { throw ("Hotspot failed: " + $res.Status + " " + $res.AdditionalErrorMessage) }
}
Write-Output ("SSID:" + $cfg.Ssid)
Write-Output ("PASS:" + $cfg.Passphrase)
''';
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-NonInteractive', '-Command', psScript],
        );
        if (res.exitCode == 0) {
          String? ssid;
          String? pass;
          for (final raw in res.stdout.toString().split(RegExp(r'\r?\n'))) {
            final line = raw.trim();
            if (line.startsWith('SSID:')) ssid = line.substring(5).trim();
            if (line.startsWith('PASS:')) pass = line.substring(5).trim();
          }
          if (ssid != null && pass != null && ssid.isNotEmpty) {
            _directHotspotActive = true;
            return (ssid: ssid, password: pass, error: null);
          }
        }
        final err = res.stderr.toString().trim();
        return (
          ssid: null,
          password: null,
          error: err.isNotEmpty
              ? err
              : 'Could not start Windows Mobile Hotspot. Enable Wi-Fi first.',
        );
      } else if (Platform.isLinux) {
        if (!await _commandExists('nmcli')) {
          return (
            ssid: null,
            password: null,
            error: 'NetworkManager (nmcli) is required to create a Wi-Fi hotspot.',
          );
        }
        final res = await Process.run('nmcli', [
          'device',
          'wifi',
          'hotspot',
          'con-name',
          'MaterialShare-Hotspot',
          'ssid',
          genSsid,
          'password',
          genPass,
        ]);
        if (res.exitCode == 0) {
          _directHotspotActive = true;
          _directHotspotConnectionName = 'MaterialShare-Hotspot';
          return (ssid: genSsid, password: genPass, error: null);
        }
        final err = res.stderr.toString().trim();
        return (
          ssid: null,
          password: null,
          error: err.isNotEmpty ? err : 'nmcli failed to create Wi-Fi hotspot.',
        );
      } else if (Platform.isMacOS) {
        return (
          ssid: null,
          password: null,
          error:
              'macOS does not allow apps to start SoftAP programmatically. Connect your Mac to your phone hotspot or enable Internet Sharing in System Settings.',
        );
      }
    } catch (e) {
      return (ssid: null, password: null, error: e.toString());
    }
    return (ssid: null, password: null, error: 'Unsupported platform');
  }

  /// Stops the local Wi-Fi Hotspot started by `startDirectHotspot()`.
  static Future<void> stopDirectHotspot() async {
    if (!_directHotspotActive) return;
    _directHotspotActive = false;
    try {
      if (Platform.isWindows) {
        const psScript = r'''
[Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime] | Out-Null
[Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime] | Out-Null
$profile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
if ($null -eq $profile) {
  $profiles = [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles()
  if ($profiles.Count -gt 0) { $profile = $profiles[0] }
}
if ($null -ne $profile) {
  $mgr = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($profile)
  if ($mgr.TetheringOperationalState -eq 'On') {
    $asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $op = $mgr.StopTetheringAsync()
    $t = $asTask.MakeGenericMethod([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult]).Invoke($null, @($op))
    $t.Wait()
  }
}
''';
        await Process.run(
          'powershell',
          ['-NoProfile', '-NonInteractive', '-Command', psScript],
        );
      } else if (Platform.isLinux) {
        final con = _directHotspotConnectionName ?? 'MaterialShare-Hotspot';
        await Process.run('nmcli', ['connection', 'down', con]);
        await Process.run('nmcli', ['connection', 'delete', con]);
        _directHotspotConnectionName = null;
      }
    } catch (_) {}
  }

  static Future<void> trimMemory() async {
    if (!_windowInitialized) return;
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
    if (Platform.isWindows) {
      try {
        await _windowsChannel.invokeMethod<void>('trimMemory');
      } catch (_) {}
    }
  }

  static Future<void> configureTray({
    required bool minimizeToTray,
    required VisibilityMode visibility,
    String localeMode = 'system',
    required VoidCallback onShow,
    required ValueChanged<VisibilityMode> onSetVisibility,
    required VoidCallback onTempEveryone,
    required VoidCallback onQuit,
    ValueChanged<bool>? onWindowVisibilityChanged,
  }) async {
    if (!_isDesktop) return;
    _onShow = onShow;
    _onSetVisibility = onSetVisibility;
    _onTempEveryone = onTempEveryone;
    _onQuit = onQuit;
    _onWindowVisibilityChanged = onWindowVisibilityChanged;
    _currentVisibility = visibility;
    _localeMode = localeMode;
    await setMinimizeToTray(minimizeToTray);

    try {
      if (!_trayInitialized) {
        final icon = tray.TrayIcon.create();
        if (icon != null) {
          _trayInitialized = true;
          _trayIcon = icon;
          icon.icon = _loadTrayImage();
          icon.setContextMenuTrigger(
            Platform.isWindows
                ? tray.ContextMenuTrigger.none
                : tray.ContextMenuTrigger.rightClicked,
          );
          icon.addListener((event) {
            if (event is tray.TrayIconClickedEvent) {
              _onShow?.call();
            } else if (event is tray.TrayIconRightClickedEvent &&
                Platform.isWindows) {
              unawaited(_popupNativeWindowsTrayMenu());
            }
          });
          icon.setVisible(true);
        }
      }
      await updateTrayMenu(visibility, localeMode: localeMode);
    } catch (_) {
      // Ignore when desktop environment has no tray support
    }
  }

  static tray.Image? _loadTrayImage() {
    final path = _resolveTrayIconPath();
    if (File(path).existsSync()) {
      final img = tray.Image.fromFile(path);
      if (img != null) return img;
    }
    return tray.ImageAsset.fromAsset(
      Platform.isWindows
          ? 'assets/icons/app_icon.ico'
          : 'assets/icons/app_icon.png',
    );
  }

  static String _resolveTrayIconPath() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    if (Platform.isWindows) {
      final abs = p.join(
        exeDir,
        'data',
        'flutter_assets',
        'assets',
        'icons',
        'app_icon.ico',
      );
      if (File(abs).existsSync()) return abs;
      return 'assets/icons/app_icon.ico';
    }
    final absPng = p.join(
      exeDir,
      'data',
      'flutter_assets',
      'assets',
      'icons',
      'app_icon.png',
    );
    if (File(absPng).existsSync()) return absPng;
    return 'assets/icons/app_icon.png';
  }

  static void _addMenuAction(
    tray.Menu menu, {
    required String label,
    required String actionKey,
    bool checkbox = false,
    bool checked = false,
  }) {
    final item = tray.MenuItem.createWithLabelAndType(
      label,
      checkbox ? tray.MenuItemType.checkbox : tray.MenuItemType.normal,
    );
    if (item == null) return;
    if (checkbox) {
      item.state =
          checked ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
    }
    item.addListener((event) {
      if (event is tray.MenuItemClickedEvent) {
        _handleTrayAction(actionKey);
      }
    });
    menu.addItem(item);
  }

  static Future<void> updateTrayMenu(
    VisibilityMode visibility, {
    String? localeMode,
  }) async {
    _currentVisibility = visibility;
    if (localeMode != null) {
      _localeMode = localeMode;
    }
    if (!_isDesktop || !_trayInitialized || _trayIcon == null) return;
    final tr = AppStrings.forMode(_localeMode);
    try {
      _trayIcon!.setTooltip(
        'Material Share · ${tr.visibilityLabel(visibility)}',
      );
      // On Windows we render our own themed auto-dismiss native menu via Win32
      // (`_popupNativeWindowsTrayMenu`), so only Linux/macOS need tray_manager's menu.
      if (!Platform.isWindows) {
        final menu = tray.Menu.create();
        if (menu != null) {
          _addMenuAction(menu, label: tr.trayOpen, actionKey: 'show');
          menu.addSeparator();
          _addMenuAction(
            menu,
            label: tr.visibilityLabel(VisibilityMode.everyone),
            actionKey: 'vis_everyone',
            checkbox: true,
            checked: visibility == VisibilityMode.everyone,
          );
          _addMenuAction(
            menu,
            label: tr.visibilityLabel(VisibilityMode.allContacts),
            actionKey: 'vis_contacts',
            checkbox: true,
            checked: visibility == VisibilityMode.allContacts,
          );
          _addMenuAction(
            menu,
            label: tr.visibilityLabel(VisibilityMode.yourDevices),
            actionKey: 'vis_your_devices',
            checkbox: true,
            checked: visibility == VisibilityMode.yourDevices,
          );
          _addMenuAction(
            menu,
            label: tr.visibilityLabel(VisibilityMode.noOne),
            actionKey: 'vis_no_one',
            checkbox: true,
            checked: visibility == VisibilityMode.noOne,
          );
          menu.addSeparator();
          _addMenuAction(menu, label: tr.trayTemp10, actionKey: 'vis_temp_10');
          menu.addSeparator();
          _addMenuAction(menu, label: tr.trayQuit, actionKey: 'quit');
          _trayMenu?.dispose();
          _trayMenu = menu;
          _trayIcon!.setContextMenu(menu);
        }
      }
    } catch (_) {}
  }

  static Future<void> _popupNativeWindowsTrayMenu() async {
    final v = _currentVisibility;
    final tr = AppStrings.forMode(_localeMode);
    final items = <Map<String, Object>>[
      {'type': 'normal', 'key': 'show', 'label': tr.trayOpen},
      {'type': 'separator'},
      {
        'type': 'checkbox',
        'key': 'vis_everyone',
        'label': tr.visibilityLabel(VisibilityMode.everyone),
        'checked': v == VisibilityMode.everyone,
      },
      {
        'type': 'checkbox',
        'key': 'vis_contacts',
        'label': tr.visibilityLabel(VisibilityMode.allContacts),
        'checked': v == VisibilityMode.allContacts,
      },
      {
        'type': 'checkbox',
        'key': 'vis_your_devices',
        'label': tr.visibilityLabel(VisibilityMode.yourDevices),
        'checked': v == VisibilityMode.yourDevices,
      },
      {
        'type': 'checkbox',
        'key': 'vis_no_one',
        'label': tr.visibilityLabel(VisibilityMode.noOne),
        'checked': v == VisibilityMode.noOne,
      },
      {'type': 'separator'},
      {'type': 'normal', 'key': 'vis_temp_10', 'label': tr.trayTemp10},
      {'type': 'separator'},
      {'type': 'normal', 'key': 'quit', 'label': tr.trayQuit},
    ];
    try {
      final chosen = await _windowsChannel.invokeMethod<String>(
        'popupTrayMenu',
        items,
      );
      if (chosen != null && chosen.isNotEmpty) {
        _handleTrayAction(chosen);
      }
    } catch (_) {
      _trayIcon?.openContextMenu();
    }
  }

  static Future<void> setMinimizeToTray(bool enabled) async {
    _minimizeToTray = enabled;
  }

  static Future<void> showAndFocus() async {
    if (!_isDesktop || !_windowInitialized) return;
    try {
      final window = _window ?? WindowManager.instance.getCurrent();
      if (window != null) {
        if (window.isMinimized) {
          window.restore();
        }
        window.show();
        window.focus();
      }
      _onWindowVisibilityChanged?.call(true);
    } catch (_) {}
  }

  static Future<void> cleanupForExit() async {
    _quitting = true;
    await setWakeLock(false);
    await stopDirectHotspot();
    try {
      await _ipcServer?.close();
      _ipcServer = null;
      if (_ipcLockFile != null && await _ipcLockFile!.exists()) {
        await _ipcLockFile!.delete();
      }
    } catch (_) {}
    try {
      _trayIcon?.setVisible(false);
      _trayIcon?.dispose();
      _trayIcon = null;
      _trayMenu?.dispose();
      _trayMenu = null;
    } catch (_) {}
    try {
      final window = _window ?? WindowManager.instance.getCurrent();
      window?.close();
    } catch (_) {}
  }

  static Future<void> quitApp() async {
    await cleanupForExit();
    exit(0);
  }

  static void _handleTrayAction(String key) {
    switch (key) {
      case 'show':
        _onShow?.call();
      case 'vis_everyone':
        _onSetVisibility?.call(VisibilityMode.everyone);
      case 'vis_contacts':
        _onSetVisibility?.call(VisibilityMode.allContacts);
      case 'vis_your_devices':
        _onSetVisibility?.call(VisibilityMode.yourDevices);
      case 'vis_no_one':
        _onSetVisibility?.call(VisibilityMode.noOne);
      case 'vis_temp_10':
        _onTempEveryone?.call();
      case 'quit':
        _onQuit?.call();
    }
  }

  /// Registers or removes OS autostart (`--minimized`) for Windows, Linux, and macOS.
  static Future<bool> applyLaunchOnStartup(bool enabled) async {
    if (!_isDesktop || !_windowInitialized) return false;
    final exe = Platform.resolvedExecutable;
    try {
      if (Platform.isWindows) {
        const regKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
        if (enabled) {
          final res = await Process.run('reg', [
            'add',
            regKey,
            '/v',
            'MaterialShare',
            '/t',
            'REG_SZ',
            '/d',
            '"$exe" --minimized',
            '/f',
          ]);
          return res.exitCode == 0;
        } else {
          await Process.run('reg', [
            'delete',
            regKey,
            '/v',
            'MaterialShare',
            '/f',
          ]);
          return true;
        }
      } else if (Platform.isLinux) {
        final home = Platform.environment['HOME'];
        if (home == null || home.isEmpty) return false;
        final desktopFile = File(
          p.join(home, '.config', 'autostart', 'material-share.desktop'),
        );
        if (enabled) {
          await desktopFile.parent.create(recursive: true);
          await desktopFile.writeAsString(
            '[Desktop Entry]\n'
            'Type=Application\n'
            'Name=Material Share\n'
            'Exec="$exe" --minimized\n'
            'X-GNOME-Autostart-enabled=true\n',
          );
        } else if (await desktopFile.exists()) {
          await desktopFile.delete();
        }
        return true;
      } else if (Platform.isMacOS) {
        final home = Platform.environment['HOME'];
        if (home == null || home.isEmpty) return false;
        final plist = File(
          p.join(home, 'Library', 'LaunchAgents', 'dev.materialshare.app.plist'),
        );
        if (enabled) {
          await plist.parent.create(recursive: true);
          await plist.writeAsString(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '  <key>Label</key><string>dev.materialshare.app</string>\n'
            '  <key>ProgramArguments</key>\n'
            '  <array><string>$exe</string><string>--minimized</string></array>\n'
            '  <key>RunAtLoad</key><true/>\n'
            '</dict>\n'
            '</plist>\n',
          );
        } else if (await plist.exists()) {
          await plist.delete();
        }
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Whether this OS / DE supports file manager right-click integration.
  static bool supportsFileManagerContextMenu() {
    if (Platform.isWindows || Platform.isMacOS) return true;
    if (Platform.isLinux) {
      final de = detectLinuxDesktopEnvironment();
      return de == LinuxDesktopEnvironment.kde ||
          de == LinuxDesktopEnvironment.gnome;
    }
    return false;
  }

  /// Checks whether file manager right-click integration is installed for the current OS / DE.
  static Future<bool> isFileManagerContextMenuEnabled() async {
    if (Platform.isWindows) return isWindowsContextMenuEnabled();
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return false;
      return Directory(
        p.join(home, 'Library', 'Services', 'Send with Material Share.workflow'),
      ).exists();
    }
    if (Platform.isLinux) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return false;
      final de = detectLinuxDesktopEnvironment();
      if (de == LinuxDesktopEnvironment.kde) {
        return File(
          p.join(home, '.local', 'share', 'kio', 'servicemenus', 'material-share.desktop'),
        ).exists();
      }
      if (de == LinuxDesktopEnvironment.gnome) {
        return File(
          p.join(home, '.local', 'share', 'nautilus', 'scripts', 'Material Share'),
        ).exists();
      }
    }
    return false;
  }

  /// Installs or removes file manager right-click integration
  /// (Windows Explorer, macOS Finder Quick Action, Linux KDE Dolphin / GNOME Nautilus).
  static Future<bool> setFileManagerContextMenu(bool enabled) async {
    if (Platform.isWindows) return setWindowsContextMenu(enabled);
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return false;
      final exe = Platform.resolvedExecutable;
      final bundleDir = Directory(
        p.join(home, 'Library', 'Services', 'Send with Material Share.workflow'),
      );
      try {
        if (enabled) {
          final contentsDir = Directory(p.join(bundleDir.path, 'Contents'));
          await contentsDir.create(recursive: true);
          await File(p.join(contentsDir.path, 'Info.plist')).writeAsString(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '  <key>NSServices</key>\n'
            '  <array>\n'
            '    <dict>\n'
            '      <key>NSMenuItem</key>\n'
            '      <dict><key>default</key><string>Send with Material Share</string></dict>\n'
            '      <key>NSMessage</key><string>runWorkflowAsService</string>\n'
            '      <key>NSSendFileTypes</key><array><string>public.item</string></array>\n'
            '    </dict>\n'
            '  </array>\n'
            '</dict>\n'
            '</plist>\n',
          );
          final escapedExe = exe
              .replaceAll('&', '&amp;')
              .replaceAll('<', '&lt;')
              .replaceAll('>', '&gt;');
          await File(p.join(contentsDir.path, 'document.wflow')).writeAsString(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '  <key>AMApplicationBuild</key><string>523</string>\n'
            '  <key>AMApplicationVersion</key><string>2.10</string>\n'
            '  <key>AMDocumentVersion</key><string>2</string>\n'
            '  <key>actions</key>\n'
            '  <array>\n'
            '    <dict>\n'
            '      <key>action</key>\n'
            '      <dict>\n'
            '        <key>AMAccepts</key><dict><key>Container</key><string>List</string><key>Optional</key><true/><key>Types</key><array><string>com.apple.cocoa.path</string></array></dict>\n'
            '        <key>AMActionVersion</key><string>2.0.3</string>\n'
            '        <key>AMBundleIdentifier</key><string>com.apple.RunShellScript</string>\n'
            '        <key>ActionName</key><string>Run Shell Script</string>\n'
            '        <key>ActionParameters</key>\n'
            '        <dict>\n'
            '          <key>COMMAND_STRING</key><string>"$escapedExe" "\$@"</string>\n'
            '          <key>CheckedForUserDefaultShell</key><true/>\n'
            '          <key>inputMethod</key><integer>1</integer>\n'
            '          <key>shell</key><string>/bin/zsh</string>\n'
            '          <key>source</key><string></string>\n'
            '        </dict>\n'
            '        <key>BundleIdentifier</key><string>com.apple.RunShellScript</string>\n'
            '        <key>Class Name</key><string>RunShellScriptAction</string>\n'
            '        <key>UUID</key><string>7A1E6B24-8E6A-47F2-9D1C-4C129D3B82A4</string>\n'
            '      </dict>\n'
            '    </dict>\n'
            '  </array>\n'
            '  <key>workflowMetaData</key>\n'
            '  <dict>\n'
            '    <key>applicationBundleIDsByPath</key><dict/>\n'
            '    <key>serviceApplicationGroupName</key><string>Finder</string>\n'
            '    <key>serviceInputTypeIdentifier</key><string>com.apple.Automator.fileSystemObject</string>\n'
            '    <key>workflowTypeIdentifier</key><string>com.apple.Automator.servicesMenu</string>\n'
            '  </dict>\n'
            '</dict>\n'
            '</plist>\n',
          );
          await Process.run('/System/Library/CoreServices/pbs', ['-update']);
        } else if (await bundleDir.exists()) {
          await bundleDir.delete(recursive: true);
          await Process.run('/System/Library/CoreServices/pbs', ['-update']);
        }
        return true;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isLinux) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return false;
      final exe = Platform.resolvedExecutable;
      final de = detectLinuxDesktopEnvironment();
      try {
        if (de == LinuxDesktopEnvironment.kde) {
          final file = File(
            p.join(home, '.local', 'share', 'kio', 'servicemenus', 'material-share.desktop'),
          );
          if (enabled) {
            await file.parent.create(recursive: true);
            await file.writeAsString(
              '[Desktop Entry]\n'
              'Type=Service\n'
              'MimeType=all/all;\n'
              'Actions=sendWithMaterialShare;\n'
              'X-KDE-Priority=TopLevel\n'
              '\n'
              '[Desktop Action sendWithMaterialShare]\n'
              'Name=Send with Material Share\n'
              'Name[ru]=Отправить через Material Share\n'
              'Icon=material-share\n'
              'Exec="$exe" %F\n',
            );
          } else if (await file.exists()) {
            await file.delete();
          }
          return true;
        }
        if (de == LinuxDesktopEnvironment.gnome) {
          final script = File(
            p.join(home, '.local', 'share', 'nautilus', 'scripts', 'Material Share'),
          );
          if (enabled) {
            await script.parent.create(recursive: true);
            await script.writeAsString(
              '#!/bin/sh\n'
              'exec "$exe" "\$@"\n',
            );
            await Process.run('chmod', ['+x', script.path]);
          } else if (await script.exists()) {
            await script.delete();
          }
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Reads text, copied file paths, or a screenshot/image PNG from the OS clipboard.
  static Future<({List<String> files, String? text, String? imagePath})>
      readClipboardPayload() async {
    if (!_isDesktop) return (files: const <String>[], text: null, imagePath: null);

    // 1. Try native file drop list or image first (so screenshots/copied files work with Ctrl+V).
    final tempDir = Directory(
      p.join(Directory.systemTemp.path, 'material_share_clipboard'),
    );
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final imgOut = p.join(tempDir.path, 'clipboard_$stamp.png');

    try {
      if (Platform.isWindows) {
        final escapedOut = imgOut.replaceAll("'", "''");
        final psScript =
            "Add-Type -AssemblyName System.Windows.Forms; "
            "if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) { "
            "  foreach (\$f in [System.Windows.Forms.Clipboard]::GetFileDropList()) { Write-Output ('FILE:' + \$f) } "
            "} elseif ([System.Windows.Forms.Clipboard]::ContainsImage()) { "
            "  New-Item -ItemType Directory -Force -Path '${tempDir.path.replaceAll("'", "''")}' | Out-Null; "
            "  \$img = [System.Windows.Forms.Clipboard]::GetImage(); "
            "  \$img.Save('$escapedOut', [System.Drawing.Imaging.ImageFormat]::Png); "
            "  \$img.Dispose(); "
            "  Write-Output 'IMG:$escapedOut' "
            "}";
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-NonInteractive', '-STA', '-Command', psScript],
        );
        if (res.exitCode == 0) {
          final lines = res.stdout
              .toString()
              .split(RegExp(r'\r?\n'))
              .map((l) => l.trim())
              .where((l) => l.isNotEmpty)
              .toList();
          final files = <String>[];
          String? imagePath;
          for (final l in lines) {
            if (l.startsWith('FILE:')) {
              final fp = l.substring(5);
              if (FileSystemEntity.typeSync(fp) != FileSystemEntityType.notFound) {
                files.add(fp);
              }
            } else if (l.startsWith('IMG:')) {
              final ip = l.substring(4);
              if (File(ip).existsSync()) imagePath = ip;
            }
          }
          if (files.isNotEmpty || imagePath != null) {
            return (files: files, text: null, imagePath: imagePath);
          }
        }
      } else if (Platform.isLinux) {
        final useWayland = await _commandExists('wl-paste');
        final useX11 = !useWayland && await _commandExists('xclip');
        if (useWayland || useX11) {
          final typesRes = useWayland
              ? await Process.run('wl-paste', ['--list-types'])
              : await Process.run('xclip', ['-selection', 'clipboard', '-t', 'TARGETS', '-o']);
          final types = typesRes.stdout.toString();
          if (types.contains('text/uri-list')) {
            final uriRes = useWayland
                ? await Process.run('wl-paste', ['--type', 'text/uri-list'])
                : await Process.run('xclip', ['-selection', 'clipboard', '-t', 'text/uri-list', '-o']);
            final files = <String>[];
            for (final raw in uriRes.stdout.toString().split(RegExp(r'\r?\n'))) {
              final trimmed = raw.trim();
              if (trimmed.startsWith('file://')) {
                final uri = Uri.tryParse(trimmed);
                if (uri != null) {
                  final path = uri.toFilePath();
                  if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) {
                    files.add(path);
                  }
                }
              }
            }
            if (files.isNotEmpty) {
              return (files: files, text: null, imagePath: null);
            }
          }
          if (types.contains('image/png')) {
            await tempDir.create(recursive: true);
            final imgRes = useWayland
                ? await Process.run('wl-paste', ['--type', 'image/png'], stdoutEncoding: null)
                : await Process.run('xclip', ['-selection', 'clipboard', '-t', 'image/png', '-o'], stdoutEncoding: null);
            if (imgRes.exitCode == 0 && imgRes.stdout is List<int>) {
              final bytes = imgRes.stdout as List<int>;
              if (bytes.isNotEmpty) {
                await File(imgOut).writeAsBytes(bytes, flush: true);
                return (files: const <String>[], text: null, imagePath: imgOut);
              }
            }
          }
        }
      } else if (Platform.isMacOS) {
        if (await _commandExists('pngpaste')) {
          await tempDir.create(recursive: true);
          final res = await Process.run('pngpaste', [imgOut]);
          if (res.exitCode == 0 && File(imgOut).existsSync()) {
            return (files: const <String>[], text: null, imagePath: imgOut);
          }
        }
      }
    } catch (_) {}

    // 2. Fallback to plain text / URL from Flutter Clipboard.
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim();
      if (text != null && text.isNotEmpty) {
        return (files: const <String>[], text: text, imagePath: null);
      }
    } catch (_) {}

    return (files: const <String>[], text: null, imagePath: null);
  }

  /// Checks whether Windows Explorer context menu ("Отправить через Material Share") is registered.
  static Future<bool> isWindowsContextMenuEnabled() async {
    if (!Platform.isWindows || !_windowInitialized) return false;
    try {
      final res = await Process.run('reg', [
        'query',
        r'HKCU\Software\Classes\*\shell\MaterialShare',
      ]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Registers or removes per-user Windows Explorer context menu for files & folders (no admin required).
  static Future<bool> setWindowsContextMenu(bool enabled) async {
    if (!Platform.isWindows || !_windowInitialized) return false;
    final exe = Platform.resolvedExecutable;
    const roots = [
      r'HKCU\Software\Classes\*\shell\MaterialShare',
      r'HKCU\Software\Classes\Directory\shell\MaterialShare',
    ];
    try {
      for (final root in roots) {
        if (enabled) {
          await Process.run('reg', [
            'add',
            root,
            '/ve',
            '/d',
            AppStrings.forMode(_localeMode).isRu
                ? 'Отправить через Material Share'
                : 'Send with Material Share',
            '/f',
          ]);
          await Process.run('reg', [
            'add',
            root,
            '/v',
            'Icon',
            '/t',
            'REG_SZ',
            '/d',
            '"$exe",0',
            '/f',
          ]);
          await Process.run('reg', [
            'add',
            '$root\\command',
            '/ve',
            '/d',
            '"$exe" "%1"',
            '/f',
          ]);
        } else {
          await Process.run('reg', ['delete', root, '/f']);
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> notify({
    required String title,
    required String body,
    VoidCallback? onClick,
    String? actionLabel,
    VoidCallback? onAction,
  }) async {
    if (!_isDesktop || !_windowInitialized) return;
    final id = _nextNotificationId++;
    if (onClick != null) {
      if (_notificationCallbacks.length > 32) {
        _notificationCallbacks.remove(_notificationCallbacks.keys.first);
      }
      _notificationCallbacks[id] = onClick;
    }
    if (onAction != null) {
      if (_notificationActionCallbacks.length > 32) {
        _notificationActionCallbacks
            .remove(_notificationActionCallbacks.keys.first);
      }
      _notificationActionCallbacks[id] = onAction;
    }

    if (Platform.isMacOS) {
      await _notifyMacosNative(
        id: id,
        title: title,
        body: body,
        actionLabel: actionLabel,
      );
      return;
    }

    if (!_notificationsInitialized) return;
    try {
      const details = NotificationDetails(
        linux: LinuxNotificationDetails(),
        windows: WindowsNotificationDetails(),
      );
      await _notifications.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (e) {
      debugPrint('DesktopShell.notify failed: $e');
    }
  }

  static Future<void> _notifyMacosNative({
    required int id,
    required String title,
    required String body,
    String? actionLabel,
  }) async {
    try {
      final ok = await _macosNotifChannel.invokeMethod<bool>('show', {
        'id': id,
        'title': title,
        'body': body,
        'actionLabel': ?actionLabel,
      });
      if (ok != true) {
        debugPrint('DesktopShell._notifyMacosNative returned $ok');
      }
    } catch (e) {
      debugPrint('DesktopShell._notifyMacosNative failed: $e');
    }
  }

  /// Detects the active Linux desktop environment (`KDE`, `GNOME`, `Hyprland`, or `Unsupported`).
  static LinuxDesktopEnvironment detectLinuxDesktopEnvironment([
    Map<String, String>? env,
  ]) {
    final map = env ?? Platform.environment;
    final xdg = (map['XDG_CURRENT_DESKTOP'] ?? '').toLowerCase();
    final session = (map['DESKTOP_SESSION'] ?? '').toLowerCase();
    final combined = '$xdg $session';
    if (combined.contains('kde') ||
        combined.contains('plasma') ||
        map.containsKey('KDE_FULL_SESSION')) {
      return LinuxDesktopEnvironment.kde;
    }
    if (combined.contains('gnome') ||
        combined.contains('ubuntu') ||
        combined.contains('pantheon') ||
        combined.contains('cinnamon')) {
      return LinuxDesktopEnvironment.gnome;
    }
    if (combined.contains('hyprland') ||
        map.containsKey('HYPRLAND_INSTANCE_SIGNATURE')) {
      return LinuxDesktopEnvironment.hyprland;
    }
    return LinuxDesktopEnvironment.unsupported;
  }

  /// Ordered candidate commands to open OS settings for a given Linux DE and section.
  static List<List<String>> linuxSettingsCommands(
    LinuxDesktopEnvironment de,
    String section,
  ) {
    return switch (de) {
      LinuxDesktopEnvironment.kde => switch (section) {
          'network' => const [
              ['systemsettings', 'kcm_networkmanagement'],
              ['kcmshell6', 'kcm_networkmanagement'],
              ['kcmshell5', 'kcm_networkmanagement'],
              ['nm-connection-editor'],
            ],
          'bluetooth' => const [
              ['systemsettings', 'kcm_bluetooth'],
              ['kcmshell6', 'kcm_bluetooth'],
              ['kcmshell5', 'kcm_bluetooth'],
              ['blueman-manager'],
            ],
          'notifications' => const [
              ['systemsettings', 'kcm_notifications'],
              ['kcmshell6', 'kcm_notifications'],
              ['kcmshell5', 'kcm_notifications'],
            ],
          'firewall' => const [
              ['systemsettings', 'kcm_firewall'],
              ['kcmshell6', 'kcm_firewall'],
              ['kcmshell5', 'kcm_firewall'],
              ['gufw'],
            ],
          _ => const [
              ['systemsettings'],
              ['systemsettings5'],
            ],
        },
      LinuxDesktopEnvironment.gnome => switch (section) {
          'network' => const [
              ['gnome-control-center', 'wifi'],
              ['gnome-control-center', 'network'],
              ['nm-connection-editor'],
            ],
          'bluetooth' => const [
              ['gnome-control-center', 'bluetooth'],
              ['blueman-manager'],
            ],
          'notifications' => const [
              ['gnome-control-center', 'notifications'],
            ],
          'firewall' => const [
              ['gufw'],
              ['gnome-control-center', 'network'],
            ],
          _ => const [
              ['gnome-control-center'],
            ],
        },
      LinuxDesktopEnvironment.hyprland => switch (section) {
          'network' => const [
              ['nm-connection-editor'],
              ['iwgtk'],
              ['nmgui'],
              ['systemsettings', 'kcm_networkmanagement'],
              ['gnome-control-center', 'network'],
            ],
          'bluetooth' => const [
              ['blueman-manager'],
              ['overskride'],
              ['blueberry'],
              ['systemsettings', 'kcm_bluetooth'],
              ['gnome-control-center', 'bluetooth'],
            ],
          'notifications' => const [
              ['swaync-client', '-t', '-sw'],
              ['systemsettings', 'kcm_notifications'],
              ['gnome-control-center', 'notifications'],
            ],
          'firewall' => const [
              ['gufw'],
            ],
          _ => const [
              ['nwg-look'],
              ['nm-connection-editor'],
            ],
        },
      LinuxDesktopEnvironment.unsupported => switch (section) {
          'network' => const [
              ['nm-connection-editor'],
              ['iwgtk'],
              ['systemsettings', 'kcm_networkmanagement'],
              ['gnome-control-center', 'network'],
            ],
          'bluetooth' => const [
              ['blueman-manager'],
              ['overskride'],
              ['systemsettings', 'kcm_bluetooth'],
              ['gnome-control-center', 'bluetooth'],
            ],
          'notifications' => const [
              ['systemsettings', 'kcm_notifications'],
              ['gnome-control-center', 'notifications'],
            ],
          'firewall' => const [
              ['gufw'],
            ],
          _ => const [
              ['systemsettings'],
              ['gnome-control-center'],
            ],
        },
    };
  }

  static Future<bool> _commandExists(String binary) async {
    try {
      final res = await Process.run('which', [binary]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _tryStartFirstAvailable(
    List<List<String>> candidates,
  ) async {
    for (final cmd in candidates) {
      if (cmd.isEmpty) continue;
      if (!await _commandExists(cmd.first)) continue;
      try {
        await Process.start(
          cmd.first,
          cmd.sublist(1),
          mode: ProcessStartMode.detached,
        );
        return true;
      } catch (_) {}
    }
    return false;
  }

  static Future<bool> openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) return true;
    } catch (_) {}
    if (Platform.isWindows) {
      try {
        await Process.start('rundll32', ['url.dll,FileProtocolHandler', url]);
        return true;
      } catch (_) {}
    } else if (Platform.isMacOS) {
      try {
        await Process.start('open', [url]);
        return true;
      } catch (_) {}
    } else if (Platform.isLinux) {
      final de = detectLinuxDesktopEnvironment();
      final candidates = <List<String>>[
        ['xdg-open', url],
        if (de == LinuxDesktopEnvironment.kde) ['kioclient', 'exec', url],
        if (de == LinuxDesktopEnvironment.kde) ['kioclient5', 'exec', url],
        if (de == LinuxDesktopEnvironment.gnome) ['gio', 'open', url],
      ];
      return _tryStartFirstAvailable(candidates);
    }
    return false;
  }

  static Future<bool> openPathInFileManager(String path) async {
    if (path.isEmpty) return false;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [path]);
        return true;
      } else if (Platform.isMacOS) {
        await Process.start('open', [path]);
        return true;
      } else if (Platform.isLinux) {
        final de = detectLinuxDesktopEnvironment();
        final candidates = <List<String>>[
          ['xdg-open', path],
          if (de == LinuxDesktopEnvironment.kde) ['dolphin', path],
          if (de == LinuxDesktopEnvironment.kde) ['kioclient', 'exec', path],
          if (de == LinuxDesktopEnvironment.gnome) ['nautilus', path],
          if (de == LinuxDesktopEnvironment.gnome) ['gio', 'open', path],
          ['thunar', path],
          ['pcmanfm', path],
        ];
        return await _tryStartFirstAvailable(candidates);
      }
    } catch (_) {}
    return false;
  }

  static Future<bool> openSystemSettings(String section) async {
    try {
      if (Platform.isWindows) {
        final uri = switch (section) {
          'bluetooth' => 'ms-settings:bluetooth',
          'network' => 'ms-settings:network-status',
          'notifications' => 'ms-settings:notifications',
          'firewall' => 'ms-settings:windowsdefender',
          _ => 'ms-settings:',
        };
        return await launchUrl(Uri.parse(uri));
      } else if (Platform.isMacOS) {
        final target = switch (section) {
          'bluetooth' =>
            'x-apple.systempreferences:com.apple.BluetoothSettings',
          'network' => 'x-apple.systempreferences:com.apple.Network-Settings',
          'notifications' =>
            'x-apple.systempreferences:com.apple.Notifications-Settings',
          _ => 'x-apple.systempreferences:',
        };
        return await launchUrl(Uri.parse(target));
      } else if (Platform.isLinux) {
        final de = detectLinuxDesktopEnvironment();
        return await _tryStartFirstAvailable(
          linuxSettingsCommands(de, section),
        );
      }
    } catch (_) {}
    return false;
  }

  /// Copies an image file to the OS clipboard so it can be pasted directly into
  /// messengers or browsers with Ctrl+V / Cmd+V.
  static Future<bool> copyImageToClipboard(String imagePath) async {
    if (!_isDesktop || imagePath.isEmpty) return false;
    if (!File(imagePath).existsSync()) return false;

    if (Platform.isWindows) {
      try {
        final escaped = imagePath.replaceAll("'", "''");
        final script =
            "Add-Type -AssemblyName System.Windows.Forms; "
            "Add-Type -AssemblyName System.Drawing; "
            "\$img = [System.Drawing.Image]::FromFile('$escaped'); "
            "try { [System.Windows.Forms.Clipboard]::SetImage(\$img) } finally { \$img.Dispose() }";
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-Sta', '-NonInteractive', '-Command', script],
        );
        return res.exitCode == 0;
      } catch (_) {
        return false;
      }
    }

    if (Platform.isMacOS) {
      try {
        final escaped =
            imagePath.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
        final script =
            'ObjC.import("AppKit"); '
            'var img = \$.NSImage.alloc.initWithContentsOfFile("$escaped"); '
            'if (img && !img.isNil()) { '
            'var pb = \$.NSPasteboard.generalPasteboard; '
            'pb.clearContents; '
            'pb.writeObjects(\$([img])); '
            '}';
        final res = await Process.run(
          'osascript',
          ['-l', 'JavaScript', '-e', script],
        );
        return res.exitCode == 0;
      } catch (_) {
        return false;
      }
    }

    if (Platform.isLinux) {
      final ext = p.extension(imagePath).toLowerCase();
      final mime = switch (ext) {
        '.png' => 'image/png',
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.webp' => 'image/webp',
        '.gif' => 'image/gif',
        '.bmp' => 'image/bmp',
        _ => 'image/png',
      };
      try {
        if (await _commandExists('wl-copy')) {
          final proc = await Process.start('wl-copy', ['--type', mime]);
          await File(imagePath).openRead().pipe(proc.stdin);
          return await proc.exitCode == 0;
        }
        if (await _commandExists('xclip')) {
          final res = await Process.run(
            'xclip',
            ['-selection', 'clipboard', '-t', mime, '-i', imagePath],
          );
          return res.exitCode == 0;
        }
      } catch (_) {}
    }

    return false;
  }
}
