import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kequi/kequi.dart';

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';

/// 1:1 equivalent of Quick Share's Backup & Sync Pairing flow
/// (`/backup_edu_page`, `/backup_guide_page`, `/pairing_targets_dialog`).
class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.controller});

  final NearbyController controller;

  Future<void> _pickDefaultBackupDir() async {
    final uri = await FilePicker.pickDirectory();
    final dir = uri?.toFilePath();
    if (dir == null || dir.isEmpty) return;
    controller.saveBackupSettings(
      controller.backupSettings.copyWith(savePath: dir),
    );
  }

  Future<void> _pickBindingDir(SyncBinding binding) async {
    final uri = await FilePicker.pickDirectory();
    final dir = uri?.toFilePath();
    if (dir == null || dir.isEmpty) return;
    controller.updateBindingSavePath(binding.bindingId, dir);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final backup = controller.backupSettings;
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
              tr.backupTitle,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w400,
                fontSize: 22,
                color: cs.onSurface,
              ),
            ),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: cs.primary,
                            ),
                            child: Icon(
                              Icons.backup_outlined,
                              color: cs.onPrimary,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  tr.backupEnableTitle,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  tr.backupEnableSubtitle,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 14),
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
                                  ? tr.stopPairingAction
                                  : tr.pairDeviceAction,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    ExpressiveGroup(
                      outerCorner: 18,
                      innerCorner: 4,
                      spacing: 2,
                      children: [
                        _BackupSettingRow(
                          title: 'Включить приём резервных копий',
                          subtitle:
                              'Разрешать привязанным устройствам синхронизировать файлы на этот компьютер',
                          trailing: Switch(
                            value: backup.enabled,
                            onChanged: (v) => controller.saveBackupSettings(
                              backup.copyWith(enabled: v),
                            ),
                          ),
                          onTap: () => controller.saveBackupSettings(
                            backup.copyWith(enabled: !backup.enabled),
                          ),
                        ),
                        _BackupSettingRow(
                          title: 'Автоприём для привязанных устройств',
                          subtitle: 'Сохранять копии без подтверждения',
                          trailing: Switch(
                            value: backup.autoAccept,
                            onChanged: (v) => controller.saveBackupSettings(
                              backup.copyWith(autoAccept: v),
                            ),
                          ),
                          onTap: () => controller.saveBackupSettings(
                            backup.copyWith(autoAccept: !backup.autoAccept),
                          ),
                        ),
                        _BackupSettingRow(
                          title: 'Только по Wi-Fi / LAN',
                          subtitle:
                              'Не использовать медленные каналы для синхронизации',
                          trailing: Switch(
                            value: backup.wifiOnly,
                            onChanged: (v) => controller.saveBackupSettings(
                              backup.copyWith(wifiOnly: v),
                            ),
                          ),
                          onTap: () => controller.saveBackupSettings(
                            backup.copyWith(wifiOnly: !backup.wifiOnly),
                          ),
                        ),
                        _BackupSettingRow(
                          title: 'Папка резервных копий по умолчанию',
                          subtitle: backup.savePath.isEmpty
                              ? 'Не выбрана'
                              : backup.savePath,
                          onTap: _pickDefaultBackupDir,
                        ),
                      ],
                    ),
                    if (controller.pairingScanning) ...[
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Text(
                            'Устройства рядом для привязки',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const Spacer(),
                          const ShapeLoadingIndicator(size: 16),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (controller.discoveredTargets.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainer,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Text(
                            'Поиск устройств для привязки… Убедитесь, что устройство открыто в режиме обмена.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      else
                        ExpressiveGroup(
                          outerCorner: 18,
                          innerCorner: 4,
                          spacing: 2,
                          children: [
                            for (final t in controller.discoveredTargets)
                              ExpressiveGroupTile(
                                color: cs.surfaceContainer,
                                onTap: () => controller.pairDevice(t.id),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 38,
                                      height: 38,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: cs.primary,
                                      ),
                                      child: Icon(
                                        iconForDeviceType(t.deviceType.name),
                                        size: 19,
                                        color: cs.onPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            t.deviceName,
                                            style: theme.textTheme.titleSmall
                                                ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            t.ipAddress ?? t.endpointId,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    FilledButton.tonal(
                                      onPressed: () =>
                                          controller.pairDevice(t.id),
                                      child: const Text('Привязать'),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                    ],
                    const SizedBox(height: 20),
                    Text(
                      'Привязанные устройства',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (backup.bindings.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.link_off_rounded,
                              size: 34,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Нет привязанных устройств',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Нажмите «Привязать», чтобы выбрать телефон или компьютер в сети.',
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
                        outerCorner: 18,
                        innerCorner: 4,
                        spacing: 2,
                        children: [
                          for (final b in backup.bindings)
                            ExpressiveGroupTile(
                              color: cs.surfaceContainer,
                              onTap: () => DesktopShell.openPathInFileManager(
                                b.savePath,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 14,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: cs.secondaryContainer,
                                    ),
                                    child: Icon(
                                      iconForDeviceType(
                                          b.remoteDeviceType.name),
                                      size: 19,
                                      color: cs.onSecondaryContainer,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          b.remoteDeviceName,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          b.savePath,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Сменить папку сохранения',
                                    onPressed: () => _pickBindingDir(b),
                                    icon: const Icon(
                                      Icons.folder_outlined,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Удалить привязку',
                                    onPressed: () =>
                                        controller.deleteBinding(b.bindingId),
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 20,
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
            ),
          ),
        );
      },
    );
  }
}

class _BackupSettingRow extends StatelessWidget {
  const _BackupSettingRow({
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ExpressiveGroupTile(
      color: cs.surfaceContainer,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 13,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 16),
            trailing!,
          ],
        ],
      ),
    );
  }
}
