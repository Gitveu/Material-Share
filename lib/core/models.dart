import 'dart:convert';

enum VisibilityMode {
  noOne(0),
  allContacts(1),
  selectedContacts(2),
  yourDevices(3),
  everyone(4);

  const VisibilityMode(this.code);
  final int code;

  String get wireName => switch (this) {
        VisibilityMode.noOne => 'no_one',
        VisibilityMode.allContacts => 'all_contacts',
        VisibilityMode.selectedContacts => 'selected_contacts',
        VisibilityMode.yourDevices => 'your_devices',
        VisibilityMode.everyone => 'everyone',
      };

  String get label => switch (this) {
        VisibilityMode.noOne => 'Скрыто',
        VisibilityMode.allContacts => 'Все контакты',
        VisibilityMode.selectedContacts => 'Выбранные контакты',
        VisibilityMode.yourDevices => 'Ваши устройства',
        VisibilityMode.everyone => 'Все рядом',
      };

  String get description => switch (this) {
        VisibilityMode.noOne => 'Устройство не видно для других',
        VisibilityMode.allContacts => 'Контакты с аккаунтом Google рядом',
        VisibilityMode.selectedContacts => 'Только выбранные доверенные контакты',
        VisibilityMode.yourDevices => 'Устройства с тем же аккаунтом Google',
        VisibilityMode.everyone => 'Любое устройство рядом может отправить вам файлы',
      };

  static VisibilityMode fromJson(dynamic raw) {
    if (raw is int) {
      return VisibilityMode.values.firstWhere(
        (v) => v.code == raw,
        orElse: () => VisibilityMode.everyone,
      );
    }
    return switch (raw?.toString()) {
      'no_one' => VisibilityMode.noOne,
      'all_contacts' => VisibilityMode.allContacts,
      'selected_contacts' => VisibilityMode.selectedContacts,
      'your_devices' => VisibilityMode.yourDevices,
      _ => VisibilityMode.everyone,
    };
  }
}

enum DeviceType {
  unknown,
  phone,
  tablet,
  laptop,
  car,
  foldable,
  xr;

  static DeviceType fromJson(dynamic raw) => switch (raw?.toString()) {
        'phone' => DeviceType.phone,
        'tablet' => DeviceType.tablet,
        'laptop' => DeviceType.laptop,
        'car' => DeviceType.car,
        'foldable' => DeviceType.foldable,
        'xr' => DeviceType.xr,
        _ => DeviceType.unknown,
      };
}

enum TextType {
  unknown,
  url,
  address,
  phoneNumber,
  text;

  String get wireName => switch (this) {
        TextType.unknown => 'unknown',
        TextType.url => 'url',
        TextType.address => 'address',
        TextType.phoneNumber => 'phone_number',
        TextType.text => 'text',
      };

  static TextType fromJson(dynamic raw) => switch (raw?.toString()) {
        'url' => TextType.url,
        'address' => TextType.address,
        'phone_number' => TextType.phoneNumber,
        'text' => TextType.text,
        _ => TextType.unknown,
      };
}

enum WifiSecurityType {
  unknown,
  open,
  psk,
  wep,
  sae;

  String get wireName => name;

  String get label => switch (this) {
        WifiSecurityType.open => 'Открытая (Open)',
        WifiSecurityType.psk => 'WPA / WPA2 (PSK)',
        WifiSecurityType.sae => 'WPA3 (SAE)',
        WifiSecurityType.wep => 'WEP',
        WifiSecurityType.unknown => 'Авто',
      };

  static WifiSecurityType fromJson(dynamic raw) => switch (raw?.toString()) {
        'open' => WifiSecurityType.open,
        'psk' => WifiSecurityType.psk,
        'wep' => WifiSecurityType.wep,
        'sae' => WifiSecurityType.sae,
        _ => WifiSecurityType.unknown,
      };
}

enum TransferStatus {
  unknown,
  connecting,
  awaitingLocalConfirmation,
  awaitingRemoteAcceptance,
  inProgress,
  complete,
  failed,
  rejected,
  cancelled,
  timedOut,
  connectionResponseFailed,
  mediaUnavailable,
  notEnoughSpace,
  unsupportedAttachmentType,
  deviceAuthenticationFailed,
  incompletePayloads;

