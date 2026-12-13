import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';
import 'oauth_setup_dialog.dart';

/// Shared 1-click Google Sign-In trigger with automatic fallback to OAuth setup.
Future<void> triggerGoogleSignIn(
  BuildContext context,
  NearbyController controller,
) async {
  final result = await controller.signInWithGoogle();
  if (!context.mounted) return;
  if (result == SignInTriggerResult.needsOAuthConfig) {
    final saved = await OAuthSetupDialog.show(
      context,
      controller,
      proceedToSignIn: true,
    );
    if (saved && context.mounted) {
      await controller.signInWithGoogle();
    }
  }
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
      title: const Text('Кто может отправлять вам файлы'),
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
                                mode.label,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                mode.description,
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
                                'Только на 10 минут',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                'Затем вернуться к режиму «${widget.controller.settings.fallbackVisibility.label}»',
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
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _apply,
          child: const Text('Готово'),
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
        final acc = controller.account;

        return AlertDialog(
          titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 8),
          contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          title: Row(
            children: [
              const Expanded(child: Text('Аккаунт Google')),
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
                            const Expanded(
                              child: Text('Синхронизировать сертификаты'),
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
                            const Expanded(child: Text('Выйти из аккаунта')),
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
                          'Вход в аккаунт Google',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Для автоматического приёма с ваших устройств и обмена с контактами.',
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
                          label: const Text('Войти в аккаунт Google'),
                        ),
                        const SizedBox(height: 6),
                        TextButton(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            OAuthSetupDialog.show(context, controller);
                          },
                          child: const Text('Настройки OAuth 2.0 Client'),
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
                          const Expanded(child: Text('История передач')),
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
                          const Expanded(child: Text('Синхронизация и бэкап')),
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
    final acc = account;
    return Tooltip(
      message: acc != null
          ? '${acc.displayName}\n${acc.email}'
          : 'Войти в аккаунт Google',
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
      return AlertDialog(
        title: const Text('Состояние сети и диагностика'),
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
                    label: 'Сеть',
                    value: radio.localIps.isEmpty
                        ? 'Офлайн'
                        : radio.localIps.first,
                    template: '255.255.255.255',
                  ),
                  StatMetric(
                    icon: Icons.lan_rounded,
                    label: 'Порт TCP',
                    value: radio.listeningPort > 0
                        ? ':${radio.listeningPort}'
                        : '—',
                    template: ':65535',
                  ),
                  StatMetric(
                    icon: Icons.bluetooth_rounded,
                    label: 'Bluetooth',
                    value: radio.bluetoothEnabled ? 'Готов' : 'Выкл',
                    template: 'Готов',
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
            onPressed: () => DesktopShell.openSystemSettings('network'),
            child: const Text('Настройки сети ОС'),
          ),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: dump));
              LiquidToast.show(
                const LiquidToast(
                  icon: Icons.check_rounded,
                  message: Text('Дамп скопирован в буфер обмена'),
                ),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Копировать'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      );
    },
  );
}
