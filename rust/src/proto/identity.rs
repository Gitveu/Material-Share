use prost::Message;

/// `google/nearby/identity/v1/resources.proto`, `rpcs.proto`, `binding.proto`
/// observed in `nearby_share.exe` (`nearby.googleapis.com`).

#[derive(Clone, PartialEq, Message)]
pub struct GetAccountInfoRequest {
    #[prost(string, tag = "1")]
    pub name: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct AccountInfoProto {
    #[prost(string, tag = "1")]
    pub current_dusi: String,
    #[prost(string, tag = "2")]
    pub account_name: String,
    #[prost(string, tag = "3")]
    pub full_name: String,
    #[prost(string, tag = "4")]
    pub icon_url: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct IdentityDevice {
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(string, tag = "2")]
    pub display_name: String,
    #[prost(int32, tag = "3")]
    pub device_type: i32,
}

#[derive(Clone, PartialEq, Message)]
pub struct SharedCredential {
    #[prost(bytes = "vec", tag = "1")]
    pub secret_id: Vec<u8>,
    #[prost(bytes = "vec", tag = "2")]
    pub data: Vec<u8>,
    #[prost(int32, tag = "3")]
    pub credential_type: i32,
    #[prost(int64, tag = "4")]
    pub start_time_millis: i64,
    #[prost(int64, tag = "5")]
    pub end_time_millis: i64,
}

#[derive(Clone, PartialEq, Message)]
pub struct PublishDeviceRequest {
    #[prost(message, optional, tag = "1")]
    pub device: Option<IdentityDevice>,
    #[prost(message, repeated, tag = "2")]
    pub shared_credentials: Vec<SharedCredential>,
}

#[derive(Clone, PartialEq, Message)]
pub struct PublishDeviceResponse {
    #[prost(message, optional, tag = "1")]
    pub device: Option<IdentityDevice>,
}

#[derive(Clone, PartialEq, Message)]
pub struct QuerySharedCredentialsRequest {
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
    #[prost(string, repeated, tag = "2")]
    pub binding_ids: Vec<String>,
    #[prost(string, tag = "3")]
    pub page_token: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct InitiateBindingRequest {
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(string, tag = "2")]
    pub target_device_id: String,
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
    #[prost(string, tag = "2")]
    pub binding_id: String,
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
}

#[derive(Clone, PartialEq, Message)]
pub struct BindingProto {
    #[prost(string, tag = "1")]
    pub binding_id: String,
    #[prost(string, tag = "2")]
    pub remote_device_id: String,
    #[prost(string, tag = "3")]
    pub remote_device_name: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct ListBindingsResponse {
    #[prost(message, repeated, tag = "1")]
    pub bindings: Vec<BindingProto>,
}