  bool get isFinal => switch (this) {
        TransferStatus.complete ||
        TransferStatus.failed ||
        TransferStatus.rejected ||
        TransferStatus.cancelled ||
        TransferStatus.timedOut ||
        TransferStatus.connectionResponseFailed ||
        TransferStatus.mediaUnavailable ||
        TransferStatus.notEnoughSpace ||
        TransferStatus.unsupportedAttachmentType ||
        TransferStatus.deviceAuthenticationFailed ||
        TransferStatus.incompletePayloads =>
          true,
        _ => false,
      };

  String get label => switch (this) {
        TransferStatus.connecting => 'Подключение…',
        TransferStatus.awaitingLocalConfirmation => 'Ожидает вашего подтверждения',
        TransferStatus.awaitingRemoteAcceptance => 'Ожидает принятия на устройстве…',
        TransferStatus.inProgress => 'Передача…',
        TransferStatus.complete => 'Завершено',
        TransferStatus.failed => 'Ошибка передачи',
        TransferStatus.rejected => 'Отклонено',
        TransferStatus.cancelled => 'Отменено',
        TransferStatus.timedOut => 'Истекло время ожидания',
        TransferStatus.connectionResponseFailed => 'Ошибка ответа соединения',
        TransferStatus.mediaUnavailable => 'Файл недоступен',
        TransferStatus.notEnoughSpace => 'Недостаточно места на диске',
        TransferStatus.unsupportedAttachmentType => 'Неподдерживаемый тип вложения',
        TransferStatus.deviceAuthenticationFailed => 'Ошибка проверки устройства',
        TransferStatus.incompletePayloads => 'Передача прервана',
        TransferStatus.unknown => 'Неизвестно',
      };

  static TransferStatus fromJson(dynamic raw) => switch (raw?.toString()) {
        'connecting' => TransferStatus.connecting,
        'awaiting_local_confirmation' => TransferStatus.awaitingLocalConfirmation,
        'awaiting_remote_acceptance' => TransferStatus.awaitingRemoteAcceptance,
        'in_progress' => TransferStatus.inProgress,
        'complete' => TransferStatus.complete,
        'failed' => TransferStatus.failed,
        'rejected' => TransferStatus.rejected,
        'cancelled' => TransferStatus.cancelled,
        'timed_out' => TransferStatus.timedOut,
        'connection_response_failed' => TransferStatus.connectionResponseFailed,
        'media_unavailable' => TransferStatus.mediaUnavailable,
        'not_enough_space' => TransferStatus.notEnoughSpace,
        'unsupported_attachment_type' => TransferStatus.unsupportedAttachmentType,
        'device_authentication_failed' => TransferStatus.deviceAuthenticationFailed,
        'incomplete_payloads' => TransferStatus.incompletePayloads,
        _ => TransferStatus.unknown,
      };
}

class ShareTarget {
  const ShareTarget({
    required this.id,
    required this.deviceName,
    this.fullName,
    this.imageUrl,
    this.deviceId,
    required this.deviceType,
    required this.isKnown,
    required this.isIncoming,
    required this.forSelfShare,
    required this.vendorId,
    required this.receiveDisabled,
    required this.endpointId,
    this.ipAddress,
    this.port,
    required this.medium,
  });

  final int id;
  final String deviceName;
  final String? fullName;
  final String? imageUrl;
  final String? deviceId;
  final DeviceType deviceType;
  final bool isKnown;
  final bool isIncoming;
  final bool forSelfShare;
  final int vendorId;
  final bool receiveDisabled;
  final String endpointId;
  final String? ipAddress;
  final int? port;
  final String medium;

