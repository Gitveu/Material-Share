import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nearby_share/core/app_strings.dart';
import 'package:nearby_share/core/models.dart';
import 'package:nearby_share/core/nearby_controller.dart';
import 'package:nearby_share/core/nearby_ffi.dart';
import 'package:nearby_share/main.dart';

void main() {
  group('AppStrings localization', () {
    test('localeForMode resolves ru, en, and system cleanly', () {
      expect(AppStrings.localeForMode('ru'), const Locale('ru'));
      expect(AppStrings.localeForMode('en'), const Locale('en'));
      expect(AppStrings.localeForMode('system'), isNull);
      expect(AppStrings.localeForMode('unknown'), isNull);
    });

    test('covers all VisibilityMode, TransferStatus, and WifiSecurityType values in RU and EN', () {
      for (final mode in VisibilityMode.values) {
        expect(AppStrings.ru.visibilityLabel(mode), isNotEmpty);
        expect(AppStrings.en.visibilityLabel(mode), isNotEmpty);
        expect(AppStrings.ru.visibilitySubtitle(mode), isNotEmpty);
        expect(AppStrings.en.visibilitySubtitle(mode), isNotEmpty);
        expect(
          AppStrings.ru.visibilityLabel(mode),
          isNot(AppStrings.en.visibilityLabel(mode)),
        );
      }

      for (final status in TransferStatus.values) {
        expect(AppStrings.ru.transferStatusLabel(status), isNotEmpty);
        expect(AppStrings.en.transferStatusLabel(status), isNotEmpty);
      }

      for (final sec in WifiSecurityType.values) {
        expect(AppStrings.ru.wifiSecurityLabel(sec), isNotEmpty);
        expect(AppStrings.en.wifiSecurityLabel(sec), isNotEmpty);
      }
    });
  });

  group('SettingsPage language, theme, and toggles', () {
    testWidgets('switching language between RU, EN, and System updates UI live', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1000, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final backend = MockNearbyCoreBackend();
      backend.updateSettings(AppSettings.defaults().copyWith(localeMode: 'ru'));
      final controller = NearbyController(backend: backend);
      await controller.start();

      await tester.pumpWidget(NearbyApp(controller: controller));
      await tester.pump(const Duration(milliseconds: 120));

      // Open Settings (Russian)
      await tester.tap(find.byTooltip('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);

      // Expand About Material Share to reach Language & Appearance group
      await tester.ensureVisible(find.text('О приложении Material Share'));
      await tester.tap(find.text('О приложении Material Share'));
      await tester.pumpAndSettle();
      expect(find.text('Язык интерфейса'), findsOneWidget);

      // Switch to English
      await tester.ensureVisible(find.text('English'));
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();

      expect(controller.settings.localeMode, 'en');
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Interface language'), findsOneWidget);
      expect(find.text('Device name'), findsOneWidget);
      expect(find.text('Palette accent'), findsOneWidget);

      // Switch back to System (first 'System' segment belongs to Interface language)
      await tester.ensureVisible(find.text('System').first);
      await tester.tap(find.text('System').first);
      await tester.pumpAndSettle();
      expect(controller.settings.localeMode, 'system');

      // Switch explicitly back to Russian
      await tester.ensureVisible(find.text('Русский'));
      await tester.tap(find.text('Русский'));
      await tester.pumpAndSettle();
      expect(controller.settings.localeMode, 'ru');
      expect(find.text('Настройки'), findsOneWidget);

      controller.dispose();
    });

    testWidgets('selecting theme mode, palette accent, and toggles persists settings', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1000, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final backend = MockNearbyCoreBackend();
      backend.updateSettings(
        AppSettings.defaults().copyWith(
          localeMode: 'en',
          useDynamicColor: true,
          launchOnStartup: false,
          autoAcceptSelfShare: true,
        ),
      );
      final controller = NearbyController(backend: backend);
      await controller.start();

      await tester.pumpWidget(NearbyApp(controller: controller));
      await tester.pump(const Duration(milliseconds: 120));

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      // Toggle autostart & auto-accept
      await tester.tap(find.text('Launch automatically at sign-in'));
      await tester.pumpAndSettle();
      expect(controller.settings.launchOnStartup, isTrue);

      await tester.tap(find.text('Auto-accept from your devices'));
      await tester.pumpAndSettle();
      expect(controller.settings.autoAcceptSelfShare, isFalse);

      // Expand advanced section
      await tester.ensureVisible(find.text('About Material Share'));
      await tester.tap(find.text('About Material Share'));
      await tester.pumpAndSettle();

      // Switch theme to Dark
      await tester.ensureVisible(find.text('Dark'));
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(controller.settings.themeMode, 'dark');

      // Pick Sage palette seed -> disables dynamic color
      await tester.ensureVisible(find.text('Sage'));
      await tester.tap(find.text('Sage'));
      await tester.pumpAndSettle();
      expect(controller.settings.useDynamicColor, isFalse);
      expect(controller.settings.seedColorArgb, 0xFF3E8E6E);

      controller.dispose();
    });
  });
}
