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

  static Window? _window;
  static tray.TrayIcon? _trayIcon;
  static tray.Menu? _trayMenu;

  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  static bool _notificationsInitialized = false;
  static int _nextNotificationId = 1;
  static final Map<int, VoidCallback> _notificationCallbacks = {};
  static int _lastTaskbarPercent = -2;
  static DateTime _lastTaskbarUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _windowInitialized = false;
  static bool _trayInitialized = false;
  static bool _minimizeToTray = true;
  static bool _quitting = false;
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
    try {
      final window = WindowManager.instance.getCurrent();
      if (window != null) {
        _window = window;
        window.title = 'Material Share';
        window.setSize(const Size(1020, 700).toNative(), false);
        window.minimumSize = const Size(720, 520).toNative();
        window.center();
        window.addListener((event) {
          if (event is WindowCloseRequestedEvent &&
              !_quitting &&
              _minimizeToTray) {
            event.request.cancel();
            window.hide();
            _onWindowVisibilityChanged?.call(false);
            Timer(const Duration(milliseconds: 250), () {
              unawaited(trimMemory());
            });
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
      const initSettings = InitializationSettings(
        macOS: DarwinInitializationSettings(
          requestAlertPermission: true,
          requestSoundPermission: true,
          requestBadgePermission: false,
        ),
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
    if (Platform.isWindows) return true;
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

  /// Installs or removes file manager right-click integration (Windows Explorer, KDE Dolphin, GNOME Nautilus).
  static Future<bool> setFileManagerContextMenu(bool enabled) async {
    if (Platform.isWindows) return setWindowsContextMenu(enabled);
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
  }) async {
    if (!_isDesktop || !_windowInitialized || !_notificationsInitialized) return;
    try {
      final id = _nextNotificationId++;
      if (onClick != null) {
        if (_notificationCallbacks.length > 32) {
          _notificationCallbacks.remove(_notificationCallbacks.keys.first);
        }
        _notificationCallbacks[id] = onClick;
      }
      const details = NotificationDetails(
        macOS: DarwinNotificationDetails(),
        linux: LinuxNotificationDetails(),
        windows: WindowsNotificationDetails(),
      );
      await _notifications.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (_) {}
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
}
