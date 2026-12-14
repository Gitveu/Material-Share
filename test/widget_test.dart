import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/desktop_shell.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/main.dart';

void main() {
  testWidgets('NearbyApp renders original-style Quick Share shell & Settings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final backend = MockNearbyCoreBackend();
    backend.updateSettings(
      AppSettings.defaults().copyWith(localeMode: 'ru'),
    );
    final controller = NearbyController(backend: backend);
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 150));

    // Main screen: device name, visibility pill, full dropzone
    expect(find.text('Nearby Desktop'), findsOneWidget);
    expect(find.text('Все рядом'), findsOneWidget);
    expect(find.text('Перетащите файлы, папки или текст сюда'), findsOneWidget);
    expect(find.text('Выбрать'), findsOneWidget);

    // Open visibility dropdown via top-bar pill and switch to Hidden directly
    await tester.tap(find.text('Все рядом'));
    await tester.pumpAndSettle();
    expect(find.text('Всем на 10 минут'), findsOneWidget);
    expect(find.text('Ваши устройства'), findsOneWidget);

    await tester.tap(find.text('Скрыто'));
    await tester.pumpAndSettle();
    expect(controller.settings.visibility, VisibilityMode.noOne);
    expect(find.text('Скрыто'), findsOneWidget);

    // Open Settings via top-bar gear icon
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    expect(find.text('Имя устройства'), findsOneWidget);
    expect(find.text('Доступность устройства'), findsOneWidget);
    expect(find.text('Сохранять полученные файлы в'), findsOneWidget);
    expect(find.text('Запускать автоматически при входе'), findsOneWidget);
    expect(find.text('Отправлять данные диагностики'), findsNothing);
    expect(find.text('Обновления'), findsOneWidget);
    expect(find.text('О приложении Material Share'), findsOneWidget);

    // Expand About Material Share and navigate to History
    await tester.ensureVisible(find.text('О приложении Material Share'));
    await tester.tap(find.text('О приложении Material Share'));
    await tester.pumpAndSettle();
    expect(find.text('Войти в аккаунт Google'), findsOneWidget);
    expect(find.text('Язык интерфейса'), findsOneWidget);
    expect(find.text('Автор'), findsOneWidget);
    expect(find.text('Репозиторий'), findsOneWidget);
    expect(find.text('Лицензия'), findsNothing);

    await tester.ensureVisible(find.text('История передач'));
    await tester.tap(find.text('История передач'));
    await tester.pumpAndSettle();
    expect(find.text('История передач пуста'), findsOneWidget);

    // Return back to SharePage
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    expect(find.text('Перетащите файлы, папки или текст сюда'), findsOneWidget);

    // Staging text switches dropzone into send workspace
    controller.setStagedText(
      title: 'Ссылка',
      body: 'https://example.com',
      type: TextType.url,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Ссылка'), findsOneWidget);
    expect(find.text('Нажмите на устройство для отправки'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('Onboarding page completes and enters main shell', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final backend = MockNearbyCoreBackend();
    backend.updateSettings(
      AppSettings.defaults().copyWith(
        onboardingCompleted: false,
        localeMode: 'ru',
      ),
    );
    final controller = NearbyController(backend: backend);
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Начать работу'), findsOneWidget);
    expect(find.text('Войти в аккаунт Google'), findsOneWidget);

    await tester.ensureVisible(find.text('Начать работу'));
    await tester.tap(find.text('Начать работу'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(controller.settings.onboardingCompleted, isTrue);
    expect(find.text('Перетащите файлы, папки или текст сюда'), findsOneWidget);

    controller.dispose();
  });

  test('DesktopShell.parseLaunchArgs recognizes --minimized and skips unknown flags', () {
    final parsed = DesktopShell.parseLaunchArgs([
      '--minimized',
      '--unknown-flag',
      'nonexistent_file_12345.bin',
    ]);
    expect(parsed.minimized, isTrue);
    expect(parsed.paths, isEmpty);
  });

  testWidgets('Completed transfer card renders actions and dismisses cleanly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final backend = _CompletingMockBackend();
    backend.updateSettings(
      AppSettings.defaults().copyWith(localeMode: 'ru'),
    );
    final controller = NearbyController(backend: backend);
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 220));

    expect(find.text('Получено от OnePlus 13'), findsAtLeastNWidgets(1));
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('Открыть папку'), findsOneWidget);
    expect(find.text('Готово'), findsOneWidget);

    await tester.tap(find.text('Готово'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Перетащите файлы, папки или текст сюда'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    controller.dispose();
  });
}

class _CompletingMockBackend extends MockNearbyCoreBackend {
  bool _emitted = false;

  @override
  List<CoreEvent> pollEvents() {
    if (_emitted) return const [];
    _emitted = true;
    return [
      CoreEvent(
        type: 'transfer_update',
        raw: {
          'event': 'transfer_update',
          'target': {
            'id': 42,
            'device_name': 'OnePlus 13',
            'device_type': 'phone',
            'is_known': true,
            'is_incoming': true,
            'for_self_share': true,
            'vendor_id': 0,
            'receive_disabled': false,
            'endpoint_id': 'ABCD',
            'medium': 'WIFI_LAN',
          },
          'metadata': {
            'share_target_id': 42,
            'status': 'complete',
            'progress': 1.0,
            'is_original': true,
            'is_final_status': true,
            'is_self_share': true,
            'transferred_bytes': 2048,
            'total_bytes': 2048,
            'transfer_speed': 0,
            'estimated_time_remaining': 0,
            'destination_directory': 'C:\\Users\\Test\\Downloads',
            'attachments': [
              {
                'kind': 'file',
                'id': 1,
                'file_name': 'photo.jpg',
                'size': 2048,
              },
            ],
          },
        },
      ),
    ];
  }
}
