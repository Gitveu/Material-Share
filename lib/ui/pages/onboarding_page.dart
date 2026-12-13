import 'package:material_ui/material_ui.dart';
import 'package:kequi/kequi.dart';

import '../../core/app_strings.dart';
import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';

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
    await widget.controller.signInWithGoogle();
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
    final tr = AppStrings.of(context);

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
                            tr.appName,
                            style: theme.textTheme.headlineMedium,
                          ),
                          Text(
                            tr.onboardingSubtitle,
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
                ExpressiveSectionHeader(
                  tr.deviceNameTitle,
                  icon: Icons.laptop_rounded,
                ),
                ExpressiveCard(
                  child: TextField(
                    controller: _nameCtrl,
                    maxLength: 64,
                    decoration: InputDecoration(
                      labelText: tr.deviceNameTitle,
                      helperText: tr.deviceNameHint,
                      prefixIcon: const Icon(Icons.badge_outlined),
                    ),
                  ),
                ),
                ExpressiveSectionHeader(
                  tr.visibilityDropdownHint,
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
                        title: tr.visibilityLabel(mode),
                        subtitle: tr.visibilitySubtitle(mode),
                        selected: _visibility == mode,
                        onTap: () => setState(() => _visibility = mode),
                      ),
                  ],
                ),
                ExpressiveSectionHeader(
                  tr.onboardingAccountStep,
                  icon: Icons.account_circle_outlined,
                ),
                ExpressiveGroup(
                  children: [
                    ExpressiveActionTile(
                      icon: acc == null
                          ? Icons.login_rounded
                          : Icons.verified_user_rounded,
                      title: acc == null
                          ? tr.signInGoogleTitle
                          : acc.displayName,
                      subtitle: acc == null ? tr.onboardingAccountHint : acc.email,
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
                      label: Text(tr.onboardingFinish),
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
