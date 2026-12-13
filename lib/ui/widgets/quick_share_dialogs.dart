import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';

/// Shared 1-click Google Sign-In trigger.
Future<void> triggerGoogleSignIn(
  BuildContext context,
  NearbyController controller,
) async {
  await controller.signInWithGoogle();
}

/// 1:1 equivalent of Quick Share's `/visibility_dialog`, shared by the top-bar
/// visibility dropdown pill and Settings -> Device visibility.
Future<void> showVisibilityDialog(
  BuildContext context,
  NearbyController controller,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _VisibilityDialog(controller: controller),
  );
}

class _VisibilityDialog extends StatefulWidget {
  const _VisibilityDialog({required this.controller});

  final NearbyController controller;

  @override
  State<_VisibilityDialog> createState() => _VisibilityDialogState();
}

class _VisibilityDialogState extends State<_VisibilityDialog> {
  late VisibilityMode _selected = widget.controller.settings.visibility;
  late bool _temporary10Min =
      widget.controller.settings.visibility == VisibilityMode.everyone &&
          widget.controller.highVisibilityRemaining != null;

  void _apply() {
    widget.controller.setVisibility(
      _selected,
      temporarySeconds:
          _selected == VisibilityMode.everyone && _temporary10Min ? 600 : 0,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final modes = const [
      VisibilityMode.everyone,
      VisibilityMode.allContacts,
      VisibilityMode.yourDevices,
      VisibilityMode.noOne,
    ];

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      title: Text(tr.visibilityDropdownHint),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpressiveGroup(
              outerCorner: 16,
              innerCorner: 4,
              spacing: 2,
              children: [
                for (final mode in modes)
                  ExpressiveGroupTile(
                    color: _selected == mode
                        ? cs.primaryContainer.withValues(alpha: 0.35)
                        : cs.surfaceContainer,
                    onTap: () => setState(() => _selected = mode),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _selected == mode
                                ? cs.primary
                                : cs.surfaceContainerHigh,
                          ),
                          child: Icon(
                            iconForVisibility(mode.wireName),
                            size: 18,
                            color: _selected == mode
                                ? cs.onPrimary
                                : cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                tr.visibilityLabel(mode),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                tr.visibilitySubtitle(mode),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          _selected == mode
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          size: 20,
                          color: _selected == mode
                              ? cs.primary
                              : cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            if (_selected == VisibilityMode.everyone) ...[
              const SizedBox(height: 12),
              ExpressiveGroup(
                outerCorner: 16,
                innerCorner: 4,
                children: [
                  ExpressiveGroupTile(
                    color: cs.surfaceContainer,
                    onTap: () =>
                        setState(() => _temporary10Min = !_temporary10Min),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.timer_outlined,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                                Text(
                                  tr.onlyFor10Minutes,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  tr.fallbackVisibilityHint(
                                    widget.controller.settings.fallbackVisibility,
                                  ),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: _temporary10Min,
                            onChanged: (v) =>
                                setState(() => _temporary10Min = v),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr.cancel),
          ),
          FilledButton(
            onPressed: _apply,
            child: Text(tr.done),
          ),
        ],
    );
  }
}

/// 1:1 equivalent of Quick Share's `/account_menu` popover dialog.
Future<void> showAccountDialog(
  BuildContext context,
  NearbyController controller, {
  required VoidCallback onOpenHistory,
  required VoidCallback onOpenBackup,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: controller,
      builder: (ctx, _) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        final tr = AppStrings.of(ctx);
        final acc = controller.account;

        return AlertDialog(
          titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 8),
          contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          title: Row(
            children: [
              Expanded(child: Text(tr.googleAccountTitle)),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (acc != null) ...[
                  ExpressiveGroup(
                    outerCorner: 16,
                    innerCorner: 4,
                    spacing: 2,
                    children: [
                      ExpressiveGroupTile(
                        color: cs.surfaceContainer,
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            _AccountAvatar(account: acc, radius: 22),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    acc.displayName,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    acc.email,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      ExpressiveGroupTile(
                        color: cs.surfaceContainer,
                        onTap: () => controller.syncCloudNow(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.sync_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(tr.syncCertsTitle),
                            ),
                          ],
                        ),
                      ),
                      ExpressiveGroupTile(
                        color: cs.surfaceContainer,
                        onTap: () {
                          controller.signOut();
                          Navigator.of(ctx).pop();
                        },
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.logout_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: Text(tr.signOutAccount)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  ExpressiveCard(
                    color: cs.surfaceContainer,
                    corner: 16,
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          tr.googleSignInHeading,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          tr.googleSignInDesc,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: () async {
                            Navigator.of(ctx).pop();
                            await triggerGoogleSignIn(context, controller);
                          },
                          icon: const Icon(Icons.login_rounded, size: 18),
                          label: Text(tr.signInGoogleTitle),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                ExpressiveGroup(
                  outerCorner: 16,
                  innerCorner: 4,
                  spacing: 2,
                  children: [
                    ExpressiveGroupTile(
                      color: cs.surfaceContainer,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onOpenHistory();
                      },
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: Text(tr.historyTitle)),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                    ExpressiveGroupTile(
                      color: cs.surfaceContainer,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onOpenBackup();
                      },
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.backup_outlined,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: Text(tr.backupTitle)),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Circular account avatar with photo, initial letter fallback, or signed-out icon.
class _AccountAvatar extends StatelessWidget {
  const _AccountAvatar({required this.account, this.radius = 17});

  final AccountInfo? account;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final acc = account;
    if (acc == null) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: cs.surfaceContainerHigh,
        child: Icon(
          Icons.person_outline_rounded,
          size: radius * 1.15,
          color: cs.onSurfaceVariant,
        ),
      );
    }

    final initial = (acc.displayName.isNotEmpty
            ? acc.displayName
            : (acc.email.isNotEmpty ? acc.email : 'G'))
        .characters
        .first
        .toUpperCase();
    final hasPhoto = acc.pictureUrl != null && acc.pictureUrl!.isNotEmpty;

    return CircleAvatar(
      radius: radius,
      backgroundColor: cs.primaryContainer,
      foregroundImage: hasPhoto ? NetworkImage(acc.pictureUrl!) : null,
      onForegroundImageError: hasPhoto ? (_, _) {} : null,
      child: Text(
        initial,
        style: TextStyle(
          color: cs.onPrimaryContainer,
          fontWeight: FontWeight.w600,
          fontSize: radius * 0.85,
        ),
      ),
    );
  }
}

/// Public wrapper for the circular account avatar used in the top bar.
class AccountAvatarButton extends StatelessWidget {
  const AccountAvatarButton({
    super.key,
    required this.account,
    required this.onTap,
  });

  final AccountInfo? account;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tr = AppStrings.of(context);
    final acc = account;
    return Tooltip(
      message: acc != null
          ? '${acc.displayName}\n${acc.email}'
          : tr.signInGoogleTitle,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: _AccountAvatar(account: acc, radius: 16),
          ),
        ),
      ),
    );
  }
}

/// Clean diagnostics & network status dialog opened from `?` or Settings.
Future<void> showDiagnosticsDialog(
  BuildContext context,
  NearbyController controller,
) async {
  final dump = controller.dumpDiagnostics();
  final radio = controller.radio;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final cs = theme.colorScheme;
      final tr = AppStrings.of(ctx);
      return AlertDialog(
        title: Text(tr.networkDiagnosticsTitle),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StatStrip(
                fill: true,
                metrics: [
                  StatMetric(
                    icon: Icons.wifi_rounded,
                    label: tr.networkLabel,
                    value: radio.localIps.isEmpty
                        ? tr.offlineLabel
                        : radio.localIps.first,
                    template: '255.255.255.255',
                  ),
                  StatMetric(
                    icon: Icons.lan_rounded,
                    label: tr.tcpPortLabel,
                    value: radio.listeningPort > 0
                        ? ':${radio.listeningPort}'
                        : '—',
                    template: ':65535',
                  ),
                  StatMetric(
                    icon: Icons.bluetooth_rounded,
                    label: 'Bluetooth',
                    value: radio.bluetoothEnabled ? tr.readyLabel : tr.offLabel,
                    template: tr.readyLabel,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      dump,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        height: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final ok = await DesktopShell.openSystemSettings('network');
              if (!ok) {
                final deName = Platform.isLinux
                    ? DesktopShell.detectLinuxDesktopEnvironment().displayName
                    : Platform.operatingSystem;
                LiquidToast.show(
                  LiquidToast(
                    icon: Icons.info_outline_rounded,
                    message: Text(tr.osSettingsUnavailable(deName)),
                  ),
                );
              }
            },
            child: Text(tr.osNetworkSettingsShort),
          ),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: dump));
              LiquidToast.show(
                LiquidToast(
                  icon: Icons.check_rounded,
                  message: Text(tr.dumpCopiedClipboard),
                ),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: Text(tr.copyAction),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr.close),
          ),
        ],
      );
    },
  );
}