  factory ShareTarget.fromJson(Map<String, dynamic> j) => ShareTarget(
        id: (j['id'] as num).toInt(),
        deviceName: j['device_name'] as String? ?? 'Устройство рядом',
        fullName: j['full_name'] as String?,
        imageUrl: j['image_url'] as String?,
        deviceId: j['device_id'] as String?,
        deviceType: DeviceType.fromJson(j['device_type']),
        isKnown: j['is_known'] as bool? ?? false,
        isIncoming: j['is_incoming'] as bool? ?? false,
        forSelfShare: j['for_self_share'] as bool? ?? false,
        vendorId: (j['vendor_id'] as num?)?.toInt() ?? 0,
        receiveDisabled: j['receive_disabled'] as bool? ?? false,
        endpointId: j['endpoint_id'] as String? ?? '',
        ipAddress: j['ip_address'] as String?,
        port: (j['port'] as num?)?.toInt(),
        medium: j['medium'] as String? ?? 'WIFI_LAN',
      );
}

class AttachmentItem {
  const AttachmentItem({
    required this.kind,
    required this.id,
    required this.displayName,
    required this.size,
    this.mimeType,
    this.filePath,
    this.parentFolder,
    this.textBody,
    this.textType,
    this.ssid,
    this.password,
    this.securityType,
    this.hiddenSsid = false,
  });

  final String kind; // 'file' | 'text' | 'wifi_credentials'
  final int id;
  final String displayName;
  final int size;
  final String? mimeType;
  final String? filePath;
  final String? parentFolder;
  final String? textBody;
  final TextType? textType;
  final String? ssid;
  final String? password;
  final WifiSecurityType? securityType;
  final bool hiddenSsid;

  factory AttachmentItem.fromJson(Map<String, dynamic> j) {
    final kind = j['kind'] as String? ?? 'file';
    return switch (kind) {
      'text' => AttachmentItem(
          kind: kind,
          id: (j['id'] as num?)?.toInt() ?? 0,
          displayName: j['text_title'] as String? ?? 'Текст',
          size: (j['size'] as num?)?.toInt() ?? 0,
          mimeType: j['mime_type'] as String? ?? 'text/plain',
          textBody: j['text_body'] as String? ?? '',
          textType: TextType.fromJson(j['text_type']),
        ),
      'wifi_credentials' => AttachmentItem(
          kind: kind,
          id: (j['id'] as num?)?.toInt() ?? 0,
          displayName: 'Wi-Fi: ${j['ssid'] ?? ''}',
          size: 0,
          ssid: j['ssid'] as String? ?? '',
          password: j['password'] as String?,
          securityType: WifiSecurityType.fromJson(j['security_type']),
          hiddenSsid: j['hidden_ssid'] as bool? ?? false,
        ),
      _ => AttachmentItem(
          kind: 'file',
          id: (j['id'] as num?)?.toInt() ?? 0,
          displayName: j['file_name'] as String? ?? 'Файл',
          size: (j['size'] as num?)?.toInt() ?? 0,
          mimeType: j['mime_type'] as String?,
          filePath: j['file_path'] as String?,
          parentFolder: j['parent_folder'] as String?,
        ),
    };
  }
}

class TransferMetadata {
  const TransferMetadata({
    required this.shareTargetId,
    required this.status,
    required this.progress,
    this.token,
    required this.isOriginal,
    required this.isFinalStatus,
    required this.isSelfShare,
    required this.transferredBytes,
    required this.totalBytes,
    required this.transferSpeed,
    required this.estimatedTimeRemaining,
    this.destinationDirectory,
    this.bindingId,
    this.errorMessage,
    required this.attachments,
  });

  final int shareTargetId;
  final TransferStatus status;
  final double progress;
  final String? token;
  final bool isOriginal;
  final bool isFinalStatus;
  final bool isSelfShare;
  final int transferredBytes;
  final int totalBytes;
  final int transferSpeed;
  final int estimatedTimeRemaining;
  final String? destinationDirectory;
  final String? bindingId;
  final String? errorMessage;
  final List<AttachmentItem> attachments;

