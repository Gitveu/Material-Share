import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';
import 'package:path/path.dart' as p;

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';

enum _HistoryFilter { all, incoming, outgoing, files, text }

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.controller});

  final NearbyController controller;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  _HistoryFilter _filter = _HistoryFilter.all;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<TransferHistoryItem> _applyFilters(List<TransferHistoryItem> items) {
    final q = _query.trim().toLowerCase();
    return items.where((item) {
      final matchesFilter = switch (_filter) {
        _HistoryFilter.all => true,
        _HistoryFilter.incoming => item.isIncoming,
        _HistoryFilter.outgoing => !item.isIncoming,
        _HistoryFilter.files => item.attachments.any((a) => a.kind == 'file'),
        _HistoryFilter.text => item.attachments.any(
            (a) => a.kind == 'text' || a.kind == 'wifi_credentials',
          ),
      };
      if (!matchesFilter) return false;
      if (q.isEmpty) return true;

      if (item.peerName.toLowerCase().contains(q)) return true;
      for (final att in item.attachments) {
        if (att.displayName.toLowerCase().contains(q)) return true;
        if (att.textBody != null && att.textBody!.toLowerCase().contains(q)) {
          return true;
        }
        if (att.ssid != null && att.ssid!.toLowerCase().contains(q)) {
          return true;
        }
      }
      return false;
    }).toList();
  }

  List<String> _resolveExistingFilePaths(TransferHistoryItem item) {
    final paths = <String>[];
    for (final att in item.attachments) {
      if (att.kind != 'file') continue;
      final candidates = <String>[
        if (att.filePath != null && att.filePath!.isNotEmpty) att.filePath!,
        if (item.destinationDirectory != null &&
            item.destinationDirectory!.isNotEmpty &&
            att.displayName.isNotEmpty)
          p.join(item.destinationDirectory!, att.displayName),
      ];
      for (final candidate in candidates) {
        try {
          final type = FileStat.statSync(candidate).type;
          if (type == FileSystemEntityType.file ||
              type == FileSystemEntityType.directory) {
            if (!paths.contains(candidate)) {
              paths.add(candidate);
            }
            break;
          }
        } catch (_) {}
      }
    }
    return paths;
  }

  bool _canResend(TransferHistoryItem item) {
    if (item.isIncoming || item.attachments.isEmpty) return false;
    final hasText = item.attachments.any(
      (a) => a.kind == 'text' && (a.textBody?.isNotEmpty ?? false),
    );
    final hasWifi = item.attachments.any(
      (a) => a.kind == 'wifi_credentials' && (a.ssid?.isNotEmpty ?? false),
    );
    final hasFiles = item.attachments.any((a) => a.kind == 'file');
    return hasText || hasWifi || hasFiles;
  }

  void _resendItem(TransferHistoryItem item) {
    final tr = AppStrings.of(context);
    final ctrl = widget.controller;

    final filePaths = _resolveExistingFilePaths(item);
    final firstText = item.attachments
        .where((a) => a.kind == 'text' && (a.textBody?.isNotEmpty ?? false))
        .firstOrNull;
    final firstWifi = item.attachments
        .where((a) =>
            a.kind == 'wifi_credentials' && (a.ssid?.isNotEmpty ?? false))
        .firstOrNull;

    if (filePaths.isEmpty && firstText == null && firstWifi == null) {
      LiquidToast.show(
        LiquidToast(
          icon: Icons.error_outline_rounded,
          message: Text(
            tr.isRu
                ? 'Исходные файлы больше не найдены на диске'
                : 'Original files are no longer available on disk',
          ),
        ),
      );
      return;
    }

    ctrl.clearAllStaged();
    if (filePaths.isNotEmpty) {
      ctrl.addFiles(filePaths);
    }
    if (firstText != null) {
      ctrl.setStagedText(
        title: firstText.displayName,
        body: firstText.textBody!,
        type: firstText.textType ?? TextType.text,
      );
    }
    if (firstWifi != null) {
      ctrl.setStagedWifi(
        ssid: firstWifi.ssid!,
        password: firstWifi.password,
        security: firstWifi.securityType ?? WifiSecurityType.psk,
        hidden: firstWifi.hiddenSsid,
      );
    }

    Navigator.of(context).pop();
  }

  String _filterLabel(AppStrings tr, _HistoryFilter filter) => switch (filter) {
        _HistoryFilter.all => tr.isRu ? 'Все' : 'All',
        _HistoryFilter.incoming => tr.isRu ? 'Входящие' : 'Incoming',
        _HistoryFilter.outgoing => tr.isRu ? 'Исходящие' : 'Outgoing',
        _HistoryFilter.files => tr.isRu ? 'Файлы' : 'Files',
        _HistoryFilter.text => tr.isRu ? 'Текст' : 'Text',
      };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final allItems = widget.controller.history;
        final items = _applyFilters(allItems);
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
              if (allItems.isNotEmpty)
                TextButton.icon(
                  onPressed: widget.controller.clearHistory,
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
                child: allItems.isEmpty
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
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _searchController,
                            onChanged: (v) => setState(() => _query = v),
                            decoration: InputDecoration(
                              hintText: tr.isRu
                                  ? 'Поиск по файлу, тексту или устройству'
                                  : 'Search by file, text, or device',
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 20,
                              ),
                              suffixIcon: _query.isNotEmpty
                                  ? IconButton(
                                      tooltip: tr.clear,
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                      ),
                                      onPressed: () {
                                        _searchController.clear();
                                        setState(() => _query = '');
                                      },
                                    )
                                  : null,
                              filled: true,
                              fillColor: cs.surfaceContainerHigh,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final f in _HistoryFilter.values)
                                FilterChip(
                                  selected: _filter == f,
                                  showCheckmark: false,
                                  label: Text(_filterLabel(tr, f)),
                                  onSelected: (_) =>
                                      setState(() => _filter = f),
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (items.isEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 36,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainer,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 36,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    tr.isRu
                                        ? 'Ничего не найдено'
                                        : 'No matching transfers',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            ExpressiveGroup(
                              outerCorner: 18,
                              innerCorner: 4,
                              spacing: 2,
                              children: [
                                for (final item in items)
                                  _HistoryTile(
                                    item: item,
                                    onResend: _canResend(item)
                                        ? () => _resendItem(item)
                                        : null,
                                  ),
                              ],
                            ),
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
  const _HistoryTile({required this.item, this.onResend});

  final TransferHistoryItem item;
  final VoidCallback? onResend;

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
    final fileNames = item.attachments
        .where((a) => a.kind == 'file' && a.displayName.isNotEmpty)
        .map((a) => a.displayName)
        .toList();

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
                if (fileNames.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      fileNames.join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurface,
                      ),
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
          if (onResend != null)
            IconButton(
              tooltip: tr.isRu ? 'Отправить снова' : 'Send again',
              icon: const Icon(Icons.replay_rounded, size: 18),
              onPressed: onResend,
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
