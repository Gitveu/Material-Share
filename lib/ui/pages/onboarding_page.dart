import 'package:flutter/material.dart';
import 'package:kequi/kequi.dart';

import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';
import '../widgets/oauth_setup_dialog.dart';

/// 1:1 equivalent of Quick Share's `/onboarding_page` styled with `kequi`.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.controller});

  final NearbyController controller;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  late final TextEditingController _nameCtrl = TextEditingController(
    text: widget.controller.settings.deviceName,
  );
  late VisibilityMode _visibility = widget.controller.settings.visibility;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    final result = await widget.controller.signInWithGoogle();
    if (!mounted) return;
    if (result == SignInTriggerResult.needsOAuthConfig) {
      final saved = await OAuthSetupDialog.show(
        context,
        widget.controller,
        proceedToSignIn: true,
      );
      if (saved && mounted) {
        await widget.controller.signInWithGoogle();
      }
    }
  }

  void _finish() {
    final name = _nameCtrl.text.trim();
    if (name.isNotEmpty) {
      widget.controller.setDeviceName(name);
    }
    widget.controller.setVisibility(_visibility);
    widget.controller.completeOnboarding();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final acc = widget.controller.account;

    return Scaffold(
      backgroundColor: cs.surface,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ExpressiveSpacing.extraLarge),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ExpressiveIconBadge(
                      icon: Icons.near_me_rounded,
                      accent: ExpressiveAccent.primary,
                      size: 56,
                      iconSize: 28,
                    ),
                    const SizedBox(width: ExpressiveSpacing.large),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Quick Share',
                            style: theme.textTheme.headlineMedium,
                          ),
                          Text(
                            'Быстрый обмен файлами, ссылками и сетями Wi-Fi с устройствами рядом',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ExpressiveSpacing.extraLarge),
                const ExpressiveSectionHeader(
                  'Устройство',
                  icon: Icons.laptop_rounded,
                ),
                ExpressiveCard(
                  child: TextField(
                    controller: _nameCtrl,
                    maxLength: 64,
                    decoration: const InputDecoration(
                      labelText: 'Имя этого устройства',
                      helperText: 'Отображается на устройствах рядом при обмене',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                  ),
                ),
                const ExpressiveSectionHeader(
                  'Кто может отправлять вам файлы',
                  icon: Icons.visibility_rounded,
                ),
                ExpressiveGroup(
                  children: [
                    for (final mode in [
                      VisibilityMode.everyone,
                      VisibilityMode.yourDevices,
                      VisibilityMode.allContacts,
                      VisibilityMode.noOne,
                    ])
                      ExpressiveActionTile(
                        icon: iconForVisibility(mode.wireName),
                        title: mode.label,
                        subtitle: mode.description,
                        selected: _visibility == mode,
                        onTap: () => setState(() => _visibility = mode),
                      ),
                  ],
                ),
                const ExpressiveSectionHeader(
                  'Аккаунт Google (необязательно)',
                  icon: Icons.account_circle_outlined,
                ),
                ExpressiveGroup(
                  children: [
                    ExpressiveActionTile(
                      icon: acc == null
                          ? Icons.login_rounded
                          : Icons.verified_user_rounded,
                      title: acc == null
                          ? 'Войти в аккаунт Google'
                          : acc.displayName,
                      subtitle: acc == null
                          ? 'Для автоматического приёма с ваших устройств и обмена с контактами'
                          : acc.email,
                      accent: ExpressiveAccent.tertiary,
                      onTap: _signIn,
                    ),
                  ],
                ),
                const SizedBox(height: ExpressiveSpacing.extraLarge),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton.icon(
                      onPressed: _finish,
                      icon: const Icon(Icons.arrow_forward_rounded),
                      label: const Text('Начать работу'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
