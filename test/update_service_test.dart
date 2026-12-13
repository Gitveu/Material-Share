import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/core/update_service.dart';
import 'package:nearby_share/ui/widgets/update_dialog.dart';

void main() {
  group('UpdateService version comparison', () {
    test('compares semver & 4-part tags accurately', () {
      expect(UpdateService.isNewerRelease('v1.0.2758', '1.0.2757'), isTrue);
      expect(UpdateService.isNewerRelease('1.1.0', '1.0.2757'), isTrue);
      expect(UpdateService.isNewerRelease('v1.0.2757.1', '1.0.2757'), isTrue);
      expect(UpdateService.isNewerRelease('v1.0.2757', '1.0.2757'), isFalse);
      expect(UpdateService.isNewerRelease('1.0.2756', '1.0.2757'), isFalse);
      expect(UpdateService.isNewerRelease('1.0.2758', '1.0.2758-beta.1'), isTrue);
      expect(UpdateService.isNewerRelease('1.0.2758-beta.1', '1.0.2758'), isFalse);
    });
  });

  group('UpdateService asset selection', () {
    final assets = <Map<String, dynamic>>[
      {
        'name': 'MaterialShare-Setup-Windows-x64.exe',
        'browser_download_url': 'https://example.com/setup.exe',
        'size': 13000000,
      },
      {
        'name': 'MaterialShare-Portable-Windows-x64.zip',
        'browser_download_url': 'https://example.com/portable.zip',
        'size': 15000000,
      },
      {
        'name': 'MaterialShare-macOS.dmg',
        'browser_download_url': 'https://example.com/app.dmg',
        'size': 18000000,
      },
      {
        'name': 'MaterialShare-Linux-x64.tar.gz',
        'browser_download_url': 'https://example.com/linux.tar.gz',
        'size': 14000000,
      },
    ];

    test('selects Inno Setup for installed Windows and ZIP for portable', () {
      final installed = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: true,
        isMacOS: false,
        isLinux: false,
        windowsInstalled: true,
      );
      expect(installed.name, 'MaterialShare-Setup-Windows-x64.exe');
      expect(installed.openInBrowser, isFalse);

      final portable = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: true,
        isMacOS: false,
        isLinux: false,
        windowsInstalled: false,
      );
      expect(portable.name, 'MaterialShare-Portable-Windows-x64.zip');
      expect(portable.openInBrowser, isFalse);
    });

    test('selects DMG on macOS and tar.gz on Linux', () {
      final mac = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: true,
        isLinux: false,
      );
      expect(mac.name, 'MaterialShare-macOS.dmg');

      final linux = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: false,
        isLinux: true,
      );
      expect(linux.name, 'MaterialShare-Linux-x64.tar.gz');
    });
  });

  test('sanitizeReleaseNotes strips HTML badges while preserving code spans', () {
    const raw = '''
<div align="center"><img src="banner.png"/></div>
<!-- comment -->
## What's Changed
- Added `UpdateService` &amp; Inno Setup
- Fixed &lt;tag&gt; rendering
''';
    final cleaned = sanitizeReleaseNotes(raw);
    expect(cleaned, isNot(contains('<div')));
    expect(cleaned, isNot(contains('<!--')));
    expect(cleaned, contains('`UpdateService`'));
    expect(cleaned, contains('& Inno Setup'));
    expect(cleaned, contains('<tag>'));
  });

  testWidgets('UpdateDialog displays version transition, notes, and actions', (
    tester,
  ) async {
    final controller = NearbyController(backend: MockNearbyCoreBackend());
    await controller.start();

    const info = UpdateInfo(
      currentVersion: '1.0.2757',
      latestVersion: 'v1.0.2758',
      downloadUrl: 'https://example.com/MaterialShare-Setup-Windows-x64.exe',
      releaseNotes: '## Изменения\n- Улучшена скорость передачи',
      assetSize: 13 * 1024 * 1024,
      assetName: 'MaterialShare-Setup-Windows-x64.exe',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateDialog(info: info, controller: controller),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Доступно обновление'), findsOneWidget);
    expect(find.textContaining('v1.0.2757 → v1.0.2758'), findsOneWidget);
    expect(find.textContaining('Улучшена скорость передачи'), findsOneWidget);
    expect(find.text('Пропустить'), findsOneWidget);
    expect(find.text('Позже'), findsOneWidget);
    expect(find.text('Обновить'), findsOneWidget);

    controller.dispose();
  });
}