  factory TransferMetadata.fromJson(Map<String, dynamic> j) => TransferMetadata(
        shareTargetId: (j['share_target_id'] as num).toInt(),
        status: TransferStatus.fromJson(j['status']),
        progress: (j['progress'] as num?)?.toDouble() ?? 0.0,
        token: j['token'] as String?,
        isOriginal: j['is_original'] as bool? ?? true,
        isFinalStatus: j['is_final_status'] as bool? ?? false,
        isSelfShare: j['is_self_share'] as bool? ?? false,
        transferredBytes: (j['transferred_bytes'] as num?)?.toInt() ?? 0,
        totalBytes: (j['total_bytes'] as num?)?.toInt() ?? 0,
        transferSpeed: (j['transfer_speed'] as num?)?.toInt() ?? 0,
        estimatedTimeRemaining:
            (j['estimated_time_remaining'] as num?)?.toInt() ?? 0,
        destinationDirectory: j['destination_directory'] as String?,
        bindingId: j['binding_id'] as String?,
        errorMessage: j['error_message'] as String?,
        attachments: [
          for (final a in (j['attachments'] as List<dynamic>? ?? const []))
            AttachmentItem.fromJson(a as Map<String, dynamic>),
        ],
      );
}

class AccountInfo {
  const AccountInfo({
    required this.id,
    required this.displayName,
    this.givenName,
    this.familyName,
    required this.email,
    this.pictureUrl,
    this.currentDusi,
  });

  final String id;
  final String displayName;
  final String? givenName;
  final String? familyName;
  final String email;
  final String? pictureUrl;
  final String? currentDusi;

  factory AccountInfo.fromJson(Map<String, dynamic> j) => AccountInfo(
        id: j['id'] as String? ?? '',
        displayName: j['display_name'] as String? ?? '',
        givenName: j['given_name'] as String?,
        familyName: j['family_name'] as String?,
        email: j['email'] as String? ?? '',
        pictureUrl: j['picture_url'] as String?,
        currentDusi: j['current_dusi'] as String?,
      );
}

class RadioStatus {
  const RadioStatus({
    required this.bluetoothPresent,
    required this.bluetoothEnabled,
    required this.wifiLanEnabled,
    required this.bleExtendedAdvertising,
    required this.localIps,
    required this.listeningPort,
  });

  final bool bluetoothPresent;
  final bool bluetoothEnabled;
  final bool wifiLanEnabled;
  final bool bleExtendedAdvertising;
  final List<String> localIps;
  final int listeningPort;

  factory RadioStatus.fromJson(Map<String, dynamic> j) => RadioStatus(
        bluetoothPresent: j['bluetooth_present'] as bool? ?? false,
        bluetoothEnabled: j['bluetooth_enabled'] as bool? ?? false,
        wifiLanEnabled: j['wifi_lan_enabled'] as bool? ?? false,
        bleExtendedAdvertising: j['ble_extended_advertising'] as bool? ?? false,
        localIps: [
          for (final ip in (j['local_ips'] as List<dynamic>? ?? const []))
            ip.toString(),
        ],
        listeningPort: (j['listening_port'] as num?)?.toInt() ?? 0,
      );
}

class SystemHealth {
  const SystemHealth({
    required this.bluetoothPresent,
    required this.bluetoothDisabled,
    required this.lanDisabled,
    required this.firewallWarning,
    required this.notificationsDisabled,
    required this.focusAssistActive,
    required this.adminMode,
    required this.osName,
    required this.osVersion,
    required this.appVersion,
  });

  final bool bluetoothPresent;
  final bool bluetoothDisabled;
  final bool lanDisabled;
  final bool firewallWarning;
  final bool notificationsDisabled;
  final bool focusAssistActive;
  final bool adminMode;
  final String osName;
  final String osVersion;
  final String appVersion;

  factory SystemHealth.fromJson(Map<String, dynamic> j) => SystemHealth(
        bluetoothPresent: j['bluetooth_present'] as bool? ?? true,
        bluetoothDisabled: j['bluetooth_disabled'] as bool? ?? false,
        lanDisabled: j['lan_disabled'] as bool? ?? false,
        firewallWarning: j['firewall_warning'] as bool? ?? false,
        notificationsDisabled: j['notifications_disabled'] as bool? ?? false,
        focusAssistActive: j['focus_assist_active'] as bool? ?? false,
        adminMode: j['admin_mode'] as bool? ?? false,
        osName: j['os_name'] as String? ?? '',
        osVersion: j['os_version'] as String? ?? '',
        appVersion: j['app_version'] as String? ?? '1.0.0',
      );
}

