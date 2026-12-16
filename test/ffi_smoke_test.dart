import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/core/update_service.dart';

void main() {
  test('Live FFI smoke test against compiled Rust nearby_core library', () {
    final backend = NearbyCoreFfi.tryLoad();
    expect(
      backend.isNativeLoaded,
      isTrue,
      reason: 'Expected compiled native Rust library: ${backend.loadError}',
    );

    final tmp = Directory.systemTemp.createTempSync('nearby_ffi_test_');
    addTearDown(() {
      try {
        backend.close();
      } catch (_) {}
      if (tmp.existsSync()) {
        tmp.deleteSync(recursive: true);
      }
    });

    backend.init(dataDir: tmp.path);

    final updated = backend.setDeviceName('FFI Test PC');
    expect(updated.deviceName, 'FFI Test PC');

    final vis = backend.setVisibility(
      VisibilityMode.everyone,
      temporarySeconds: 600,
    );
    expect(vis.visibility, VisibilityMode.everyone);
    expect(vis.highVisibilityExpirationMs, isNotNull);

    final qrUrl = backend.getQrCodeUrl();
    expect(qrUrl, startsWith('https://quickshare.google/qrcode#key='));

    final radio = backend.getRadioStatus();
    expect(radio.listeningPort, greaterThan(0));

    final dump = backend.dumpDiagnostics();
    expect(dump, contains('FFI Test PC'));
    expect(dump, contains('Version: $currentAppVersion'));
    expect(dump, contains('mDNS Backend:'));

    backend.close();
  });
}
