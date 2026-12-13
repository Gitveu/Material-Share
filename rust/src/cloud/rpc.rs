use std::time::Duration;

use prost::Message;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use thiserror::Error;

use crate::proto::identity::{
    AccountInfoProto, DeleteBindingRequest, GetAccountInfoRequest, IdentityDevice,
    InitiateBindingRequest, InitiateBindingResponse, JoinBindingRequest, ListBindingsRequest,
    ListBindingsResponse, PublishDeviceRequest, PublishDeviceResponse,
    QuerySharedCredentialsRequest, QuerySharedCredentialsResponse,
    QuerySharedCredentialsWithBindingIdsRequest, SharedCredential,
};

/// Exact Google Nearby Identity v1 gRPC endpoint verified in `nearby_share.exe`.
pub const NEARBY_GRPC_BASE: &str = "https://nearby.googleapis.com";

#[derive(Debug, Error)]
pub enum RpcError {
    #[error("HTTP/2 transport error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("protobuf decode error: {0}")]
    Decode(#[from] prost::DecodeError),
    #[error("gRPC error (status {grpc_status:?}): {message}")]
    Grpc {
        grpc_status: Option<String>,
        message: String,
    },
}

/// Minimal HTTP/2 gRPC client speaking `application/grpc+proto` to `nearby.googleapis.com`.
pub struct NearbyIdentityClient {
    http: reqwest::Client,
    base_url: String,
}

impl NearbyIdentityClient {
    pub fn new() -> Result<Self, RpcError> {
        let http = reqwest::Client::builder()
            .http2_prior_knowledge()
            .timeout(Duration::from_secs(20))
            .build()?;
        Ok(Self {
            http,
            base_url: NEARBY_GRPC_BASE.to_string(),
        })
    }

    async fn unary<Req: Message, Resp: Message + Default>(
        &self,
        method_path: &str,
        access_token: &str,
        request: &Req,
    ) -> Result<Resp, RpcError> {
        let payload = request.encode_to_vec();
        let mut framed = Vec::with_capacity(5 + payload.len());
        framed.push(0u8); // uncompressed gRPC frame
        framed.extend_from_slice(&(payload.len() as u32).to_be_bytes());
        framed.extend_from_slice(&payload);

        let url = format!("{}{}", self.base_url, method_path);
        let resp = self
            .http
            .post(&url)
            .header(CONTENT_TYPE, "application/grpc+proto")
            .header("te", "trailers")
            .header(AUTHORIZATION, format!("Bearer {access_token}"))
            .body(framed)
            .send()
            .await?;

        let status = resp.status();
        let grpc_status = resp
            .headers()
            .get("grpc-status")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let grpc_message = resp
            .headers()
            .get("grpc-message")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);

        let bytes = resp.bytes().await?;
        if !status.is_success() {
            return Err(RpcError::Grpc {
                grpc_status,
                message: grpc_message.unwrap_or_else(|| format!("HTTP {status}")),
            });
        }
        if let Some(ref gs) = grpc_status {
            if gs != "0" {
                return Err(RpcError::Grpc {
                    grpc_status: Some(gs.clone()),
                    message: grpc_message.unwrap_or_else(|| "gRPC call failed".into()),
                });
            }
        }
        if bytes.len() < 5 {
            return Ok(Resp::default());
        }
        let msg_len = u32::from_be_bytes([bytes[1], bytes[2], bytes[3], bytes[4]]) as usize;
        if bytes.len() < 5 + msg_len {
            return Err(RpcError::Grpc {
                grpc_status,
                message: "truncated gRPC response frame".into(),
            });
        }
        Ok(Resp::decode(&bytes[5..5 + msg_len])?)
    }

    pub async fn get_account_info(&self, access_token: &str) -> Result<AccountInfoProto, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/GetAccountInfo",
            access_token,
            &GetAccountInfoRequest {
                name: "users/me".into(),
            },
        )
        .await
    }

    pub async fn publish_device(
        &self,
        access_token: &str,
        device_id: &str,
        display_name: &str,
        device_type: i32,
        credentials: Vec<SharedCredential>,
    ) -> Result<PublishDeviceResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/PublishDevice",
            access_token,
            &PublishDeviceRequest {
                device: Some(IdentityDevice {
                    name: format!("users/me/devices/{device_id}"),
                    display_name: display_name.to_string(),
                    device_type,
                }),
                shared_credentials: credentials,
            },
        )
        .await
    }

    pub async fn query_shared_credentials(
        &self,
        access_token: &str,
        device_id: &str,
        page_token: String,
    ) -> Result<QuerySharedCredentialsResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/QuerySharedCredentials",
            access_token,
            &QuerySharedCredentialsRequest {
                name: format!("users/me/devices/{device_id}"),
                page_size: 100,
                page_token,
            },
        )
        .await
    }

    pub async fn query_shared_credentials_with_binding_ids(
        &self,
        access_token: &str,
        device_id: &str,
        binding_ids: Vec<String>,
    ) -> Result<QuerySharedCredentialsResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/QuerySharedCredentialsWithBindingIds",
            access_token,
            &QuerySharedCredentialsWithBindingIdsRequest {
                name: format!("users/me/devices/{device_id}"),
                binding_ids,
                page_token: String::new(),
            },
        )
        .await
    }

    pub async fn initiate_binding(
        &self,
        access_token: &str,
        device_id: &str,
        target_device_id: &str,
    ) -> Result<InitiateBindingResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/InitiateBinding",
            access_token,
            &InitiateBindingRequest {
                name: format!("users/me/devices/{device_id}"),
                target_device_id: target_device_id.to_string(),
            },
        )
        .await
    }

    pub async fn join_binding(
        &self,
        access_token: &str,
        device_id: &str,
        binding_id: &str,
    ) -> Result<(), RpcError> {
        let _: () = self
            .unary(
                "/google.nearby.identity.v1.NearbyService/JoinBinding",
                access_token,
                &JoinBindingRequest {
                    name: format!("users/me/devices/{device_id}"),
                    binding_id: binding_id.to_string(),
                },
            )
            .await?;
        Ok(())
    }

    pub async fn delete_binding(&self, access_token: &str, binding_id: &str) -> Result<(), RpcError> {
        let _: () = self
            .unary(
                "/google.nearby.identity.v1.NearbyService/DeleteBinding",
                access_token,
                &DeleteBindingRequest {
                    name: format!("users/me/bindings/{binding_id}"),
                },
            )
            .await?;
        Ok(())
    }

    pub async fn list_bindings(&self, access_token: &str) -> Result<ListBindingsResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/ListBindings",
            access_token,
            &ListBindingsRequest {
                parent: "users/me".into(),
            },
        )
        .await
    }
}
