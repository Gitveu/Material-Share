use serde::{Deserialize, Serialize};

/// Device visibility levels matching `nearby.sharing.proto.DeviceVisibility`
/// from `nearby_share.exe` (`nearby_sharing_settings.cc`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum Visibility {
    NoOne = 0,
    AllContacts = 1,
    SelectedContacts = 2,
    YourDevices = 3,
    #[default]
    Everyone = 4,
}

impl Visibility {
    pub fn from_i32(v: i32) -> Self {
        match v {
            0 => Self::NoOne,
            1 => Self::AllContacts,
            2 => Self::SelectedContacts,
            3 => Self::YourDevices,
            _ => Self::Everyone,
        }
    }

    pub fn as_i32(self) -> i32 {
        self as i32
    }

    pub fn is_advertising(self) -> bool {
        self != Self::NoOne
    }

    pub fn includes_device_name(self) -> bool {
        matches!(self, Self::Everyone)
    }
}

/// Device form-factor matching `nearby.sharing.proto.ShareTargetType`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum DeviceType {
    Unknown = 0,
    Phone = 1,
    Tablet = 2,
    #[default]
    Laptop = 3,
    Car = 4,
    Foldable = 5,
    Xr = 6,
}

impl DeviceType {
    pub fn from_u8(v: u8) -> Self {
        match v {
            1 => Self::Phone,
            2 => Self::Tablet,
            3 => Self::Laptop,
            4 => Self::Car,
            5 => Self::Foldable,
            6 => Self::Xr,
            _ => Self::Unknown,
        }
    }

    pub fn as_u8(self) -> u8 {
        match self {
            Self::Unknown => 0,
            Self::Phone => 1,
            Self::Tablet => 2,
            Self::Laptop => 3,
            Self::Car => 4,
            Self::Foldable => 5,
            Self::Xr => 6,
        }
    }
}

/// ShareTarget matching `location/nearby/cpp/sharing/clients/proto/share_target.proto`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShareTarget {
    pub id: i64,
    pub device_name: String,
    pub full_name: Option<String>,
    pub image_url: Option<String>,
    pub device_id: Option<String>,
    pub device_type: DeviceType,
    pub is_known: bool,
    pub is_incoming: bool,
    pub for_self_share: bool,
    pub vendor_id: u8,
    pub receive_disabled: bool,
    pub endpoint_id: String,
    pub ip_address: Option<String>,
    pub port: Option<u16>,
    pub medium: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum TextType {
    #[default]
    Unknown = 0,
    Text = 1,
    Url = 2,
    Address = 3,
    PhoneNumber = 4,
}

