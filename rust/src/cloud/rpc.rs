use std::time::Duration;

use http_body_util::BodyExt;
use prost::Message;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use thiserror::Error;

use crate::{
    crypto::certificates::{PrivateCertificate, PublicCertificate},
    models::Visibility,
    proto::{
        identity::{
            AccountInfoProto, DeleteBindingRequest, GetAccountInfoRequest, GetAccountInfoResponse,
            IdentityDevice, InitiateBindingRequest, InitiateBindingResponse, JoinBindingRequest,
            ListBindingsRequest, ListBindingsResponse, PerVisibilitySharedCredentials,
            PublishDeviceRequest, PublishDeviceResponse, QuerySharedCredentialsRequest,
            QuerySharedCredentialsResponse, QuerySharedCredentialsWithBindingIdsRequest,
            SharedCredential,
        },
        wire::{ProtoTimestamp, PublicCertificateProto},
    },
};

/// Exact Google Nearby Identity v1 gRPC endpoint verified in `nearby_share.exe` (`sub_140369D60`).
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
            .header(CONTENT_TYPE, "application/grpc")
            .header("te", "trailers")
            .header("grpc-accept-encoding", "identity")
            .header(AUTHORIZATION, format!("Bearer {access_token}"))
            .body(framed)
            .send()
            .await?;

        let status = resp.status();
        let mut grpc_status = resp
            .headers()
            .get("grpc-status")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let mut grpc_message = resp
            .headers()
            .get("grpc-message")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);

        let collected = reqwest::Body::from(resp).collect().await?;
        if let Some(trailers) = collected.trailers() {
            if grpc_status.is_none() {
                grpc_status = trailers
                    .get("grpc-status")
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
            }
            if grpc_message.is_none() {
                grpc_message = trailers
                    .get("grpc-message")
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
            }
        }
        let bytes = collected.to_bytes();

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

    pub async fn get_account_info(
        &self,
        access_token: &str,
    ) -> Result<Option<AccountInfoProto>, RpcError> {
        let resp: GetAccountInfoResponse = self
            .unary(
                "/google.nearby.identity.v1.NearbyService/GetAccountInfo",
                access_token,
                &GetAccountInfoRequest {},
            )
            .await?;
        Ok(resp.account_info)
    }

    /// Uploads local private certificates (converted to `PublicCertificateProto` inside
    /// `PerVisibilitySharedCredentials` for `VISIBILITY_SELF` and `VISIBILITY_CONTACTS`),
    /// matching `NearbyShareCertificateManagerImpl::UploadDeviceCertificatesInExecutor`.
    pub async fn publish_device_certificates(
        &self,
        access_token: &str,
        device_id: &str,
        display_name: &str,
        private_certs: &[PrivateCertificate],
        force_update_contacts: bool,
    ) -> Result<PublishDeviceResponse, RpcError> {
        let mut self_creds = Vec::new();
        let mut contacts_creds = Vec::new();

        for cert in private_certs {
            let pub_proto = cert.to_public_certificate_proto();
            let cred = SharedCredential {
                id: cert.shared_credential_id(),
                data_type: SharedCredential::DATA_TYPE_PUBLIC_CERTIFICATE,
                data: pub_proto.encode_to_vec(),
                expiration_time: pub_proto.end_time.clone().or(Some(ProtoTimestamp {
                    seconds: cert.not_after_ms / 1000,
                    nanos: 0,
                })),
            };
            if cert.visibility == Visibility::YourDevices {
                self_creds.push(cred);
            } else if matches!(
                cert.visibility,
                Visibility::AllContacts | Visibility::SelectedContacts
            ) {
                contacts_creds.push(cred);
            }
        }

        let per_vis = vec![
            PerVisibilitySharedCredentials {
                visibility: PerVisibilitySharedCredentials::VISIBILITY_SELF,
                shared_credentials: self_creds,
            },
            PerVisibilitySharedCredentials {
                visibility: PerVisibilitySharedCredentials::VISIBILITY_CONTACTS,
                shared_credentials: contacts_creds,
            },
        ];

        let contact = if force_update_contacts {
            IdentityDevice::CONTACT_GOOGLE_CONTACT_LATEST
        } else {
            IdentityDevice::CONTACT_GOOGLE_CONTACT
        };

        self.unary(
            "/google.nearby.identity.v1.NearbyService/PublishDevice",
            access_token,
            &PublishDeviceRequest {
                device: Some(IdentityDevice {
                    name: format!("devices/{device_id}"),
                    display_name: display_name.to_string(),
                    contact,
                    per_visibility_shared_credentials: per_vis,
                }),
            },
        )
        .await
    }

    /// Downloads all pages of remote devices' & contacts' `PublicCertificate`s from
    /// `QuerySharedCredentials` (`devices/{device_id}`).
    pub async fn download_public_certificates(
        &self,
        access_token: &str,
        device_id: &str,
    ) -> Result<Vec<PublicCertificate>, RpcError> {
        let mut out = Vec::new();
        let mut page_token = String::new();
        for _ in 0..20 {
            let resp: QuerySharedCredentialsResponse = self
                .unary(
                    "/google.nearby.identity.v1.NearbyService/QuerySharedCredentials",
                    access_token,
                    &QuerySharedCredentialsRequest {
                        name: format!("devices/{device_id}"),
                        page_size: 100,
                        page_token: page_token.clone(),
                    },
                )
                .await?;
            for cred in resp.shared_credentials {
                if cred.data_type != SharedCredential::DATA_TYPE_PUBLIC_CERTIFICATE {
                    continue;
                }
                if let Ok(proto) = PublicCertificateProto::decode(cred.data.as_slice()) {
                    if let Some(cert) = PublicCertificate::from_proto(proto) {
                        out.push(cert);
                    }
                }
            }
            if resp.next_page_token.is_empty() {
                break;
            }
            page_token = resp.next_page_token;
        }
        Ok(out)
    }

    pub async fn query_shared_credentials_with_binding_ids(
        &self,
        access_token: &str,
        device_id: &str,
        page_token: String,
    ) -> Result<QuerySharedCredentialsResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/QuerySharedCredentialsWithBindingIds",
            access_token,
            &QuerySharedCredentialsWithBindingIdsRequest {
                name: format!("devices/{device_id}"),
                page_size: 100,
                page_token,
                join_binding_time: None,
            },
        )
        .await
    }

    pub async fn initiate_binding(
        &self,
        access_token: &str,
        device_id: &str,
    ) -> Result<InitiateBindingResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/InitiateBinding",
            access_token,
            &InitiateBindingRequest {
                name: format!("devices/{device_id}"),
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
                    name: format!("devices/{device_id}/bindings/{binding_id}"),
                },
            )
            .await?;
        Ok(())
    }

    pub async fn delete_binding(
        &self,
        access_token: &str,
        device_id: &str,
        binding_id: &str,
    ) -> Result<(), RpcError> {
        let _: () = self
            .unary(
                "/google.nearby.identity.v1.NearbyService/DeleteBinding",
                access_token,
                &DeleteBindingRequest {
                    name: format!("devices/{device_id}/bindings/{binding_id}"),
                },
            )
            .await?;
        Ok(())
    }

    pub async fn list_bindings(
        &self,
        access_token: &str,
        device_id: &str,
    ) -> Result<ListBindingsResponse, RpcError> {
        self.unary(
            "/google.nearby.identity.v1.NearbyService/ListBindings",
            access_token,
            &ListBindingsRequest {
                parent: format!("devices/{device_id}"),
                binding_time: None,
            },
        )
        .await
    }
}
