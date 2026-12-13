use prost::Message;

/// `third_party/nearby/sharing/proto/wire_format.proto`
#[derive(Clone, PartialEq, Message)]
pub struct SharingFrame {
    #[prost(int32, optional, tag = "1")]
    pub version: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub v1: Option<SharingV1Frame>,
}

impl SharingFrame {
    pub const VERSION_V1: i32 = 1;
}

#[derive(Clone, PartialEq, Message)]
pub struct SharingV1Frame {
    #[prost(int32, optional, tag = "1")]
    pub r#type: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub introduction: Option<IntroductionFrame>,
    #[prost(message, optional, tag = "3")]
    pub connection_response: Option<SharingConnectionResponseFrame>,
    #[prost(message, optional, tag = "4")]
    pub paired_key_encryption: Option<PairedKeyEncryptionFrame>,
    #[prost(message, optional, tag = "5")]
    pub paired_key_result: Option<PairedKeyResultFrame>,
    #[prost(message, optional, tag = "6")]
    pub certificate_info: Option<CertificateInfoFrame>,
    #[prost(message, optional, tag = "7")]
    pub progress_update: Option<ProgressUpdateFrame>,
}

impl SharingV1Frame {
    pub const TYPE_INTRODUCTION: i32 = 1;
    pub const TYPE_RESPONSE: i32 = 2;
    pub const TYPE_PAIRED_KEY_ENCRYPTION: i32 = 3;
    pub const TYPE_PAIRED_KEY_RESULT: i32 = 4;
    pub const TYPE_CERTIFICATE_INFO: i32 = 5;
    pub const TYPE_CANCEL: i32 = 6;
    pub const TYPE_PROGRESS_UPDATE: i32 = 7;
}

#[derive(Clone, PartialEq, Message)]
pub struct FileMetadata {
    #[prost(string, optional, tag = "1")]
    pub name: Option<String>,
    #[prost(int32, optional, tag = "2")]
    pub r#type: Option<i32>,
    #[prost(int64, optional, tag = "3")]
    pub payload_id: Option<i64>,
    #[prost(int64, optional, tag = "4")]
    pub size: Option<i64>,
    #[prost(string, optional, tag = "5")]
    pub mime_type: Option<String>,
    #[prost(int64, optional, tag = "6")]
    pub id: Option<i64>,
    #[prost(string, optional, tag = "7")]
    pub parent_folder: Option<String>,
}

#[derive(Clone, PartialEq, Message)]
pub struct TextMetadata {
    #[prost(string, optional, tag = "2")]
    pub text_title: Option<String>,
    #[prost(int32, optional, tag = "3")]
    pub r#type: Option<i32>,
    #[prost(int64, optional, tag = "4")]
    pub payload_id: Option<i64>,
    #[prost(int64, optional, tag = "5")]
    pub size: Option<i64>,
    #[prost(int64, optional, tag = "6")]
    pub id: Option<i64>,
}

#[derive(Clone, PartialEq, Message)]
pub struct WifiCredentialsMetadata {
    #[prost(string, optional, tag = "2")]
    pub ssid: Option<String>,
    #[prost(int32, optional, tag = "3")]
    pub security_type: Option<i32>,
    #[prost(int64, optional, tag = "4")]
    pub payload_id: Option<i64>,
    #[prost(int64, optional, tag = "5")]
    pub id: Option<i64>,
}

#[derive(Clone, PartialEq, Message)]
pub struct AppMetadata {
    #[prost(string, optional, tag = "1")]
    pub app_name: Option<String>,
    #[prost(int64, optional, tag = "2")]
    pub size: Option<i64>,
    #[prost(int64, repeated, packed = "false", tag = "3")]
    pub payload_id: Vec<i64>,
    #[prost(int64, optional, tag = "4")]
    pub id: Option<i64>,
    #[prost(string, repeated, tag = "5")]
    pub file_name: Vec<String>,
    #[prost(int64, repeated, packed = "false", tag = "6")]
    pub file_size: Vec<i64>,
    #[prost(string, optional, tag = "7")]
    pub package_name: Option<String>,
}

#[derive(Clone, PartialEq, Message)]
pub struct IntroductionFrame {
    #[prost(message, repeated, tag = "1")]
    pub file_metadata: Vec<FileMetadata>,
    #[prost(message, repeated, tag = "2")]
    pub text_metadata: Vec<TextMetadata>,
    #[prost(string, optional, tag = "3")]
    pub required_package: Option<String>,
    #[prost(message, repeated, tag = "4")]
    pub wifi_credentials_metadata: Vec<WifiCredentialsMetadata>,
    #[prost(message, repeated, tag = "5")]
    pub app_metadata: Vec<AppMetadata>,
    #[prost(bool, optional, tag = "6")]
    pub start_transfer: Option<bool>,
    #[prost(int32, optional, tag = "8")]
    pub use_case: Option<i32>,
}