class AppSettings {
  const AppSettings({
    required this.deviceName,
    required this.visibility,
    required this.fallbackVisibility,
    this.highVisibilityExpirationMs,
    required this.customSavePath,
    required this.analyticsEnabled,
    required this.autoAcceptSelfShare,
    required this.fastInitiationNotification,
    required this.launchOnStartup,
    required this.minimizeToTray,
    required this.onboardingCompleted,
    required this.allowedContactIds,
    this.oauthClientId,
    this.oauthClientSecret,
    required this.themeMode,
    required this.useDynamicColor,
    required this.seedColorArgb,
    this.localeMode = 'system',
  });

  final String deviceName;
  final VisibilityMode visibility;
  final VisibilityMode fallbackVisibility;
  final int? highVisibilityExpirationMs;
  final String customSavePath;
  final bool analyticsEnabled;
  final bool autoAcceptSelfShare;
  final bool fastInitiationNotification;
  final bool launchOnStartup;
  final bool minimizeToTray;
  final bool onboardingCompleted;
  final List<String> allowedContactIds;
  final String? oauthClientId;
  final String? oauthClientSecret;
  final String themeMode;
  final bool useDynamicColor;
  final int seedColorArgb;
  final String localeMode;

  AppSettings copyWith({
    String? deviceName,
    VisibilityMode? visibility,
    VisibilityMode? fallbackVisibility,
    int? highVisibilityExpirationMs,
    bool clearExpiration = false,
    String? customSavePath,
    bool? analyticsEnabled,
    bool? autoAcceptSelfShare,
    bool? fastInitiationNotification,
    bool? launchOnStartup,
    bool? minimizeToTray,
    bool? onboardingCompleted,
    List<String>? allowedContactIds,
    String? oauthClientId,
    String? oauthClientSecret,
    String? themeMode,
    bool? useDynamicColor,
    int? seedColorArgb,
    String? localeMode,
  }) =>
      AppSettings(
        deviceName: deviceName ?? this.deviceName,
        visibility: visibility ?? this.visibility,
        fallbackVisibility: fallbackVisibility ?? this.fallbackVisibility,
        highVisibilityExpirationMs: clearExpiration
            ? null
            : (highVisibilityExpirationMs ?? this.highVisibilityExpirationMs),
        customSavePath: customSavePath ?? this.customSavePath,
        analyticsEnabled: analyticsEnabled ?? this.analyticsEnabled,
        autoAcceptSelfShare: autoAcceptSelfShare ?? this.autoAcceptSelfShare,
        fastInitiationNotification:
            fastInitiationNotification ?? this.fastInitiationNotification,
        launchOnStartup: launchOnStartup ?? this.launchOnStartup,
        minimizeToTray: minimizeToTray ?? this.minimizeToTray,
        onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
        allowedContactIds: allowedContactIds ?? this.allowedContactIds,
        oauthClientId: oauthClientId ?? this.oauthClientId,
        oauthClientSecret: oauthClientSecret ?? this.oauthClientSecret,
        themeMode: themeMode ?? this.themeMode,
        useDynamicColor: useDynamicColor ?? this.useDynamicColor,
        seedColorArgb: seedColorArgb ?? this.seedColorArgb,
        localeMode: localeMode ?? this.localeMode,
      );

