import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/core/release_signature.dart';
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
        'name': 'MaterialShare-macOS-arm64.dmg',
        'browser_download_url': 'https://example.com/app-arm64.dmg',
        'size': 18000000,
      },
      {
        'name': 'MaterialShare-macOS-x86_64.dmg',
        'browser_download_url': 'https://example.com/app-x86_64.dmg',
        'size': 18500000,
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

    test('selects arm64/x86_64 DMG on macOS and tar.gz on Linux', () {
      final macArm = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: true,
        isLinux: false,
        macArm64: true,
      );
      expect(macArm.name, 'MaterialShare-macOS-arm64.dmg');

      final macIntel = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: true,
        isLinux: false,
        macArm64: false,
      );
      expect(macIntel.name, 'MaterialShare-macOS-x86_64.dmg');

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
      releaseNotes:
          '## Изменения\n- Улучшена скорость передачи\n\n**Full Changelog**: https://github.com/Gitveu/Material-Share/compare/v1.2...v1.3',
      assetSize: 13 * 1024 * 1024,
      assetName: 'MaterialShare-Setup-Windows-x64.exe',
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const [Locale('en'), Locale('ru')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: UpdateDialog(info: info, controller: controller),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Доступно обновление'), findsOneWidget);
    expect(find.textContaining('v1.0.2757 → v1.0.2758'), findsOneWidget);
    expect(find.textContaining('Улучшена скорость передачи'), findsOneWidget);
    expect(find.textContaining('Full Changelog'), findsOneWidget);
    expect(find.textContaining('**Full Changelog**'), findsNothing);
    expect(find.text('Пропустить версию'), findsOneWidget);
    expect(find.text('Позже'), findsOneWidget);
    expect(find.text('Обновить'), findsOneWidget);

    controller.dispose();
  });

  group('ReleaseSignature Ed25519 & SHA-256 verification', () {
    test('verifies valid Ed25519 signature and rejects tampered sums or keys', () async {
      final originalKeys = ReleaseSignature.publicKeys;
      addTearDown(() => ReleaseSignature.publicKeys = originalKeys);

      final algo = Ed25519();
      final keyPair = await algo.newKeyPair();
      final pub = await keyPair.extractPublicKey();
      ReleaseSignature.publicKeys = [base64.encode(pub.bytes)];

      final sumsBytes = utf8.encode(
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  MaterialShare-Setup-Windows-x64.exe\n',
      );
      final sig = await algo.sign(sumsBytes, keyPair: keyPair);
      final sigB64 = base64.encode(sig.bytes);

      expect(await ReleaseSignature.verify(sumsBytes, sigB64), isTrue);

      // Tampered byte must fail
      final tampered = List<int>.from(sumsBytes)..[0] ^= 0x01;
      expect(await ReleaseSignature.verify(tampered, sigB64), isFalse);

      // Untrusted key must fail
      final otherPair = await algo.newKeyPair();
      final otherSig = await algo.sign(sumsBytes, keyPair: otherPair);
      expect(
        await ReleaseSignature.verify(sumsBytes, base64.encode(otherSig.bytes)),
        isFalse,
      );
    });

    test('parses SHA256SUMS and verifies real file digest', () async {
      final tmp = await Directory.systemTemp.createTemp('ms_sig_test_');
      addTearDown(() => tmp.delete(recursive: true));
      final f = File('${tmp.path}/MaterialShare-Setup-Windows-x64.exe');
      await f.writeAsString('material-share-release-bytes');
      final digest = crypto.sha256.convert(utf8.encode('material-share-release-bytes')).toString();

      final sums = '$digest  MaterialShare-Setup-Windows-x64.exe\n';
      final parsed = ReleaseSignature.parseExpectedSha256(
        sums,
        'MaterialShare-Setup-Windows-x64.exe',
      );
      expect(parsed, digest);
      expect(await ReleaseSignature.verifyFileSha256(f, parsed!), isTrue);
      expect(
        await ReleaseSignature.verifyFileSha256(f, '0' * 64),
        isFalse,
      );
    });
  });
}
