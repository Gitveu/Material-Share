use prost::Message;

/// `third_party/nearby/connections/implementation/proto/offline_wire_formats.proto`
#[derive(Clone, PartialEq, Message)]
pub struct OfflineFrame {
    #[prost(int32, optional, tag = "1")]
    pub version: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub v1: Option<OfflineV1Frame>,
}

impl OfflineFrame {
    pub const VERSION_V1: i32 = 1;
}

#[derive(Clone, PartialEq, Message)]
pub struct OfflineV1Frame {
    #[prost(int32, optional, tag = "1")]
    pub r#type: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub connection_request: Option<OfflineConnectionRequestFrame>,
    #[prost(message, optional, tag = "3")]
    pub connection_response: Option<OfflineConnectionResponseFrame>,
    #[prost(message, optional, tag = "4")]
    pub payload_transfer: Option<PayloadTransferFrame>,
    #[prost(message, optional, tag = "5")]
    pub bandwidth_upgrade_negotiation: Option<BandwidthUpgradeNegotiationFrame>,
    #[prost(message, optional, tag = "6")]
    pub keep_alive: Option<KeepAliveFrame>,
    #[prost(message, optional, tag = "7")]
    pub disconnection: Option<DisconnectionFrame>,
}

impl OfflineV1Frame {
    pub const TYPE_CONNECTION_REQUEST: i32 = 1;
    pub const TYPE_CONNECTION_RESPONSE: i32 = 2;
    pub const TYPE_PAYLOAD_TRANSFER: i32 = 3;
    pub const TYPE_BANDWIDTH_UPGRADE_NEGOTIATION: i32 = 4;
    pub const TYPE_KEEP_ALIVE: i32 = 5;
    pub const TYPE_DISCONNECTION: i32 = 6;
}

#[derive(Clone, PartialEq, Message)]
pub struct OfflineConnectionRequestFrame {
    #[prost(string, optional, tag = "1")]
    pub endpoint_id: Option<String>,
    #[prost(string, optional, tag = "2")]
    pub endpoint_name: Option<String>,
    #[prost(bytes = "vec", optional, tag = "3")]
    pub handshake_data: Option<Vec<u8>>,
    #[prost(int32, optional, tag = "4")]
    pub nonce: Option<i32>,
    #[prost(int32, repeated, packed = "false", tag = "5")]
    pub mediums: Vec<i32>,
    #[prost(bytes = "vec", optional, tag = "6")]
    pub endpoint_info: Option<Vec<u8>>,
    #[prost(int32, optional, tag = "8")]
    pub keep_alive_interval_millis: Option<i32>,
    #[prost(int32, optional, tag = "9")]
    pub keep_alive_timeout_millis: Option<i32>,
}

pub const MEDIUM_WIFI_LAN: i32 = 5;

#[derive(Clone, PartialEq, Message)]
pub struct OsInfo {
    #[prost(int32, optional, tag = "1")]
    pub r#type: Option<i32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct OfflineConnectionResponseFrame {
    #[prost(int32, optional, tag = "1")]
    pub status: Option<i32>,
    #[prost(bytes = "vec", optional, tag = "2")]
    pub handshake_data: Option<Vec<u8>>,
    #[prost(int32, optional, tag = "3")]
    pub response: Option<i32>,
    #[prost(message, optional, tag = "4")]
    pub os_info: Option<OsInfo>,
    #[prost(int32, optional, tag = "5")]
    pub multiplex_socket_bitmask: Option<i32>,
    #[prost(int32, optional, tag = "6")]
    pub nearby_status: Option<i32>,
}

impl OfflineConnectionResponseFrame {
    pub const RESPONSE_ACCEPT: i32 = 1;
    pub const RESPONSE_REJECT: i32 = 2;
}

#[derive(Clone, PartialEq, Message)]
pub struct PayloadTransferFrame {
    #[prost(int32, optional, tag = "1")]
    pub packet_type: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub payload_header: Option<PayloadHeader>,
    #[prost(message, optional, tag = "3")]
    pub payload_chunk: Option<PayloadChunk>,
    #[prost(message, optional, tag = "4")]
    pub control_message: Option<ControlMessage>,
}

impl PayloadTransferFrame {
    pub const PACKET_TYPE_DATA: i32 = 1;
    pub const PACKET_TYPE_CONTROL: i32 = 2;
    pub const PACKET_TYPE_PAYLOAD_ACK: i32 = 3;
}

#[derive(Clone, PartialEq, Message)]
pub struct PayloadHeader {
    #[prost(int64, optional, tag = "1")]
    pub id: Option<i64>,
    #[prost(int32, optional, tag = "2")]
    pub r#type: Option<i32>,
    #[prost(int64, optional, tag = "3")]
    pub total_size: Option<i64>,
    #[prost(bool, optional, tag = "4")]
    pub is_sensitive: Option<bool>,
    #[prost(string, optional, tag = "5")]
    pub file_name: Option<String>,
    #[prost(string, optional, tag = "6")]
    pub parent_folder: Option<String>,
}

impl PayloadHeader {
    pub const TYPE_BYTES: i32 = 1;
    pub const TYPE_FILE: i32 = 2;
    pub const TYPE_STREAM: i32 = 3;
}

#[derive(Clone, PartialEq, Message)]
pub struct PayloadChunk {
    #[prost(int32, optional, tag = "1")]
    pub flags: Option<i32>,
    #[prost(int64, optional, tag = "2")]
    pub offset: Option<i64>,
    #[prost(bytes = "vec", optional, tag = "3")]
    pub body: Option<Vec<u8>>,
    #[prost(int32, optional, tag = "4")]
    pub index: Option<i32>,
}

