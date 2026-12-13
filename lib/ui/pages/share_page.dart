import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';
import 'package:path/path.dart' as p;

import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';
import '../widgets/transfer_request_dialog.dart';

/// Main Quick Share workspace combining `/send_surface_view` and `/receive_surface_view`
/// in `kequi`'s Material 3 Expressive design system.
class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.controller});

  final NearbyController controller;

  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> {
  bool _dragging = false;

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (result == null) return;
    final paths = result.paths.whereType<String>().toList();
    if (paths.isNotEmpty) {
      widget.controller.addFiles(paths);
    }
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      widget.controller.addFiles([dir]);
    }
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

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final settings = ctrl.settings;
    final radio = ctrl.radio;
    final health = ctrl.health;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final remaining = ctrl.highVisibilityRemaining;

    return ExpressivePage(
      title: 'Quick Share',
      largeTitle: false,
      actions: [
        IconButton(
          tooltip: 'Обмен по QR-коду',
          icon: const Icon(Icons.qr_code_2_rounded),
          onPressed: _openQrDialog,
        ),
        IconButton(
          tooltip: 'Обновить статус сети',
          icon: const Icon(Icons.refresh_rounded),
          onPressed: ctrl.refreshRadioAndHealth,
        ),
        const SizedBox(width: 8),
      ],
      children: [
        DesktopPageLayout(
          maxWidth: DesktopBreakpoints.serversContentMaxWidth,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!ctrl.isNativeLoaded) ...[
                ExpressiveNotice(
                  color: AppTheme.orange(context),
                  icon: Icons.warning_amber_rounded,
                  outlined: true,
                  text:
                      'Режим предпросмотра UI: нативное Rust-ядро ещё не собрано (${ctrl.nativeLoadError ?? 'nearby_core'}).',
                ),
                const SizedBox(height: ExpressiveSpacing.medium),
              ],
              if (health != null && health.lanDisabled) ...[
                ExpressiveNotice(
                  color: cs.error,
                  icon: Icons.wifi_off_rounded,
                  outlined: true,
                  text:
                      'Локальная сеть Wi-Fi / LAN не обнаружена. Подключитесь к сети для быстрого обмена.',
                  action: TextButton(
                    onPressed: () => DesktopShell.openSystemSettings('network'),
                    child: const Text('Настройки сети'),
                  ),
                ),
                const SizedBox(height: ExpressiveSpacing.medium),
              ],
              if (health != null && health.bluetoothDisabled) ...[
                ExpressiveNotice(
                  color: AppTheme.orange(context),
                  icon: Icons.bluetooth_disabled_rounded,
                  outlined: true,
                  text:
                      'Bluetooth выключен. Обмен по Wi-Fi LAN работает, но быстрое обнаружение BLE недоступно.',
                  action: TextButton(
                    onPressed: () => DesktopShell.openSystemSettings('bluetooth'),
                    child: const Text('Bluetooth'),
                  ),
                ),
                const SizedBox(height: ExpressiveSpacing.medium),
              ],

              // ---- Receive Surface & Visibility Card ----
              ExpressiveCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        ExpressiveIconBadge(
                          icon: iconForVisibility(settings.visibility.wireName),
                          accent: settings.visibility == VisibilityMode.noOne
                              ? ExpressiveAccent.secondary
                              : ExpressiveAccent.primary,
                          size: 46,
                        ),
                        const SizedBox(width: ExpressiveSpacing.large),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                settings.deviceName,
                                style: theme.textTheme.titleLarge,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                remaining != null
                                    ? 'Видно всем ещё ${remaining.inMinutes}:${(remaining.inSeconds % 60).toString().padLeft(2, '0')}'
                                    : '${settings.visibility.label} · ${settings.visibility.description}',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (settings.visibility != VisibilityMode.everyone ||
                            remaining == null)
                          FilledButton.tonalIcon(
                            onPressed: () => ctrl.setVisibility(
                              VisibilityMode.everyone,
                              temporarySeconds: 600,
                            ),
                            icon: const Icon(Icons.timer_rounded, size: 18),
                            label: const Text('Всем на 10 мин'),
                          )
                        else
                          OutlinedButton.icon(
                            onPressed: () => ctrl.setVisibility(
                              settings.fallbackVisibility,
                            ),
                            icon: const Icon(Icons.timer_off_rounded, size: 18),
                            label: const Text('Завершить'),
                          ),
                      ],
                    ),
                    const SizedBox(height: ExpressiveSpacing.large),
                    ExpressiveConnectedButtons<VisibilityMode>(
                      selected: settings.visibility,
                      onChanged: (mode) => ctrl.setVisibility(mode),
                      segments: const [
                        ExpressiveSegment(
                          value: VisibilityMode.everyone,
                          label: 'Все',
                          icon: Icons.public_rounded,
                        ),
                        ExpressiveSegment(
                          value: VisibilityMode.allContacts,
                          label: 'Контакты',
                          icon: Icons.contacts_rounded,
                        ),
                        ExpressiveSegment(
                          value: VisibilityMode.yourDevices,
                          label: 'Ваши',
                          icon: Icons.devices_rounded,
                        ),
                        ExpressiveSegment(
                          value: VisibilityMode.noOne,
                          label: 'Скрыто',
                          icon: Icons.visibility_off_rounded,
                        ),
                      ],
                    ),
                    const SizedBox(height: ExpressiveSpacing.medium),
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
                  ],
                ),
              ),

              // ---- Active Transfers ----
              if (ctrl.activeTransfers.isNotEmpty) ...[
                const ExpressiveSectionHeader(
                  'Активные передачи',
                  icon: Icons.swap_vert_rounded,
                ),
                ExpressiveGroup(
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

              // ---- Send Dropzone & Staged Payloads ----
              const ExpressiveSectionHeader(
                'Отправка',
                icon: Icons.upload_rounded,
              ),
              DropTarget(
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
                        ? cs.primaryContainer.withValues(alpha: 0.45)
                        : cs.surfaceContainerHigh,
                    borderRadius: ExpressiveShape.radius(
                      ExpressiveShape.extraLarge,
                    ),
                    border: Border.all(
                      color: _dragging ? cs.primary : cs.outlineVariant,
                      width: _dragging ? 2 : 1,
                    ),
                  ),
                  padding: const EdgeInsets.all(ExpressiveSpacing.large),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!ctrl.hasStagedPayload)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Column(
                            children: [
                              Icon(
                                _dragging
                                    ? Icons.file_download_done_rounded
                                    : Icons.drive_folder_upload_rounded,
                                size: 36,
                                color: _dragging
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(height: ExpressiveSpacing.small),
                              Text(
                                _dragging
                                    ? 'Отпустите, чтобы добавить файлы'
                                    : 'Перетащите файлы или папки сюда',
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Или выберите вложения кнопками ниже, затем нажмите на нужное устройство',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        )
                      else ...[
                        Row(
                          children: [
                            Text(
                              'Готово к отправке',
                              style: theme.textTheme.titleMedium,
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: ctrl.clearAllStaged,
                              icon: const Icon(Icons.close_rounded, size: 18),
                              label: const Text('Очистить'),
                            ),
                          ],
                        ),
                        const SizedBox(height: ExpressiveSpacing.small),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final path in ctrl.stagedFiles)
                              InputChip(
                                avatar: const Icon(
                                  Icons.insert_drive_file_outlined,
                                  size: 16,
                                ),
                                label: Text(p.basename(path)),
                                onDeleted: () => ctrl.removeFile(path),
                              ),
                            if (ctrl.stagedTextBody != null)
                              InputChip(
                                avatar: Icon(
                                  ctrl.stagedTextType == TextType.url
                                      ? Icons.link_rounded
                                      : Icons.notes_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  ctrl.stagedTextTitle ?? 'Текст',
                                ),
                                onDeleted: ctrl.clearStagedText,
                              ),
                            if (ctrl.stagedWifiSsid != null)
                              InputChip(
                                avatar: const Icon(Icons.wifi_rounded, size: 16),
                                label: Text('Wi-Fi: ${ctrl.stagedWifiSsid}'),
                                onDeleted: ctrl.clearStagedWifi,
                              ),
                          ],
                        ),
                        const SizedBox(height: ExpressiveSpacing.medium),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: _pickFiles,
                            icon: const Icon(Icons.attach_file_rounded, size: 18),
                            label: const Text('Файлы'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _pickFolder,
                            icon: const Icon(Icons.folder_open_rounded, size: 18),
                            label: const Text('Папка'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _composeText(),
                            icon: const Icon(Icons.text_fields_rounded, size: 18),
                            label: const Text('Текст / URL'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _composeText(fromClipboard: true),
                            icon: const Icon(Icons.content_paste_rounded, size: 18),
                            label: const Text('Из буфера'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _composeWifi,
                            icon: const Icon(Icons.wifi_password_rounded, size: 18),
                            label: const Text('Wi-Fi'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _openQrDialog,
                            icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                            label: const Text('QR-код'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              // ---- Nearby Discovered Devices ----
              ExpressiveSectionHeader(
                'Устройства рядом',
                icon: Icons.radar_rounded,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ShapeLoadingIndicator(size: 20),
                    const SizedBox(width: 8),
                    Text(
                      'Поиск по mDNS',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (ctrl.discoveredTargets.isEmpty)
                ExpressiveCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 28,
                  ),
                  child: Column(
                    children: [
                      const ShapeLoadingIndicator(size: 44),
                      const SizedBox(height: ExpressiveSpacing.medium),
                      Text(
                        'Поиск устройств Quick Share в локальной сети…',
                        style: theme.textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Убедитесь, что на втором устройстве включён Quick Share и оно подключено к той же сети Wi-Fi, либо используйте QR-код.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              else
                ExpressiveGroup(
                  children: [
                    for (final target in ctrl.discoveredTargets)
                      _DiscoveredTargetTile(
                        target: target,
                        canSend: ctrl.hasStagedPayload,
                        activeMeta: ctrl.activeTransfers[target.id],
                        onTap: () => ctrl.sendToTarget(target.id),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DiscoveredTargetTile extends StatelessWidget {
  const _DiscoveredTargetTile({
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

    final subtitleParts = <String>[
      if (target.forSelfShare) 'Ваше устройство' else if (target.isKnown) 'Контакт',
      if (target.ipAddress != null) target.ipAddress!,
      target.medium,
    ];

    return ExpressiveGroupTile(
      onTap: onTap,
      child: Row(
        children: [
          ExpressiveIconBadge(
            icon: iconForDeviceType(target.deviceType.name),
            accent: target.forSelfShare
                ? ExpressiveAccent.tertiary
                : ExpressiveAccent.primary,
          ),
          const SizedBox(width: ExpressiveSpacing.large),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(target.deviceName, style: theme.textTheme.titleMedium),
                Text(
                  activeMeta != null
                      ? activeMeta!.status.label
                      : subtitleParts.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: canSend ? onTap : null,
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text('Отправить'),
          ),
        ],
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
    final peerName = target?.deviceName ?? 'Устройство #${meta.shareTargetId}';
    final incoming = target?.isIncoming ?? false;

    return ExpressiveGroupTile(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ExpressiveIconBadge(
                icon: incoming
                    ? Icons.download_rounded
                    : Icons.upload_rounded,
                accent: ExpressiveAccent.primary,
              ),
              const SizedBox(width: ExpressiveSpacing.medium),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$peerName · ${meta.status.label}',
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      '${formatBytes(meta.transferredBytes)} / ${formatBytes(meta.totalBytes)} · ${formatSpeed(meta.transferSpeed)} · ${formatEta(meta.estimatedTimeRemaining)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              if (meta.token != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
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
                tooltip: 'Отменить передачу',
                onPressed: onCancel,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: ExpressiveSpacing.small),
          LinearProgressIndicator(
            value: meta.status == TransferStatus.inProgress
                ? meta.progress.clamp(0.0, 1.0)
                : null,
          ),
        ],
      ),
    );
  }
}
