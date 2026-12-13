import 'package:material_ui/material_ui.dart';
import 'package:kequi/kequi.dart';

/// Default Quick Share Google Blue seed color.
const int kQuickShareSeedArgb = 0xFF1A73E8;

/// Builds Material 3 Expressive themes powered by `packages/kequi`,
/// calibrated to match official Google Quick Share's calm neutral charcoal
/// dark palette and crisp light palette by default.
ThemeData buildNearbyTheme({
  required Brightness brightness,
  ColorScheme? dynamicScheme,
  required Color seedColor,
  IconShape iconShape = IconShape.square,
}) {
  final ColorScheme scheme;
  if (dynamicScheme != null) {
    scheme = dynamicScheme;
  } else if (seedColor.toARGB32() == kQuickShareSeedArgb) {
    scheme = _quickShareColorScheme(brightness);
  } else {
    scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
  }

  final textTheme = buildExpressiveTextTheme(brightness);
  final components = buildExpressiveComponentThemes(scheme);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    textTheme: textTheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: components.appBar.copyWith(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    cardTheme: components.card,
    dialogTheme: components.dialog,
    bottomSheetTheme: components.sheet,
    snackBarTheme: components.snackBar,
    chipTheme: components.chip,
    filledButtonTheme: components.filledButton,
    outlinedButtonTheme: components.outlinedButton,
    textButtonTheme: components.textButton,
    floatingActionButtonTheme: components.fab,
    navigationBarTheme: components.navigationBar,
    listTileTheme: components.listTile,
    inputDecorationTheme: components.inputDecoration,
    popupMenuTheme: components.popupMenu.copyWith(
      color: scheme.surfaceContainerHigh,
    ),
    segmentedButtonTheme: components.segmentedButton,
    progressIndicatorTheme: components.progressIndicator,
    sliderTheme: components.slider,
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.onPrimary;
        }
        return scheme.outline;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primary;
        }
        return scheme.surfaceContainerHighest;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return Colors.transparent;
        }
        return scheme.outline;
      }),
    ),
    extensions: [
      ExpressiveIconShapeTheme(shape: iconShape),
    ],
  );
}

ColorScheme _quickShareColorScheme(Brightness brightness) {
  final base = ColorScheme.fromSeed(
    seedColor: const Color(kQuickShareSeedArgb),
    brightness: brightness,
  );

  if (brightness == Brightness.dark) {
    return base.copyWith(
      primary: const Color(0xFFA8C7FA),
      onPrimary: const Color(0xFF062E6F),
      primaryContainer: const Color(0xFF0842A0),
      onPrimaryContainer: const Color(0xFFD3E3FD),
      secondary: const Color(0xFFC2E7FF),
      onSecondary: const Color(0xFF003355),
      secondaryContainer: const Color(0xFF3C4043),
      onSecondaryContainer: const Color(0xFFE3E3E3),
      tertiary: const Color(0xFF81C995),
      onTertiary: const Color(0xFF0D3818),
      tertiaryContainer: const Color(0xFF1E4628),
      onTertiaryContainer: const Color(0xFFC4EED0),
      surface: const Color(0xFF1F2022),
      surfaceContainerLowest: const Color(0xFF18191B),
      surfaceContainerLow: const Color(0xFF28292C),
      surfaceContainer: const Color(0xFF323336),
      surfaceContainerHigh: const Color(0xFF3A3C40),
      surfaceContainerHighest: const Color(0xFF44464B),
      onSurface: const Color(0xFFE8EAED),
      onSurfaceVariant: const Color(0xFFBDC1C6),
      outline: const Color(0xFF8E918F),
      outlineVariant: const Color(0xFF5F6368),
    );
  }

  return base.copyWith(
    primary: const Color(0xFF1A73E8),
    onPrimary: const Color(0xFFFFFFFF),
    primaryContainer: const Color(0xFFD3E3FD),
    onPrimaryContainer: const Color(0xFF041E49),
    secondary: const Color(0xFF185ABC),
    onSecondary: const Color(0xFFFFFFFF),
    secondaryContainer: const Color(0xFFE8F0FE),
    onSecondaryContainer: const Color(0xFF174EA6),
    surface: const Color(0xFFFFFFFF),
    surfaceContainerLowest: const Color(0xFFFFFFFF),
    surfaceContainerLow: const Color(0xFFF8F9FA),
    surfaceContainer: const Color(0xFFF1F3F4),
    surfaceContainerHigh: const Color(0xFFE8EAED),
    surfaceContainerHighest: const Color(0xFFDADCE0),
    onSurface: const Color(0xFF1F1F1F),
    onSurfaceVariant: const Color(0xFF5F6368),
    outline: const Color(0xFF747775),
    outlineVariant: const Color(0xFFC4C7C5),
  );
}

IconData iconForDeviceType(String typeName) => switch (typeName) {
      'phone' => Icons.smartphone_rounded,
      'tablet' => Icons.tablet_android_rounded,
      'laptop' => Icons.laptop_rounded,
      'car' => Icons.directions_car_rounded,
      'foldable' => Icons.devices_fold_rounded,
      'xr' => Icons.view_in_ar_rounded,
      _ => Icons.devices_other_rounded,
    };

IconData iconForVisibility(String wireName) => switch (wireName) {
      'everyone' => Icons.people_alt_outlined,
      'all_contacts' => Icons.contacts_outlined,
      'selected_contacts' => Icons.group_outlined,
      'your_devices' => Icons.devices_rounded,
      _ => Icons.visibility_off_outlined,
    };
