import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/main.dart';

void main() {
  testWidgets('NearbyApp renders kequi navigation rail and switches tabs', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = NearbyController(backend: MockNearbyCoreBackend());
    await controller.start();

    await tester.pumpWidget(NearbyApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Quick Share'), findsOneWidget);
    expect(find.text('Обмен'), findsOneWidget);
    expect(find.text('История'), findsOneWidget);
    expect(find.text('Бэкап'), findsOneWidget);
    expect(find.text('Настройки'), findsOneWidget);

    // Switch visibility mode via ExpressiveConnectedButtons
    await tester.tap(find.text('Скрыто'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.visibility, VisibilityMode.noOne);

    // Switch to History tab
    await tester.tap(find.text('История'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('История передач пока пуста'), findsOneWidget);

    // Switch to Backup tab
    await tester.tap(find.text('Бэкап'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Синхронизация и бэкап'), findsOneWidget);

    // Switch to Settings tab
    await tester.tap(find.text('Настройки'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Аккаунт Google и облако'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('Onboarding page completes and enters main shell', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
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
    expect(find.text('Устройства рядом'), findsOneWidget);

    controller.dispose();
  });
}
