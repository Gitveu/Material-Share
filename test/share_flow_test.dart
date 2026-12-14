import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/ui/pages/history_page.dart';
import 'package:nearby_share/ui/widgets/transfer_request_dialog.dart';

void main() {
  group('TransferRequestDialog', () {
    PendingIncomingRequest makeRequest({
      required bool forSelfShare,
      String? token = '4821',
      int fileCount = 2,
    }) {
      return PendingIncomingRequest(
        target: ShareTarget(
          id: 7,
          deviceName: 'Pixel 9 Pro',
          deviceType: DeviceType.phone,
          isKnown: forSelfShare,
          isIncoming: true,
          forSelfShare: forSelfShare,
          vendorId: 0,
          receiveDisabled: false,
          endpointId: 'EP01',
          medium: 'WIFI_LAN',
        ),
        metadata: TransferMetadata(
          shareTargetId: 7,
          status: TransferStatus.awaitingLocalConfirmation,
          progress: 0,
          token: token,
          isOriginal: true,
          isFinalStatus: false,
          isSelfShare: forSelfShare,
          transferredBytes: 0,
          totalBytes: fileCount * 1024,
          transferSpeed: 0,
          estimatedTimeRemaining: 0,
          attachments: [
            for (var i = 0; i < fileCount; i++)
              AttachmentItem(
                kind: 'file',
                id: i + 1,
                displayName: 'doc_$i.pdf',
                size: 1024,
              ),
          ],
        ),
      );
    }

    testWidgets('shows PIN for non-self share and invokes accept/reject callbacks', (
      tester,
    ) async {
      var accepted = false;
      var rejected = false;

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Scaffold(
            body: TransferRequestDialog(
              request: makeRequest(forSelfShare: false, fileCount: 7),
              onAccept: () => accepted = true,
              onReject: () => rejected = true,
            ),
          ),
        ),
      );

      expect(find.text('Pixel 9 Pro'), findsOneWidget);
      expect(find.text('4821'), findsOneWidget);
      expect(find.text('doc_0.pdf'), findsOneWidget);
      expect(find.textContaining('2 more item'), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(accepted, isTrue);

      await tester.tap(find.text('Reject'));
      await tester.pump();
      expect(rejected, isTrue);
    });

    testWidgets('hides PIN banner for self-share transfers', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Scaffold(
            body: TransferRequestDialog(
              request: makeRequest(forSelfShare: true, token: '9999'),
              onAccept: () {},
              onReject: () {},
            ),
          ),
        ),
      );

      expect(find.text('Pixel 9 Pro'), findsOneWidget);
      expect(find.text('9999'), findsNothing);
    });
  });

  group('ComposeTextDialog and ComposeWifiDialog', () {
    testWidgets('ComposeTextDialog auto-detects URLs and returns staged payload', (
      tester,
    ) async {
      ({String title, String body, TextType type})? result;

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog(
                    context: ctx,
                    builder: (_) => const ComposeTextDialog(
                      initialBody: 'https://github.com/Gitveu/Material-Share',
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Share text or link'), findsOneWidget);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.type, TextType.url);
      expect(result!.body, 'https://github.com/Gitveu/Material-Share');
    });

    testWidgets('ComposeWifiDialog returns SSID and password', (tester) async {
      ({
        String ssid,
        String? password,
        WifiSecurityType security,
        bool hidden,
      })? result;

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog(
                    context: ctx,
                    builder: (_) => const ComposeWifiDialog(),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Network name (SSID)'),
        'Studio_5G',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'secretpass',
      );
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.ssid, 'Studio_5G');
      expect(result!.password, 'secretpass');
      expect(result!.security, WifiSecurityType.psk);
      expect(result!.hidden, isFalse);
    });
  });

  group('HistoryPage & Controller staging', () {
    testWidgets('HistoryPage displays items and clears history', (tester) async {
      final backend = _HistoryMockBackend();
      final controller = NearbyController(backend: backend);
      await controller.start();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: HistoryPage(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Transfer history'), findsOneWidget);
      expect(find.text('From: Pixel 9'), findsOneWidget);
      expect(find.text('To: MacBook'), findsOneWidget);

      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();

      expect(controller.history, isEmpty);
      expect(find.text('No transfers yet'), findsOneWidget);

      controller.dispose();
    });

    testWidgets('HistoryPage filters, searches, and resends text', (tester) async {
      final backend = _HistoryMockBackend();
      final controller = NearbyController(backend: backend);
      await controller.start();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: HistoryPage(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // Filter by Outgoing
      await tester.tap(find.text('Outgoing'));
      await tester.pumpAndSettle();
      expect(find.text('To: MacBook'), findsOneWidget);
      expect(find.text('From: Pixel 9'), findsNothing);

      // Reset to All and search by file name
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'archive.zip');
      await tester.pumpAndSettle();
      expect(find.text('From: Pixel 9'), findsOneWidget);
      expect(find.text('To: MacBook'), findsNothing);

      // Search for MacBook text item and resend it
      await tester.enterText(find.byType(TextField), 'MacBook');
      await tester.pumpAndSettle();
      expect(find.text('To: MacBook'), findsOneWidget);
      await tester.tap(find.byTooltip('Send again'));
      await tester.pumpAndSettle();
      expect(
        controller.stagedTextBody,
        'https://github.com/Gitveu/Material-Share',
      );

      controller.dispose();
    });

    test('NearbyController stages and clears files, text, and Wi-Fi cleanly', () async {
      final controller = NearbyController(backend: MockNearbyCoreBackend());
      await controller.start();

      expect(controller.hasStagedPayload, isFalse);

      controller.addFiles(['a.txt', 'a.txt', 'b.png']);
      expect(controller.stagedFiles, ['a.txt', 'b.png']);
      expect(controller.hasStagedPayload, isTrue);

      controller.setStagedText(
        title: 'Note',
        body: 'Hello Quick Share',
        type: TextType.text,
      );
      controller.setStagedWifi(ssid: 'HomeNet', password: 'pw');
      expect(controller.stagedTextBody, 'Hello Quick Share');
      expect(controller.stagedWifiSsid, 'HomeNet');

      controller.removeFile('a.txt');
      expect(controller.stagedFiles, ['b.png']);

      controller.clearAllStaged();
      expect(controller.hasStagedPayload, isFalse);

      controller.dispose();
    });
  });
}

class _HistoryMockBackend extends MockNearbyCoreBackend {
  final List<TransferHistoryItem> _items = [
    TransferHistoryItem(
      id: 'h1',
      timestampMs: DateTime(2026, 12, 13, 18, 0).millisecondsSinceEpoch,
      isIncoming: true,
      peerName: 'Pixel 9',
      peerDeviceType: DeviceType.phone,
      status: TransferStatus.complete,
      totalBytes: 4096,
      destinationDirectory: '/tmp/downloads',
      attachments: const [
        AttachmentItem(
          kind: 'file',
          id: 1,
          displayName: 'archive.zip',
          size: 4096,
        ),
      ],
    ),
    TransferHistoryItem(
      id: 'h2',
      timestampMs: DateTime(2026, 12, 13, 18, 5).millisecondsSinceEpoch,
      isIncoming: false,
      peerName: 'MacBook',
      peerDeviceType: DeviceType.laptop,
      status: TransferStatus.complete,
      totalBytes: 32,
      attachments: const [
        AttachmentItem(
          kind: 'text',
          id: 2,
          displayName: 'Link',
          size: 32,
          textBody: 'https://github.com/Gitveu/Material-Share',
          textType: TextType.url,
        ),
      ],
    ),
  ];

  @override
  List<TransferHistoryItem> getHistory() => List.unmodifiable(_items);

  @override
  void clearHistory() => _items.clear();
}
