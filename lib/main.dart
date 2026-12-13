import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:kequi/kequi.dart';

import 'core/desktop_shell.dart';
import 'core/nearby_controller.dart';
import 'core/nearby_ffi.dart';
import 'ui/pages/backup_page.dart';
import 'ui/pages/history_page.dart';
import 'ui/pages/onboarding_page.dart';
import 'ui/pages/settings_page.dart';
import 'ui/pages/share_page.dart';
import 'ui/theme.dart';
import 'ui/widgets/transfer_request_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FloatingBar.load();
  LiquidToast.enabled = true;
  await DesktopShell.initializeWindow();

  final controller = NearbyController();
  await controller.start();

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
              title: 'Quick Share',
              debugShowCheckedModeBanner: false,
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

class _MainShell extends StatefulWidget {
  const _MainShell({required this.controller});

  final NearbyController controller;

  @override
  State<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<_MainShell> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final hasActive = ctrl.activeTransfers.isNotEmpty;
    final destinations = [
      KequiNavDestination(
        icon: Icons.near_me_rounded,
        label: 'Обмен',
        badge: hasActive,
      ),
      KequiNavDestination(
        icon: Icons.history_rounded,
        label: 'История',
      ),
      KequiNavDestination(
        icon: Icons.backup_rounded,
        label: 'Бэкап',
        badge: ctrl.pairingScanning,
      ),
      KequiNavDestination(
        icon: Icons.settings_rounded,
        label: 'Настройки',
      ),
    ];

    final pages = [
      SharePage(controller: ctrl),
      HistoryPage(controller: ctrl),
      BackupPage(controller: ctrl),
      SettingsPage(controller: ctrl),
    ];

    final width = MediaQuery.sizeOf(context).width;
    final useRail = width >= 640;

    if (useRail) {
      LiquidToast.source.value = KequiNavRail.width;
      return Scaffold(
        body: Row(
          children: [
            KequiNavRail(
              index: _tabIndex,
              destinations: destinations,
              onTap: (i) => setState(() => _tabIndex = i),
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: Theme.of(context).colorScheme.outlineVariant.withValues(
                    alpha: 0.45,
                  ),
            ),
            Expanded(
              child: KequiDesktopTabSwitcher(
                index: _tabIndex,
                children: pages,
              ),
            ),
          ],
        ),
      );
    }

    LiquidToast.source.value = null;
    return Scaffold(
      body: KequiDesktopTabSwitcher(
        index: _tabIndex,
        children: pages,
      ),
      bottomNavigationBar: KequiBottomNav(
        index: _tabIndex,
        destinations: destinations,
        onTap: (i) => setState(() => _tabIndex = i),
      ),
    );
  }
}
