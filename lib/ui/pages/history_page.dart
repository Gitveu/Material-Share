import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.controller});

  final NearbyController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final items = controller.history;
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final tr = AppStrings.of(context);

        return Scaffold(
          backgroundColor: cs.surface,
          appBar: AppBar(
            backgroundColor: cs.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            toolbarHeight: 64,
            leading: IconButton(
              tooltip: tr.back,
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            title: Text(
              tr.historyTitle,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w400,
                fontSize: 22,
                color: cs.onSurface,
              ),
            ),
            actions: [
              if (items.isNotEmpty)
                TextButton.icon(
                  onPressed: controller.clearHistory,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: Text(tr.clear),
                ),
              const SizedBox(width: 12),
            ],
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: items.isEmpty
                    ? Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 48,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.history_rounded,
                              size: 40,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              tr.historyEmpty,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              tr.historyEmptySubtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : ExpressiveGroup(
                        outerCorner: 18,
                        innerCorner: 4,
                        spacing: 2,
                        children: [
                          for (final item in items) _HistoryTile(item: item),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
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
    final tr = AppStrings.of(context);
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
      color: cs.surfaceContainer,
      onTap: item.destinationDirectory != null
          ? () => DesktopShell.openPathInFileManager(item.destinationDirectory!)
          : null,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: ok
                  ? (item.isIncoming ? cs.primary : cs.secondaryContainer)
                  : cs.errorContainer,
            ),
            child: Icon(
              item.isIncoming ? Icons.download_rounded : Icons.upload_rounded,
              size: 19,
              color: ok
                  ? (item.isIncoming ? cs.onPrimary : cs.onSecondaryContainer)
                  : cs.onErrorContainer,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.isIncoming ? (tr.isRu ? 'От' : 'From') : (tr.isRu ? 'Кому' : 'To')}: ${item.peerName}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${tr.transferStatusLabel(item.status)} · ${tr.attachmentsCount(item.attachments.length)} · ${tr.formatBytes(item.totalBytes)} · $timeLabel',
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
                      tr.wifiHistorySummary(
                        firstWifi.ssid ?? '',
                        firstWifi.password != null,
                      ),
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
              tooltip: tr.copyTextTooltip,
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: firstText.textBody!));
                LiquidToast.show(
                  LiquidToast(
                    icon: Icons.check_rounded,
                    message: Text(tr.textCopiedMsg),
                  ),
                );
              },
            ),
          if (firstWifi?.password != null)
            IconButton(
              tooltip: tr.copyWifiPasswordTooltip,
              icon: const Icon(Icons.wifi_password_rounded, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: firstWifi!.password!));
                LiquidToast.show(
                  LiquidToast(
                    icon: Icons.check_rounded,
                    message: Text(tr.wifiPasswordCopiedMsg),
                  ),
                );
              },
            ),
          if (item.destinationDirectory != null)
            IconButton(
              tooltip: tr.openFolderTooltip,
              icon: const Icon(Icons.folder_open_rounded, size: 18),
              onPressed: () =>
                  DesktopShell.openPathInFileManager(item.destinationDirectory!),
            ),
        ],
      ),
    );
  }
}
