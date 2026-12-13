import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import 'models.dart';

/// Cross-platform desktop shell (Windows, Linux, macOS):
/// - Window lifecycle & minimize-to-tray (`window_manager` + `tray_manager`)
/// - OS autostart (`HKCU\Run`, XDG autostart `.desktop`, macOS `LaunchAgents`)
/// - Windows Explorer context menu (`HKCU\Software\Classes\*\shell\QuickShare`)
/// - Single-instance loopback IPC forwarding CLI file arguments to running app
/// - Interactive native notifications (`local_notifier`)
class DesktopShell with WindowListener, TrayListener {
  DesktopShell._();

  static final DesktopShell instance = DesktopShell._();

  static const _windowsChannel = MethodChannel(
    'dev.materialshare/windows_shell',
  );

  static bool _windowInitialized = false;
  static bool _trayInitialized = false;
  static bool _minimizeToTray = true;
  static bool _quitting = false;
  static VisibilityMode _currentVisibility = VisibilityMode.everyone;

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
    try {
      await windowManager.ensureInitialized();
      windowManager.addListener(instance);
      const options = WindowOptions(
        size: Size(1020, 700),
        minimumSize: Size(720, 520),
        center: true,
        title: 'Material Share',
      );
      await windowManager.waitUntilReadyToShow(options, () async {
        if (startMinimized) {
          await windowManager.hide();
        } else {
          await windowManager.show();
          await windowManager.focus();
        }
      });
    } catch (_) {
      // Ignore in headless / widget test environments
    }

    try {
      await localNotifier.setup(
        appName: 'Material Share',
        shortcutPolicy: ShortcutPolicy.requireCreate,
      );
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
    await setMinimizeToTray(minimizeToTray);

    try {
      if (!_trayInitialized) {
        _trayInitialized = true;
        trayManager.addListener(instance);
        final iconPath = _resolveTrayIconPath();
        await trayManager.setIcon(iconPath);
      }
      await updateTrayMenu(visibility);
    } catch (_) {
      // Ignore when desktop environment has no tray support
    }
  }

  static String _resolveTrayIconPath() {
    if (Platform.isWindows) {
      final abs = p.join(
        p.dirname(Platform.resolvedExecutable),
        'data',
        'flutter_assets',
        'assets',
        'icons',
        'app_icon.ico',
      );
      if (File(abs).existsSync()) return abs;
      return 'assets/icons/app_icon.ico';
    }
    return 'assets/icons/app_icon.png';
  }

  static Future<void> updateTrayMenu(VisibilityMode visibility) async {
    _currentVisibility = visibility;
    if (!_isDesktop || !_trayInitialized) return;
    try {
      await trayManager.setToolTip('Material Share · ${visibility.label}');
      // On Windows we render our own themed auto-dismiss native menu via Win32
      // (`_popupNativeWindowsTrayMenu`), so only Linux/macOS need tray_manager's menu.
      if (!Platform.isWindows) {
        final menu = Menu(
          items: [
            MenuItem(key: 'show', label: 'Открыть Material Share'),
            MenuItem.separator(),
            MenuItem.checkbox(
              key: 'vis_everyone',
              label: 'Все рядом',
              checked: visibility == VisibilityMode.everyone,
            ),
            MenuItem.checkbox(
              key: 'vis_contacts',
              label: 'Все контакты',
              checked: visibility == VisibilityMode.allContacts,
            ),
            MenuItem.checkbox(
              key: 'vis_your_devices',
              label: 'Ваши устройства',
              checked: visibility == VisibilityMode.yourDevices,
            ),
            MenuItem.checkbox(
              key: 'vis_no_one',
              label: 'Скрыто',
              checked: visibility == VisibilityMode.noOne,
            ),
            MenuItem.separator(),
            MenuItem(key: 'vis_temp_10', label: 'Всем на 10 минут'),
            MenuItem.separator(),
            MenuItem(key: 'quit', label: 'Выход'),
          ],
        );
        await trayManager.setContextMenu(menu);
      }
    } catch (_) {}
  }

