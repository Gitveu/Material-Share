import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../../core/desktop_shell.dart';
import '../../core/nearby_controller.dart';

/// 1:1 equivalent of Quick Share's `/settings_page_v2`, `/account_menu`,
/// `/device_name_dialog`, `/visibility_dialog`, and `/about_setting`
/// built on `packages/kequi`.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller});

  final NearbyController controller;

  Future<void> _editDeviceName(BuildContext context) async {
    final ctrl = TextEditingController(text: controller.settings.deviceName);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Имя устройства'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 64,
          decoration: const InputDecoration(
            labelText: 'Имя в Quick Share',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.isNotEmpty) {
      controller.setDeviceName(res);
    }
  }

  Future<void> _pickSavePath() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      controller.setSavePath(dir);
    }
  }

  Future<void> _editOAuthConfig(BuildContext context) async {
    final idCtrl = TextEditingController(
      text: controller.settings.oauthClientId ?? '',
    );
    final secretCtrl = TextEditingController(
      text: controller.settings.oauthClientSecret ?? '',
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Конфигурация Google OAuth 2.0'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ExpressiveNotice(
                color: Color(0xFF1A73E8),
                icon: Icons.security_rounded,
                text:
                    'Для входа в аккаунт Google и облачных RPC nearby.googleapis.com укажите Desktop OAuth Client ID (или задайте переменные NEARBY_OAUTH_CLIENT_ID / NEARBY_OAUTH_CLIENT_SECRET).',
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(
                  labelText: 'OAuth Client ID',
                  hintText: 'xxxx.apps.googleusercontent.com',
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              TextField(
                controller: secretCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'OAuth Client Secret (необязательно для PKCE)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (saved == true) {
      controller.updateSettings(
        controller.settings.copyWith(
          oauthClientId: idCtrl.text.trim().isEmpty ? null : idCtrl.text.trim(),
          oauthClientSecret:
              secretCtrl.text.trim().isEmpty ? null : secretCtrl.text.trim(),
        ),
      );
    }
    idCtrl.dispose();
    secretCtrl.dispose();
  }

  Future<void> _showDiagnosticsDump(BuildContext context) async {
    final dump = controller.dumpDiagnostics();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Диагностический дамп Quick Share'),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: SelectableText(
              dump,
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    height: 1.4,
                  ),
            ),
          ),
        ),
        actions: [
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = controller.settings;
    final acc = controller.account;
    final health = controller.health;
    final cs = Theme.of(context).colorScheme;

    const paletteSeeds = [
      (name: 'Google Blue', argb: 0xFF1A73E8),
      (name: 'Sage', argb: 0xFF3E8E6E),
      (name: 'Indigo', argb: 0xFF5C6BC0),
      (name: 'Terracotta', argb: 0xFFC46D50),
      (name: 'Plum', argb: 0xFF8E558A),
    ];

    return ExpressivePage(
      title: 'Настройки',
      largeTitle: false,
      children: [
        DesktopPageLayout(
          maxWidth: DesktopBreakpoints.serversContentMaxWidth,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---- Google Account & Cloud RPCs ----
              const ExpressiveSectionHeader(
                'Аккаунт Google и облако',
                icon: Icons.account_circle_rounded,
              ),
              ExpressiveGroup(
                children: [
                  if (acc == null)
                    ExpressiveActionTile(
                      icon: Icons.login_rounded,
                      title: 'Войти в аккаунт Google',
                      subtitle:
                          'OAuth 2.0 PKCE + сертификаты контактов и «Ваших устройств»',
                      accent: ExpressiveAccent.primary,
                      onTap: () => controller.signInWithGoogle(),
                    )
                  else ...[
                    ExpressiveGroupTile(
                      child: Row(
                        children: [
                          ExpressiveIconBadge(
                            icon: Icons.verified_user_rounded,
                            accent: ExpressiveAccent.primary,
                          ),
                          const SizedBox(width: ExpressiveSpacing.large),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  acc.displayName,
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                                Text(
                                  acc.email,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: cs.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          OutlinedButton(
                            onPressed: controller.signOut,
                            child: const Text('Выйти'),
                          ),
                        ],
                      ),
                    ),
                    ExpressiveActionTile(
                      icon: Icons.sync_rounded,
                      title: 'Синхронизировать сертификаты и привязки',
                      subtitle:
                          'PublishDevice / QuerySharedCredentials / ListBindings (nearby.googleapis.com)',
                      onTap: () => controller.syncCloudNow(),
                    ),
                  ],
                  ExpressiveActionTile(
                    icon: Icons.key_rounded,
                    title: 'Настройки OAuth 2.0 Client',
                    subtitle: s.oauthClientId ?? 'Не задан (или из env)',
                    onTap: () => _editOAuthConfig(context),
                  ),
                ],
              ),

              // ---- Device & Sharing ----
              const ExpressiveSectionHeader(
                'Устройство и приём',
                icon: Icons.devices_rounded,
              ),
              ExpressiveGroup(
                children: [
                  ExpressiveActionTile(
                    icon: Icons.badge_outlined,
                    title: 'Имя устройства',
                    subtitle: s.deviceName,
                    onTap: () => _editDeviceName(context),
                  ),
                  ExpressiveActionTile(
                    icon: Icons.folder_open_rounded,
                    title: 'Папка сохранения файлов',
                    subtitle: s.customSavePath.isEmpty
                        ? 'Загрузки по умолчанию'
                        : s.customSavePath,
                    onTap: _pickSavePath,
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.verified_rounded,
                    title: 'Автоприём с ваших устройств',
                    subtitle:
                        'Принимать файлы от устройств с тем же аккаунтом без подтверждения PIN',
                    value: s.autoAcceptSelfShare,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(autoAcceptSelfShare: v),
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.notifications_active_outlined,
                    title: 'Уведомления о быстрой передаче рядом',
                    subtitle: 'Реагировать на BLE Fast Initiation поблизости',
                    value: s.fastInitiationNotification,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(fastInitiationNotification: v),
                    ),
                  ),
                ],
              ),

              // ---- Appearance (kequi) ----
              const ExpressiveSectionHeader(
                'Оформление (kequi)',
                icon: Icons.palette_outlined,
              ),
              ExpressiveGroup(
                children: [
                  ExpressiveGroupTile(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Тема интерфейса',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: ExpressiveSpacing.small),
                        ExpressiveConnectedButtons<String>(
                          selected: s.themeMode,
                          onChanged: (mode) => controller.updateSettings(
                            s.copyWith(themeMode: mode),
                          ),
                          segments: const [
                            ExpressiveSegment(
                              value: 'system',
                              label: 'Системная',
                              icon: Icons.brightness_auto_rounded,
                            ),
                            ExpressiveSegment(
                              value: 'light',
                              label: 'Светлая',
                              icon: Icons.light_mode_rounded,
                            ),
                            ExpressiveSegment(
                              value: 'dark',
                              label: 'Тёмная',
                              icon: Icons.dark_mode_rounded,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.auto_awesome_rounded,
                    title: 'Динамический цвет системы',
                    subtitle:
                        'Использовать системный акцент Material You (если поддерживается ОС)',
                    value: s.useDynamicColor,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(useDynamicColor: v),
                    ),
                  ),
                  ExpressiveGroupTile(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Базовый акцент палитры',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: ExpressiveSpacing.small),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final seed in paletteSeeds)
                              ChoiceChip(
                                avatar: CircleAvatar(
                                  backgroundColor: Color(seed.argb),
                                  radius: 8,
                                ),
                                label: Text(seed.name),
                                selected: s.seedColorArgb == seed.argb,
                                onSelected: (_) => controller.updateSettings(
                                  s.copyWith(
                                    seedColorArgb: seed.argb,
                                    useDynamicColor: false,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              // ---- Desktop & Diagnostics ----
              const ExpressiveSectionHeader(
                'Система и диагностика',
                icon: Icons.tune_rounded,
              ),
              ExpressiveGroup(
                children: [
                  ExpressiveSwitchTile(
                    icon: Icons.power_settings_new_rounded,
                    title: 'Запускать при входе в систему',
                    subtitle: 'Поддерживать приём Quick Share в фоне',
                    value: s.launchOnStartup,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(launchOnStartup: v),
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.minimize_rounded,
                    title: 'Сворачивать в системный трей',
                    subtitle: 'Не завершать приём при закрытии окна',
                    value: s.minimizeToTray,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(minimizeToTray: v),
                    ),
                  ),
                  ExpressiveSwitchTile(
                    icon: Icons.analytics_outlined,
                    title: 'Диагностические данные',
                    subtitle: 'Собирать локальную телеметрию для отладки',
                    value: s.analyticsEnabled,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(analyticsEnabled: v),
                    ),
                  ),
                  ExpressiveActionTile(
                    icon: Icons.bug_report_outlined,
                    title: 'Экспорт диагностического дампа',
                    subtitle: 'Сформировать отчёт о состоянии радио, сети и сессий',
                    onTap: () => _showDiagnosticsDump(context),
                  ),
                  ExpressiveActionTile(
                    icon: Icons.settings_ethernet_rounded,
                    title: 'Открыть настройки сети ОС',
                    subtitle: 'Проверить Wi-Fi и брандмауэр',
                    onTap: () => DesktopShell.openSystemSettings('network'),
                  ),
                  ExpressiveActionTile(
                    icon: Icons.info_outline_rounded,
                    title: 'О приложении Quick Share',
                    subtitle:
                        'Версия протокола ${health?.appVersion ?? '1.0.2757'} · Rust Core FFI + Flutter kequi (AGPL-3.0)',
                    onTap: () => _showDiagnosticsDump(context),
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
