import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/macos_dmg_updater.dart';
import 'package:path/path.dart' as p;

Directory _createFakeAppBundle(
  Directory parent, {
  String name = 'Material Share.app',
  String version = '1.3.0',
  bool executableScript = false,
}) {
  final app = Directory(p.join(parent.path, name));
  final macosDir = Directory(p.join(app.path, 'Contents', 'MacOS'))
    ..createSync(recursive: true);
  final exeFile = File(p.join(macosDir.path, 'Material Share'))
    ..writeAsStringSync(
      executableScript ? '#!/bin/sh\n# bin-$version\n' : 'bin-$version',
    );
  if (executableScript && !Platform.isWindows) {
    Process.runSync('/bin/chmod', ['+x', exeFile.path]);
  }
  File(p.join(app.path, 'Contents', 'Info.plist')).writeAsStringSync(
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
    '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    '<plist version="1.0"><dict>'
    '<key>CFBundleExecutable</key><string>Material Share</string>'
    '<key>CFBundleIdentifier</key><string>dev.materialshare.app</string>'
    '<key>CFBundlePackageType</key><string>APPL</string>'
    '<key>CFBundleShortVersionString</key><string>$version</string>'
    '</dict></plist>',
  );
  return app;
}

void main() {
  late Directory tmp;
  final realExecutable = MacosDmgUpdater.executablePath;
  final realRunProcess = MacosDmgUpdater.runProcess;
  final realStartDetached = MacosDmgUpdater.startDetached;
  final realCleanup = MacosDmgUpdater.cleanupBeforeExit;
  final realExit = MacosDmgUpdater.exitProcess;
  final realTempDir = MacosDmgUpdater.tempDir;
  final realPid = MacosDmgUpdater.currentPid;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ms_macos_dmg_upd_');
    MacosDmgUpdater.tempDir = () => tmp;
    MacosDmgUpdater.currentPid = () => 42424;
    MacosDmgUpdater.cleanupBeforeExit = () async {};
  });

  tearDown(() {
    MacosDmgUpdater.executablePath = realExecutable;
    MacosDmgUpdater.runProcess = realRunProcess;
    MacosDmgUpdater.startDetached = realStartDetached;
    MacosDmgUpdater.cleanupBeforeExit = realCleanup;
    MacosDmgUpdater.exitProcess = realExit;
    MacosDmgUpdater.tempDir = realTempDir;
    MacosDmgUpdater.currentPid = realPid;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('currentAppBundlePath', () {
    test('resolves a normal installed .app bundle', () {
      final app = _createFakeAppBundle(tmp);
      final exe = p.join(app.path, 'Contents', 'MacOS', 'Material Share');
      expect(
        MacosDmgUpdater.currentAppBundlePath(resolvedExecutable: exe),
        app.path,
      );
    });

    test('rejects mounted /Volumes and Gatekeeper AppTranslocation paths', () {
      expect(
        MacosDmgUpdater.currentAppBundlePath(
          resolvedExecutable:
              '/Volumes/Material Share 1.3.0/Material Share.app/Contents/MacOS/Material Share',
        ),
        isNull,
      );
      expect(
        MacosDmgUpdater.currentAppBundlePath(
          resolvedExecutable:
              '/private/var/folders/xx/AppTranslocation/ABC/d/Material Share.app/Contents/MacOS/Material Share',
        ),
        isNull,
      );
      expect(
        MacosDmgUpdater.currentAppBundlePath(
          resolvedExecutable: '/usr/local/bin/material_share',
        ),
        isNull,
      );
    });

    test('rejects symlinked .app bundles', () {
      if (Platform.isWindows) return;
      final real = _createFakeAppBundle(tmp, name: 'real.app');
      final link = Link(p.join(tmp.path, 'Material Share.app'))
        ..createSync(real.path);
      final exe = p.join(link.path, 'Contents', 'MacOS', 'Material Share');
      expect(
        MacosDmgUpdater.currentAppBundlePath(resolvedExecutable: exe),
        isNull,
      );
    });
  });

  group('findAppBundleInMount', () {
    test('finds Material Share.app or single valid .app bundle', () {
      final mount = Directory(p.join(tmp.path, 'mnt'))..createSync();
      final app = _createFakeAppBundle(mount);
      expect(MacosDmgUpdater.findAppBundleInMount(mount), app.path);

      final empty = Directory(p.join(tmp.path, 'empty'))..createSync();
      expect(MacosDmgUpdater.findAppBundleInMount(empty), isNull);
    });
  });

  group('applyDmgUpdate (mocked tools)', () {
    test(
      'mounts with -nobrowse, stages via ditto, verifies codesign, strips quarantine, detaches, launches swap and exits',
      () async {
        final installRoot = Directory(p.join(tmp.path, 'Apps'))..createSync();
        final installedApp = _createFakeAppBundle(
          installRoot,
          version: '1.3.0',
        );
        final dmgFile = File(p.join(tmp.path, 'MaterialShare-macOS-x86_64.dmg'))
          ..writeAsStringSync('fake-dmg');

        MacosDmgUpdater.executablePath = () =>
            p.join(installedApp.path, 'Contents', 'MacOS', 'Material Share');

        final calls = <String>[];
        final detachedArgs = <List<String>>[];
        final exitCodes = <int>[];

        MacosDmgUpdater.runProcess = (exe, args) async {
          calls.add('$exe ${args.join(' ')}');
          if (exe == '/usr/bin/hdiutil' && args.first == 'attach') {
            final mountPoint = args[args.indexOf('-mountpoint') + 1];
            _createFakeAppBundle(Directory(mountPoint), version: '1.3.1');
            return ProcessResult(0, 0, '', '');
          }
          if (exe == '/usr/bin/ditto') {
            final dst = args[1];
            _createFakeAppBundle(
              Directory(p.dirname(dst)),
              name: p.basename(dst),
              version: '1.3.1',
            );
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 0, '', '');
        };

        MacosDmgUpdater.startDetached = (exe, args) async {
          calls.add('detached:$exe');
          detachedArgs.add(args);
        };
        MacosDmgUpdater.exitProcess = exitCodes.add;

        final applied = await MacosDmgUpdater.applyDmgUpdate(
          dmgPath: dmgFile.path,
          beforeRestart: () async => calls.add('beforeRestart'),
        );

        expect(applied, isTrue);
        expect(exitCodes, [0]);
        expect(dmgFile.existsSync(), isTrue);

        expect(
          calls.first,
          allOf(
            contains('/usr/bin/hdiutil attach'),
            contains('-nobrowse'),
            contains('-readonly'),
            contains('-noautoopen'),
          ),
        );
        final signatureIdx = calls.indexWhere(
          (c) => c.contains('/usr/bin/codesign'),
        );
        final quarantineIdx = calls.indexWhere(
          (c) => c.contains('/usr/bin/xattr'),
        );
        final detachIdx = calls.indexWhere((c) => c.contains('hdiutil detach'));
        final beforeRestartIdx = calls.indexOf('beforeRestart');
        final detachedIdx = calls.indexOf('detached:/bin/sh');
        expect(signatureIdx, greaterThan(0));
        expect(quarantineIdx, greaterThan(signatureIdx));
        expect(detachIdx, greaterThan(quarantineIdx));
        expect(beforeRestartIdx, greaterThan(detachIdx));
        expect(detachedIdx, greaterThan(beforeRestartIdx));

        final scriptArgs = detachedArgs.single;
        expect(scriptArgs[1], '42424');
        expect(p.dirname(scriptArgs[2]), installRoot.path);
        expect(scriptArgs[3], installedApp.path);
        expect(scriptArgs[4], dmgFile.path);
        expect(File(scriptArgs[0]).existsSync(), isTrue);
      },
    );

    test('rejects a broken app signature before removing quarantine', () async {
      final installRoot = Directory(p.join(tmp.path, 'Apps'))..createSync();
      final installedApp = _createFakeAppBundle(installRoot);
      final dmgFile = File(p.join(tmp.path, 'MaterialShare.dmg'))
        ..writeAsStringSync('fake-dmg');
      MacosDmgUpdater.executablePath = () =>
          p.join(installedApp.path, 'Contents', 'MacOS', 'Material Share');

      var quarantineRemoved = false;
      var beforeRestartCalled = false;
      var launchedScript = false;
      MacosDmgUpdater.runProcess = (exe, args) async {
        if (exe == '/usr/bin/hdiutil' && args.first == 'attach') {
          final mountPoint = args[args.indexOf('-mountpoint') + 1];
          _createFakeAppBundle(Directory(mountPoint), version: '1.3.1');
          return ProcessResult(0, 0, '', '');
        }
        if (exe == '/usr/bin/ditto') {
          final dst = args[1];
          _createFakeAppBundle(
            Directory(p.dirname(dst)),
            name: p.basename(dst),
            version: '1.3.1',
          );
          return ProcessResult(0, 0, '', '');
        }
        if (exe == '/usr/bin/codesign') {
          return ProcessResult(0, 1, '', 'code object is not signed at all');
        }
        if (exe == '/usr/bin/xattr') quarantineRemoved = true;
        return ProcessResult(0, 0, '', '');
      };
      MacosDmgUpdater.startDetached = (_, _) async => launchedScript = true;
      MacosDmgUpdater.exitProcess = (_) {};

      await expectLater(
        MacosDmgUpdater.applyDmgUpdate(
          dmgPath: dmgFile.path,
          beforeRestart: () async => beforeRestartCalled = true,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('code object is not signed at all'),
          ),
        ),
      );

      expect(quarantineRemoved, isFalse);
      expect(beforeRestartCalled, isFalse);
      expect(launchedScript, isFalse);
      expect(dmgFile.existsSync(), isTrue);
      expect(
        installRoot.listSync().where(
          (e) => p.basename(e.path).startsWith('.material_share_update_'),
        ),
        isEmpty,
      );
    });

    test(
      'returns false for fallback when running from a mounted /Volumes DMG',
      () async {
        final dmgFile = File(p.join(tmp.path, 'MaterialShare.dmg'))
          ..writeAsStringSync('fake-dmg');
        MacosDmgUpdater.executablePath = () =>
            '/Volumes/Material Share 1.3.0/Material Share.app/Contents/MacOS/Material Share';

        var ranProcess = false;
        MacosDmgUpdater.runProcess = (_, _) async {
          ranProcess = true;
          return ProcessResult(0, 0, '', '');
        };

        final applied = await MacosDmgUpdater.applyDmgUpdate(
          dmgPath: dmgFile.path,
        );
        expect(applied, isFalse);
        expect(ranProcess, isFalse);
        expect(dmgFile.existsSync(), isTrue);
      },
    );
  });

  group('platform integration', () {
    test(
      'updater shell script waits for PID, atomically swaps .app with spaces, and cleans up',
      () async {
        final apps = Directory(p.join(tmp.path, 'Apps'))..createSync();
        final target = _createFakeAppBundle(apps, version: '1.3.0');
        final staged = _createFakeAppBundle(
          apps,
          name: '.material_share_update_test.app',
          version: '1.3.1',
        );
        final script = File(p.join(tmp.path, 'swap.sh'))
          ..writeAsStringSync(MacosDmgUpdater.updaterScript(relaunch: false));
        final dmg = File(p.join(tmp.path, 'update.dmg'))
          ..writeAsStringSync('dmg');

        final sleeper = await Process.start('/bin/sleep', ['0.3']);
        final res = await Process.run(
          '/bin/sh',
          [script.path, '${sleeper.pid}', staged.path, target.path, dmg.path],
          environment: {'TMPDIR': tmp.path},
        );

        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(
          File(
            p.join(target.path, 'Contents', 'MacOS', 'Material Share'),
          ).readAsStringSync(),
          'bin-1.3.1',
        );
        expect(staged.existsSync(), isFalse);
        expect(dmg.existsSync(), isFalse);
        expect(script.existsSync(), isFalse);
        expect(apps.listSync().where((e) => e.path.contains('.old.')), isEmpty);
      },
      skip: Platform.isWindows ? 'requires a POSIX shell' : false,
    );

    test(
      'updater restores and reopens the previous app when the new launch fails',
      () async {
        final apps = Directory(p.join(tmp.path, 'Apps'))..createSync();
        final target = _createFakeAppBundle(apps, version: '1.3.0');
        final staged = _createFakeAppBundle(
          apps,
          name: '.material_share_update_test.app',
          version: '1.3.1',
        );
        final launched = File(p.join(tmp.path, 'launched'));
        final dmg = File(p.join(tmp.path, 'update.dmg'))
          ..writeAsStringSync('dmg');
        final fakeOpen = File(p.join(tmp.path, 'open'))
          ..writeAsStringSync(r'''#!/bin/sh
set -eu
bin=$(cat "$2/Contents/MacOS/Material Share")
printf '%s\n' "$bin" >> "$MS_OPEN_LOG"
[ "$bin" = bin-1.3.0 ]
''');
        await Process.run('/bin/chmod', ['+x', fakeOpen.path]);
        final script = File(p.join(tmp.path, 'swap.sh'))
          ..writeAsStringSync(
            MacosDmgUpdater.updaterScript().replaceAll(
              '/usr/bin/open',
              '"${fakeOpen.path}"',
            ),
          );
        final sleeper = await Process.start('/bin/sleep', ['0.3']);

        final result = await Process.run(
          '/bin/sh',
          [script.path, '${sleeper.pid}', staged.path, target.path, dmg.path],
          environment: {'TMPDIR': tmp.path, 'MS_OPEN_LOG': launched.path},
        );

        expect(result.exitCode, 1, reason: '${result.stderr}');
        expect(launched.readAsLinesSync(), ['bin-1.3.1', 'bin-1.3.0']);
        expect(
          File(
            p.join(target.path, 'Contents', 'MacOS', 'Material Share'),
          ).readAsStringSync(),
          'bin-1.3.0',
        );
        expect(staged.existsSync(), isFalse);
        expect(dmg.existsSync(), isTrue);
        expect(script.existsSync(), isFalse);
        expect(apps.listSync().where((e) => e.path.contains('.old.')), isEmpty);
      },
      skip: Platform.isWindows ? 'requires a POSIX shell' : false,
    );

    test(
      'mounts a real UDZO DMG silently via hdiutil and stages via ditto',
      () async {
        final srcFolder = Directory(p.join(tmp.path, 'dmg_src'))..createSync();
        final sourceApp = _createFakeAppBundle(
          srcFolder,
          version: '1.3.1',
          executableScript: true,
        );
        final sign = await Process.run('/usr/bin/codesign', [
          '--force',
          '--deep',
          '--sign',
          '-',
          sourceApp.path,
        ]);
        expect(sign.exitCode, 0, reason: '${sign.stderr}');
        final dmgPath = p.join(tmp.path, 'test-update.dmg');

        final create = await Process.run('/usr/bin/hdiutil', [
          'create',
          '-volname',
          'Material Share test',
          '-srcfolder',
          srcFolder.path,
          '-fs',
          'HFS+',
          '-format',
          'UDZO',
          '-ov',
          dmgPath,
        ]);
        expect(create.exitCode, 0, reason: '${create.stderr}');

        final installRoot = Directory(p.join(tmp.path, 'Installed'))
          ..createSync();
        final installedApp = _createFakeAppBundle(
          installRoot,
          version: '1.3.0',
        );

        MacosDmgUpdater.executablePath = () =>
            p.join(installedApp.path, 'Contents', 'MacOS', 'Material Share');
        MacosDmgUpdater.runProcess = realRunProcess;
        MacosDmgUpdater.exitProcess = (_) {};

        List<String>? capturedArgs;
        MacosDmgUpdater.startDetached = (_, args) async => capturedArgs = args;

        final applied = await MacosDmgUpdater.applyDmgUpdate(dmgPath: dmgPath);
        expect(applied, isTrue);
        expect(capturedArgs, isNotNull);
        expect(File(dmgPath).existsSync(), isTrue);

        final stagedApp = capturedArgs![2];
        expect(
          File(
            p.join(stagedApp, 'Contents', 'MacOS', 'Material Share'),
          ).readAsStringSync(),
          '#!/bin/sh\n# bin-1.3.1\n',
        );
      },
      skip: !Platform.isMacOS ? 'requires macOS DMG tools' : false,
    );
  });
}
