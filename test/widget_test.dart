import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

    final controller = NearbyController(backend: MockNearbyCoreBackend());
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 150));

    // Main screen: device name, visibility pill, full dropzone
    expect(find.text('Nearby Desktop'), findsOneWidget);
    expect(find.text('Все рядом'), findsOneWidget);
    expect(find.text('Перетащите файлы или папки'), findsOneWidget);
    expect(find.text('Выбрать'), findsOneWidget);

    // Open visibility dialog via top-bar pill and switch to Hidden
    await tester.tap(find.text('Все рядом'));
    await tester.pumpAndSettle();
    expect(find.text('Кто может отправлять вам файлы'), findsOneWidget);

    await tester.tap(find.text('Скрыто'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    expect(controller.settings.visibility, VisibilityMode.noOne);
    expect(find.text('Скрыто'), findsOneWidget);

    // Open Settings via top-bar gear icon
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    expect(find.text('Имя устройства'), findsOneWidget);
    expect(find.text('Видимость устройства'), findsOneWidget);
    expect(find.text('Сохранять полученные файлы в'), findsOneWidget);
    expect(find.text('Запускать автоматически при входе'), findsOneWidget);
    expect(find.text('Отправлять данные диагностики'), findsOneWidget);
    expect(find.text('О приложении Quick Share'), findsOneWidget);

    // Expand About Quick Share and navigate to History
    await tester.ensureVisible(find.text('О приложении Quick Share'));
    await tester.tap(find.text('О приложении Quick Share'));
    await tester.pumpAndSettle();
    expect(find.text('Войти в аккаунт Google'), findsOneWidget);

    await tester.ensureVisible(find.text('История передач'));
    await tester.tap(find.text('История передач'));
    await tester.pumpAndSettle();
    expect(find.text('История передач пока пуста'), findsOneWidget);

    // Return back to SharePage
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    expect(find.text('Перетащите файлы или папки'), findsOneWidget);

    // Staging text switches dropzone into send workspace
    controller.setStagedText(
      title: 'Ссылка',
      body: 'https://example.com',
      type: TextType.url,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Готово к отправке'), findsOneWidget);
    expect(find.text('Устройства рядом'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('Onboarding page completes and enters main shell', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final backend = MockNearbyCoreBackend();
    backend.updateSettings(
      AppSettings.defaults().copyWith(onboardingCompleted: false),
    );
    final controller = NearbyController(backend: backend);
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Начать работу'), findsOneWidget);

    // Tapping Google Sign-In on onboarding opens OAuth setup when unconfigured
    await tester.ensureVisible(find.text('Войти в аккаунт Google'));
    await tester.tap(find.text('Войти в аккаунт Google'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Настройка входа Google OAuth 2.0'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.ensureVisible(find.text('Начать работу'));
    await tester.tap(find.text('Начать работу'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(controller.settings.onboardingCompleted, isTrue);
    expect(find.text('Перетащите файлы или папки'), findsOneWidget);

    controller.dispose();
  });
}
