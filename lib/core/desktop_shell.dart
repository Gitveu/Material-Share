import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

/// Cross-platform desktop helpers (Windows, Linux, macOS) replacing
/// the Windows-only `LaunchSettingsPlugin`, `NotificationsPlugin`,
/// `AppManagementPlugin`, and shell open actions from `nearby_share.exe`.
abstract final class DesktopShell {
  static bool _initialized = false;

  static Future<void> initializeWindow() async {
    if (_initialized || kIsWeb) return;
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    _initialized = true;
    try {
      await windowManager.ensureInitialized();
      const options = WindowOptions(
        size: Size(1080, 740),
        minimumSize: Size(760, 560),
        center: true,
        title: 'Quick Share',
      );
      await windowManager.waitUntilReadyToShow(options, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    } catch (_) {
      // Ignore in headless / test environments
    }

    try {
      await localNotifier.setup(
        appName: 'Quick Share',
        shortcutPolicy: ShortcutPolicy.requireCreate,
      );
    } catch (_) {}
  }

  static Future<void> notify({
    required String title,
    required String body,
  }) async {
    try {
      final n = LocalNotification(title: title, body: body);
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
