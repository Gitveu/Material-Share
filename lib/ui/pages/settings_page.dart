import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kequi/kequi.dart';

import '../../core/app_strings.dart';
import '../../core/desktop_shell.dart';
import '../../core/nearby_controller.dart';
import '../../core/update_service.dart';
import '../widgets/quick_share_dialogs.dart';
import '../widgets/update_dialog.dart';
import 'history_page.dart';

/// 1:1 equivalent of Google Quick Share's `/settings_page_v2`:
/// top bar with back arrow, title, and `?`, followed by a centered 560px
/// column with two calm grouped cards (`ExpressiveGroup`) and an expandable
/// `About Quick Share` drawer holding secondary & cross-platform options.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller});

  final NearbyController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _aboutExpanded = false;
  bool _contextMenuEnabled = false;
  bool _checkingUpdates = false;
  UpdateInfo? _availableUpdate = UpdateService.cachedUpdate;
  String? _updateStatusNote;

  @override
  void initState() {
    super.initState();
    if (DesktopShell.supportsFileManagerContextMenu()) {
      DesktopShell.isFileManagerContextMenuEnabled().then((enabled) {
        if (mounted) {
          setState(() => _contextMenuEnabled = enabled);
        }
      });
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdates) return;
    final existing = _availableUpdate;
    if (existing != null && existing.hasNewVersion) {
      await showUpdateDialog(context, existing, controller: widget.controller);
      return;
    }

    setState(() {
      _checkingUpdates = true;
      _updateStatusNote = null;
    });
    try {
      final info = await UpdateService.checkForUpdate(force: true);
      if (!mounted) return;
      final tr = AppStrings.of(context);
      setState(() {
        _checkingUpdates = false;
        _availableUpdate = info;
        _updateStatusNote = info == null
            ? '${tr.latestVersionInstalled} ($currentAppVersion)'
            : null;
      });
      if (info != null && info.hasNewVersion) {
        await showUpdateDialog(context, info, controller: widget.controller);
      } else {
        LiquidToast.show(
          LiquidToast(
            icon: Icons.check_circle_outline_rounded,
            message: Text(tr.latestVersionInstalled),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      setState(() {
        _checkingUpdates = false;
        _updateStatusNote = msg;
      });
      LiquidToast.show(
        LiquidToast(
          icon: Icons.info_outline_rounded,
          message: Text(msg),
        ),
      );
    }
  }

  Future<void> _toggleContextMenu(bool enabled) async {
    final ok = await DesktopShell.setFileManagerContextMenu(enabled);
    if (!mounted) return;
    if (ok) {
      setState(() => _contextMenuEnabled = enabled);
    }
  }

  Future<void> _editDeviceName(BuildContext context) async {
    final tr = AppStrings.of(context);
    final ctrl = TextEditingController(
      text: widget.controller.settings.deviceName,
    );
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr.deviceNameDialogTitle),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 64,
          decoration: InputDecoration(
            labelText: tr.deviceNameHint,
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(tr.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.isNotEmpty) {
      widget.controller.setDeviceName(res);
    }
  }

  Future<void> _pickSavePath() async {
    final uri = await FilePicker.pickDirectory();
    final dir = uri?.toFilePath();
    if (dir != null && dir.isNotEmpty) {
      widget.controller.setSavePath(dir);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final s = ctrl.settings;
        final acc = ctrl.account;
        final health = ctrl.health;
        final remaining = ctrl.highVisibilityRemaining;
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final tr = AppStrings.of(context);

        final visibilitySubtitle = remaining != null
            ? tr.tempEveryoneRemaining(
                remaining.inMinutes,
                remaining.inSeconds % 60,
              )
            : tr.visibilitySubtitle(s.visibility);

        const paletteSeeds = [
          (name: 'Google Blue', argb: 0xFF1A73E8),
          (name: 'Sage', argb: 0xFF3E8E6E),
          (name: 'Indigo', argb: 0xFF5C6BC0),
          (name: 'Terracotta', argb: 0xFFC46D50),
          (name: 'Plum', argb: 0xFF8E558A),
        ];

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
              tr.settingsTitle,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w400,
                fontSize: 22,
                color: cs.onSurface,
              ),
            ),
            actions: [
              IconButton(
                tooltip: tr.diagnosticsTitle,
                icon: Icon(
                  Icons.help_outline_rounded,
                  size: 22,
                  color: cs.onSurfaceVariant,
                ),
                onPressed: () => showDiagnosticsDialog(context, ctrl),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ---- Group 1: Device identity & visibility ----
                    ExpressiveGroup(
                      outerCorner: 18,
                      innerCorner: 4,
                      spacing: 2,
                      children: [
                        _CleanSettingsTile(
                          title: tr.deviceNameTitle,
                          subtitle: s.deviceName,
                          onTap: () => _editDeviceName(context),
                        ),
                        _CleanSettingsTile(
                          title: tr.visibilityTitle,
                          subtitle: visibilitySubtitle,
                          onTap: () => showVisibilityDialog(context, ctrl),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // ---- Group 2: Storage, startup, updates & About ----
                    ExpressiveGroup(
                      outerCorner: 18,
                      innerCorner: 4,
                      spacing: 2,
                      children: [
                        _CleanSettingsTile(
                          title: tr.savePathTitle,
                          subtitle: s.customSavePath.isEmpty
                              ? tr.defaultDownloads
                              : s.customSavePath,
                          onTap: _pickSavePath,
                        ),
                        _CleanSettingsTile(
                          title: tr.launchOnStartupTitle,
                          subtitle: tr.launchOnStartupSubtitle,
                          trailing: Switch(
                            value: s.launchOnStartup,
                            onChanged: (v) => ctrl.updateSettings(
                              s.copyWith(launchOnStartup: v),
                            ),
                          ),
                          onTap: () => ctrl.updateSettings(
                            s.copyWith(launchOnStartup: !s.launchOnStartup),
                          ),
                        ),
                        _CleanSettingsTile(
                          title: tr.autoAcceptTitle,
                          subtitle: tr.autoAcceptSubtitle,
                          trailing: Switch(
                            value: s.autoAcceptSelfShare,
                            onChanged: (v) => ctrl.updateSettings(
                              s.copyWith(autoAcceptSelfShare: v),
                            ),
                          ),
                          onTap: () => ctrl.updateSettings(
                            s.copyWith(
                              autoAcceptSelfShare: !s.autoAcceptSelfShare,
                            ),
                          ),
                        ),
                        _CleanSettingsTile(
                          title: tr.updatesTitle,
                          subtitle: _checkingUpdates
                              ? tr.checkingUpdates
                              : _availableUpdate != null &&
                                      _availableUpdate!.hasNewVersion
                                  ? tr.updateAvailableSubtitle(
                                      _availableUpdate!.displayLatestVersion,
                                    )
                                  : _updateStatusNote ??
                                      tr.checkUpdatesSubtitle(
                                        currentAppVersion,
                                      ),
                          trailing: _checkingUpdates
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                )
                              : _availableUpdate != null &&
                                      _availableUpdate!.hasNewVersion
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: cs.primaryContainer,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        _availableUpdate!.displayLatestVersion,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                          color: cs.onPrimaryContainer,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                  : Icon(
                                      Icons.system_update_alt_rounded,
                                      size: 20,
                                      color: cs.onSurfaceVariant,
                                    ),
                          onTap: _checkForUpdates,
                        ),
                        _CleanSettingsTile(
                          title: tr.aboutAppTitle,
                          subtitle: tr.versionLabel(
                            health?.appVersion ?? currentAppVersion,
                          ),
                          trailing: AnimatedRotation(
                            turns: _aboutExpanded ? 0.5 : 0.0,
                            duration: ExpressiveMotion.durationFast,
                            curve: ExpressiveMotion.emphasized,
                            child: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          onTap: () =>
                              setState(() => _aboutExpanded = !_aboutExpanded),
                        ),
                      ],
                    ),

                    // ---- Expandable Advanced / Account / Language / Theme section ----
                    AnimatedCrossFade(
                      duration: ExpressiveMotion.durationDefault,
                      sizeCurve: ExpressiveMotion.emphasized,
                      crossFadeState: _aboutExpanded
                          ? CrossFadeState.showSecond
                          : CrossFadeState.showFirst,
                      firstChild: const SizedBox.shrink(),
                      secondChild: Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ExpressiveGroup(
                              outerCorner: 18,
                              innerCorner: 4,
                              spacing: 2,
                              children: [
                                if (acc == null)
                                  _CleanSettingsTile(
                                    title: tr.signInGoogleTitle,
                                    subtitle: tr.signInGoogleSubtitle,
                                    trailing: Icon(
                                      Icons.login_rounded,
                                      size: 20,
                                      color: cs.primary,
                                    ),
                                    onTap: () =>
                                        triggerGoogleSignIn(context, ctrl),
                                  )
                                else ...[
                                  _CleanSettingsTile(
                                    title: acc.displayName,
                                    subtitle: acc.email,
                                    trailing: OutlinedButton(
                                      onPressed: ctrl.signOut,
                                      child: Text(tr.signOut),
                                    ),
                                  ),
                                  _CleanSettingsTile(
                                    title: tr.syncCertsTitle,
                                    subtitle:
                                        'PublishDevice / QuerySharedCredentials (nearby.googleapis.com)',
                                    trailing: Icon(
                                      Icons.sync_rounded,
                                      size: 20,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    onTap: () => ctrl.syncCloudNow(),
                                  ),
                                ],
                                _CleanSettingsTile(
                                  title: tr.bleNotifTitle,
                                  subtitle: tr.bleNotifSubtitle,
                                  trailing: Switch(
                                    value: s.fastInitiationNotification,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(fastInitiationNotification: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      fastInitiationNotification:
                                          !s.fastInitiationNotification,
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.autoCopyTextTitle,
                                  subtitle: tr.autoCopyTextSubtitle,
                                  trailing: Switch(
                                    value: s.autoCopyReceivedText,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(autoCopyReceivedText: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      autoCopyReceivedText:
                                          !s.autoCopyReceivedText,
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.autoOpenUrlsTitle,
                                  subtitle: tr.autoOpenUrlsSubtitle,
                                  trailing: Switch(
                                    value: s.autoOpenReceivedUrls,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(autoOpenReceivedUrls: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      autoOpenReceivedUrls:
                                          !s.autoOpenReceivedUrls,
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.organizeByDeviceTitle,
                                  subtitle: tr.organizeByDeviceSubtitle,
                                  trailing: Switch(
                                    value: s.organizeByDevice,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(organizeByDevice: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      organizeByDevice: !s.organizeByDevice,
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.playSoundsTitle,
                                  subtitle: tr.playSoundsSubtitle,
                                  trailing: Switch(
                                    value: s.playSounds,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(playSounds: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(playSounds: !s.playSounds),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.minimizeToTrayTitle,
                                  subtitle: tr.minimizeToTraySubtitle,
                                  trailing: Switch(
                                    value: s.minimizeToTray,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(minimizeToTray: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      minimizeToTray: !s.minimizeToTray,
                                    ),
                                  ),
                                ),
                                if (DesktopShell
                                    .supportsFileManagerContextMenu())
                                  _CleanSettingsTile(
                                    title: Platform.isWindows
                                        ? tr.contextMenuTitle
                                        : (Platform.isMacOS
                                            ? tr.macosContextMenuTitle
                                            : tr.linuxContextMenuTitle),
                                    subtitle: Platform.isWindows
                                        ? tr.contextMenuSubtitle
                                        : (Platform.isMacOS
                                            ? tr.macosContextMenuSubtitle
                                            : tr.linuxContextMenuSubtitle(
                                                DesktopShell
                                                        .detectLinuxDesktopEnvironment()
                                                    .displayName,
                                              )),
                                    trailing: Switch(
                                      value: _contextMenuEnabled,
                                      onChanged: _toggleContextMenu,
                                    ),
                                    onTap: () =>
                                        _toggleContextMenu(!_contextMenuEnabled),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            ExpressiveGroup(
                              outerCorner: 18,
                              innerCorner: 4,
                              spacing: 2,
                              children: [
                                ExpressiveGroupTile(
                                  color: cs.surfaceContainer,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 16,
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          tr.languageTitle,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        ExpressiveConnectedButtons<String>(
                                          selected: s.localeMode,
                                          onChanged: (lang) =>
                                              ctrl.updateSettings(
                                            s.copyWith(localeMode: lang),
                                          ),
                                          segments: [
                                            ExpressiveSegment(
                                              value: 'system',
                                              label: tr.languageSystem,
                                              icon: Icons.translate_rounded,
                                            ),
                                            ExpressiveSegment(
                                              value: 'ru',
                                              label: tr.languageRussian,
                                            ),
                                            ExpressiveSegment(
                                              value: 'en',
                                              label: tr.languageEnglish,
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                ExpressiveGroupTile(
                                  color: cs.surfaceContainer,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 16,
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          tr.themeTitle,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        ExpressiveConnectedButtons<String>(
                                          selected: s.themeMode,
                                          onChanged: (mode) =>
                                              ctrl.updateSettings(
                                            s.copyWith(themeMode: mode),
                                          ),
                                          segments: [
                                            ExpressiveSegment(
                                              value: 'system',
                                              label: tr.themeSystem,
                                              icon:
                                                  Icons.brightness_auto_rounded,
                                            ),
                                            ExpressiveSegment(
                                              value: 'light',
                                              label: tr.themeLight,
                                              icon: Icons.light_mode_rounded,
                                            ),
                                            ExpressiveSegment(
                                              value: 'dark',
                                              label: tr.themeDark,
                                              icon: Icons.dark_mode_rounded,
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.dynamicColorTitle,
                                  subtitle: tr.dynamicColorSubtitle,
                                  trailing: Switch(
                                    value: s.useDynamicColor,
                                    onChanged: (v) => ctrl.updateSettings(
                                      s.copyWith(useDynamicColor: v),
                                    ),
                                  ),
                                  onTap: () => ctrl.updateSettings(
                                    s.copyWith(
                                      useDynamicColor: !s.useDynamicColor,
                                    ),
                                  ),
                                ),
                                ExpressiveGroupTile(
                                  color: cs.surfaceContainer,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 16,
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          tr.paletteAccentTitle,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          children: [
                                            for (final seed in paletteSeeds)
                                              ChoiceChip(
                                                avatar: CircleAvatar(
                                                  backgroundColor:
                                                      Color(seed.argb),
                                                  radius: 7,
                                                ),
                                                label: Text(seed.name),
                                                selected: !s.useDynamicColor &&
                                                    s.seedColorArgb ==
                                                        seed.argb,
                                                onSelected: (_) =>
                                                    ctrl.updateSettings(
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
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            ExpressiveGroup(
                              outerCorner: 18,
                              innerCorner: 4,
                              spacing: 2,
                              children: [
                                _CleanSettingsTile(
                                  title: tr.historyTitle,
                                  subtitle: tr.historySubtitle,
                                  trailing: Icon(
                                    Icons.chevron_right_rounded,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          HistoryPage(controller: ctrl),
                                    ),
                                  ),
                                ),
                                _CleanSettingsTile(
                                  title: tr.diagnosticsTitle,
                                  subtitle: tr.diagnosticsSubtitle,
                                  onTap: () =>
                                      showDiagnosticsDialog(context, ctrl),
                                ),
                                if (Platform.isLinux)
                                  _CleanSettingsTile(
                                    title: tr.desktopEnvironmentTitle,
                                    subtitle: DesktopShell
                                            .detectLinuxDesktopEnvironment()
                                        .displayName,
                                  ),
                                _CleanSettingsTile(
                                  title: tr.osNetworkSettingsTitle,
                                  subtitle: tr.osNetworkSettingsSubtitle,
                                  onTap: () async {
                                    final ok =
                                        await DesktopShell.openSystemSettings(
                                      'network',
                                    );
                                    if (!ok) {
                                      final deName = Platform.isLinux
                                          ? DesktopShell
                                                  .detectLinuxDesktopEnvironment()
                                              .displayName
                                          : Platform.operatingSystem;
                                      LiquidToast.show(
                                        LiquidToast(
                                          icon: Icons.info_outline_rounded,
                                          message: Text(
                                            tr.osSettingsUnavailable(deName),
                                          ),
                                        ),
                                      );
                                    }
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            ExpressiveGroup(
                              outerCorner: 18,
                              innerCorner: 4,
                              spacing: 2,
                              children: [
                                _LinkAboutTile(
                                  icon: Icons.person_outline_rounded,
                                  title: tr.authorTitle,
                                  subtitle: 'Gitveu · github.com/Gitveu',
                                  onTap: () => DesktopShell.openUrl(
                                    'https://github.com/Gitveu',
                                  ),
                                ),
                                _LinkAboutTile(
                                  icon: Icons.code_rounded,
                                  title: tr.repositoryTitle,
                                  subtitle: 'github.com/Gitveu/Material-Share',
                                  onTap: () => DesktopShell.openUrl(
                                    'https://github.com/Gitveu/Material-Share',
                                  ),
                                ),
                                _LinkAboutTile(
                                  icon: Icons.palette_outlined,
                                  title: tr.designSystemTitle,
                                  subtitle: 'kequi · Lemonochka/keqdroid',
                                  onTap: () => DesktopShell.openUrl(
                                    'https://github.com/Lemonochka/keqdroid',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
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

/// Clean Quick Share settings row matching Screenshot 2:
/// bold title, muted subtitle, optional right switch/chevron, zero visual noise.
class _CleanSettingsTile extends StatelessWidget {
  const _CleanSettingsTile({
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
                    color: cs.onSurface,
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

/// Clean icon + title + subtitle link row (modeled after `keqdroid`'s About links, without avatar).
class _LinkAboutTile extends StatelessWidget {
  const _LinkAboutTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ExpressiveGroupTile(
      color: cs.surfaceContainer,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surfaceContainerHigh,
            ),
            child: Icon(icon, size: 19, color: cs.onSurfaceVariant),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.open_in_new_rounded,
            size: 16,
            color: cs.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}
