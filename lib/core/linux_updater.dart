import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'desktop_shell.dart';

enum LinuxInstallKind { deb, pacman, rpm, portable, readOnly }

typedef LinuxProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> args);

typedef LinuxDetachedLauncher =
    Future<void> Function(String executable, List<String> args);

/// In-place Linux updater for `.deb`, Arch `.pkg.tar.zst`, `.rpm`, and
/// portable `.tar.gz` releases (modeled after `keqdroid`'s `LinuxInstall`).
class LinuxUpdater {
  LinuxUpdater._();

  static const packageDirName = 'material-share';
  static const executableName = 'material_share';

  static Future<LinuxInstallKind>? _detected;

  @visibleForTesting
  static String Function() executablePath = () => Platform.resolvedExecutable;

  @visibleForTesting
  static LinuxProcessRunner runProcess = (exe, args) => Process.run(exe, args);

  @visibleForTesting
  static LinuxDetachedLauncher startDetached = (exe, args) async {
    await Process.start(exe, args, mode: ProcessStartMode.detached);
  };

  @visibleForTesting
  static Future<void> Function() cleanupBeforeExit = _defaultCleanupBeforeExit;

  @visibleForTesting
  static void Function(int code) exitProcess = exit;

  @visibleForTesting
  static Directory Function() tempDir = () => Directory.systemTemp;

  @visibleForTesting
  static int Function() currentPid = () => pid;

  @visibleForTesting
  static String? Function() pkexecPath = _findPkexec;

  /// Image-based distributions (Fedora Silverblue / Kinoite / Bazzite) mount
  /// `/usr` read-only and reject `rpm -U`.
  @visibleForTesting
  static bool Function() imageBasedSystem = () =>
      File('/run/ostree-booted').existsSync();

  static Future<void> _defaultCleanupBeforeExit() async {
    try {
      await DesktopShell.cleanupForExit();
    } catch (_) {}
  }

