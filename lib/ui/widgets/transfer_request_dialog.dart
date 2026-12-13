import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/models.dart';
import '../../core/nearby_controller.dart';
import '../theme.dart';

/// 1:1 equivalent of Quick Share's `/transfer_request_dialog`
/// with PIN verification, attachment preview, and Accept/Reject actions.
class TransferRequestDialog extends StatelessWidget {
  const TransferRequestDialog({
    super.key,
    required this.request,
    required this.onAccept,
    required this.onReject,
  });

  final PendingIncomingRequest request;
  final VoidCallback onAccept;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final target = request.target;
    final meta = request.metadata;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
      contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      title: Row(
        children: [
          ExpressiveIconBadge(
            icon: iconForDeviceType(target.deviceType.name),
            accent: ExpressiveAccent.primary,
            size: 44,
          ),
          const SizedBox(width: ExpressiveSpacing.medium),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  target.deviceName,
                  style: theme.textTheme.titleLarge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  target.forSelfShare
                      ? 'Ваше устройство хочет отправить файлы'
                      : 'Хочет поделиться с вами',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (meta.token != null && meta.token!.isNotEmpty) ...[
              ExpressiveCard(
                color: cs.primaryContainer.withValues(alpha: 0.45),
                corner: ExpressiveShape.large,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Icon(Icons.verified_user_rounded, color: cs.primary, size: 20),
                    const SizedBox(width: ExpressiveSpacing.medium),
                    Expanded(
                      child: Text(
                        'Сверьте PIN-код на обоих устройствах',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    ),
                    Text(
                      meta.token!,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: cs.onPrimaryContainer,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 3,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
            ],
            ExpressiveGroup(
              children: [
                for (final att in meta.attachments.take(5))
                  ExpressiveGroupTile(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          switch (att.kind) {
                            'text' => Icons.notes_rounded,
                            'wifi_credentials' => Icons.wifi_rounded,
                            _ => Icons.insert_drive_file_rounded,
                          },
                          size: 20,
                          color: cs.primary,
                        ),
                        const SizedBox(width: ExpressiveSpacing.medium),
                        Expanded(
                          child: Text(
                            att.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        if (att.size > 0)
                          Text(
                            formatBytes(att.size),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                      ],
                    ),
                  ),
                if (meta.attachments.length > 5)
                  ExpressiveGroupTile(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Text(
                      'И ещё ${meta.attachments.length - 5} влож. · всего ${formatBytes(meta.totalBytes)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: onReject,
          child: const Text('Отклонить'),
        ),
        FilledButton.icon(
          onPressed: onAccept,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('Принять'),
        ),
      ],
    );
  }
}

/// Shows this device's Quick Share QR code (`https://near.by/qrcode?...`)
/// or lets the user paste a peer's QR URL to connect and send directly.
class QrShareDialog extends StatefulWidget {
  const QrShareDialog({
    super.key,
    required this.controller,
  });

  final NearbyController controller;

  @override
  State<QrShareDialog> createState() => _QrShareDialogState();
}

class _QrShareDialogState extends State<QrShareDialog> {
  String? _qrUrl;
  final _remoteQrCtrl = TextEditingController();
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _qrUrl = widget.controller.generateQrCodeUrl();
  }

  @override
  void dispose() {
    _remoteQrCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AlertDialog(
      title: const Text('Обмен по QR-коду'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpressiveConnectedButtons<int>(
              selected: _tab,
              onChanged: (v) => setState(() => _tab = v),
              segments: const [
                ExpressiveSegment(
                  value: 0,
                  label: 'Мой QR (приём)',
                  icon: Icons.qr_code_2_rounded,
                ),
                ExpressiveSegment(
                  value: 1,
                  label: 'Отправить по QR',
                  icon: Icons.qr_code_scanner_rounded,
                ),
              ],
            ),
            const SizedBox(height: ExpressiveSpacing.large),
            if (_tab == 0) ...[
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: ExpressiveShape.radius(ExpressiveShape.large),
                    border: Border.all(color: cs.outlineVariant),
                  ),
                  child: _qrUrl == null
                      ? const SizedBox.square(
                          dimension: 200,
                          child: Center(child: ShapeLoadingIndicator()),
                        )
                      : QrImageView(
                          data: _qrUrl!,
                          size: 208,
                          backgroundColor: Colors.white,
                        ),
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              Text(
                'Отсканируйте код на другом устройстве Quick Share — соединение установится с автоматическим подтверждением без PIN.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (_qrUrl != null) ...[
                const SizedBox(height: ExpressiveSpacing.small),
                ExpressiveActionTile(
                  icon: Icons.copy_rounded,
                  title: 'Скопировать ссылку QR',
                  subtitle: _qrUrl!,
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: _qrUrl!));
                    LiquidToast.show(
                      const LiquidToast(
                        icon: Icons.check_rounded,
                        message: Text('Ссылка QR скопирована'),
                      ),
                    );
                  },
                ),
              ],
            ] else ...[
              TextField(
                controller: _remoteQrCtrl,
                decoration: const InputDecoration(
                  labelText: 'Ссылка QR (https://near.by/qrcode?...)',
                  hintText: 'Вставьте ссылку, считанную с другого устройства',
                  prefixIcon: Icon(Icons.link_rounded),
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              ExpressiveNotice(
                color: cs.primary,
                icon: Icons.info_outline_rounded,
                text: widget.controller.hasStagedPayload
                    ? 'Будут отправлены все выбранные файлы/вложения напрямую по адресу из QR.'
                    : 'Сначала добавьте файлы, текст или Wi-Fi на главном экране.',
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (_tab == 0)
          TextButton.icon(
            onPressed: () => setState(
              () => _qrUrl = widget.controller.generateQrCodeUrl(),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Обновить код'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
        if (_tab == 1)
          FilledButton.icon(
            onPressed: widget.controller.hasStagedPayload
                ? () {
                    final ok = widget.controller.sendViaQrUrl(_remoteQrCtrl.text);
                    if (ok && context.mounted) {
                      Navigator.of(context).pop();
                    }
                  }
                : null,
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('Отправить'),
          ),
      ],
    );
  }
}

/// Dialog for staging a Text or URL attachment (matching Quick Share text/URL share).
class ComposeTextDialog extends StatefulWidget {
  const ComposeTextDialog({super.key, this.initialBody});

  final String? initialBody;

  @override
  State<ComposeTextDialog> createState() => _ComposeTextDialogState();
}

class _ComposeTextDialogState extends State<ComposeTextDialog> {
  final _titleCtrl = TextEditingController();
  late final _bodyCtrl = TextEditingController(text: widget.initialBody ?? '');
  TextType _type = TextType.text;

  @override
  void initState() {
    super.initState();
    _detectType(_bodyCtrl.text);
  }

  void _detectType(String value) {
    final trimmed = value.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      _type = TextType.url;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Отправить текст или ссылку'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExpressiveConnectedButtons<TextType>(
              selected: _type,
              onChanged: (v) => setState(() => _type = v),
              segments: const [
                ExpressiveSegment(value: TextType.text, label: 'Текст'),
                ExpressiveSegment(value: TextType.url, label: 'Ссылка'),
                ExpressiveSegment(value: TextType.phoneNumber, label: 'Телефон'),
              ],
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(
                labelText: 'Заголовок (необязательно)',
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _bodyCtrl,
              maxLines: 4,
              onChanged: (v) => setState(() => _detectType(v)),
              decoration: const InputDecoration(
                labelText: 'Содержимое',
                hintText: 'Введите текст или URL…',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            final body = _bodyCtrl.text.trim();
            if (body.isEmpty) return;
            Navigator.of(context).pop((
              title: _titleCtrl.text.trim().isEmpty
                  ? (_type == TextType.url ? 'Ссылка' : 'Текст')
                  : _titleCtrl.text.trim(),
              body: body,
              type: _type,
            ));
          },
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}

/// Dialog for staging Wi-Fi credentials attachment (`WifiCredentialsMetadata`).
class ComposeWifiDialog extends StatefulWidget {
  const ComposeWifiDialog({super.key});

  @override
  State<ComposeWifiDialog> createState() => _ComposeWifiDialogState();
}

class _ComposeWifiDialogState extends State<ComposeWifiDialog> {
  final _ssidCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  WifiSecurityType _security = WifiSecurityType.psk;
  bool _hidden = false;

  @override
  void dispose() {
    _ssidCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Поделиться сетью Wi-Fi'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _ssidCtrl,
              decoration: const InputDecoration(
                labelText: 'Имя сети (SSID)',
                prefixIcon: Icon(Icons.wifi_rounded),
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            DropdownButtonFormField<WifiSecurityType>(
              initialValue: _security,
              decoration: const InputDecoration(labelText: 'Тип защиты'),
              items: [
                for (final s in [
                  WifiSecurityType.psk,
                  WifiSecurityType.sae,
                  WifiSecurityType.open,
                  WifiSecurityType.wep,
                ])
                  DropdownMenuItem(value: s, child: Text(s.label)),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _security = v);
              },
            ),
            if (_security != WifiSecurityType.open) ...[
              const SizedBox(height: ExpressiveSpacing.medium),
              TextField(
                controller: _passCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Пароль',
                  prefixIcon: Icon(Icons.lock_outline_rounded),
                ),
              ),
            ],
            const SizedBox(height: ExpressiveSpacing.small),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Скрытая сеть (Hidden SSID)'),
              value: _hidden,
              onChanged: (v) => setState(() => _hidden = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            final ssid = _ssidCtrl.text.trim();
            if (ssid.isEmpty) return;
            Navigator.of(context).pop((
              ssid: ssid,
              password: _security == WifiSecurityType.open
                  ? null
                  : _passCtrl.text,
              security: _security,
              hidden: _hidden,
            ));
          },
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}
