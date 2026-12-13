import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:kequi/kequi.dart';

import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';

/// 1:1 equivalent of Quick Share's Backup & Sync Pairing flow
/// (`/backup_edu_page`, `/backup_guide_page`, `/pairing_targets_dialog`,
/// `StartPairingClientDart`, `InitiatePairingDart`, `SaveBackupSettingsDart`).
class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.controller});

  final NearbyController controller;

  Future<void> _pickDefaultBackupDir() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir == null || dir.isEmpty) return;
    controller.saveBackupSettings(
      controller.backupSettings.copyWith(savePath: dir),
    );
  }

  Future<void> _pickBindingDir(SyncBinding binding) async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir == null || dir.isEmpty) return;
    controller.updateBindingSavePath(binding.bindingId, dir);
  }

  @override
  Widget build(BuildContext context) {
    final backup = controller.backupSettings;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ExpressivePage(
      title: 'Синхронизация и бэкап',
      largeTitle: false,
      children: [
        DesktopPageLayout(
          maxWidth: DesktopBreakpoints.serversContentMaxWidth,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExpressiveCard(
                child: Row(
                  children: [
                    const ExpressiveIconBadge(
                      icon: Icons.backup_rounded,
                      accent: ExpressiveAccent.tertiary,
                      size: 48,
                    ),
                    const SizedBox(width: ExpressiveSpacing.large),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Резервное копирование с Android и ПК',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Привяжите устройства один раз, чтобы автоматически сохранять фото и файлы в выбранную папку по локальной сети.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: ExpressiveSpacing.medium),
                    FilledButton.icon(
                      onPressed: () => controller.togglePairingScan(
                        !controller.pairingScanning,
                      ),
                      icon: Icon(
                        controller.pairingScanning
                            ? Icons.stop_rounded
                            : Icons.add_link_rounded,
                        size: 18,
                      ),
                      label: Text(
                        controller.pairingScanning
                            ? 'Остановить поиск'
                            : 'Привязать устройство',
                      ),
                    ),
                  ],
                ),
              ),
              const ExpressiveSectionHeader(
                'Параметры резервного копирования',
                icon: Icons.tune_rounded,
              ),
              ExpressiveGroup(
                children: [
                  ExpressiveSwitchTile(
                    icon: Icons.cloud_done_rounded,
                    title: 'Включить приём резервных копий',
                    subtitle:
                        'Разрешать привязанным устройствам синхронизировать файлы на этот компьютер',
                    value: backup.enabled,
                    onChanged: (v) => controller.saveBackupSettings(
                      backup.copyWith(enabled: v),
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.bolt_rounded,
                    title: 'Автоприём для привязанных устройств',
                    subtitle: 'Сохранять копии без подтверждения PIN-кодом',
                    value: backup.autoAccept,
                    onChanged: (v) => controller.saveBackupSettings(
                      backup.copyWith(autoAccept: v),
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.wifi_rounded,
                    title: 'Только по Wi-Fi / LAN',
                    subtitle: 'Не использовать медленные каналы для синхронизации',
                    value: backup.wifiOnly,
                    onChanged: (v) => controller.saveBackupSettings(
                      backup.copyWith(wifiOnly: v),
                    ),
                  ),
                  ExpressiveActionTile(
                    icon: Icons.folder_rounded,
                    title: 'Папка резервных копий по умолчанию',
                    subtitle: backup.savePath.isEmpty
                        ? 'Не выбрана'
                        : backup.savePath,
                    onTap: _pickDefaultBackupDir,
                  ),
                ],
              ),
              if (controller.pairingScanning) ...[
                ExpressiveSectionHeader(
                  'Устройства рядом для привязки',
                  icon: Icons.radar_rounded,
                  trailing: const ShapeLoadingIndicator(size: 20),
                ),
                if (controller.discoveredTargets.isEmpty)
                  ExpressiveCard(
                    child: Text(
                      'Поиск устройств для привязки… Убедитесь, что устройство открыто в Quick Share.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  ExpressiveGroup(
                    children: [
                      for (final t in controller.discoveredTargets)
                        ExpressiveGroupTile(
                          onTap: () => controller.pairDevice(t.id),
                          child: Row(
                            children: [
                              ExpressiveIconBadge(
                                icon: iconForDeviceType(t.deviceType.name),
                                accent: ExpressiveAccent.primary,
                              ),
                              const SizedBox(width: ExpressiveSpacing.large),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      t.deviceName,
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    Text(
                                      t.ipAddress ?? t.endpointId,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              FilledButton.tonal(
                                onPressed: () => controller.pairDevice(t.id),
                                child: const Text('Привязать'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
              ],
              const ExpressiveSectionHeader(
                'Привязанные устройства',
                icon: Icons.devices_rounded,
              ),
              if (backup.bindings.isEmpty)
                ExpressiveCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 28,
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.link_off_rounded,
                        size: 36,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(height: ExpressiveSpacing.small),
                      Text(
                        'Нет привязанных устройств',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Нажмите «Привязать устройство», чтобы выбрать телефон или компьютер в сети.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              else
                ExpressiveGroup(
                  children: [
                    for (final b in backup.bindings)
                      ExpressiveGroupTile(
                        onTap: () =>
                            DesktopShell.openPathInFileManager(b.savePath),
                        child: Row(
                          children: [
                            ExpressiveIconBadge(
                              icon: iconForDeviceType(b.remoteDeviceType.name),
                              accent: ExpressiveAccent.tertiary,
                            ),
                            const SizedBox(width: ExpressiveSpacing.large),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    b.remoteDeviceName,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  Text(
                                    b.savePath,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Сменить папку сохранения',
                              onPressed: () => _pickBindingDir(b),
                              icon: const Icon(Icons.folder_outlined),
                            ),
                            IconButton(
                              tooltip: 'Удалить привязку',
                              onPressed: () =>
                                  controller.deleteBinding(b.bindingId),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                color: cs.error,
                              ),
                            ),
                          ],
                        ),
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
