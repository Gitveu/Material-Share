import 'dart:async';
import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kequi/kequi.dart';

import 'core/app_strings.dart';
import 'core/desktop_shell.dart';
import 'core/models.dart';
import 'core/nearby_controller.dart';
import 'core/nearby_ffi.dart';
import 'core/update_service.dart';
import 'ui/pages/onboarding_page.dart';
import 'ui/pages/share_page.dart';
import 'ui/theme.dart';
import 'ui/widgets/transfer_request_dialog.dart';
import 'ui/widgets/update_dialog.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final parsed = DesktopShell.parseLaunchArgs(args);

  // If another instance is already running, forward CLI file args & focus it.
  final forwarded = await DesktopShell.tryForwardToRunningInstance(
    filePaths: parsed.paths,
    showWindow: !parsed.minimized || parsed.paths.isNotEmpty,
  );
  if (forwarded) {
    exit(0);
  }

  await FloatingBar.load();
  LiquidToast.enabled = true;
  await DesktopShell.initializeWindow(
    startMinimized: parsed.minimized && parsed.paths.isEmpty,
  );

  final controller = NearbyController();
  await controller.start();
  await DesktopShell.syncThemeMode(controller.settings.themeMode);

  if (parsed.paths.isNotEmpty) {
    controller.addFiles(parsed.paths);
  }
  final startedHidden = parsed.minimized && parsed.paths.isEmpty;
  if (startedHidden) {
    controller.setWindowVisible(false);
    unawaited(DesktopShell.trimMemory());
  }

  await DesktopShell.startSingleInstanceServer(
    onMessage: (files, showWindow) {
      if (files.isNotEmpty) {
        controller.addFiles(files);
      }
      if (showWindow) {
        DesktopShell.showAndFocus();
      }
    },
  );

  await DesktopShell.configureTray(
    minimizeToTray: controller.settings.minimizeToTray,
    visibility: controller.settings.visibility,
    localeMode: controller.settings.localeMode,
    onShow: DesktopShell.showAndFocus,
    onSetVisibility: (mode) => controller.setVisibility(mode),
    onTempEveryone: () => controller.setVisibility(
      VisibilityMode.everyone,
      temporarySeconds: 600,
    ),
    onQuit: () async {
      controller.dispose();
      await DesktopShell.quitApp();
    },
    onWindowVisibilityChanged: controller.setWindowVisible,
  );

  runApp(NearbyApp(controller: controller));
}

class NearbyApp extends StatefulWidget {
  const NearbyApp({
    super.key,
    required this.controller,
  });

  final NearbyController controller;

  factory NearbyApp.forTest({NearbyCoreBackend? backend}) {
    final c = NearbyController(backend: backend ?? MockNearbyCoreBackend());
    c.start();
    return NearbyApp(controller: c);
  }

  @override
  State<NearbyApp> createState() => _NearbyAppState();
}

class _NearbyAppState extends State<NearbyApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final s = widget.controller.settings;
        final mode = switch (s.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        final seed = Color(s.seedColorArgb);

        return DynamicColorBuilder(
          builder: (lightDynamic, darkDynamic) {
            final lightTheme = buildNearbyTheme(
              brightness: Brightness.light,
              dynamicScheme: s.useDynamicColor ? lightDynamic : null,
              seedColor: seed,
            );
            final darkTheme = buildNearbyTheme(
              brightness: Brightness.dark,
              dynamicScheme: s.useDynamicColor ? darkDynamic : null,
              seedColor: seed,
            );

            return MaterialApp(
              navigatorKey: _navigatorKey,
              title: 'Material Share',
              debugShowCheckedModeBanner: false,
              locale: AppStrings.localeForMode(s.localeMode),
              supportedLocales: const [
                Locale('en'),
                Locale('ru'),
              ],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              themeMode: mode,
              theme: lightTheme,
              darkTheme: darkTheme,
              builder: (context, child) => FloatingBarScope(
                style: LiquidBarStyle.mainland,
                child: LiquidToastHost(
                  child: _ControllerEffectsHost(
                    controller: widget.controller,
                    navigatorKey: _navigatorKey,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
              home: s.onboardingCompleted
                  ? _MainShell(controller: widget.controller)
                  : OnboardingPage(controller: widget.controller),
            );
          },
        );
      },
    );
  }
}

/// Global listener mounted inside `MaterialApp` + `LiquidToastHost` so toasts
/// and incoming transfer dialogs work on both `OnboardingPage` and `_MainShell`.
class _ControllerEffectsHost extends StatefulWidget {
  const _ControllerEffectsHost({
    required this.controller,
    required this.navigatorKey,
    required this.child,
  });

  final NearbyController controller;
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<_ControllerEffectsHost> createState() => _ControllerEffectsHostState();
}

class _ControllerEffectsHostState extends State<_ControllerEffectsHost> {
  int? _shownDialogTargetId;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleControllerEffects);
    if (DesktopShell.isWindowInitialized) {
      unawaited(_checkStartupUpdates());
    }
  }

  Future<void> _checkStartupUpdates() async {
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    final info = await UpdateService.checkForUpdate();
    if (!mounted || info == null || !info.hasNewVersion) return;
    final navCtx = widget.navigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;
    await autoPromptForUpdate(navCtx, info, controller: widget.controller);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerEffects);
    super.dispose();
  }

  void _handleControllerEffects() {
    if (!mounted) return;
    final ctrl = widget.controller;

    if (ctrl.lastError != null) {
      final msg = ctrl.lastError!;
      ctrl.clearMessages();
      LiquidToast.show(
        LiquidToast(
          icon: Icons.error_outline_rounded,
          color: Theme.of(context).colorScheme.error,
          ink: Theme.of(context).colorScheme.onError,
          message: Text(msg),
        ),
      );
    } else if (ctrl.lastInfo != null) {
      final msg = ctrl.lastInfo!;
      ctrl.clearMessages();
      LiquidToast.show(
        LiquidToast(
          icon: Icons.check_circle_outline_rounded,
          message: Text(msg),
        ),
      );
    }

    final req = ctrl.currentIncomingRequest;
    if (req == null && _shownDialogTargetId != null) {
      final navState = widget.navigatorKey.currentState;
      _shownDialogTargetId = null;
      if (navState != null && navState.canPop()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && navState.canPop()) {
            navState.pop();
          }
        });
      }
      return;
    }
    if (req != null && _shownDialogTargetId != req.target.id) {
      _shownDialogTargetId = req.target.id;
      DesktopShell.showAndFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final navCtx = widget.navigatorKey.currentContext;
        if (!mounted || navCtx == null) return;
        if (ctrl.currentIncomingRequest?.target.id != req.target.id) {
          _shownDialogTargetId = null;
          return;
        }
        await showDialog<void>(
          context: navCtx,
          barrierDismissible: false,
          builder: (ctx) => TransferRequestDialog(
            request: req,
            onAccept: () {
              ctrl.acceptTransfer(req.target.id);
              Navigator.of(ctx).pop();
            },
            onReject: () {
              ctrl.rejectTransfer(req.target.id);
              Navigator.of(ctx).pop();
            },
          ),
        );
        if (mounted && _shownDialogTargetId == req.target.id) {
          _shownDialogTargetId = null;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _MainShell extends StatelessWidget {
  const _MainShell({required this.controller});

  final NearbyController controller;

  @override
  Widget build(BuildContext context) {
    LiquidToast.source.value = null;
    return SharePage(controller: controller);
  }
}
