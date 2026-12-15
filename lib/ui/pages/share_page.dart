import 'dart:io';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';
import 'package:path/path.dart' as p;

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';
import '../widgets/quick_share_dialogs.dart';
import '../widgets/transfer_request_dialog.dart';
import 'history_page.dart';
import 'settings_page.dart';

enum _TopMenuAction { history, qr, directWifi, diagnostics, refresh }

enum _SelectSource { files, folder, text, clipboard, wifi, qr }

enum _VisibilityChoice { noOne, yourDevices, contacts, everyone, everyone10Min }

/// Main Quick Share window matching the official Google Quick Share layout:
/// clean top bar (device name, visibility pill, help/tools, settings, avatar)
/// and full-height dashed dropzone that smoothly transitions to the send &
/// transfer surface once files are staged or transfers are active.
class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.controller});

  final NearbyController controller;

  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> {
  bool _dragging = false;
  bool _filesCardExpanded = true;

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(controller: widget.controller),
      ),
    );
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HistoryPage(controller: widget.controller),
      ),
    );
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles();
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isNotEmpty) {
      widget.controller.addFiles(paths);
    }
  }

  Future<void> _pickFolder() async {
    final uri = await FilePicker.pickDirectory();
    final dir = uri?.toFilePath();
    if (dir != null && dir.isNotEmpty) {
      widget.controller.addFiles([dir]);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final tr = AppStrings.of(context);
    final payload = await DesktopShell.readClipboardPayload();
    if (!mounted) return;

    if (payload.files.isNotEmpty) {
      widget.controller.addFiles(payload.files);
      LiquidToast.show(
        LiquidToast(
          icon: Icons.content_paste_rounded,
          message: Text(tr.clipboardPastedFiles(payload.files.length)),
        ),
      );
      return;
    }

    if (payload.imagePath != null) {
      widget.controller.addFiles([payload.imagePath!]);
      LiquidToast.show(
        LiquidToast(
          icon: Icons.image_outlined,
          message: Text(
            tr.clipboardPastedScreenshot(p.basename(payload.imagePath!)),
          ),
        ),
      );
      return;
    }

    final text = payload.text;
    if (text != null && text.isNotEmpty) {
      final isUrl =
          text.startsWith('http://') || text.startsWith('https://');
      widget.controller.setStagedText(
        title: isUrl ? (tr.isRu ? 'Ссылка' : 'Link') : tr.textLabel,
        body: text,
        type: isUrl ? TextType.url : TextType.text,
      );
      LiquidToast.show(
        LiquidToast(
          icon: Icons.content_paste_rounded,
          message: Text(tr.clipboardPastedText),
        ),
      );
      return;
    }

    LiquidToast.show(
      LiquidToast(
        icon: Icons.info_outline_rounded,
        message: Text(tr.clipboardEmptyOrUnsupported),
      ),
    );
  }

  Future<void> _composeText({bool fromClipboard = false}) async {
    String? initial;
    if (fromClipboard) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      initial = data?.text;
    }
    if (!mounted) return;
    final res = await showDialog<({String title, String body, TextType type})>(
      context: context,
      builder: (_) => ComposeTextDialog(initialBody: initial),
    );
    if (res != null) {
      widget.controller.setStagedText(
        title: res.title,
        body: res.body,
        type: res.type,
      );
    }
  }

  Future<void> _composeWifi() async {
    final res = await showDialog<
        ({
          String ssid,
          String? password,
          WifiSecurityType security,
          bool hidden,
        })>(
      context: context,
      builder: (_) => const ComposeWifiDialog(),
    );
    if (res != null) {
      widget.controller.setStagedWifi(
        ssid: res.ssid,
        password: res.password,
        security: res.security,
        hidden: res.hidden,
      );
    }
  }

  Future<void> _openQrDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => QrShareDialog(controller: widget.controller),
    );
  }

  void _handleSelectSource(_SelectSource source) {
    switch (source) {
      case _SelectSource.files:
        _pickFiles();
      case _SelectSource.folder:
        _pickFolder();
      case _SelectSource.text:
        _composeText();
      case _SelectSource.clipboard:
        _pasteFromClipboard();
      case _SelectSource.wifi:
        _composeWifi();
      case _SelectSource.qr:
        _openQrDialog();
    }
  }

  void _handleTopMenu(_TopMenuAction action) {
    switch (action) {
      case _TopMenuAction.history:
        _openHistory();
      case _TopMenuAction.qr:
        _openQrDialog();
      case _TopMenuAction.directWifi:
        showDirectHotspotDialog(context, widget.controller);
      case _TopMenuAction.diagnostics:
        showDiagnosticsDialog(context, widget.controller);
      case _TopMenuAction.refresh:
        widget.controller.refreshRadioAndHealth();
    }
  }

  List<PopupMenuEntry<_SelectSource>> _buildSelectMenuItems(
    BuildContext context,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tr = AppStrings.of(context);
    return [
      PopupMenuItem(
        value: _SelectSource.files,
        child: Row(
          children: [
            Icon(Icons.insert_drive_file_outlined,
                size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.isRu ? 'Файлы' : 'Files'),
          ],
        ),
      ),
      PopupMenuItem(
        value: _SelectSource.folder,
        child: Row(
          children: [
            Icon(Icons.folder_outlined, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.isRu ? 'Папка' : 'Folder'),
          ],
        ),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: _SelectSource.text,
        child: Row(
          children: [
            Icon(Icons.text_fields_rounded,
                size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.shareText),
          ],
        ),
      ),
      PopupMenuItem(
        value: _SelectSource.clipboard,
        child: Row(
          children: [
            Icon(Icons.content_paste_rounded,
                size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.isRu ? 'Из буфера обмена' : 'From clipboard'),
          ],
        ),
      ),
      PopupMenuItem(
        value: _SelectSource.wifi,
        child: Row(
          children: [
            Icon(Icons.wifi_rounded, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.shareWifi),
          ],
        ),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: _SelectSource.qr,
        child: Row(
          children: [
            Icon(Icons.qr_code_2_rounded, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Text(tr.qrCode),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final settings = ctrl.settings;
    final health = ctrl.health;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final remaining = ctrl.highVisibilityRemaining;

    final showActiveWorkspace =
        ctrl.hasStagedPayload || ctrl.activeTransfers.isNotEmpty;
    final completedTransfer =
        !showActiveWorkspace ? ctrl.lastCompletedTransfer : null;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _pasteFromClipboard,
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
            _pasteFromClipboard,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
      backgroundColor: cs.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ---- Top Bar (identical to official Quick Share) ----
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 20, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      settings.deviceName,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w400,
                        fontSize: 22,
                        color: cs.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 12),
                  _VisibilityDropdownPill(
                    visibility: settings.visibility,
                    remaining: remaining,
                    onSelected: (choice) {
                      switch (choice) {
                        case _VisibilityChoice.noOne:
                          ctrl.setVisibility(VisibilityMode.noOne);
                        case _VisibilityChoice.yourDevices:
                          ctrl.setVisibility(VisibilityMode.yourDevices);
                        case _VisibilityChoice.contacts:
                          ctrl.setVisibility(VisibilityMode.allContacts);
                        case _VisibilityChoice.everyone:
                          ctrl.setVisibility(VisibilityMode.everyone);
                        case _VisibilityChoice.everyone10Min:
                          ctrl.setVisibility(
                            VisibilityMode.everyone,
                            temporarySeconds: 600,
                          );
                      }
                    },
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<_TopMenuAction>(
                    tooltip: AppStrings.of(context).isRu
                        ? 'Справка и инструменты'
                        : 'Help & tools',
                    icon: Icon(
                      Icons.help_outline_rounded,
                      size: 22,
                      color: cs.onSurfaceVariant,
                    ),
                    onSelected: _handleTopMenu,
                    itemBuilder: (ctx) {
                      final menuCs = Theme.of(ctx).colorScheme;
                      final tr = AppStrings.of(ctx);
                      return [
                        PopupMenuItem(
                          value: _TopMenuAction.history,
                          child: Row(
                            children: [
                              Icon(Icons.history_rounded,
                                  size: 18, color: menuCs.onSurfaceVariant),
                              const SizedBox(width: 12),
                              Text(tr.historyTitle),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: _TopMenuAction.qr,
                          child: Row(
                            children: [
                              Icon(Icons.qr_code_2_rounded,
                                  size: 18, color: menuCs.onSurfaceVariant),
                              const SizedBox(width: 12),
                              Text(tr.qrCode),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: _TopMenuAction.directWifi,
                          child: Row(
                            children: [
                              Icon(Icons.wifi_tethering_rounded,
                                  size: 18, color: menuCs.onSurfaceVariant),
                              const SizedBox(width: 12),
                              Text(tr.directWifiTitle),
                            ],
                          ),
                        ),
                        const PopupMenuDivider(),
                        PopupMenuItem(
                          value: _TopMenuAction.diagnostics,
                          child: Row(
                            children: [
                              Icon(Icons.monitor_heart_outlined,
                                  size: 18, color: menuCs.onSurfaceVariant),
                              const SizedBox(width: 12),
                              Text(tr.diagnosticsTitle),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: _TopMenuAction.refresh,
                          child: Row(
                            children: [
                              Icon(Icons.refresh_rounded,
                                  size: 18, color: menuCs.onSurfaceVariant),
                              const SizedBox(width: 12),
                              Text(tr.isRu
                                  ? 'Обновить статус сети'
                                  : 'Refresh network status'),
                            ],
                          ),
                        ),
                      ];
                    },
                  ),
                  IconButton(
                    tooltip: AppStrings.of(context).settingsTooltip,
                    icon: Icon(
                      Icons.settings_outlined,
                      size: 22,
                      color: cs.onSurfaceVariant,
                    ),
                    onPressed: _openSettings,
                  ),
                  const SizedBox(width: 4),
                  AccountAvatarButton(
                    account: ctrl.account,
                    onTap: () => showAccountDialog(
                      context,
                      ctrl,
                      onOpenHistory: _openHistory,
                    ),
                  ),
                ],
              ),
            ),

            // ---- Critical connectivity notices only ----
            if (!ctrl.isNativeLoaded)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                child: ExpressiveNotice(
                  color: AppTheme.orange(context),
                  icon: Icons.warning_amber_rounded,
                  outlined: true,
                  text: AppStrings.of(context)
                      .uiPreviewBanner(ctrl.nativeLoadError ?? 'nearby_core'),
                ),
              ),
            if (health != null && health.lanDisabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                child: ExpressiveNotice(
                  color: cs.error,
                  icon: Icons.wifi_off_rounded,
                  outlined: true,
                  text: AppStrings.of(context).lanDisabledBanner,
                  action: TextButton(
                    onPressed: () async {
                      final tr = AppStrings.of(context);
                      final ok =
                          await DesktopShell.openSystemSettings('network');
                      if (!ok) {
                        final deName = Platform.isLinux
                            ? DesktopShell.detectLinuxDesktopEnvironment()
                                .displayName
                            : Platform.operatingSystem;
                        LiquidToast.show(
                          LiquidToast(
                            icon: Icons.info_outline_rounded,
                            message: Text(tr.osSettingsUnavailable(deName)),
                          ),
                        );
                      }
                    },
                    child: Text(AppStrings.of(context).osNetworkSettingsTitle),
                  ),
                ),
              ),

            // ---- Main Full-Height Dropzone / Active Workspace ----
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: DropTarget(
                  onDragEntered: (_) => setState(() => _dragging = true),
                  onDragExited: (_) => setState(() => _dragging = false),
                  onDragDone: (details) {
                    setState(() => _dragging = false);
                    ctrl.addFiles(details.files.map((f) => f.path));
                  },
                  child: AnimatedContainer(
                    duration: ExpressiveMotion.durationFast,
                    curve: ExpressiveMotion.emphasized,
                    decoration: BoxDecoration(
                      color: _dragging
                          ? cs.primaryContainer.withValues(alpha: 0.28)
                          : cs.surfaceContainer,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: AnimatedSwitcher(
                      duration: ExpressiveMotion.durationDefault,
                      switchInCurve: ExpressiveMotion.emphasized,
                      switchOutCurve: ExpressiveMotion.emphasized,
                      child: showActiveWorkspace
                          ? _buildActiveWorkspace(context, ctrl)
                          : completedTransfer != null
                              ? _buildCompletedTransferCard(
                                  context,
                                  ctrl,
                                  completedTransfer,
                                )
                              : _buildIdleDropzone(context, ctrl),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
      ),
    );
  }

  Widget _buildIdleDropzone(BuildContext context, NearbyController ctrl) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final targets = ctrl.discoveredTargets;

    return Padding(
      key: const ValueKey('idle_dropzone'),
      padding: const EdgeInsets.all(14),
      child: CustomPaint(
        painter: _DashedRoundedRectPainter(
          color: _dragging
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.78),
          radius: 18,
          strokeWidth: _dragging ? 2.0 : 1.5,
          dashLength: 7,
          gapLength: 5,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedScale(
                    scale: _dragging ? 1.07 : 1.0,
                    duration: ExpressiveMotion.durationFast,
                    curve: ExpressiveMotion.emphasized,
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: cs.primary,
                      ),
                      child: Icon(
                        _dragging
                            ? Icons.file_download_done_rounded
                            : Icons.note_add_outlined,
                        size: 32,
                        color: cs.onPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    _dragging ? tr.dropHereNow : tr.dropFilesHint,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  PopupMenuButton<_SelectSource>(
                    tooltip: tr.selectFiles,
                    onSelected: _handleSelectSource,
                    itemBuilder: _buildSelectMenuItems,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_rounded,
                            size: 18,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            tr.isRu ? 'Выбрать' : 'Select',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (targets.isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                bottom: 16,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: cs.primary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            targets.length == 1
                                ? (tr.isRu
                                    ? 'Рядом: ${targets.first.deviceName}'
                                    : 'Nearby: ${targets.first.deviceName}')
                                : (tr.isRu
                                    ? 'Рядом устройств: ${targets.length}'
                                    : 'Nearby devices: ${targets.length}'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveWorkspace(BuildContext context, NearbyController ctrl) {
    // Receive-only state (incoming transfer active without staged outgoing items)
    if (!ctrl.hasStagedPayload && ctrl.activeTransfers.isNotEmpty) {
      return Center(
        key: const ValueKey('receive_only_workspace'),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildActiveTransfersSection(context, ctrl),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      key: const ValueKey('send_workspace'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSelectedFilesCard(context, ctrl),
          const SizedBox(height: 12),
          Expanded(
            child: _buildOtherDevicesCard(context, ctrl),
          ),
        ],
      ),
    );
  }

  String _stagedSummaryLabel(NearbyController ctrl) {
    final tr = AppStrings.forMode(ctrl.settings.localeMode);
    final parts = <String>[];
    if (ctrl.stagedFiles.isNotEmpty) {
      var totalBytes = 0;
      for (final path in ctrl.stagedFiles) {
        try {
          final stat = FileStat.statSync(path);
          if (stat.type == FileSystemEntityType.file) {
            totalBytes += stat.size;
          }
        } catch (_) {}
      }
      final countLabel = tr.attachmentsCountShort(ctrl.stagedFiles.length);
      parts.add(
        totalBytes > 0
            ? '$countLabel · ${tr.formatBytes(totalBytes)}'
            : countLabel,
      );
    }
    if (ctrl.stagedTextBody != null) {
      parts.add(
        ctrl.stagedTextType == TextType.url ? tr.linkLabel : tr.textWordLower,
      );
    }
    if (ctrl.stagedWifiSsid != null) {
      parts.add('Wi-Fi');
    }
    return parts.join(' · ');
  }

  Widget _buildCompletedTransferCard(
    BuildContext context,
    NearbyController ctrl,
    TransferHistoryItem item,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final destDir = item.destinationDirectory;
    final firstUrl = item.attachments
        .where((a) =>
            a.kind == 'text' &&
            a.textType == TextType.url &&
            (a.textBody?.isNotEmpty ?? false))
        .map((a) => a.textBody!)
        .firstOrNull;
    final firstText = item.attachments
        .where((a) =>
            a.kind == 'text' &&
            a.textType != TextType.url &&
            (a.textBody?.isNotEmpty ?? false))
        .map((a) => a.textBody!)
        .firstOrNull;
    final firstWifiPass = item.attachments
        .where((a) =>
            a.kind == 'wifi_credentials' && (a.password?.isNotEmpty ?? false))
        .map((a) => a.password!)
        .firstOrNull;
    String? firstImagePath;
    if (item.isIncoming) {
      for (final att in item.attachments) {
        if (att.kind != 'file') continue;
        final candidates = <String>[
          if (att.filePath != null && att.filePath!.isNotEmpty) att.filePath!,
          if (destDir != null && destDir.isNotEmpty && att.displayName.isNotEmpty)
            p.join(destDir, att.displayName),
        ];
        for (final candidate in candidates) {
          if (!_imageExtensions.contains(p.extension(candidate).toLowerCase())) {
            continue;
          }
          try {
            if (FileStat.statSync(candidate).type == FileSystemEntityType.file) {
              firstImagePath = candidate;
              break;
            }
          } catch (_) {}
        }
        if (firstImagePath != null) break;
      }
    }

    final visibleAttachments = item.attachments.take(4).toList();
    final remainingCount = item.attachments.length - visibleAttachments.length;

    return Center(
      key: ValueKey('completed_${item.id}'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: firstImagePath != null
                    ? SizedBox(
                        width: 112,
                        height: 112,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _FileThumbnailImage(
                              path: firstImagePath,
                              size: 112,
                              borderRadius: 20,
                            ),
                            Positioned(
                              right: -6,
                              bottom: -6,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: cs.primary,
                                  border: Border.all(
                                    color: cs.surface,
                                    width: 2.5,
                                  ),
                                ),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: cs.onPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cs.primaryContainer,
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 36,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
              ),
              const SizedBox(height: 16),
              Text(
                item.isIncoming
                    ? '${AppStrings.of(context).receivedFrom} ${item.peerName}'
                    : '${AppStrings.of(context).sentTo} ${item.peerName}',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                '${tr.attachmentsCount(item.attachments.length)} · ${tr.formatBytes(item.totalBytes)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                textAlign: TextAlign.center,
              ),
              if (visibleAttachments.isNotEmpty) ...[
                const SizedBox(height: 18),
                ExpressiveGroup(
                  outerCorner: 16,
                  innerCorner: 4,
                  spacing: 2,
                  children: [
                    for (final att in visibleAttachments)
                      ExpressiveGroupTile(
                        color: cs.surfaceContainerHigh,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              switch (att.kind) {
                                'text' => att.textType == TextType.url
                                    ? Icons.link_rounded
                                    : Icons.notes_rounded,
                                'wifi_credentials' => Icons.wifi_rounded,
                                _ => Icons.insert_drive_file_outlined,
                              },
                              size: 18,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                att.displayName,
                                style: theme.textTheme.bodyMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (att.size > 0) ...[
                              const SizedBox(width: 8),
                              Text(
                                tr.formatBytes(att.size),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    if (remainingCount > 0)
                      ExpressiveGroupTile(
                        color: cs.surfaceContainerHigh,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Text(
                          tr.andMoreCount(remainingCount),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  if (item.isIncoming &&
                      destDir != null &&
                      destDir.isNotEmpty)
                    FilledButton.icon(
                      onPressed: () =>
                          DesktopShell.openPathInFileManager(destDir),
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: Text(AppStrings.of(context).openFolder),
                    ),
                  if (item.isIncoming && firstImagePath != null)
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        final tr = AppStrings.of(context);
                        final ok = await DesktopShell.copyImageToClipboard(
                          firstImagePath!,
                        );
                        if (!context.mounted) return;
                        LiquidToast.show(
                          LiquidToast(
                            icon: ok
                                ? Icons.check_rounded
                                : Icons.error_outline_rounded,
                            message: Text(
                              ok
                                  ? tr.copied
                                  : (tr.isRu
                                      ? 'Не удалось скопировать изображение'
                                      : 'Failed to copy image'),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: Text(
                        tr.isRu ? 'Копировать картинку' : 'Copy image',
                      ),
                    ),
                  if (item.isIncoming && firstUrl != null)
                    FilledButton.tonalIcon(
                      onPressed: () => DesktopShell.openUrl(firstUrl),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: Text(AppStrings.of(context).openLink),
                    ),
                  if (item.isIncoming && firstText != null)
                    FilledButton.tonalIcon(
                      onPressed: () {
                        final tr = AppStrings.of(context);
                        Clipboard.setData(ClipboardData(text: firstText));
                        LiquidToast.show(
                          LiquidToast(
                            icon: Icons.copy_rounded,
                            message: Text(tr.copied),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: Text(AppStrings.of(context).copy),
                    ),
                  if (item.isIncoming && firstWifiPass != null)
                    FilledButton.tonalIcon(
                      onPressed: () {
                        final tr = AppStrings.of(context);
                        Clipboard.setData(ClipboardData(text: firstWifiPass));
                        LiquidToast.show(
                          LiquidToast(
                            icon: Icons.wifi_password_rounded,
                            message: Text(tr.copied),
                          ),
                        );
                      },
                      icon: const Icon(Icons.wifi_password_rounded, size: 18),
                      label: Text(AppStrings.of(context).isRu
                          ? 'Скопировать пароль Wi-Fi'
                          : 'Copy Wi-Fi password'),
                    ),
                  OutlinedButton(
                    onPressed: ctrl.clearLastCompletedTransfer,
                    child: Text(AppStrings.of(context).done),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _selectedFilesSubtitle(AppStrings tr, NearbyController ctrl) {
    final summary = _stagedSummaryLabel(ctrl);
    if (ctrl.stagedFiles.length == 1 &&
        ctrl.stagedTextBody == null &&
        ctrl.stagedWifiSsid == null) {
      final path = ctrl.stagedFiles.first;
      final isImg =
          _imageExtensions.contains(p.extension(path).toLowerCase());
      final label = isImg
          ? (tr.isRu ? '1 изображение' : 'Sharing 1 image')
          : p.basename(path);
      final size = _fileSubtitle(tr, path);
      return size != null ? '$label · $size' : label;
    }
    if (ctrl.stagedFiles.isNotEmpty &&
        ctrl.stagedTextBody == null &&
        ctrl.stagedWifiSsid == null) {
      final allImages = ctrl.stagedFiles.every(
        (path) => _imageExtensions.contains(p.extension(path).toLowerCase()),
      );
      if (allImages) {
        final count = ctrl.stagedFiles.length;
        final mod100 = count % 100;
        final mod10 = count % 10;
        final ruWord = (mod100 >= 11 && mod100 <= 14)
            ? 'изображений'
            : switch (mod10) {
                1 => 'изображение',
                2 || 3 || 4 => 'изображения',
                _ => 'изображений',
              };
        final prefix = tr.isRu ? '$count $ruWord' : 'Sharing $count images';
        final totalBytes = ctrl.stagedFiles.fold<int>(0, (acc, path) {
          try {
            final st = FileStat.statSync(path);
            return acc + (st.type == FileSystemEntityType.file ? st.size : 0);
          } catch (_) {
            return acc;
          }
        });
        return totalBytes > 0
            ? '$prefix · ${tr.formatBytes(totalBytes)}'
            : prefix;
      }
    }
    return summary;
  }

  Widget _buildSelectedFilesCard(BuildContext context, NearbyController ctrl) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final subtitle = _selectedFilesSubtitle(tr, ctrl);

    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.22),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.surfaceContainerHighest,
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr.isRu ? 'Выбранные файлы' : 'Selected files',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: cs.surfaceContainerHighest,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => setState(
                    () => _filesCardExpanded = !_filesCardExpanded,
                  ),
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      _filesCardExpanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_filesCardExpanded) ...[
            const SizedBox(height: 14),
            SizedBox(
              height: 100,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final path in ctrl.stagedFiles)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _buildStagedPreviewTile(context, ctrl, path),
                    ),
                  if (ctrl.stagedTextBody != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _buildStagedSpecialTile(
                        context,
                        icon: ctrl.stagedTextType == TextType.url
                            ? Icons.link_rounded
                            : Icons.notes_rounded,
                        title: ctrl.stagedTextTitle ?? tr.textLabel,
                        subtitle: ctrl.stagedTextBody!,
                        onRemove: ctrl.clearStagedText,
                      ),
                    ),
                  if (ctrl.stagedWifiSsid != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _buildStagedSpecialTile(
                        context,
                        icon: Icons.wifi_rounded,
                        title: 'Wi-Fi',
                        subtitle: ctrl.stagedWifiSsid!,
                        onRemove: ctrl.clearStagedWifi,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                FilledButton.tonalIcon(
                  onPressed: ctrl.clearAllStaged,
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.surfaceContainerHighest,
                    foregroundColor: cs.onSurface,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 17),
                  label: Text(tr.clearSelection),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<_SelectSource>(
                  tooltip: tr.selectFiles,
                  onSelected: _handleSelectSource,
                  itemBuilder: _buildSelectMenuItems,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.add_rounded, size: 18, color: cs.onPrimary),
                        const SizedBox(width: 6),
                        Text(
                          tr.isRu ? 'Добавить' : 'Add',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: cs.onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStagedPreviewTile(
    BuildContext context,
    NearbyController ctrl,
    String path,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final ext = p.extension(path).toLowerCase();
    final name = p.basename(path);
    FileStat? stat;
    try {
      stat = FileStat.statSync(path);
    } catch (_) {}
    final isDir = stat?.type == FileSystemEntityType.directory;
    final isImage =
        stat?.type == FileSystemEntityType.file && _imageExtensions.contains(ext);

    Widget content;
    if (isImage) {
      content = Tooltip(
        message: name,
        child: _FileThumbnailImage(
          path: path,
          size: 96,
          borderRadius: 16,
        ),
      );
    } else {
      content = Container(
        width: 112,
        height: 96,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(
              isDir ? Icons.folder_outlined : Icons.insert_drive_file_outlined,
              size: 26,
              color: cs.primary,
            ),
            Text(
              name,
              style: theme.textTheme.labelSmall?.copyWith(
                color: cs.onSurface,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: content,
        ),
        Positioned(
          top: 0,
          right: -4,
          child: Material(
            color: cs.surface.withValues(alpha: 0.92),
            shape: const CircleBorder(),
            elevation: 1,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => ctrl.removeFile(path),
              child: Tooltip(
                message: tr.removeTooltip,
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStagedSpecialTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onRemove,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            width: 168,
            height: 96,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 18, color: cs.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: -4,
          child: Material(
            color: cs.surface.withValues(alpha: 0.92),
            shape: const CircleBorder(),
            elevation: 1,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onRemove,
              child: Tooltip(
                message: tr.removeTooltip,
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOtherDevicesCard(BuildContext context, NearbyController ctrl) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final targets = ctrl.discoveredTargets;
    final extraTransfers = ctrl.activeTransfers.entries.where((entry) {
      final hasAvatar = targets.any((t) => t.id == entry.key);
      final meta = entry.value;
      final target = ctrl.transferTarget(entry.key);
      final showPin = meta.token != null &&
          meta.token!.isNotEmpty &&
          !(target?.forSelfShare ?? false) &&
          !meta.isSelfShare;
      return !hasAvatar || showPin || (target?.isIncoming ?? false);
    }).toList();

    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.22),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.primary,
                ),
                child: Icon(
                  Icons.devices_rounded,
                  size: 17,
                  color: cs.onPrimary,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                tr.isRu ? 'Устройства рядом' : 'Other devices',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              const ShapeLoadingIndicator(size: 14),
              const SizedBox(width: 6),
              Text(
                tr.isRu ? 'Поиск' : 'Scanning',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.tonalIcon(
                onPressed: _openQrDialog,
                style: FilledButton.styleFrom(
                  backgroundColor: cs.surfaceContainerHighest,
                  foregroundColor: cs.onSurface,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  shape: const StadiumBorder(),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                label: Text(tr.qrCode),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: targets.isEmpty && extraTransfers.isEmpty
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const ShapeLoadingIndicator(size: 36),
                          const SizedBox(height: 14),
                          Text(
                            tr.searchingDevices,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            tr.noDevicesHint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (targets.isNotEmpty)
                          Wrap(
                            alignment: WrapAlignment.start,
                            spacing: 16,
                            runSpacing: 16,
                            children: [
                              for (final target in targets)
                                _QuickShareTargetAvatar(
                                  target: target,
                                  canSend: ctrl.hasStagedPayload,
                                  activeMeta: ctrl.activeTransfers[target.id],
                                  onTap: () {
                                    if (ctrl.activeTransfers
                                        .containsKey(target.id)) {
                                      ctrl.cancelTransfer(target.id);
                                    } else {
                                      ctrl.sendToTarget(target.id);
                                    }
                                  },
                                ),
                            ],
                          ),
                        if (extraTransfers.isNotEmpty) ...[
                          if (targets.isNotEmpty) const SizedBox(height: 14),
                          ExpressiveGroup(
                            outerCorner: 16,
                            innerCorner: 4,
                            spacing: 2,
                            children: [
                              for (final entry in extraTransfers)
                                _ActiveTransferTile(
                                  target: ctrl.transferTarget(entry.key),
                                  meta: entry.value,
                                  onCancel: () =>
                                      ctrl.cancelTransfer(entry.key),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  static const _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
  };

  String? _fileSubtitle(AppStrings tr, String path) {
    try {
      final stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.directory) return tr.folderLabel;
      if (stat.type == FileSystemEntityType.file) {
        return tr.formatBytes(stat.size);
      }
    } catch (_) {}
    return null;
  }

  Widget _buildActiveTransfersSection(
    BuildContext context,
    NearbyController ctrl,
  ) {
    final theme = Theme.of(context);
    final tr = AppStrings.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr.isRu ? 'Активные передачи' : 'Active transfers',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        ExpressiveGroup(
          outerCorner: 16,
          innerCorner: 4,
          spacing: 2,
          children: [
            for (final entry in ctrl.activeTransfers.entries)
              _ActiveTransferTile(
                target: ctrl.transferTarget(entry.key),
                meta: entry.value,
                onCancel: () => ctrl.cancelTransfer(entry.key),
              ),
          ],
        ),
      ],
    );
  }
}

class _VisibilityDropdownPill extends StatelessWidget {
  const _VisibilityDropdownPill({
    required this.visibility,
    required this.remaining,
    required this.onSelected,
  });

  final VisibilityMode visibility;
  final Duration? remaining;
  final ValueChanged<_VisibilityChoice> onSelected;

  _VisibilityChoice get _currentChoice {
    if (visibility == VisibilityMode.everyone && remaining != null) {
      return _VisibilityChoice.everyone10Min;
    }
    return switch (visibility) {
      VisibilityMode.noOne => _VisibilityChoice.noOne,
      VisibilityMode.yourDevices => _VisibilityChoice.yourDevices,
      VisibilityMode.allContacts ||
      VisibilityMode.selectedContacts =>
        _VisibilityChoice.contacts,
      VisibilityMode.everyone => _VisibilityChoice.everyone,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final isHidden = visibility == VisibilityMode.noOne;
    final current = _currentChoice;

    final label = remaining != null
        ? '${tr.visibilityLabel(visibility)} · ${remaining!.inMinutes}:${(remaining!.inSeconds % 60).toString().padLeft(2, '0')}'
        : tr.visibilityLabel(visibility);

    final options = [
      (
        choice: _VisibilityChoice.noOne,
        icon: Icons.visibility_off_outlined,
        label: tr.visibilityLabel(VisibilityMode.noOne),
      ),
      (
        choice: _VisibilityChoice.yourDevices,
        icon: Icons.devices_rounded,
        label: tr.visibilityLabel(VisibilityMode.yourDevices),
      ),
      (
        choice: _VisibilityChoice.contacts,
        icon: Icons.contacts_outlined,
        label: tr.visibilityLabel(VisibilityMode.allContacts),
      ),
      (
        choice: _VisibilityChoice.everyone,
        icon: Icons.people_alt_outlined,
        label: tr.visibilityLabel(VisibilityMode.everyone),
      ),
      (
        choice: _VisibilityChoice.everyone10Min,
        icon: Icons.people_alt_outlined,
        label: tr.trayTemp10,
      ),
    ];

    return PopupMenuButton<_VisibilityChoice>(
      tooltip: tr.visibilityTitle,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      padding: EdgeInsets.zero,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      constraints: const BoxConstraints(minWidth: 256, maxWidth: 290),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      color: cs.surfaceContainerLow,
      onSelected: onSelected,
      itemBuilder: (ctx) {
        final menuTheme = Theme.of(ctx);
        final menuCs = menuTheme.colorScheme;
        return [
          for (final opt in options)
            PopupMenuItem<_VisibilityChoice>(
              value: opt.choice,
              padding: EdgeInsets.zero,
              height: 46,
              child: Container(
                width: double.infinity,
                color: current == opt.choice
                    ? menuCs.primaryContainer
                    : Colors.transparent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      opt.icon,
                      size: 20,
                      color: current == opt.choice
                          ? menuCs.onPrimaryContainer
                          : menuCs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        opt.label,
                        style: menuTheme.textTheme.bodyMedium?.copyWith(
                          color: current == opt.choice
                              ? menuCs.onPrimaryContainer
                              : menuCs.onSurface,
                          fontWeight: current == opt.choice
                              ? FontWeight.w500
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (current == opt.choice) ...[
                      const SizedBox(width: 8),
                      Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: menuCs.onPrimaryContainer,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ];
      },
      child: Material(
        color: cs.surfaceContainerHigh,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isHidden ? cs.surfaceContainerHighest : cs.primary,
                ),
                child: Icon(
                  iconForVisibility(visibility.wireName),
                  size: 16,
                  color: isHidden ? cs.onSurfaceVariant : cs.onPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: cs.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashedRoundedRectPainter extends CustomPainter {
  const _DashedRoundedRectPainter({
    required this.color,
    required this.radius,
    required this.strokeWidth,
    required this.dashLength,
    required this.gapLength,
  });

  final Color color;
  final double radius;
  final double strokeWidth;
  final double dashLength;
  final double gapLength;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final rect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final path = ui.Path()..addRRect(rrect);

    final dashed = ui.Path();
    for (final metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final next = (distance + dashLength).clamp(0.0, metric.length);
        dashed.addPath(metric.extractPath(distance, next), Offset.zero);
        distance += dashLength + gapLength;
      }
    }
    canvas.drawPath(dashed, paint);
  }

  @override
  bool shouldRepaint(_DashedRoundedRectPainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.strokeWidth != strokeWidth ||
      old.dashLength != dashLength ||
      old.gapLength != gapLength;
}

class _FileThumbnailImage extends StatefulWidget {
  const _FileThumbnailImage({
    required this.path,
    required this.size,
    required this.borderRadius,
  });

  final String path;
  final double size;
  final double borderRadius;

  @override
  State<_FileThumbnailImage> createState() => _FileThumbnailImageState();
}

class _FileThumbnailImageState extends State<_FileThumbnailImage> {
  Future<Uint8List?>? _nativeThumbFuture;
  bool _useNativeFallback = false;

  @override
  void didUpdateWidget(covariant _FileThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _useNativeFallback = false;
      _nativeThumbFuture = null;
    }
  }

  void _triggerNativeFallback() {
    if (_useNativeFallback) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _useNativeFallback) return;
      setState(() {
        _useNativeFallback = true;
        _nativeThumbFuture = DesktopShell.getFileThumbnail(
          widget.path,
          size: (widget.size * 2.5).round(),
        );
      });
    });
  }

  Widget _placeholder(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(widget.borderRadius),
      ),
      child: Icon(
        Icons.image_outlined,
        size: widget.size * 0.45,
        color: cs.onPrimaryContainer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_useNativeFallback) {
      return FutureBuilder<Uint8List?>(
        future: _nativeThumbFuture,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            return _placeholder(context);
          }
          return ClipRRect(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: Image.memory(
              bytes,
              width: widget.size,
              height: widget.size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _placeholder(context),
            ),
          );
        },
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Image.file(
        File(widget.path),
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) {
          _triggerNativeFallback();
          return _placeholder(context);
        },
      ),
    );
  }
}

class _QuickShareTargetAvatar extends StatelessWidget {
  const _QuickShareTargetAvatar({
    required this.target,
    required this.canSend,
    required this.activeMeta,
    required this.onTap,
  });

  final ShareTarget target;
  final bool canSend;
  final TransferMetadata? activeMeta;
  final VoidCallback onTap;

  String _deviceTypeLabel(AppStrings tr, DeviceType type) => switch (type) {
        DeviceType.phone => tr.isRu ? 'Телефон' : 'Phone',
        DeviceType.tablet => tr.isRu ? 'Планшет' : 'Tablet',
        DeviceType.laptop => tr.isRu ? 'Компьютер' : 'Laptop',
        DeviceType.car => tr.isRu ? 'Авто' : 'Car',
        DeviceType.foldable => tr.isRu ? 'Складной' : 'Foldable',
        _ => tr.isRu ? 'Устройство' : 'Device',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final isTransferring = activeMeta != null;

    String statusText;
    if (activeMeta != null) {
      if (activeMeta!.status == TransferStatus.inProgress) {
        final pct = (activeMeta!.progress.clamp(0.0, 1.0) * 100).round();
        statusText = tr.isRu ? 'Отправка… $pct%' : 'Sending… $pct%';
      } else {
        statusText = tr.transferStatusLabel(activeMeta!.status);
      }
    } else if (target.medium == 'BLUETOOTH') {
      statusText = target.forSelfShare
          ? '${tr.yourDeviceBadge} · Bluetooth'
          : 'Bluetooth';
    } else if (target.forSelfShare) {
      statusText = tr.yourDeviceBadge;
    } else {
      statusText = _deviceTypeLabel(tr, target.deviceType);
    }

    return SizedBox(
      width: 108,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: (canSend || isTransferring) ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 66,
                height: 66,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (isTransferring)
                      SizedBox(
                        width: 66,
                        height: 66,
                        child: CircularProgressIndicator(
                          strokeWidth: 3.2,
                          value: activeMeta!.status == TransferStatus.inProgress
                              ? activeMeta!.progress.clamp(0.0, 1.0)
                              : null,
                        ),
                      ),
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: target.forSelfShare
                            ? cs.primaryContainer
                            : cs.surfaceContainerHighest,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        iconForDeviceType(target.deviceType.name),
                        size: 26,
                        color: target.forSelfShare
                            ? cs.onPrimaryContainer
                            : cs.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                target.deviceName,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Text(
                statusText,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: isTransferring ? cs.primary : cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActiveTransferTile extends StatelessWidget {
  const _ActiveTransferTile({
    required this.target,
    required this.meta,
    required this.onCancel,
  });

  final ShareTarget? target;
  final TransferMetadata meta;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final peerName = target?.deviceName ??
        (tr.isRu
            ? 'Устройство #${meta.shareTargetId}'
            : 'Device #${meta.shareTargetId}');
    final incoming = target?.isIncoming ?? false;
    final showPin = meta.token != null &&
        meta.token!.isNotEmpty &&
        !(target?.forSelfShare ?? false) &&
        !meta.isSelfShare;

    return ExpressiveGroupTile(
      color: cs.surfaceContainerHigh,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.primary,
                ),
                child: Icon(
                  incoming ? Icons.download_rounded : Icons.upload_rounded,
                  size: 19,
                  color: cs.onPrimary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$peerName · ${tr.transferStatusLabel(meta.status)}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${tr.formatBytes(meta.transferredBytes)} / ${tr.formatBytes(meta.totalBytes)} · ${tr.formatSpeed(meta.transferSpeed)} · ${tr.formatEta(meta.estimatedTimeRemaining)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              if (showPin)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Chip(
                    label: Text(
                      'PIN ${meta.token}',
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              IconButton(
                tooltip: tr.cancel,
                onPressed: onCancel,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 5,
              value: meta.status == TransferStatus.inProgress
                  ? meta.progress.clamp(0.0, 1.0)
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
