import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.controller});

  final NearbyController controller;

  @override
  Widget build(BuildContext context) {
    final items = controller.history;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ExpressivePage(
      title: 'История',
      largeTitle: false,
      actions: [
        if (items.isNotEmpty)
          TextButton.icon(
            onPressed: controller.clearHistory,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Очистить'),
          ),
        const SizedBox(width: 8),
      ],
      children: [
        DesktopPageLayout(
          maxWidth: DesktopBreakpoints.serversContentMaxWidth,
          padding: EdgeInsets.zero,
          child: items.isEmpty
              ? ExpressiveCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 40,
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.history_rounded,
                        size: 40,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(height: ExpressiveSpacing.medium),
                      Text(
                        'История передач пока пуста',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Здесь появятся все отправленные и полученные файлы, ссылки и сети Wi-Fi.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : ExpressiveGroup(
                  children: [
                    for (final item in items) _HistoryTile(item: item),
                  ],
                ),
        ),
      ],
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item});

  final TransferHistoryItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dt = DateTime.fromMillisecondsSinceEpoch(item.timestampMs).toLocal();
    final timeLabel =
        '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

    final ok = item.status == TransferStatus.complete;
    final firstText = item.attachments
        .where((a) => a.kind == 'text' && (a.textBody?.isNotEmpty ?? false))
        .firstOrNull;
    final firstWifi = item.attachments
        .where((a) => a.kind == 'wifi_credentials')
        .firstOrNull;

    return ExpressiveGroupTile(
      onTap: item.destinationDirectory != null
          ? () => DesktopShell.openPathInFileManager(item.destinationDirectory!)
          : null,
      child: Row(
        children: [
          ExpressiveIconBadge(
            icon: item.isIncoming
                ? Icons.download_rounded
                : Icons.upload_rounded,
            background: ok ? null : cs.errorContainer,
            foreground: ok ? null : cs.onErrorContainer,
            accent: item.isIncoming
                ? ExpressiveAccent.primary
                : ExpressiveAccent.secondary,
          ),
          const SizedBox(width: ExpressiveSpacing.large),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.isIncoming ? 'От' : 'Кому'}: ${item.peerName}',
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  '${item.status.label} · ${item.attachments.length} влож. · ${formatBytes(item.totalBytes)} · $timeLabel',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (firstText != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      firstText.textBody!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.primary,
                      ),
                    ),
                  ),
                if (firstWifi != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Wi-Fi: ${firstWifi.ssid} ${firstWifi.password != null ? '(пароль получен)' : '(открытая)'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.tertiary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (firstText != null)
            IconButton(
              tooltip: 'Скопировать текст',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: firstText.textBody!));
                LiquidToast.show(
                  const LiquidToast(
                    icon: Icons.check_rounded,
                    message: Text('Текст скопирован'),
                  ),
                );
              },
            ),
          if (firstWifi?.password != null)
            IconButton(
              tooltip: 'Скопировать пароль Wi-Fi',
              icon: const Icon(Icons.wifi_password_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: firstWifi!.password!));
                LiquidToast.show(
                  const LiquidToast(
                    icon: Icons.check_rounded,
                    message: Text('Пароль Wi-Fi скопирован'),
                  ),
                );
              },
            ),
          if (item.destinationDirectory != null)
            IconButton(
              tooltip: 'Открыть папку',
              icon: const Icon(Icons.folder_open_rounded),
              onPressed: () =>
                  DesktopShell.openPathInFileManager(item.destinationDirectory!),
            ),
        ],
      ),
    );
  }
}