  Map<String, dynamic> toJson() => {
        'device_name': deviceName,
        'visibility': visibility.wireName,
        'fallback_visibility': fallbackVisibility.wireName,
        'high_visibility_expiration_ms': highVisibilityExpirationMs,
        'custom_save_path': customSavePath,
        'analytics_enabled': analyticsEnabled,
        'auto_accept_self_share': autoAcceptSelfShare,
        'fast_initiation_notification': fastInitiationNotification,
        'launch_on_startup': launchOnStartup,
        'minimize_to_tray': minimizeToTray,
        'onboarding_completed': onboardingCompleted,
        'allowed_contact_ids': allowedContactIds,
        'oauth_client_id': oauthClientId,
        'oauth_client_secret': oauthClientSecret,
        'theme_mode': themeMode,
        'use_dynamic_color': useDynamicColor,
        'seed_color_argb': seedColorArgb,
        'locale_mode': localeMode,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        deviceName: j['device_name'] as String? ?? 'Nearby Desktop',
        visibility: VisibilityMode.fromJson(j['visibility']),
        fallbackVisibility: VisibilityMode.fromJson(j['fallback_visibility']),
        highVisibilityExpirationMs:
            (j['high_visibility_expiration_ms'] as num?)?.toInt(),
        customSavePath: j['custom_save_path'] as String? ?? '',
        analyticsEnabled: j['analytics_enabled'] as bool? ?? false,
        autoAcceptSelfShare: j['auto_accept_self_share'] as bool? ?? true,
        fastInitiationNotification:
            j['fast_initiation_notification'] as bool? ?? true,
        launchOnStartup: j['launch_on_startup'] as bool? ?? false,
        minimizeToTray: j['minimize_to_tray'] as bool? ?? true,
        onboardingCompleted: j['onboarding_completed'] as bool? ?? false,
        allowedContactIds: [
          for (final id in (j['allowed_contact_ids'] as List<dynamic>? ?? const []))
            id.toString(),
        ],
        oauthClientId: j['oauth_client_id'] as String?,
        oauthClientSecret: j['oauth_client_secret'] as String?,
        themeMode: j['theme_mode'] as String? ?? 'system',
        useDynamicColor: j['use_dynamic_color'] as bool? ?? false,
        seedColorArgb: (j['seed_color_argb'] as num?)?.toInt() ?? 0xFF1A73E8,
        localeMode: j['locale_mode'] as String? ?? 'system',
      );

  factory AppSettings.defaults() => const AppSettings(
        deviceName: 'Nearby Desktop',
        visibility: VisibilityMode.everyone,
        fallbackVisibility: VisibilityMode.yourDevices,
        customSavePath: '',
        analyticsEnabled: false,
        autoAcceptSelfShare: true,
        fastInitiationNotification: true,
        launchOnStartup: false,
        minimizeToTray: true,
        onboardingCompleted: true,
        allowedContactIds: [],
        themeMode: 'system',
        useDynamicColor: false,
        seedColorArgb: 0xFF1A73E8,
        localeMode: 'system',
      );
}

class SyncBinding {
  const SyncBinding({
    required this.bindingId,
    required this.remoteDeviceId,
    required this.remoteDeviceName,
    required this.remoteDeviceType,
    required this.savePath,
    required this.createdAtMs,
    this.lastSyncMs,
  });

  final String bindingId;
  final String remoteDeviceId;
  final String remoteDeviceName;
  final DeviceType remoteDeviceType;
  final String savePath;
  final int createdAtMs;
  final int? lastSyncMs;

  Map<String, dynamic> toJson() => {
        'binding_id': bindingId,
        'remote_device_id': remoteDeviceId,
        'remote_device_name': remoteDeviceName,
        'remote_device_type': remoteDeviceType.name,
        'save_path': savePath,
        'created_at_ms': createdAtMs,
        'last_sync_ms': lastSyncMs,
      };

  factory SyncBinding.fromJson(Map<String, dynamic> j) => SyncBinding(
        bindingId: j['binding_id'] as String? ?? '',
        remoteDeviceId: j['remote_device_id'] as String? ?? '',
        remoteDeviceName: j['remote_device_name'] as String? ?? '',
        remoteDeviceType: DeviceType.fromJson(j['remote_device_type']),
        savePath: j['save_path'] as String? ?? '',
        createdAtMs: (j['created_at_ms'] as num?)?.toInt() ?? 0,
        lastSyncMs: (j['last_sync_ms'] as num?)?.toInt(),
      );
}

class BackupSettings {
  const BackupSettings({
    required this.enabled,
    required this.autoAccept,
    required this.savePath,
    required this.wifiOnly,
    required this.bindings,
  });

  final bool enabled;
  final bool autoAccept;
  final String savePath;
  final bool wifiOnly;
  final List<SyncBinding> bindings;

