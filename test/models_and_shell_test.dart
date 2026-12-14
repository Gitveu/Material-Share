import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/app_strings.dart';
import 'package:nearby_share/core/desktop_shell.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/update_service.dart';

void main() {
  group('AppSettings serialization', () {
    test('roundtrips all fields including localeMode', () {
      final original = AppSettings.defaults().copyWith(
        deviceName: 'Workstation',
        visibility: VisibilityMode.yourDevices,
        fallbackVisibility: VisibilityMode.noOne,
        customSavePath: '/tmp/share',
        autoAcceptSelfShare: false,
        launchOnStartup: true,
        minimizeToTray: false,
        themeMode: 'dark',
        useDynamicColor: true,
        seedColorArgb: 0xFF3E8E6E,
        localeMode: 'en',
        autoCopyReceivedText: false,
        autoOpenReceivedUrls: true,
      );

      final parsed = AppSettings.fromJson(original.toJson());
      expect(parsed.deviceName, 'Workstation');
      expect(parsed.visibility, VisibilityMode.yourDevices);
      expect(parsed.fallbackVisibility, VisibilityMode.noOne);
      expect(parsed.customSavePath, '/tmp/share');
      expect(parsed.autoAcceptSelfShare, isFalse);
      expect(parsed.launchOnStartup, isTrue);
      expect(parsed.minimizeToTray, isFalse);
      expect(parsed.themeMode, 'dark');
      expect(parsed.useDynamicColor, isTrue);
      expect(parsed.seedColorArgb, 0xFF3E8E6E);
      expect(parsed.localeMode, 'en');
      expect(parsed.autoCopyReceivedText, isFalse);
      expect(parsed.autoOpenReceivedUrls, isTrue);
    });

    test('defaults localeMode to system when missing in legacy JSON', () {
      final legacy = AppSettings.fromJson({
        'device_name': 'Old PC',
        'visibility': 'everyone',
      });
      expect(legacy.deviceName, 'Old PC');
      expect(legacy.localeMode, 'system');
      expect(legacy.themeMode, 'system');
      expect(legacy.minimizeToTray, isTrue);
      expect(legacy.autoCopyReceivedText, isTrue);
      expect(legacy.autoOpenReceivedUrls, isFalse);
      expect(legacy.fastInitiationNotification, isFalse);
    });
  });

  group('Model parsing & formatting', () {
    test('AttachmentItem parses file, text, and wifi_credentials payloads', () {
      final file = AttachmentItem.fromJson({
        'kind': 'file',
        'id': 1,
        'file_name': 'report.pdf',
        'size': 2048,
      });
      expect(file.kind, 'file');
      expect(file.displayName, 'report.pdf');
      expect(file.size, 2048);

      final text = AttachmentItem.fromJson({
        'kind': 'text',
        'id': 2,
        'title': 'Repo',
        'text_body': 'https://github.com/Gitveu/Material-Share',
        'text_type': 'url',
      });
      expect(text.textType, TextType.url);
      expect(text.textBody, contains('Material-Share'));

      final wifi = AttachmentItem.fromJson({
        'kind': 'wifi_credentials',
        'id': 3,
        'ssid': 'CafeWiFi',
        'password': 'pass',
        'security_type': 'sae',
        'hidden_ssid': true,
      });
      expect(wifi.ssid, 'CafeWiFi');
      expect(wifi.securityType, WifiSecurityType.sae);
      expect(wifi.hiddenSsid, isTrue);
    });

    test('formatBytes formats B, KB, MB, and GB in EN and RU', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatBytes(2 * 1024 * 1024 * 1024), '2.00 GB');

      final ru = AppStrings.forMode('ru');
      expect(ru.formatBytes(512), '512 Б');
      expect(ru.formatBytes(1024), '1.0 КБ');
      expect(ru.formatBytes(5 * 1024 * 1024), '5.0 МБ');
    });

    test('UpdateService targets Material-Share repo and compares v1.0 tags', () {
      expect(UpdateService.owner, 'Gitveu');
      expect(UpdateService.repo, 'Material-Share');
      expect(UpdateService.isNewerRelease('v1.0', '1.0.0'), isFalse);
      expect(UpdateService.isNewerRelease('v1.0.1', '1.0.0'), isTrue);
      expect(UpdateService.isNewerRelease('v1.1', '1.0.0'), isTrue);
      expect(UpdateService.isNewerRelease('v0.9', '1.0.0'), isFalse);
    });
  });

  group('DesktopShell.parseLaunchArgs', () {
    test('detects -m, /minimized, and real file paths while ignoring invalid ones', () {
      final tmp = Directory.systemTemp.createTempSync('ms_args_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final existingFile = File('${tmp.path}/sample.txt')..writeAsStringSync('hi');

      final res1 = DesktopShell.parseLaunchArgs([
        '-m',
        existingFile.path,
        '--unknown',
        '${tmp.path}/does_not_exist.bin',
      ]);
      expect(res1.minimized, isTrue);
      expect(res1.paths, [existingFile.path]);

      final res2 = DesktopShell.parseLaunchArgs(['/minimized']);
      expect(res2.minimized, isTrue);
      expect(res2.paths, isEmpty);
    });
  });

  group('Linux DE detection & settings commands', () {
    test('detects KDE, GNOME, Hyprland, and Unsupported accurately', () {
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'XDG_CURRENT_DESKTOP': 'KDE'}),
        LinuxDesktopEnvironment.kde,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'KDE_FULL_SESSION': 'true'}),
        LinuxDesktopEnvironment.kde,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME'}),
        LinuxDesktopEnvironment.gnome,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'XDG_CURRENT_DESKTOP': 'Hyprland'}),
        LinuxDesktopEnvironment.hyprland,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'HYPRLAND_INSTANCE_SIGNATURE': 'abc'}),
        LinuxDesktopEnvironment.hyprland,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({'XDG_CURRENT_DESKTOP': 'XFCE'}),
        LinuxDesktopEnvironment.unsupported,
      );
      expect(
        DesktopShell.detectLinuxDesktopEnvironment({}),
        LinuxDesktopEnvironment.unsupported,
      );
    });

    test('returns DE-appropriate network settings commands', () {
      final kdeNet = DesktopShell.linuxSettingsCommands(
        LinuxDesktopEnvironment.kde,
        'network',
      );
      expect(kdeNet.first, ['systemsettings', 'kcm_networkmanagement']);

      final gnomeNet = DesktopShell.linuxSettingsCommands(
        LinuxDesktopEnvironment.gnome,
        'network',
      );
      expect(gnomeNet.first, ['gnome-control-center', 'wifi']);

      final hyprNet = DesktopShell.linuxSettingsCommands(
        LinuxDesktopEnvironment.hyprland,
        'network',
      );
      expect(hyprNet.first, ['nm-connection-editor']);
    });

    test('buildWifiQrPayload escapes special characters properly', () {
      expect(
        DesktopShell.buildWifiQrPayload('MaterialShare-AB12', 'P@ss;word:1'),
        r'WIFI:T:WPA;S:MaterialShare-AB12;P:P@ss\;word\:1;;',
      );
    });
  });
}