impl IntroductionFrame {
    pub const USE_CASE_NEARBY_SHARE: i32 = 1;
}

#[derive(Clone, PartialEq, Message)]
pub struct SharingConnectionResponseFrame {
    #[prost(int32, optional, tag = "1")]
    pub status: Option<i32>,
}

impl SharingConnectionResponseFrame {
    pub const STATUS_ACCEPT: i32 = 1;
    pub const STATUS_REJECT: i32 = 2;
    pub const STATUS_NOT_ENOUGH_SPACE: i32 = 3;
    pub const STATUS_UNSUPPORTED_ATTACHMENT_TYPE: i32 = 4;
    pub const STATUS_TIMED_OUT: i32 = 5;
}

#[derive(Clone, PartialEq, Message)]
pub struct PairedKeyEncryptionFrame {
    #[prost(bytes = "vec", optional, tag = "1")]
    pub signed_data: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "2")]
    pub secret_id_hash: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "3")]
    pub optional_signed_data: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub qr_code_handshake_data: Option<Vec<u8>>,
}

#[derive(Clone, PartialEq, Message)]
pub struct PairedKeyResultFrame {
    #[prost(int32, optional, tag = "1")]
    pub status: Option<i32>,
    #[prost(int32, optional, tag = "2")]
    pub os_type: Option<i32>,
}

impl PairedKeyResultFrame {
    pub const STATUS_SUCCESS: i32 = 1;
    pub const STATUS_FAIL: i32 = 2;
    pub const STATUS_UNABLE: i32 = 3;
}

#[derive(Clone, PartialEq, Message)]
pub struct ProtoTimestamp {
    #[prost(int64, tag = "1")]
    pub seconds: i64,
    #[prost(int32, tag = "2")]
    pub nanos: i32,
}

/// `nearby.sharing.proto.PublicCertificate` (`sharing/proto/rpc_resources.proto`)
#[derive(Clone, PartialEq, Message)]
pub struct PublicCertificateProto {
    #[prost(bytes = "vec", tag = "1")]
    pub secret_id: Vec<u8>,
    #[prost(bytes = "vec", tag = "2")]
    pub secret_key: Vec<u8>,
    #[prost(bytes = "vec", tag = "3")]
    pub public_key: Vec<u8>,
    #[prost(message, optional, tag = "4")]
    pub start_time: Option<ProtoTimestamp>,
    #[prost(message, optional, tag = "5")]
    pub end_time: Option<ProtoTimestamp>,
    #[prost(bool, tag = "6")]
    pub for_selected_contacts: bool,
    #[prost(bytes = "vec", tag = "7")]
    pub metadata_encryption_key: Vec<u8>,
    #[prost(bytes = "vec", tag = "8")]
    pub encrypted_metadata_bytes: Vec<u8>,
    #[prost(bytes = "vec", tag = "9")]
    pub metadata_encryption_key_tag: Vec<u8>,
    #[prost(bool, tag = "10")]
    pub for_self_share: bool,
    #[prost(string, tag = "12")]
    pub binding_id: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct CertificateInfoFrame {
    #[prost(message, repeated, tag = "1")]
    pub public_certificate: Vec<PublicCertificateProto>,
}

#[derive(Clone, PartialEq, Message)]
pub struct ProgressUpdateFrame {
    #[prost(float, optional, tag = "1")]
    pub progress: Option<f32>,
    #[prost(bool, optional, tag = "2")]
    pub start_transfer: Option<bool>,
}

#[derive(Clone, PartialEq, Message)]
pub struct WifiCredentialsPayload {
    #[prost(string, optional, tag = "1")]
    pub password: Option<String>,
    #[prost(bool, optional, tag = "2")]
    pub hidden_ssid: Option<bool>,
}

/// Encrypted metadata inside a public certificate (`nearby.sharing.proto.EncryptedMetadata`).
#[derive(Clone, PartialEq, Message)]
pub struct EncryptedMetadata {
    #[prost(string, optional, tag = "1")]
    pub device_name: Option<String>,
    #[prost(string, optional, tag = "2")]
    pub full_name: Option<String>,
    #[prost(string, optional, tag = "3")]
    pub icon_url: Option<String>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub bluetooth_mac_address: Option<Vec<u8>>,
    #[prost(string, optional, tag = "5")]
    pub obfuscated_gaia_id: Option<String>,
    #[prost(string, optional, tag = "6")]
    pub account_name: Option<String>,
    #[prost(string, optional, tag = "7")]
    pub model_name: Option<String>,
    #[prost(int32, optional, tag = "8")]
    pub vendor_id: Option<i32>,
    #[prost(string, optional, tag = "9")]
    pub icon_token: Option<String>,
}
