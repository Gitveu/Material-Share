import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/app_strings.dart';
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
    final tr = AppStrings.of(context);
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
                      ? (tr.isRu
                          ? 'Ваше устройство хочет отправить файлы'
                          : 'Your device wants to share files')
                      : (tr.isRu
                          ? 'Хочет поделиться с вами'
                          : 'Wants to share with you'),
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
            if (meta.token != null &&
                meta.token!.isNotEmpty &&
                !target.forSelfShare) ...[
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
                        tr.pinLabel,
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
                      tr.moreAttachments(
                        meta.attachments.length - 5,
                        formatBytes(meta.totalBytes),
                      ),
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
          child: Text(tr.reject),
        ),
        FilledButton.icon(
          onPressed: onAccept,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(tr.accept),
        ),
      ],
    );
  }
}

/// Shows this device's Quick Share QR code (`https://quickshare.google/qrcode#key=...`)
/// for Android phones to scan, or lets the user paste an Android sender's QR URL
/// to advertise TLV type 1 (`kQrCode`) and receive automatically without PIN.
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
  bool _autoSent = false;

  @override
  void initState() {
    super.initState();
    _qrUrl = widget.controller.generateQrCodeUrl();
    widget.controller.addListener(_onControllerUpdate);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdate);
    _remoteQrCtrl.dispose();
    super.dispose();
  }

  ShareTarget? get _matchedQrPeer {
    for (final t in widget.controller.discoveredTargets) {
      if (t.medium == 'QR_WIFI_LAN') return t;
    }
    return null;
  }

  void _onControllerUpdate() {
    if (!mounted || _tab != 0) return;
    final peer = _matchedQrPeer;
    if (peer != null && widget.controller.hasStagedPayload && !_autoSent) {
      _autoSent = true;
      widget.controller.sendToTarget(peer.id);
      Navigator.of(context).pop();
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = AppStrings.of(context);
    final qrPeer = _matchedQrPeer;

    return AlertDialog(
      title: Text(tr.qrCode),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpressiveConnectedButtons<int>(
              selected: _tab,
              onChanged: (v) => setState(() => _tab = v),
              segments: [
                ExpressiveSegment(
                  value: 0,
                  label: tr.isRu ? 'Показать QR' : 'Show QR',
                  icon: Icons.qr_code_2_rounded,
                ),
                ExpressiveSegment(
                  value: 1,
                  label: tr.isRu ? 'Принять по QR' : 'Receive via QR',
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
                          dimension: 208,
                          child: Center(child: ShapeLoadingIndicator()),
                        )
                      : QrImageView(
                          data: _qrUrl!,
                          size: 216,
                          errorCorrectionLevel: QrErrorCorrectLevel.M,
                          backgroundColor: Colors.white,
                        ),
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              if (qrPeer != null) ...[
                ExpressiveNotice(
                  color: AppTheme.green(context),
                  icon: Icons.check_circle_rounded,
                  text:
                      'Телефон «${qrPeer.deviceName}» отсканировал QR-код и готов к приёму! '
                      '${widget.controller.hasStagedPayload ? 'Начинаем отправку…' : 'Выберите файлы на главном экране и нажмите на него.'}',
                ),
                const SizedBox(height: ExpressiveSpacing.small),
              ] else ...[
                Text(
                  widget.controller.hasStagedPayload
                      ? 'Отсканируйте код камерой Android — Quick Share откроется автоматически и сразу примет выбранные файлы без PIN.'
                      : 'Отсканируйте код камерой Android — телефон появится в списке «Устройства рядом» для быстрой отправки файлов без PIN.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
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
                  labelText: 'Ссылка QR (https://quickshare.google/qrcode#key=...)',
                  hintText: 'Вставьте ссылку из QR-кода, показанного на Android',
                  prefixIcon: Icon(Icons.link_rounded),
                ),
              ),
              const SizedBox(height: ExpressiveSpacing.medium),
              ExpressiveNotice(
                color: cs.primary,
                icon: Icons.info_outline_rounded,
                text:
                    'Если на телефоне включена отправка через QR-код, вставьте его ссылку сюда — '
                    'ПК начнёт рекламу с QR-токеном, и телефон отправит файлы автоматически без PIN.',
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (_tab == 0)
          TextButton.icon(
            onPressed: () => setState(() {
              _autoSent = false;
              _qrUrl = widget.controller.generateQrCodeUrl();
            }),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(tr.isRu ? 'Обновить код' : 'Refresh code'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr.close),
        ),
        if (_tab == 1)
          FilledButton.icon(
            onPressed: () {
              final ok = widget.controller.sendViaQrUrl(_remoteQrCtrl.text);
              if (ok && context.mounted) {
                Navigator.of(context).pop();
              }
            },
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(tr.isRu ? 'Активировать приём' : 'Start receiving'),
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
    final tr = AppStrings.of(context);
    return AlertDialog(
      title: Text(tr.shareTextDialogTitle),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExpressiveConnectedButtons<TextType>(
              selected: _type,
              onChanged: (v) => setState(() => _type = v),
              segments: [
                ExpressiveSegment(
                  value: TextType.text,
                  label: tr.isRu ? 'Текст' : 'Text',
                ),
                ExpressiveSegment(
                  value: TextType.url,
                  label: tr.isRu ? 'Ссылка' : 'Link',
                ),
                ExpressiveSegment(
                  value: TextType.phoneNumber,
                  label: tr.isRu ? 'Телефон' : 'Phone',
                ),
              ],
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _titleCtrl,
              decoration: InputDecoration(
                labelText: tr.textTitleLabel,
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            TextField(
              controller: _bodyCtrl,
              maxLines: 4,
              onChanged: (v) => setState(() => _detectType(v)),
              decoration: InputDecoration(
                labelText: tr.textBodyLabel,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr.cancel),
        ),
        FilledButton(
          onPressed: () {
            final body = _bodyCtrl.text.trim();
            if (body.isEmpty) return;
            Navigator.of(context).pop((
              title: _titleCtrl.text.trim().isEmpty
                  ? (_type == TextType.url
                      ? (tr.isRu ? 'Ссылка' : 'Link')
                      : (tr.isRu ? 'Текст' : 'Text'))
                  : _titleCtrl.text.trim(),
              body: body,
              type: _type,
            ));
          },
          child: Text(tr.isRu ? 'Добавить' : 'Add'),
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
    final tr = AppStrings.of(context);
    return AlertDialog(
      title: Text(tr.shareWifiDialogTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _ssidCtrl,
              decoration: InputDecoration(
                labelText: tr.wifiSsidLabel,
                prefixIcon: const Icon(Icons.wifi_rounded),
              ),
            ),
            const SizedBox(height: ExpressiveSpacing.medium),
            DropdownButtonFormField<WifiSecurityType>(
              initialValue: _security,
              decoration: InputDecoration(labelText: tr.wifiSecurityTitle),
              items: [
                for (final s in [
                  WifiSecurityType.psk,
                  WifiSecurityType.sae,
                  WifiSecurityType.open,
                  WifiSecurityType.wep,
                ])
                  DropdownMenuItem(value: s, child: Text(tr.wifiSecurityLabel(s))),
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
                decoration: InputDecoration(
                  labelText: tr.wifiPasswordLabel,
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                ),
              ),
            ],
            const SizedBox(height: ExpressiveSpacing.small),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr.wifiHiddenLabel),
              value: _hidden,
              onChanged: (v) => setState(() => _hidden = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr.cancel),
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
          child: Text(tr.isRu ? 'Добавить' : 'Add'),
        ),
      ],
    );
  }
}
