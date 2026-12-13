use prost::Message;

use crate::proto::wire::ProtoTimestamp;

/// Exact protobuf definitions decoded from `nearby_share.exe` embedded `FileDescriptorProto`s:
/// - `google/nearby/identity/v1/resources.proto`
/// - `google/nearby/identity/v1/rpcs.proto`
/// - `google/nearby/identity/v1/binding.proto`

#[derive(Clone, PartialEq, Message)]
pub struct SharedCredential {
    #[prost(int64, tag = "1")]
    pub id: i64,
    #[prost(int32, tag = "2")]
    pub data_type: i32,
    #[prost(bytes = "vec", tag = "3")]
    pub data: Vec<u8>,
    #[prost(message, optional, tag = "5")]
    pub expiration_time: Option<ProtoTimestamp>,
}

impl SharedCredential {
    pub const DATA_TYPE_UNSPECIFIED: i32 = 0;
    pub const DATA_TYPE_PUBLIC_CERTIFICATE: i32 = 1;
    pub const DATA_TYPE_SHARED_CREDENTIAL: i32 = 2;
}

#[derive(Clone, PartialEq, Message)]
pub struct PerVisibilitySharedCredentials {
    #[prost(int32, tag = "1")]
    pub visibility: i32,
    #[prost(message, repeated, tag = "2")]
    pub shared_credentials: Vec<SharedCredential>,
}

impl PerVisibilitySharedCredentials {
    pub const VISIBILITY_UNSPECIFIED: i32 = 0;
    pub const VISIBILITY_SELF: i32 = 1;
    pub const VISIBILITY_CONTACTS: i32 = 2;
}

#[derive(Clone, PartialEq, Message)]
pub struct IdentityDevice {
    /// Resource name: `devices/{device_id}`
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(string, tag = "2")]
    pub display_name: String,
    #[prost(int32, tag = "3")]
    pub contact: i32,
    #[prost(message, repeated, tag = "4")]
    pub per_visibility_shared_credentials: Vec<PerVisibilitySharedCredentials>,
}

impl IdentityDevice {
    pub const CONTACT_UNSPECIFIED: i32 = 0;
    pub const CONTACT_SELF: i32 = 1;
    pub const CONTACT_GOOGLE_CONTACT: i32 = 2;
    pub const CONTACT_GOOGLE_CONTACT_LATEST: i32 = 3;
}

#[derive(Clone, PartialEq, Message)]
pub struct AccountInfoProto {
    #[prost(string, tag = "1")]
    pub current_dusi: String,
    #[prost(int32, repeated, tag = "2")]
    pub capabilities: Vec<i32>,
}

#[derive(Clone, PartialEq, Message)]
pub struct GetAccountInfoRequest {}

#[derive(Clone, PartialEq, Message)]
pub struct GetAccountInfoResponse {
    #[prost(message, optional, tag = "1")]
    pub account_info: Option<AccountInfoProto>,
}

#[derive(Clone, PartialEq, Message)]
pub struct PublishDeviceRequest {
    #[prost(message, optional, tag = "1")]
    pub device: Option<IdentityDevice>,
}

#[derive(Clone, PartialEq, Message)]
pub struct PublishDeviceResponse {
    #[prost(int32, repeated, tag = "1")]
    pub contact_updates: Vec<i32>,
}

impl PublishDeviceResponse {
    pub const CONTACT_UPDATE_UNSPECIFIED: i32 = 0;
    pub const CONTACT_UPDATE_ADDED: i32 = 1;
    pub const CONTACT_UPDATE_REMOVED: i32 = 2;
}

#[derive(Clone, PartialEq, Message)]
pub struct QuerySharedCredentialsRequest {
    /// Resource name: `devices/{device_id}`
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(int32, tag = "2")]
    pub page_size: i32,
    #[prost(string, tag = "3")]
    pub page_token: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct QuerySharedCredentialsResponse {
    #[prost(message, repeated, tag = "1")]
    pub shared_credentials: Vec<SharedCredential>,
    #[prost(string, tag = "2")]
    pub next_page_token: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct QuerySharedCredentialsWithBindingIdsRequest {
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(int32, tag = "2")]
    pub page_size: i32,
    #[prost(string, tag = "3")]
    pub page_token: String,
    #[prost(message, optional, tag = "4")]
    pub join_binding_time: Option<ProtoTimestamp>,
}

#[derive(Clone, PartialEq, Message)]
pub struct InitiateBindingRequest {
    #[prost(string, tag = "1")]
    pub name: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct InitiateBindingResponse {
    #[prost(string, tag = "1")]
    pub binding_id: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct JoinBindingRequest {
    #[prost(string, tag = "1")]
    pub name: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct JoinBindingResponse {
    #[prost(message, optional, tag = "1")]
    pub join_binding_time: Option<ProtoTimestamp>,
}

#[derive(Clone, PartialEq, Message)]
pub struct DeleteBindingRequest {
    #[prost(string, tag = "1")]
    pub name: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct ListBindingsRequest {
    #[prost(string, tag = "1")]
    pub parent: String,
    #[prost(message, optional, tag = "2")]
    pub binding_time: Option<ProtoTimestamp>,
}

#[derive(Clone, PartialEq, Message)]
pub struct BindingProto {
    #[prost(string, tag = "1")]
    pub binding_id: String,
    #[prost(int32, tag = "2")]
    pub state: i32,
}

#[derive(Clone, PartialEq, Message)]
pub struct ListBindingsResponse {
    #[prost(message, repeated, tag = "1")]
    pub bindings: Vec<BindingProto>,
}