  static Future<void> _popupNativeWindowsTrayMenu() async {
    final v = _currentVisibility;
    final items = <Map<String, Object>>[
      {'type': 'normal', 'key': 'show', 'label': 'Открыть Material Share'},
      {'type': 'separator'},
      {
        'type': 'checkbox',
        'key': 'vis_everyone',
        'label': 'Все рядом',
        'checked': v == VisibilityMode.everyone,
      },
      {
        'type': 'checkbox',
        'key': 'vis_contacts',
        'label': 'Все контакты',
        'checked': v == VisibilityMode.allContacts,
      },
      {
        'type': 'checkbox',
        'key': 'vis_your_devices',
        'label': 'Ваши устройства',
        'checked': v == VisibilityMode.yourDevices,
      },
      {
        'type': 'checkbox',
        'key': 'vis_no_one',
        'label': 'Скрыто',
        'checked': v == VisibilityMode.noOne,
      },
      {'type': 'separator'},
      {'type': 'normal', 'key': 'vis_temp_10', 'label': 'Всем на 10 минут'},
      {'type': 'separator'},
      {'type': 'normal', 'key': 'quit', 'label': 'Выход'},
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
      await trayManager.popUpContextMenu();
    }
  }

  static Future<void> setMinimizeToTray(bool enabled) async {
    _minimizeToTray = enabled;
    if (!_isDesktop || !_windowInitialized) return;
    try {
      await windowManager.setPreventClose(enabled);
    } catch (_) {}
  }

  static Future<void> showAndFocus() async {
    if (!_isDesktop || !_windowInitialized) return;
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
      _onWindowVisibilityChanged?.call(true);
    } catch (_) {}
  }

  static Future<void> quitApp() async {
    _quitting = true;
    try {
      await _ipcServer?.close();
      _ipcServer = null;
      if (_ipcLockFile != null && await _ipcLockFile!.exists()) {
        await _ipcLockFile!.delete();
      }
    } catch (_) {}
    try {
      await trayManager.destroy();
    } catch (_) {}
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {
      exit(0);
    }
  }

  @override
  void onWindowClose() async {
    if (_quitting || !_minimizeToTray) {
      await quitApp();
      return;
    }
    try {
      await windowManager.hide();
      _onWindowVisibilityChanged?.call(false);
      Timer(const Duration(milliseconds: 250), () {
        unawaited(trimMemory());
      });
    } catch (_) {}
  }

  @override
  void onTrayIconMouseDown() {
    _onShow?.call();
  }

  @override
  void onTrayIconRightMouseDown() {
    if (Platform.isWindows) {
      unawaited(_popupNativeWindowsTrayMenu());
    } else {
      trayManager.popUpContextMenu();
    }
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    final key = menuItem.key;
    if (key != null) {
      _handleTrayAction(key);
    }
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
            'Отправить через Material Share',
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
  }) async {
    if (!_isDesktop || !_windowInitialized) return;
    try {
      final n = LocalNotification(title: title, body: body);
      if (onClick != null) {
        n.onClick = onClick;
      }
      await n.show();
    } catch (_) {}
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
      try {
        await Process.start('xdg-open', [url]);
        return true;
      } catch (_) {}
    }
    return false;
  }

  static Future<void> openPathInFileManager(String path) async {
    if (path.isEmpty) return;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [path]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [path]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [path]);
      }
    } catch (_) {}
  }

  static Future<void> openSystemSettings(String section) async {
    try {
      if (Platform.isWindows) {
        final uri = switch (section) {
          'bluetooth' => 'ms-settings:bluetooth',
          'network' => 'ms-settings:network-status',
          'notifications' => 'ms-settings:notifications',
          'firewall' => 'ms-settings:windowsdefender',
          _ => 'ms-settings:',
        };
        await launchUrl(Uri.parse(uri));
      } else if (Platform.isMacOS) {
        final target = switch (section) {
          'bluetooth' =>
            'x-apple.systempreferences:com.apple.BluetoothSettings',
          'network' => 'x-apple.systempreferences:com.apple.Network-Settings',
          'notifications' =>
            'x-apple.systempreferences:com.apple.Notifications-Settings',
          _ => 'x-apple.systempreferences:',
        };
        await launchUrl(Uri.parse(target));
      } else if (Platform.isLinux) {
        await Process.start('gnome-control-center', [section]);
      }
    } catch (_) {}
  }
}
