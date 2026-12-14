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
  bool _showStagedList = false;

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

    return Center(
      key: const ValueKey('send_workspace'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildQuickSharePreviewHeader(context, ctrl),
              const SizedBox(height: 16),
              Expanded(
                child: _buildQuickShareDevicesCard(context, ctrl),
              ),
              const SizedBox(height: 16),
              _buildQuickShareBottomActions(context, ctrl),
            ],
          ),
        ),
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
                child: Container(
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

  int _stagedTotalCount(NearbyController ctrl) {
    var count = ctrl.stagedFiles.length;
    if (ctrl.stagedTextBody != null) count++;
    if (ctrl.stagedWifiSsid != null) count++;
    return count;
  }

  String _stagedPrimaryTitle(AppStrings tr, NearbyController ctrl) {
    final totalCount = _stagedTotalCount(ctrl);
    if (totalCount == 1) {
      if (ctrl.stagedFiles.length == 1) {
        return p.basename(ctrl.stagedFiles.first);
      }
      if (ctrl.stagedTextBody != null) {
        return ctrl.stagedTextTitle ??
            (ctrl.stagedTextType == TextType.url
                ? tr.linkLabel
                : tr.textLabel);
      }
      if (ctrl.stagedWifiSsid != null) {
        return 'Wi-Fi: ${ctrl.stagedWifiSsid}';
      }
    }
    if (ctrl.stagedFiles.isNotEmpty &&
        ctrl.stagedTextBody == null &&
        ctrl.stagedWifiSsid == null) {
      final allImages = ctrl.stagedFiles.every(
        (path) => _imageExtensions.contains(p.extension(path).toLowerCase()),
      );
      if (allImages) {
        return tr.isRu
            ? '${ctrl.stagedFiles.length} изображений'
            : '${ctrl.stagedFiles.length} images';
      }
    }
    return tr.attachmentsCount(totalCount);
  }

  Widget _buildQuickShareHeroThumbnail(
    BuildContext context,
    NearbyController ctrl,
  ) {
    final cs = Theme.of(context).colorScheme;
    final totalCount = _stagedTotalCount(ctrl);
    final extraCount = totalCount - 1;

    String? firstImagePath;
    for (final path in ctrl.stagedFiles) {
      final ext = p.extension(path).toLowerCase();
      if (_imageExtensions.contains(ext)) {
        try {
          if (FileStat.statSync(path).type == FileSystemEntityType.file) {
            firstImagePath = path;
            break;
          }
        } catch (_) {}
      }
    }

    Widget box;
    if (firstImagePath != null) {
      box = _FileThumbnailImage(
        path: firstImagePath,
        size: 64,
        borderRadius: 14,
      );
    } else if (ctrl.stagedFiles.isNotEmpty) {
      var isDir = false;
      try {
        isDir = FileStat.statSync(ctrl.stagedFiles.first).type ==
            FileSystemEntityType.directory;
      } catch (_) {}
      box = Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: isDir ? cs.secondaryContainer : cs.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(
          isDir ? Icons.folder_outlined : Icons.insert_drive_file_outlined,
          size: 28,
          color: isDir ? cs.onSecondaryContainer : cs.onPrimaryContainer,
        ),
      );
    } else if (ctrl.stagedWifiSsid != null) {
      box = Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(
          Icons.wifi_rounded,
          size: 28,
          color: cs.onPrimaryContainer,
        ),
      );
    } else {
      box = Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(
          ctrl.stagedTextType == TextType.url
              ? Icons.link_rounded
              : Icons.notes_rounded,
          size: 28,
          color: cs.onPrimaryContainer,
        ),
      );
    }

    if (extraCount <= 0) return box;

    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          box,
          Positioned(
            right: -4,
            bottom: -4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: cs.primary,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: cs.surface, width: 2),
              ),
              child: Text(
                '+$extraCount',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: cs.onPrimary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickSharePreviewHeader(
    BuildContext context,
    NearbyController ctrl,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final totalCount = _stagedTotalCount(ctrl);
    final title = _stagedPrimaryTitle(tr, ctrl);
    final summary = _stagedSummaryLabel(ctrl);
    final showExpandToggle = totalCount > 1;
    final listExpanded = showExpandToggle && _showStagedList;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _buildQuickShareHeroThumbnail(context, ctrl),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (summary.isNotEmpty)
                        Flexible(
                          child: Text(
                            summary,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      if (showExpandToggle) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => setState(
                            () => _showStagedList = !_showStagedList,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  listExpanded
                                      ? (tr.isRu ? 'Скрыть' : 'Hide')
                                      : (tr.isRu ? 'Список' : 'Details'),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Icon(
                                  listExpanded
                                      ? Icons.keyboard_arrow_up_rounded
                                      : Icons.keyboard_arrow_down_rounded,
                                  size: 16,
                                  color: cs.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            PopupMenuButton<_SelectSource>(
              tooltip: tr.selectFiles,
              onSelected: _handleSelectSource,
              itemBuilder: _buildSelectMenuItems,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 18, color: cs.primary),
                    const SizedBox(width: 6),
                    Text(
                      tr.isRu ? 'Добавить' : 'Add',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            TextButton(
              onPressed: () {
                setState(() => _showStagedList = false);
                ctrl.clearAllStaged();
              },
              child: Text(tr.clearSelection),
            ),
          ],
        ),
        if (listExpanded) ...[
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 168),
            child: SingleChildScrollView(
              child: _buildStagedItemsList(context, ctrl),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildQuickShareDevicesCard(
    BuildContext context,
    NearbyController ctrl,
  ) {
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
        color: cs.surfaceContainerHigh.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(width: 84),
              Expanded(
                child: Text(
                  tr.isRu
                      ? 'Нажмите на устройство для отправки'
                      : 'Click the device you want to send files to',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(
                width: 84,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    const ShapeLoadingIndicator(size: 14),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        tr.isRu ? 'Поиск' : 'Scanning',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: targets.isEmpty && extraTransfers.isEmpty
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const ShapeLoadingIndicator(size: 40),
                          const SizedBox(height: 16),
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
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 24,
                              runSpacing: 20,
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
                          ),
                        if (extraTransfers.isNotEmpty) ...[
                          if (targets.isNotEmpty) const SizedBox(height: 16),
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

  Widget _buildQuickShareBottomActions(
    BuildContext context,
    NearbyController ctrl,
  ) {
    final tr = AppStrings.of(context);
    return Center(
      child: FilledButton.tonalIcon(
        onPressed: _openQrDialog,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: const StadiumBorder(),
        ),
        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
        label: Text(tr.qrCode),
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

  Widget _buildFileLeadingPreview(BuildContext context, String path) {
    final cs = Theme.of(context).colorScheme;
    final ext = p.extension(path).toLowerCase();
    FileStat? stat;
    try {
      stat = FileStat.statSync(path);
    } catch (_) {}

    if (stat?.type == FileSystemEntityType.directory) {
      return Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: cs.secondaryContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          Icons.folder_outlined,
          size: 18,
          color: cs.onSecondaryContainer,
        ),
      );
    }

    if (stat?.type == FileSystemEntityType.file &&
        _imageExtensions.contains(ext)) {
      return _FileThumbnailImage(
        path: path,
        size: 34,
        borderRadius: 8,
      );
    }

    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        Icons.insert_drive_file_outlined,
        size: 18,
        color: cs.onPrimaryContainer,
      ),
    );
  }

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

  Widget _buildStagedItemsList(BuildContext context, NearbyController ctrl) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);

    return ExpressiveGroup(
      outerCorner: 16,
      innerCorner: 4,
      spacing: 2,
      children: [
        for (final path in ctrl.stagedFiles)
          ExpressiveGroupTile(
            color: cs.surfaceContainerHigh,
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            child: Row(
              children: [
                _buildFileLeadingPreview(context, path),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.basename(path),
                        style: theme.textTheme.bodyMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_fileSubtitle(tr, path) case final sub?)
                        Text(
                          sub,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr.removeTooltip,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => ctrl.removeFile(path),
                ),
              ],
            ),
          ),
        if (ctrl.stagedTextBody != null)
          ExpressiveGroupTile(
            color: cs.surfaceContainerHigh,
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Row(
              children: [
                Icon(
                  ctrl.stagedTextType == TextType.url
                      ? Icons.link_rounded
                      : Icons.notes_rounded,
                  size: 20,
                  color: cs.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    ctrl.stagedTextTitle ?? tr.textLabel,
                    style: theme.textTheme.bodyMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: tr.removeTooltip,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: ctrl.clearStagedText,
                ),
              ],
            ),
          ),
        if (ctrl.stagedWifiSsid != null)
          ExpressiveGroupTile(
            color: cs.surfaceContainerHigh,
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Row(
              children: [
                Icon(Icons.wifi_rounded, size: 20, color: cs.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Wi-Fi: ${ctrl.stagedWifiSsid}',
                    style: theme.textTheme.bodyMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: tr.removeTooltip,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: ctrl.clearStagedWifi,
                ),
              ],
            ),
          ),
      ],
    );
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final isTransferring = activeMeta != null;
    final initial = target.deviceName.trim().isNotEmpty
        ? target.deviceName.trim().characters.first.toUpperCase()
        : '?';

    String? statusText;
    if (activeMeta != null) {
      if (activeMeta!.status == TransferStatus.inProgress) {
        final pct = (activeMeta!.progress.clamp(0.0, 1.0) * 100).round();
        statusText = tr.isRu ? 'Отправка… $pct%' : 'Sending… $pct%';
      } else {
        statusText = tr.transferStatusLabel(activeMeta!.status);
      }
    } else if (target.forSelfShare) {
      statusText = tr.yourDeviceBadge;
    } else if (target.isKnown) {
      statusText = tr.knownContactBadge;
    }

    return SizedBox(
      width: 112,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: (canSend || isTransferring) ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 72,
                height: 72,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (isTransferring)
                      SizedBox(
                        width: 72,
                        height: 72,
                        child: CircularProgressIndicator(
                          strokeWidth: 3.5,
                          value: activeMeta!.status == TransferStatus.inProgress
                              ? activeMeta!.progress.clamp(0.0, 1.0)
                              : null,
                        ),
                      ),
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: target.forSelfShare
                            ? cs.primaryContainer
                            : cs.secondaryContainer,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        initial,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: target.forSelfShare
                              ? cs.onPrimaryContainer
                              : cs.onSecondaryContainer,
                        ),
                      ),
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cs.surface,
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Icon(
                          iconForDeviceType(target.deviceType.name),
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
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
              if (statusText != null) ...[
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