  BackupSettings copyWith({
    bool? enabled,
    bool? autoAccept,
    String? savePath,
    bool? wifiOnly,
    List<SyncBinding>? bindings,
  }) =>
      BackupSettings(
        enabled: enabled ?? this.enabled,
        autoAccept: autoAccept ?? this.autoAccept,
        savePath: savePath ?? this.savePath,
        wifiOnly: wifiOnly ?? this.wifiOnly,
        bindings: bindings ?? this.bindings,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'auto_accept': autoAccept,
        'save_path': savePath,
        'wifi_only': wifiOnly,
        'bindings': [for (final b in bindings) b.toJson()],
      };

  factory BackupSettings.fromJson(Map<String, dynamic> j) => BackupSettings(
        enabled: j['enabled'] as bool? ?? false,
        autoAccept: j['auto_accept'] as bool? ?? true,
        savePath: j['save_path'] as String? ?? '',
        wifiOnly: j['wifi_only'] as bool? ?? true,
        bindings: [
          for (final b in (j['bindings'] as List<dynamic>? ?? const []))
            SyncBinding.fromJson(b as Map<String, dynamic>),
        ],
      );

  factory BackupSettings.defaults() => const BackupSettings(
        enabled: false,
        autoAccept: true,
        savePath: '',
        wifiOnly: true,
        bindings: [],
      );
}

class TransferHistoryItem {
  const TransferHistoryItem({
    required this.id,
    required this.timestampMs,
    required this.isIncoming,
    required this.peerName,
    required this.peerDeviceType,
    required this.status,
    required this.totalBytes,
    this.destinationDirectory,
    required this.attachments,
  });

  final String id;
  final int timestampMs;
  final bool isIncoming;
  final String peerName;
  final DeviceType peerDeviceType;
  final TransferStatus status;
  final int totalBytes;
  final String? destinationDirectory;
  final List<AttachmentItem> attachments;

  factory TransferHistoryItem.fromJson(Map<String, dynamic> j) =>
      TransferHistoryItem(
        id: j['id'] as String? ?? '',
        timestampMs: (j['timestamp_ms'] as num?)?.toInt() ?? 0,
        isIncoming: j['is_incoming'] as bool? ?? true,
        peerName: j['peer_name'] as String? ?? '',
        peerDeviceType: DeviceType.fromJson(j['peer_device_type']),
        status: TransferStatus.fromJson(j['status']),
        totalBytes: (j['total_bytes'] as num?)?.toInt() ?? 0,
        destinationDirectory: j['destination_directory'] as String?,
        attachments: [
          for (final a in (j['attachments'] as List<dynamic>? ?? const []))
            AttachmentItem.fromJson(a as Map<String, dynamic>),
        ],
      );
}

class CoreEvent {
  const CoreEvent({required this.type, required this.raw});

  final String type;
  final Map<String, dynamic> raw;

  factory CoreEvent.fromJson(Map<String, dynamic> j) =>
      CoreEvent(type: j['event'] as String? ?? 'unknown', raw: j);
}

class SendRequestPayload {
  const SendRequestPayload({
    required this.targetId,
    this.filePaths = const [],
    this.textTitle,
    this.textBody,
    this.textType = TextType.text,
    this.wifiSsid,
    this.wifiPassword,
    this.wifiSecurity = WifiSecurityType.psk,
    this.wifiHidden = false,
  });

  final int targetId;
  final List<String> filePaths;
  final String? textTitle;
  final String? textBody;
  final TextType textType;
  final String? wifiSsid;
  final String? wifiPassword;
  final WifiSecurityType wifiSecurity;
  final bool wifiHidden;

  String toJsonString() => jsonEncode({
        'target_id': targetId,
        'file_paths': filePaths,
        'text': textBody != null
            ? {
                'title': textTitle ?? 'Текст',
                'body': textBody,
                'text_type': textType.wireName,
              }
            : null,
        'wifi': wifiSsid != null
            ? {
                'ssid': wifiSsid,
                'password': wifiPassword,
                'security_type': wifiSecurity.wireName,
                'hidden_ssid': wifiHidden,
              }
            : null,
      });
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} КБ';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} МБ';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} ГБ';
}

String formatSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '—';
  return '${formatBytes(bytesPerSec)}/с';
}

String formatEta(int seconds) {
  if (seconds <= 0) return 'меньше минуты';
  if (seconds < 60) return '$seconds с';
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m мин ${s.toString().padLeft(2, '0')} с';
}