impl PayloadChunk {
    pub const FLAG_LAST_CHUNK: i32 = 1;
}

#[derive(Clone, PartialEq, Message)]
pub struct ControlMessage {
    #[prost(int32, optional, tag = "1")]
    pub event: Option<i32>,
    #[prost(int64, optional, tag = "2")]
    pub offset: Option<i64>,
}

impl ControlMessage {
    pub const EVENT_PAYLOAD_ERROR: i32 = 1;
    pub const EVENT_PAYLOAD_CANCELED: i32 = 2;
    pub const EVENT_PAYLOAD_RECEIVED_ACK: i32 = 3;
}

#[derive(Clone, PartialEq, Message)]
pub struct WifiHotspotCredentials {
    #[prost(string, optional, tag = "1")]
    pub ssid: Option<String>,
    #[prost(string, optional, tag = "2")]
    pub password: Option<String>,
    #[prost(int32, optional, tag = "3")]
    pub port: Option<i32>,
    #[prost(string, optional, tag = "4")]
    pub gateway: Option<String>,
    #[prost(int32, optional, tag = "5")]
    pub frequency: Option<i32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct WifiLanSocket {
    #[prost(bytes = "vec", optional, tag = "1")]
    pub ip_address: Option<Vec<u8>>,
    #[prost(int32, optional, tag = "2")]
    pub wifi_port: Option<i32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct WifiDirectCredentials {
    #[prost(string, optional, tag = "1")]
    pub ssid: Option<String>,
    #[prost(string, optional, tag = "2")]
    pub password: Option<String>,
    #[prost(int32, optional, tag = "3")]
    pub port: Option<i32>,
    #[prost(int32, optional, tag = "4")]
    pub frequency: Option<i32>,
    #[prost(string, optional, tag = "5")]
    pub gateway: Option<String>,
}

#[derive(Clone, PartialEq, Message)]
pub struct LocationHint {
    #[prost(string, optional, tag = "1")]
    pub location: Option<String>,
    #[prost(int32, optional, tag = "2")]
    pub format: Option<i32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct WebRtcCredentials {
    #[prost(string, optional, tag = "1")]
    pub peer_id: Option<String>,
    #[prost(message, optional, tag = "2")]
    pub location_hint: Option<LocationHint>,
}

#[derive(Clone, PartialEq, Message)]
pub struct UpgradePathInfo {
    #[prost(int32, optional, tag = "1")]
    pub medium: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub wifi_hotspot_credentials: Option<WifiHotspotCredentials>,
    #[prost(message, optional, tag = "4")]
    pub wifi_lan_socket: Option<WifiLanSocket>,
    #[prost(message, optional, tag = "5")]
    pub web_rtc_credentials: Option<WebRtcCredentials>,
    #[prost(bool, optional, tag = "6")]
    pub supports_disabling_encryption: Option<bool>,
    #[prost(bool, optional, tag = "7")]
    pub supports_client_introduction_ack: Option<bool>,
    #[prost(message, optional, tag = "8")]
    pub wifi_direct_credentials: Option<WifiDirectCredentials>,
}

impl UpgradePathInfo {
    pub const MEDIUM_WIFI_HOTSPOT: i32 = 3;
    pub const MEDIUM_WIFI_LAN: i32 = 5;
    pub const MEDIUM_WIFI_DIRECT: i32 = 8;
    pub const MEDIUM_WEB_RTC: i32 = 9;
}

#[derive(Clone, PartialEq, Message)]
pub struct ClientIntroduction {
    #[prost(string, optional, tag = "1")]
    pub endpoint_id: Option<String>,
    #[prost(bool, optional, tag = "2")]
    pub supports_disabling_encryption: Option<bool>,
}

#[derive(Clone, PartialEq, Message)]
pub struct BandwidthUpgradeNegotiationFrame {
    #[prost(int32, optional, tag = "1")]
    pub event_type: Option<i32>,
    #[prost(message, optional, tag = "2")]
    pub upgrade_path_info: Option<UpgradePathInfo>,
    #[prost(message, optional, tag = "3")]
    pub client_introduction: Option<ClientIntroduction>,
}

impl BandwidthUpgradeNegotiationFrame {
    pub const EVENT_UPGRADE_PATH_AVAILABLE: i32 = 1;
    pub const EVENT_LAST_WRITE_TO_PRIOR_CHANNEL: i32 = 2;
    pub const EVENT_SAFE_TO_CLOSE_PRIOR_CHANNEL: i32 = 3;
    pub const EVENT_CLIENT_INTRODUCTION: i32 = 4;
    pub const EVENT_UPGRADE_FAILURE: i32 = 5;
    pub const EVENT_CLIENT_INTRODUCTION_ACK: i32 = 6;
    pub const EVENT_UPGRADE_PATH_REQUEST: i32 = 7;
}

#[derive(Clone, PartialEq, Message)]
pub struct KeepAliveFrame {
    #[prost(bool, optional, tag = "1")]
    pub ack: Option<bool>,
    #[prost(uint32, optional, tag = "2")]
    pub seq_num: Option<u32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct DisconnectionFrame {
    #[prost(bool, optional, tag = "1")]
    pub request_safe_to_disconnect: Option<bool>,
    #[prost(bool, optional, tag = "2")]
    pub ack_safe_to_disconnect: Option<bool>,
}
