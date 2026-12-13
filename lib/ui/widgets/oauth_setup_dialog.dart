import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:kequi/kequi.dart';

import '../../core/nearby_controller.dart';

/// Dialog for configuring Google Desktop OAuth 2.0 credentials (manual entry or
/// 1-click import of `client_secret_*.json` from Google Cloud Console).
/// Returns `true` if saved and the user requested to proceed with Google Sign-In.
class OAuthSetupDialog extends StatefulWidget {
  const OAuthSetupDialog({
    super.key,
    required this.controller,
    this.proceedToSignIn = false,
  });

  final NearbyController controller;
  final bool proceedToSignIn;

  static Future<bool> show(
    BuildContext context,
    NearbyController controller, {
    bool proceedToSignIn = false,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => OAuthSetupDialog(
        controller: controller,
        proceedToSignIn: proceedToSignIn,
      ),
    );
    return result == true;
  }

  @override
  State<OAuthSetupDialog> createState() => _OAuthSetupDialogState();
}

class _OAuthSetupDialogState extends State<OAuthSetupDialog> {
  late final _idCtrl = TextEditingController(
    text: widget.controller.settings.oauthClientId ?? '',
  );
  late final _secretCtrl = TextEditingController(
    text: widget.controller.settings.oauthClientSecret ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _idCtrl.dispose();
    _secretCtrl.dispose();
    super.dispose();
  }

  Future<void> _importJson() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = res?.files.single.path;
    if (path == null || path.isEmpty) return;
    try {
      final raw = await File(path).readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final section = (decoded['installed'] ?? decoded['web'] ?? decoded)
          as Map<String, dynamic>;
      final clientId = section['client_id']?.toString().trim() ?? '';
      final clientSecret = section['client_secret']?.toString().trim() ?? '';
      if (clientId.isEmpty) {
        setState(() => _error = 'В файле JSON не найдено поле client_id');
        return;
      }
      setState(() {
        _idCtrl.text = clientId;
        _secretCtrl.text = clientSecret;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'Не удалось прочитать JSON: $e');
    }
  }

  void _save() {
    final id = _idCtrl.text.trim();
    final secret = _secretCtrl.text.trim();
    if (widget.proceedToSignIn && id.isEmpty) {
      setState(() => _error = 'Укажите OAuth Client ID или импортируйте JSON');
      return;
    }
    widget.controller.updateSettings(
      widget.controller.settings.copyWith(
        oauthClientId: id.isEmpty ? null : id,
        oauthClientSecret: secret.isEmpty ? null : secret,
      ),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Настройка входа Google OAuth 2.0'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpressiveNotice(
              color: cs.primary,
              icon: Icons.security_rounded,
              text:
                  'Обмен по Wi-Fi LAN, Bluetooth и QR-коду работает без входа в Google. '
                  'В релизных сборках OAuth-клиент встраивается при компиляции (Windows, macOS, Linux) '
                  'без установленного .exe. При самостоятельной сборке укажите свой Desktop OAuth Client ID '
                  'или импортируйте client_secret_*.json (используются стандартные scopes openid/email/profile).',
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _importJson,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('Импортировать client_secret_*.json'),
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _idCtrl,
              decoration: const InputDecoration(
                labelText: 'OAuth Client ID',
                hintText: 'xxxx.apps.googleusercontent.com',
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _secretCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'OAuth Client Secret (для Desktop App)',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: ExpressiveSpacing.small),
              Text(
                _error!,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: cs.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: _save,
          icon: Icon(
            widget.proceedToSignIn ? Icons.login_rounded : Icons.save_rounded,
            size: 18,
          ),
          label: Text(
            widget.proceedToSignIn ? 'Сохранить и войти' : 'Сохранить',
          ),
        ),
      ],
    );
  }
}
