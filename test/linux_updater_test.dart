import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/linux_updater.dart';
import 'package:nearby_share/core/update_service.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  final realExecutable = LinuxUpdater.executablePath;
  final realRunProcess = LinuxUpdater.runProcess;
  final realStartDetached = LinuxUpdater.startDetached;
  final realCleanup = LinuxUpdater.cleanupBeforeExit;
  final realExit = LinuxUpdater.exitProcess;
  final realTempDir = LinuxUpdater.tempDir;
  final realPid = LinuxUpdater.currentPid;
  final realPkexec = LinuxUpdater.pkexecPath;
  final realImageBased = LinuxUpdater.imageBasedSystem;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ms_linux_upd_');
    LinuxUpdater.resetDetectionCache();
    LinuxUpdater.tempDir = () => tmp;
    LinuxUpdater.currentPid = () => 51515;
    LinuxUpdater.cleanupBeforeExit = () async {};
    LinuxUpdater.pkexecPath = () => '/usr/bin/pkexec';
    LinuxUpdater.imageBasedSystem = () => false;
  });

  tearDown(() {
    LinuxUpdater.executablePath = realExecutable;
    LinuxUpdater.runProcess = realRunProcess;
    LinuxUpdater.startDetached = realStartDetached;
    LinuxUpdater.cleanupBeforeExit = realCleanup;
    LinuxUpdater.exitProcess = realExit;
    LinuxUpdater.tempDir = realTempDir;
    LinuxUpdater.currentPid = realPid;
    LinuxUpdater.pkexecPath = realPkexec;
    LinuxUpdater.imageBasedSystem = realImageBased;
    LinuxUpdater.resetDetectionCache();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('LinuxUpdater.classify', () {
    test('detects deb, pacman, rpm, portable, and readOnly/NixOS installs', () async {
      expect(
        await LinuxUpdater.classify(
          executable: '/nix/store/abc-material-share/bin/material_share',
          owns: (_, _) async => true,
          writable: (_) => true,
        ),
        LinuxInstallKind.readOnly,
      );

      expect(
        await LinuxUpdater.classify(
          executable: '/opt/material-share/material_share',
          owns: (tool, _) async => tool == 'dpkg-query',
          writable: (_) => false,
        ),
        LinuxInstallKind.deb,
      );

      expect(
        await LinuxUpdater.classify(
          executable: '/opt/material-share/material_share',
          owns: (tool, _) async => tool == 'pacman',
          writable: (_) => false,
        ),
        LinuxInstallKind.pacman,
      );

      expect(
        await LinuxUpdater.classify(
          executable: '/opt/material-share/material_share',
          owns: (tool, _) async => tool == 'rpm',
          writable: (_) => false,
        ),
        LinuxInstallKind.rpm,
      );

      expect(
        await LinuxUpdater.classify(
          executable: '/home/user/.local/share/material-share/material_share',
          owns: (_, _) async => false,
          writable: (_) => true,
        ),
        LinuxInstallKind.portable,
      );

      expect(
        await LinuxUpdater.classify(
          executable: '/usr/local/share/material-share/material_share',
          owns: (_, _) async => false,
          writable: (_) => false,
        ),
        LinuxInstallKind.readOnly,
      );
    });
  });

  group('UpdateService.selectPlatformAsset for Linux install kinds', () {
    final assets = <Map<String, dynamic>>[
      {
        'name': 'material-share_1.3.1_amd64.deb',
        'browser_download_url': 'https://example.com/app.deb',
        'size': 12000000,
      },
      {
        'name': 'material-share-1.3.1-1-x86_64.pkg.tar.zst',
        'browser_download_url': 'https://example.com/app.pkg.tar.zst',
        'size': 11000000,
      },
      {
        'name': 'MaterialShare-Linux-x64.tar.gz',
        'browser_download_url': 'https://example.com/app.tar.gz',
        'size': 14000000,
      },
    ];

    test('matches deb, pacman, portable, and readOnly accurately', () {
      final deb = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: false,
        isLinux: true,
        linuxInstallKind: LinuxInstallKind.deb,
      );
      expect(deb.name, 'material-share_1.3.1_amd64.deb');
      expect(deb.openInBrowser, isFalse);

      final arch = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: false,
        isLinux: true,
        linuxInstallKind: LinuxInstallKind.pacman,
      );
      expect(arch.name, 'material-share-1.3.1-1-x86_64.pkg.tar.zst');
      expect(arch.openInBrowser, isFalse);

      final portable = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: false,
        isLinux: true,
        linuxInstallKind: LinuxInstallKind.portable,
      );
      expect(portable.name, 'MaterialShare-Linux-x64.tar.gz');
      expect(portable.openInBrowser, isFalse);

      final readOnly = UpdateService.selectPlatformAsset(
        assets,
        fallbackHtmlUrl: 'https://example.com/releases',
        isWindows: false,
        isMacOS: false,
        isLinux: true,
        linuxInstallKind: LinuxInstallKind.readOnly,
      );
      expect(readOnly.openInBrowser, isTrue);
      expect(readOnly.url, 'https://example.com/releases');
    });
  });

  group('LinuxUpdater.installPackage', () {
    test('runs pkexec apt-get for .deb and pacman -U for .pkg.tar.zst', () async {
      final deb = File(p.join(tmp.path, 'material-share_1.3.1_amd64.deb'))
        ..writeAsStringSync('deb');
      final arch = File(p.join(tmp.path, 'material-share-1.3.1-1-x86_64.pkg.tar.zst'))
        ..writeAsStringSync('zst');

      expect(
        LinuxUpdater.packageInstallCommand(deb.path),
        ['apt-get', 'install', '-y', deb.path],
      );
      expect(
        LinuxUpdater.packageInstallCommand(arch.path),
        ['pacman', '-U', '--noconfirm', arch.path],
      );

      final calls = <String>[];
      final exitCodes = <int>[];
      LinuxUpdater.executablePath = () => '/opt/material-share/material_share';
      LinuxUpdater.runProcess = (exe, args) async {
        calls.add('$exe ${args.join(' ')}');
        return ProcessResult(0, 0, '', '');
      };
      LinuxUpdater.startDetached = (exe, args) async {
        calls.add('detached:$exe');
      };
      LinuxUpdater.exitProcess = exitCodes.add;

      final ok = await LinuxUpdater.installPackage(
        deb.path,
        beforeRestart: () async => calls.add('beforeRestart'),
      );

      expect(ok, isTrue);
      expect(exitCodes, [0]);
      expect(calls[0], '/usr/bin/pkexec apt-get install -y ${deb.path}');
      expect(calls[1], 'beforeRestart');
      expect(calls[2], 'detached:setsid');
    });

    test('returns false cleanly when PolicyKit prompt is dismissed (exit 126)', () async {
      final deb = File(p.join(tmp.path, 'material-share_1.3.1_amd64.deb'))
        ..writeAsStringSync('deb');
      LinuxUpdater.runProcess = (_, _) async => ProcessResult(0, 126, '', '');
      var exited = false;
      LinuxUpdater.exitProcess = (_) => exited = true;

      final ok = await LinuxUpdater.installPackage(deb.path);
      expect(ok, isFalse);
      expect(exited, isFalse);
    });
  });

  group('LinuxUpdater.applyPortable', () {
    test('extracts archive, locates material-share payload, launches swap and exits', () async {
      final appDir = Directory(p.join(tmp.path, 'installed'))..createSync();
      File(p.join(appDir.path, 'material_share')).writeAsStringSync('old');
      final archive = File(p.join(tmp.path, 'MaterialShare-Linux-x64.tar.gz'))
        ..writeAsStringSync('tgz');

      LinuxUpdater.executablePath = () => p.join(appDir.path, 'material_share');
      LinuxUpdater.runProcess = (exe, args) async {
        if (exe == 'tar') {
          final staging = args[args.indexOf('-C') + 1];
          final payload = Directory(p.join(staging, 'material-share'))
            ..createSync(recursive: true);
          File(p.join(payload.path, 'material_share')).writeAsStringSync('new');
        }
        return ProcessResult(0, 0, '', '');
      };

      List<String>? detachedArgs;
      LinuxUpdater.startDetached = (_, args) async => detachedArgs = args;
      final exitCodes = <int>[];
      LinuxUpdater.exitProcess = exitCodes.add;

      final ok = await LinuxUpdater.applyPortable(archive.path);
      expect(ok, isTrue);
      expect(exitCodes, [0]);
      expect(detachedArgs, isNotNull);
      expect(detachedArgs![2], '51515');
      expect(detachedArgs![4], appDir.path);
    });

    test(
      'portable shell script waits for PID, replaces files, and cleans up',
      () async {
        final appDir = Directory(p.join(tmp.path, 'app'))..createSync();
        File(p.join(appDir.path, 'material_share')).writeAsStringSync('old');
        final staging = Directory(p.join(tmp.path, 'staging'))..createSync();
        final payload = Directory(p.join(staging.path, 'material-share'))
          ..createSync();
        File(p.join(payload.path, 'material_share')).writeAsStringSync('new');
        final archive = File(p.join(tmp.path, 'update.tar.gz'))
          ..writeAsStringSync('tgz');

        final script = File(p.join(tmp.path, 'swap.sh'))
          ..writeAsStringSync(
            LinuxUpdater.fullScript(
              LinuxUpdater.portableScript(relaunch: false),
            ),
          );

        final sleeper = await Process.start('/bin/sleep', ['0.3']);
        final res = await Process.run(
          '/bin/sh',
          [
            script.path,
            '${sleeper.pid}',
            payload.path,
            appDir.path,
            staging.path,
            archive.path,
          ],
          environment: {'TMPDIR': tmp.path},
        );

        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(
          File(p.join(appDir.path, 'material_share')).readAsStringSync(),
          'new',
        );
        expect(staging.existsSync(), isFalse);
        expect(archive.existsSync(), isFalse);
        expect(script.existsSync(), isFalse);
      },
      skip: Platform.isWindows ? 'requires a POSIX shell' : false,
    );
  });
}