impl TextType {
    pub fn from_i32(v: i32) -> Self {
        match v {
            1 => Self::Text,
            2 => Self::Url,
            3 => Self::Address,
            4 => Self::PhoneNumber,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum WifiSecurityType {
    #[default]
    Unknown = 0,
    Open = 1,
    Psk = 2,
    Wep = 3,
    Sae = 4,
}

impl WifiSecurityType {
    pub fn from_i32(v: i32) -> Self {
        match v {
            1 => Self::Open,
            2 => Self::Psk,
            3 => Self::Wep,
            4 => Self::Sae,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum FileType {
    #[default]
    Unknown = 0,
    Image = 1,
    Video = 2,
    App = 3,
    Audio = 4,
    Document = 5,
    ContactCard = 6,
}

impl FileType {
    pub fn from_mime(mime: &str) -> Self {
        if mime.starts_with("image/") {
            Self::Image
        } else if mime.starts_with("video/") {
            Self::Video
        } else if mime.starts_with("audio/") {
            Self::Audio
        } else if mime == "application/vnd.android.package-archive" {
            Self::App
        } else if mime == "text/vcard" || mime == "text/x-vcard" {
            Self::ContactCard
        } else if mime.starts_with("text/")
            || mime.contains("pdf")
            || mime.contains("document")
            || mime.contains("spreadsheet")
            || mime.contains("presentation")
        {
            Self::Document
        } else {
            Self::Unknown
        }
    }

    pub fn from_i32(v: i32) -> Self {
        match v {
            1 => Self::Image,
            2 => Self::Video,
            3 => Self::App,
            4 => Self::Audio,
            5 => Self::Document,
            6 => Self::ContactCard,
            _ => Self::Unknown,
        }
    }
}

/// Attachment matching `location/nearby/cpp/sharing/clients/proto/attachment.proto`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Attachment {
    File {
        id: i64,
        file_name: String,
        mime_type: String,
        file_type: FileType,
        size: u64,
        file_path: Option<String>,
        parent_folder: Option<String>,
    },
    Text {
        id: i64,
        text_title: String,
        text_body: String,
        text_type: TextType,
        mime_type: String,
        size: u64,
    },
    WifiCredentials {
        id: i64,
        ssid: String,
        password: Option<String>,
        security_type: WifiSecurityType,
        hidden_ssid: bool,
    },
}

impl Attachment {
    pub fn size(&self) -> u64 {
        match self {
            Self::File { size, .. } => *size,
            Self::Text { size, .. } => *size,
            Self::WifiCredentials { ssid, password, .. } => {
                (ssid.len() + password.as_deref().map_or(0, str::len)) as u64
            }
        }
    }

    pub fn display_name(&self) -> String {
        match self {
            Self::File { file_name, .. } => file_name.clone(),
            Self::Text { text_title, .. } => text_title.clone(),
            Self::WifiCredentials { ssid, .. } => format!("Wi-Fi: {ssid}"),
        }
    }
}

/// TransferStatus matching `nearby.sharing.clients.proto.TransferMetadata.Status`
/// observed in `nearby_share.exe`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum TransferStatus {
    #[default]
    Unknown,
    Connecting,
    AwaitingLocalConfirmation,
    AwaitingRemoteAcceptance,
    InProgress,
    Complete,
    Failed,
    Rejected,
    Cancelled,
    TimedOut,
    ConnectionResponseFailed,
    MediaUnavailable,
    NotEnoughSpace,
    UnsupportedAttachmentType,
    DeviceAuthenticationFailed,
    IncompletePayloads,
}

impl TransferStatus {
    pub fn is_final(self) -> bool {
        matches!(
            self,
            Self::Complete
                | Self::Failed
                | Self::Rejected
                | Self::Cancelled
                | Self::TimedOut
                | Self::ConnectionResponseFailed
                | Self::MediaUnavailable
                | Self::NotEnoughSpace
                | Self::UnsupportedAttachmentType
                | Self::DeviceAuthenticationFailed
                | Self::IncompletePayloads
        )
    }
}

/// TransferMetadata matching `location/nearby/cpp/sharing/clients/proto/transfer_metadata.proto`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferMetadata {
    pub share_target_id: i64,
    pub status: TransferStatus,
    pub progress: f32,
    pub token: Option<String>,
    pub is_original: bool,
    pub is_final_status: bool,
    pub is_self_share: bool,
    pub transferred_bytes: u64,
    pub total_bytes: u64,
    pub transfer_speed: u64,
    pub estimated_time_remaining: u64,
    pub destination_directory: Option<String>,
    pub binding_id: Option<String>,
    pub error_message: Option<String>,
    pub attachments: Vec<Attachment>,
}

/// Account matching `location/nearby/cpp/sharing/clients/proto/account.proto`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AccountInfo {
    pub id: String,
    pub display_name: String,
    pub given_name: Option<String>,
    pub family_name: Option<String>,
    pub email: String,
    pub picture_url: Option<String>,
    pub current_dusi: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ContactEntry {
    pub id: String,
    pub display_name: String,
    pub email: Option<String>,
    pub phone: Option<String>,
    pub image_url: Option<String>,
    pub is_selected: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RadioStatus {
    pub bluetooth_present: bool,
    pub bluetooth_enabled: bool,
    pub wifi_lan_enabled: bool,
    pub ble_extended_advertising: bool,
    pub local_ips: Vec<String>,
    pub listening_port: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SystemHealth {
    pub bluetooth_present: bool,
    pub bluetooth_disabled: bool,
    pub lan_disabled: bool,
    pub firewall_warning: bool,
    pub notifications_disabled: bool,
    pub focus_assist_active: bool,
    pub admin_mode: bool,
    pub os_name: String,
    pub os_version: String,
    pub app_version: String,
}

fn default_locale_mode() -> String {
    "system".into()
}

/// Persistent settings matching `nearby_sharing_preferences.pb` / `preferences.json`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub device_name: String,
    pub visibility: Visibility,
    pub fallback_visibility: Visibility,
    pub high_visibility_expiration_ms: Option<i64>,
    pub custom_save_path: String,
    pub analytics_enabled: bool,
    pub auto_accept_self_share: bool,
    pub fast_initiation_notification: bool,
    pub launch_on_startup: bool,
    pub minimize_to_tray: bool,
    pub onboarding_completed: bool,
    pub allowed_contact_ids: Vec<String>,
    pub oauth_client_id: Option<String>,
    pub oauth_client_secret: Option<String>,
    pub theme_mode: String,
    pub use_dynamic_color: bool,
    pub seed_color_argb: u32,
    #[serde(default = "default_locale_mode")]
    pub locale_mode: String,
}

/// Sync / Backup settings matching `sync_config_prefs.proto` and `sync_binding_prefs.proto`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupSettings {
    pub enabled: bool,
    pub auto_accept: bool,
    pub save_path: String,
    pub wifi_only: bool,
    pub bindings: Vec<SyncBinding>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncBinding {
    pub binding_id: String,
    pub remote_device_id: String,
    pub remote_device_name: String,
    pub remote_device_type: DeviceType,
    pub save_path: String,
    pub created_at_ms: i64,
    pub last_sync_ms: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferHistoryItem {
    pub id: String,
    pub timestamp_ms: i64,
    pub is_incoming: bool,
    pub peer_name: String,
    pub peer_device_type: DeviceType,
    pub status: TransferStatus,
    pub total_bytes: u64,
    pub destination_directory: Option<String>,
    pub attachments: Vec<Attachment>,
}

/// Observer events streamed from Rust core to Flutter UI, mirroring
/// `NearbySharingServiceAdapterPlugin` callbacks (`onShareTargetDiscovered`,
/// `onShareTargetUpdated`, `onShareTargetLost`, `onTransferUpdate`,
/// `onIncomingTarget`, `onHighVisibilityChanged`, `onRadioStateChanged`,
/// `onCredentialError`, login/logout, pairing).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum CoreEvent {
    ShareTargetDiscovered {
        target: ShareTarget,
    },
    ShareTargetUpdated {
        target: ShareTarget,
    },
    ShareTargetLost {
        target_id: i64,
    },
    IncomingTarget {
        target: ShareTarget,
        metadata: TransferMetadata,
    },
    TransferUpdate {
        target: ShareTarget,
        metadata: TransferMetadata,
    },
    HighVisibilityChanged {
        enabled: bool,
        expiration_ms: Option<i64>,
    },
    RadioStateChanged {
        radio: RadioStatus,
    },
    AccountChanged {
        account: Option<AccountInfo>,
    },
    CredentialError {
        message: String,
    },
    PairingTargetDiscovered {
        target: ShareTarget,
    },
    PairingTargetLost {
        target_id: i64,
    },
    BindingsChanged {
        bindings: Vec<SyncBinding>,
    },
    SettingsChanged {
        settings: AppSettings,
    },
    HistoryUpdated {
        item: TransferHistoryItem,
    },
    FastInitiationDetected {
        silent: bool,
        rssi: i16,
    },
}

/// Request payload for sending attachments from Flutter.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SendRequest {
    pub target_id: i64,
    pub file_paths: Vec<String>,
    pub text: Option<SendTextPayload>,
    pub wifi: Option<SendWifiPayload>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SendTextPayload {
    pub title: String,
    pub body: String,
    pub text_type: TextType,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SendWifiPayload {
    pub ssid: String,
    pub password: Option<String>,
    pub security_type: WifiSecurityType,
    pub hidden_ssid: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_type_classifies_common_mimes() {
        assert_eq!(FileType::from_mime("image/png"), FileType::Image);
        assert_eq!(FileType::from_mime("video/mp4"), FileType::Video);
        assert_eq!(FileType::from_mime("audio/flac"), FileType::Audio);
        assert_eq!(
            FileType::from_mime("application/vnd.android.package-archive"),
            FileType::App
        );
        assert_eq!(FileType::from_mime("text/vcard"), FileType::ContactCard);
        assert_eq!(FileType::from_mime("application/pdf"), FileType::Document);
        assert_eq!(
            FileType::from_mime("application/octet-stream"),
            FileType::Unknown
        );
    }

    #[test]
    fn transfer_status_finality_and_enum_mappings() {
        assert!(!TransferStatus::Connecting.is_final());
        assert!(!TransferStatus::InProgress.is_final());
        assert!(!TransferStatus::AwaitingLocalConfirmation.is_final());
        assert!(TransferStatus::Complete.is_final());
        assert!(TransferStatus::Failed.is_final());
        assert!(TransferStatus::Rejected.is_final());
        assert!(TransferStatus::Cancelled.is_final());

        assert_eq!(TextType::from_i32(2), TextType::Url);
        assert_eq!(TextType::from_i32(99), TextType::Unknown);
        assert_eq!(WifiSecurityType::from_i32(4), WifiSecurityType::Sae);
        assert_eq!(WifiSecurityType::from_i32(99), WifiSecurityType::Unknown);
    }
}
