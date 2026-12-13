import 'package:flutter/material.dart';
import 'package:kequi/kequi.dart';

/// Builds Material 3 Expressive themes powered directly by `packages/kequi`.
ThemeData buildNearbyTheme({
  required Brightness brightness,
  ColorScheme? dynamicScheme,
  required Color seedColor,
  IconShape iconShape = IconShape.square,
}) {
  final scheme = dynamicScheme ??
      ColorScheme.fromSeed(
        seedColor: seedColor,
        brightness: brightness,
      );

  final textTheme = buildExpressiveTextTheme(brightness);
  final components = buildExpressiveComponentThemes(scheme);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    textTheme: textTheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: components.appBar,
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
    popupMenuTheme: components.popupMenu,
    segmentedButtonTheme: components.segmentedButton,
    progressIndicatorTheme: components.progressIndicator,
    sliderTheme: components.slider,
    extensions: [
      ExpressiveIconShapeTheme(shape: iconShape),
    ],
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
      'everyone' => Icons.public_rounded,
      'all_contacts' => Icons.contacts_rounded,
      'selected_contacts' => Icons.group_rounded,
      'your_devices' => Icons.devices_rounded,
      _ => Icons.visibility_off_rounded,
    };