  static String? _findPkexec() {
    for (final candidate in const ['/usr/bin/pkexec', '/bin/pkexec']) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  static Future<LinuxInstallKind> detect() => _detected ??= classify(
    executable: executablePath(),
    owns: _owns,
    writable: isWritableDir,
  );

  @visibleForTesting
  static void resetDetectionCache() {
    _detected = null;
  }

  @visibleForTesting
  static Future<LinuxInstallKind> classify({
    required String executable,
    required Future<bool> Function(String tool, List<String> args) owns,
    required bool Function(String dir) writable,
  }) async {
    if (executable.startsWith('/nix/store/')) {
      return LinuxInstallKind.readOnly;
    }
    if (await owns('dpkg-query', ['-S', executable])) {
      return LinuxInstallKind.deb;
    }
    if (await owns('pacman', ['-Qo', executable])) {
      return LinuxInstallKind.pacman;
    }
    if (await owns('rpm', ['-qf', executable])) {
      return LinuxInstallKind.rpm;
    }
    return writable(p.dirname(executable))
        ? LinuxInstallKind.portable
        : LinuxInstallKind.readOnly;
  }

  static Future<bool> _owns(String tool, List<String> args) async {
    try {
      return (await runProcess(tool, args)).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  static bool isWritableDir(String dir) {
    final probe = File(
      p.join(dir, '.material_share_write_probe_${currentPid()}'),
    );
    try {
      probe.writeAsStringSync('');
      probe.deleteSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @visibleForTesting
  static String? packageInstallBlocker(String packagePath) =>
      packagePath.toLowerCase().endsWith('.rpm') && imageBasedSystem()
          ? 'This system is built from an image (Fedora Silverblue, Kinoite, '
                'Bazzite and the like), where packages are layered with '
                'rpm-ostree rather than installed directly with rpm.'
          : null;

  @visibleForTesting
  static List<String> packageInstallCommand(String packagePath) {
    final lower = packagePath.toLowerCase();
    if (lower.endsWith('.deb')) {
      return ['apt-get', 'install', '-y', packagePath];
    }
    if (lower.endsWith('.pkg.tar.zst')) {
      return ['pacman', '-U', '--noconfirm', packagePath];
    }
    // The updater already verified SHA-256 against the Ed25519-signed SHA256SUMS.
    return ['rpm', '-U', '--nosignature', packagePath];
  }

  /// Installs a verified `.deb`, `.pkg.tar.zst`, or `.rpm` via `pkexec`
  /// and relaunches the app after exit.
  ///
  /// Returns `false` if the user dismissed the PolicyKit prompt or `pkexec`
  /// is unavailable, so the caller can fall back to opening the folder.
  static Future<bool> installPackage(
    String packagePath, {
    Future<void> Function()? beforeRestart,
  }) async {
    if (!File(packagePath).existsSync()) {
      throw StateError('Downloaded package not found: $packagePath');
    }
    final blocker = packageInstallBlocker(packagePath);
    if (blocker != null) {
      throw StateError(blocker);
    }

    final command = packageInstallCommand(packagePath);
    final ProcessResult result;
    try {
      result = await runProcess(pkexecPath() ?? 'pkexec', command);
    } on ProcessException {
      return false;
    }

    switch (result.exitCode) {
      case 0:
        break;
      case 126: // User dismissed PolicyKit auth dialog
      case 127: // pkexec or helper missing
        return false;
      default:
        throw StateError(
          _tail(result.stderr) ??
              'Package install failed (exit ${result.exitCode})',
        );
    }

    await beforeRestart?.call();
    await _launchAfterExit(relaunchScript(), [executablePath(), packagePath]);
    await cleanupBeforeExit();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    exitProcess(0);
    return true;
  }

  /// Applies a verified portable `.tar.gz` update in place and relaunches.
  static Future<bool> applyPortable(
    String archivePath, {
    Future<void> Function()? beforeRestart,
  }) async {
    if (!File(archivePath).existsSync()) {
      throw StateError('Downloaded archive not found: $archivePath');
    }

    final exe = executablePath();
    final appDir = p.dirname(exe);
    if (!isWritableDir(appDir)) {
      return false;
    }

    final staging = await tempDir().createTemp('material_share_update_');
    try {
      final result = await runProcess('tar', [
        '-xzf',
        archivePath,
        '-C',
        staging.path,
      ]);
      if (result.exitCode != 0) {
        throw StateError(
          _tail(result.stderr) ??
              'Failed to extract the update archive (exit ${result.exitCode})',
        );
      }

      final payloadDir = findPayloadDir(staging);
      if (payloadDir == null) {
        throw StateError(
          'Update archive does not contain $executableName',
        );
      }

      await beforeRestart?.call();
      await _launchAfterExit(portableScript(), [
        payloadDir,
        appDir,
        staging.path,
        archivePath,
      ]);
    } catch (_) {
      _deleteQuietly(staging);
      rethrow;
    }

    await cleanupBeforeExit();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    exitProcess(0);
    return true;
  }

  @visibleForTesting
  static String? findPayloadDir(Directory stagingDir) {
    final nested = p.join(stagingDir.path, packageDirName);
    if (File(p.join(nested, executableName)).existsSync()) {
      return nested;
    }
    if (File(p.join(stagingDir.path, executableName)).existsSync()) {
      return stagingDir.path;
    }
    return null;
  }

  static Future<void> _launchAfterExit(String body, List<String> args) async {
    final scriptDir = await tempDir().createTemp('material_share_update_');
    final script = File(p.join(scriptDir.path, 'update.sh'));
    await script.writeAsString('$_waitForApp\n$body', flush: true);
    final shArgs = [script.path, '${currentPid()}', ...args];
    try {
      await startDetached('setsid', ['sh', ...shArgs]);
    } on ProcessException {
      await startDetached('sh', shArgs);
    }
  }

  static void _deleteQuietly(FileSystemEntity entity) {
    try {
      if (entity.existsSync()) entity.deleteSync(recursive: true);
    } catch (_) {}
  }

  static String? _tail(Object? stderr) {
    final lines = '$stderr'
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return null;
    return lines.skip(lines.length > 3 ? lines.length - 3 : 0).join('\n');
  }

  @visibleForTesting
  static String relaunchScript({bool relaunch = true}) => '''
EXE="\$1"
PKG="\${2:-}"
log "=== package update installed, relaunching \$EXE"
if [ -n "\$PKG" ]; then rm -f "\$PKG" 2>/dev/null; fi
${relaunch ? 'setsid "\$EXE" >/dev/null 2>&1 < /dev/null &' : ':'}
''';

  @visibleForTesting
  static String portableScript({bool relaunch = true}) => '''
SRC="\$1"; DST="\$2"; STAGING="\$3"; ARCHIVE="\${4:-}"
log "=== portable update: \$SRC -> \$DST"
if cp -a --remove-destination "\$SRC/." "\$DST/" 2>>"\$LOG"; then
  log "copied"
elif cp -Rf "\$SRC/." "\$DST/" 2>>"\$LOG"; then
  log "copied (fallback)"
else
  log "copy FAILED"
  rm -rf "\$STAGING" 2>/dev/null
  exit 1
fi
rm -rf "\$STAGING" 2>/dev/null
if [ -n "\$ARCHIVE" ]; then rm -f "\$ARCHIVE" 2>/dev/null; fi
${relaunch ? 'setsid "\$DST/$executableName" >/dev/null 2>&1 < /dev/null &' : ':'}
''';

  @visibleForTesting
  static String fullScript(String body) => '$_waitForApp\n$body';

  static const _waitForApp = r'''#!/bin/sh
trap '' HUP
SCRIPT="$0"
trap 'rm -f "$SCRIPT" 2>/dev/null; rmdir "$(dirname "$SCRIPT")" 2>/dev/null' EXIT
APPPID="$1"; shift
LOG="${TMPDIR:-/tmp}/material_share_update.log"
log() { printf '%s  %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null)" "$1" >>"$LOG" 2>/dev/null; }
i=0
while [ "$i" -lt 300 ]; do
  kill -0 "$APPPID" 2>/dev/null || break
  sleep 0.2
  i=$((i + 1))
done
if kill -0 "$APPPID" 2>/dev/null; then
  log "app pid $APPPID did not exit in time; aborting update"
  exit 1
fi
sleep 0.3
''';
}
