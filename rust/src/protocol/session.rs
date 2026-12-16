use std::{
    collections::{hash_map::Entry, HashMap},
    path::{Component, Path, PathBuf},
    pin::Pin,
    sync::Arc,
    task::{Context, Poll},
    time::Instant,
};

use prost::Message;
use rand::{rngs::OsRng, Rng};
use tokio::{
    fs::{self, File},
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, WriteHalf},
    net::TcpStream,
    sync::{mpsc, oneshot, Mutex},
    time::{timeout, Duration},
};
use tracing::{debug, warn};

use crate::{
    crypto::{
        certificates::{PrivateCertificate, PublicCertificate},
        ukey2::{D2dConnectionContext, D2dEncoder, Ukey2Client, Ukey2Server},
    },
    models::{
        Attachment, DeviceType, FileType, ShareTarget, TextType, TransferMetadata, TransferStatus,
        Visibility, WifiSecurityType,
    },
    proto::{
        offline::{
            BandwidthUpgradeNegotiationFrame, ControlMessage, DisconnectionFrame, KeepAliveFrame,
            OfflineConnectionRequestFrame, OfflineConnectionResponseFrame, OfflineFrame,
            OfflineV1Frame, OsInfo, PayloadChunk, PayloadHeader, PayloadTransferFrame,
            MEDIUM_WIFI_LAN,
        },
        wire::{
            FileMetadata, IntroductionFrame, PairedKeyEncryptionFrame, PairedKeyResultFrame,
            SharingConnectionResponseFrame, SharingFrame, SharingV1Frame, TextMetadata,
            WifiCredentialsMetadata, WifiCredentialsPayload,
        },
    },
    protocol::{
        bwu::{
            accept_bwu_client_introduction, build_last_write_frame, build_safe_to_close_frame,
            build_upgrade_path_available_wifi_lan, connect_bwu_target, parse_upgrade_path_info,
            BwuWifiGuard,
        },
        endpoint_info::SharingAdvertisement,
        qr::QrCodeSession,
        transport::{
            read_encrypted_offline_frame, read_encrypted_offline_frame_dec, read_offline_frame,
            read_raw_frame, write_encrypted_offline_frame, write_encrypted_offline_frame_enc,
            write_offline_frame, write_raw_frame, TransportError,
        },
    },
};

/// Async stream wrapper that supports live mid-session Bandwidth Upgrade (BWU) from a
/// slower primary medium (e.g. Bluetooth RFCOMM) to a fast Wi-Fi LAN / Hotspot TCP socket.
enum SessionStream<S> {
    Primary(S),
    Upgraded {
        stream: TcpStream,
        _wifi_guard: Option<BwuWifiGuard>,
    },
}

impl<S> SessionStream<S> {
    fn is_upgraded(&self) -> bool {
        matches!(self, Self::Upgraded { .. })
    }

    fn upgrade_to(&mut self, tcp: TcpStream, wifi_guard: Option<BwuWifiGuard>) {
        *self = Self::Upgraded {
            stream: tcp,
            _wifi_guard: wifi_guard,
        };
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for SessionStream<S> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut tokio::io::ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        match &mut *self {
            Self::Primary(s) => Pin::new(s).poll_read(cx, buf),
            Self::Upgraded { stream, .. } => Pin::new(stream).poll_read(cx, buf),
        }
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for SessionStream<S> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        match &mut *self {
            Self::Primary(s) => Pin::new(s).poll_write(cx, buf),
            Self::Upgraded { stream, .. } => Pin::new(stream).poll_write(cx, buf),
        }
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        match &mut *self {
            Self::Primary(s) => Pin::new(s).poll_flush(cx),
            Self::Upgraded { stream, .. } => Pin::new(stream).poll_flush(cx),
        }
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        match &mut *self {
            Self::Primary(s) => Pin::new(s).poll_shutdown(cx),
            Self::Upgraded { stream, .. } => Pin::new(stream).poll_shutdown(cx),
        }
    }
}

/// 64 KiB payload chunk size, matching `google/nearby` `kMediumDefaultMaxTransmitPacketSize`
/// (`connections/implementation/flags/nearby_connections_feature_flags.h`).
const CHUNK_SIZE: usize = 64 * 1024;
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(30);
const TRANSFER_STALL_TIMEOUT: Duration = Duration::from_secs(30);
const MIN_FREE_DISK_HEADROOM_BYTES: u64 = 64 * 1024 * 1024;
const ACCEPT_TIMEOUT: Duration = Duration::from_secs(120);
/// Matches `OutgoingShareSession::DelayComplete`: wait for receiver to finish saving and disconnect.
const OUTGOING_DISCONNECT_WAIT: Duration = Duration::from_secs(30);

fn local_os_type() -> i32 {
    // `location.nearby.connections.OsInfo.OsType`: ANDROID=2, WINDOWS=3, APPLE=5, LINUX=6
    if cfg!(target_os = "windows") {
        3
    } else if cfg!(target_os = "macos") {
        5
    } else {
        6
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalDecision {
    Accept,
    Reject,
    Cancel,
}

#[derive(Debug)]
pub struct IncomingSessionConfig {
    pub local_endpoint_id: String,
    pub local_device_name: String,
    pub local_visibility: Visibility,
    pub save_dir: PathBuf,
    pub organize_by_device: bool,
    pub auto_accept_self_share: bool,
    pub private_certs: Vec<PrivateCertificate>,
    pub public_certs: Vec<PublicCertificate>,
    pub active_qr: Option<QrCodeSession>,
}

#[derive(Debug)]
pub struct OutgoingSessionConfig {
    pub local_endpoint_id: String,
    pub local_device_name: String,
    pub local_device_type: DeviceType,
    pub local_visibility: Visibility,
    pub target: ShareTarget,
    pub target_public_cert: Option<PublicCertificate>,
    pub attachments: Vec<Attachment>,
    pub private_certs: Vec<PrivateCertificate>,
    pub public_certs: Vec<PublicCertificate>,
    pub active_qr: Option<QrCodeSession>,
}

#[derive(Debug, Clone)]
pub enum SessionEvent {
    IncomingRequest {
        target: ShareTarget,
        metadata: TransferMetadata,
    },
    TransferUpdate {
        target: ShareTarget,
        metadata: TransferMetadata,
    },
}

/// Sanitizes an untrusted relative path (`parent_folder` / `file_name`) against path traversal.
pub fn sanitize_relative_path(parent_folder: Option<&str>, file_name: &str) -> PathBuf {
    let mut rel = PathBuf::new();
    if let Some(folder) = parent_folder {
        for comp in Path::new(folder).components() {
            if let Component::Normal(seg) = comp {
                let cleaned = sanitize_filename_segment(&seg.to_string_lossy());
                if !cleaned.is_empty() {
                    rel.push(cleaned);
                }
            }
        }
    }
    let leaf = Path::new(file_name)
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| file_name.to_string());
    let clean_name = sanitize_filename_segment(&leaf);
    let final_name = if clean_name.is_empty() {
        "received_file".to_string()
    } else {
        clean_name
    };
    rel.push(final_name);
    rel
}

fn is_windows_reserved_name(stem: &str) -> bool {
    let upper = stem.to_ascii_uppercase();
    matches!(
        upper.as_str(),
        "CON"
            | "PRN"
            | "AUX"
            | "NUL"
            | "COM1"
            | "COM2"
            | "COM3"
            | "COM4"
            | "COM5"
            | "COM6"
            | "COM7"
            | "COM8"
            | "COM9"
            | "LPT1"
            | "LPT2"
            | "LPT3"
            | "LPT4"
            | "LPT5"
            | "LPT6"
            | "LPT7"
            | "LPT8"
            | "LPT9"
    )
}

fn sanitize_filename_segment(seg: &str) -> String {
    const MAX_SEGMENT_CHARS: usize = 180;
    let filtered: String = seg
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let mut cleaned = filtered.trim().trim_end_matches(['.', ' ']).trim_start_matches('.').to_string();
    if cleaned.is_empty() {
        return String::new();
    }

    // Prefix Windows reserved device names (e.g. CON, NUL, COM1.txt)
    let stem = cleaned.split('.').next().unwrap_or("");
    if is_windows_reserved_name(stem) {
        cleaned = format!("_{cleaned}");
    }

    // Limit segment length while preserving file extension (avoids Windows MAX_PATH failures)
    if cleaned.chars().count() > MAX_SEGMENT_CHARS {
        if let Some(dot_idx) = cleaned.rfind('.') {
            let ext = &cleaned[dot_idx..];
            let ext_chars = ext.chars().count();
            if ext_chars > 1 && ext_chars <= 24 {
                let keep_stem = MAX_SEGMENT_CHARS.saturating_sub(ext_chars);
                let stem_trunc: String = cleaned[..dot_idx].chars().take(keep_stem).collect();
                cleaned = format!("{}{}", stem_trunc.trim_end_matches(['.', ' ']), ext);
            } else {
                cleaned = cleaned.chars().take(MAX_SEGMENT_CHARS).collect();
            }
        } else {
            cleaned = cleaned.chars().take(MAX_SEGMENT_CHARS).collect();
        }
    }
    cleaned
}

pub fn sanitize_device_folder_name(device_name: &str) -> String {
    let clean = sanitize_filename_segment(device_name);
    if clean.is_empty() {
        "Unknown Device".to_string()
    } else {
        clean.chars().take(64).collect()
    }
}

/// Finds a non-colliding file path inside `base_dir` (e.g. `file (1).txt`).
pub async fn unique_destination_path(base_dir: &Path, relative: &Path) -> Result<PathBuf, std::io::Error> {
    let full = base_dir.join(relative);
    if let Some(parent) = full.parent() {
        fs::create_dir_all(parent).await?;
    }
    if !fs::try_exists(&full).await.unwrap_or(false) {
        return Ok(full);
    }

    let stem = full
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "file".to_string());
    let ext = full
        .extension()
        .map(|e| format!(".{}", e.to_string_lossy()))
        .unwrap_or_default();
    let parent = full.parent().unwrap_or(base_dir);

    for idx in 1..10_000u32 {
        let candidate = parent.join(format!("{stem} ({idx}){ext}"));
        if !fs::try_exists(&candidate).await.unwrap_or(false) {
            return Ok(candidate);
        }
    }
    Ok(parent.join(format!("{stem}_{}{ext}", uuid::Uuid::new_v4())))
}

async fn write_sharing_frame<S: AsyncWrite + Unpin>(
    stream: &mut S,
    ctx: &mut D2dConnectionContext,
    v1: SharingV1Frame,
) -> Result<(), TransportError> {
    let sharing = SharingFrame {
        version: Some(SharingFrame::VERSION_V1),
        v1: Some(v1),
    };
    let bytes = sharing.encode_to_vec();
    let payload_id: i64 = OsRng.gen_range(1..i64::MAX);
    send_bytes_payload(stream, ctx, payload_id, bytes).await
}

fn build_keep_alive_ack(ka: Option<&KeepAliveFrame>) -> Option<OfflineFrame> {
    if ka.and_then(|k| k.ack).unwrap_or(false) {
        return None;
    }
    let seq = ka.and_then(|k| k.seq_num);
    Some(OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_KEEP_ALIVE),
            keep_alive: Some(KeepAliveFrame {
                ack: Some(true),
                seq_num: seq,
            }),
            ..Default::default()
        }),
    })
}

fn build_bwu_failure_reply(bwu: Option<&BandwidthUpgradeNegotiationFrame>) -> Option<OfflineFrame> {
    let bwu = bwu?;
    match bwu.event_type {
        Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_PATH_AVAILABLE)
        | Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_PATH_REQUEST) => Some(OfflineFrame {
            version: Some(OfflineFrame::VERSION_V1),
            v1: Some(OfflineV1Frame {
                r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
                bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                    event_type: Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_FAILURE),
                    upgrade_path_info: bwu.upgrade_path_info.clone(),
                    client_introduction: None,
                }),
                ..Default::default()
            }),
        }),
        _ => None,
    }
}

/// Attempts to perform a live Bandwidth Upgrade (`WIFI_LAN` or `WIFI_HOTSPOT` / `WIFI_DIRECT`)
/// when the peer advertises `EVENT_UPGRADE_PATH_AVAILABLE`. Falls back cleanly to
/// `EVENT_UPGRADE_FAILURE` if the upgrade path is unsupported or unreachable.
async fn handle_bwu_frame<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut SessionStream<S>,
    ctx: &mut D2dConnectionContext,
    local_endpoint_id: &str,
    bwu: Option<&BandwidthUpgradeNegotiationFrame>,
) -> Result<(), TransportError> {
    if let Some(frame) = bwu {
        if frame.event_type == Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_PATH_AVAILABLE)
            && !stream.is_upgraded()
        {
            if let Some(info) = frame.upgrade_path_info.as_ref() {
                if let Some(target) = parse_upgrade_path_info(info) {
                    let expect_ack = info.supports_client_introduction_ack.unwrap_or(false);
                    match connect_bwu_target(&target, local_endpoint_id, expect_ack).await {
                        Ok((upgraded_tcp, wifi_guard)) => {
                            let last_write = build_last_write_frame();
                            write_encrypted_offline_frame(stream, ctx, &last_write).await?;

                            let drain_deadline = Duration::from_secs(3);
                            let _ = timeout(drain_deadline, async {
                                loop {
                                    let Ok(msg) = read_encrypted_offline_frame(stream, ctx).await
                                    else {
                                        break;
                                    };
                                    let Some(v1) = msg.v1 else { continue };
                                    if v1.r#type
                                        == Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION)
                                        && v1
                                            .bandwidth_upgrade_negotiation
                                            .as_ref()
                                            .and_then(|b| b.event_type)
                                            == Some(
                                                BandwidthUpgradeNegotiationFrame::EVENT_LAST_WRITE_TO_PRIOR_CHANNEL,
                                            )
                                    {
                                        break;
                                    }
                                }
                            })
                            .await;

                            let safe_close = build_safe_to_close_frame();
                            let _ = write_encrypted_offline_frame(stream, ctx, &safe_close).await;
                            stream.upgrade_to(upgraded_tcp, wifi_guard);
                            debug!("BWU: switched active session stream to upgraded TCP channel");
                            return Ok(());
                        }
                        Err(e) => {
                            warn!("BWU upgrade failed ({e}); falling back to current channel");
                        }
                    }
                }
            }
        }
    }

    if let Some(reply) = build_bwu_failure_reply(bwu) {
        write_encrypted_offline_frame(stream, ctx, &reply).await?;
    }
    Ok(())
}

/// Proactively offers a `WIFI_LAN` Bandwidth Upgrade to a peer connected over Bluetooth
/// Classic RFCOMM when this host has a LAN IPv4 address. If the peer connects to our temporary
/// TCP listener and completes `CLIENT_INTRODUCTION`, switches the active stream seamlessly.
async fn try_initiate_wifi_lan_bwu<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut SessionStream<S>,
    ctx: &mut D2dConnectionContext,
    remote_endpoint_id: &str,
) {
    if stream.is_upgraded() {
        return;
    }
    let Some(local_ip) = crate::diagnostics::get_local_lan_ips()
        .into_iter()
        .find_map(|s| s.parse::<std::net::IpAddr>().ok())
    else {
        return;
    };
    let Ok(listener) = tokio::net::TcpListener::bind((local_ip, 0)).await else {
        return;
    };
    let Ok(local_addr) = listener.local_addr() else {
        return;
    };

    let offer = build_upgrade_path_available_wifi_lan(local_ip, local_addr.port());
    if write_encrypted_offline_frame(stream, ctx, &offer)
        .await
        .is_err()
    {
        return;
    }

    let Ok(upgraded_tcp) = accept_bwu_client_introduction(&listener, remote_endpoint_id).await
    else {
        debug!("BWU initiator: peer did not connect to Wi-Fi LAN upgrade; staying on Bluetooth");
        return;
    };

    let last_write = build_last_write_frame();
    if write_encrypted_offline_frame(stream, ctx, &last_write)
        .await
        .is_err()
    {
        return;
    }

    let _ = timeout(Duration::from_secs(3), async {
        loop {
            let Ok(msg) = read_encrypted_offline_frame(stream, ctx).await else {
                break;
            };
            let Some(v1) = msg.v1 else { continue };
            if v1.r#type == Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION)
                && v1
                    .bandwidth_upgrade_negotiation
                    .as_ref()
                    .and_then(|b| b.event_type)
                    == Some(BandwidthUpgradeNegotiationFrame::EVENT_LAST_WRITE_TO_PRIOR_CHANNEL)
            {
                break;
            }
        }
    })
    .await;

    let safe_close = build_safe_to_close_frame();
    let _ = write_encrypted_offline_frame(stream, ctx, &safe_close).await;
    stream.upgrade_to(upgraded_tcp, None);
    debug!("BWU initiator: upgraded incoming Bluetooth session to Wi-Fi LAN TCP");
}

async fn read_sharing_frame<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut SessionStream<S>,
    ctx: &mut D2dConnectionContext,
    local_endpoint_id: &str,
    stage: &str,
) -> Result<SharingV1Frame, TransportError> {
    let mut buffers: HashMap<i64, Vec<u8>> = HashMap::new();
    loop {
        let offline = read_encrypted_offline_frame(stream, ctx).await?;
        let Some(v1) = offline.v1 else {
            continue;
        };
        match v1.r#type {
            Some(OfflineV1Frame::TYPE_KEEP_ALIVE) => {
                if let Some(ack) = build_keep_alive_ack(v1.keep_alive.as_ref()) {
                    write_encrypted_offline_frame(stream, ctx, &ack).await?;
                }
            }
            Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION) => {
                handle_bwu_frame(
                    stream,
                    ctx,
                    local_endpoint_id,
                    v1.bandwidth_upgrade_negotiation.as_ref(),
                )
                .await?;
            }
            Some(OfflineV1Frame::TYPE_DISCONNECTION) => {
                return Err(TransportError::Protocol(format!(
                    "peer disconnected at {stage}"
                )));
            }
            Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER) => {
                if let Some(pt) = v1.payload_transfer {
                    let pid = pt.payload_header.as_ref().and_then(|h| h.id).unwrap_or(0);
                    if let Some(chunk) = pt.payload_chunk {
                        let body = chunk.body.unwrap_or_default();
                        let is_last =
                            (chunk.flags.unwrap_or(0) & PayloadChunk::FLAG_LAST_CHUNK) != 0;
                        let buf = buffers.entry(pid).or_default();
                        buf.extend_from_slice(&body);
                        if is_last {
                            let full = buffers.remove(&pid).unwrap_or_default();
                            if !full.is_empty() {
                                let sf = SharingFrame::decode(full.as_slice())?;
                                if let Some(sv1) = sf.v1 {
                                    return Ok(sv1);
                                }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }
}

fn build_paired_key_frame(
    auth_string: &[u8],
    local_is_incoming: bool,
    local_visibility: Visibility,
    private_certs: &[PrivateCertificate],
    peer_public_cert: Option<&PublicCertificate>,
    active_qr: Option<&QrCodeSession>,
) -> PairedKeyEncryptionFrame {
    // Matches `PairedKeyVerificationRunner::SendPairedKeyEncryptionFrame`:
    // - `signed_data`: ECDSA-P256 DER signature over `[0x01/0x02] || auth_string`
    //   using our primary private certificate (or 72 random bytes when unsigned).
    // - `optional_signed_data`: secondary visibility private certificate signature.
    // - `secret_id_hash`: 6-byte HKDF(salt=peer_public_cert.secret_key, ikm=auth_string)
    //   when the peer is a known device/contact (or 6 random bytes otherwise).
    let mut signed_data = vec![0u8; 72];
    let mut secret_id_hash = vec![0u8; 6];
    OsRng.fill(&mut signed_data[..]);
    OsRng.fill(&mut secret_id_hash[..]);

    let primary_vis = match local_visibility {
        Visibility::AllContacts => Visibility::AllContacts,
        Visibility::SelectedContacts => Visibility::SelectedContacts,
        _ => Visibility::YourDevices,
    };
    let secondary_vis = if primary_vis == Visibility::YourDevices {
        Visibility::AllContacts
    } else {
        Visibility::YourDevices
    };

    let primary_cert = private_certs
        .iter()
        .find(|c| c.visibility == primary_vis)
        .or_else(|| private_certs.first());
    if let Some(cert) = primary_cert {
        if let Ok(sig) = cert.sign_auth_token(auth_string, local_is_incoming) {
            if (64..=72).contains(&sig.len()) {
                signed_data = sig;
            }
        }
    }

    let optional_signed_data = private_certs
        .iter()
        .find(|c| c.visibility == secondary_vis)
        .and_then(|cert| cert.sign_auth_token(auth_string, local_is_incoming).ok())
        .filter(|sig| (64..=72).contains(&sig.len()));

    if let Some(peer_cert) = peer_public_cert {
        if let Ok(hash) = peer_cert.hash_authentication_token(auth_string) {
            if hash.len() == 6 {
                secret_id_hash = hash;
            }
        }
    }

    let qr_code_handshake_data = active_qr.and_then(|qr| qr.sign_handshake_auth(auth_string));

    PairedKeyEncryptionFrame {
        signed_data: Some(signed_data),
        secret_id_hash: Some(secret_id_hash),
        optional_signed_data,
        qr_code_handshake_data,
    }
}

fn verify_paired_key_frame(
    remote: &PairedKeyEncryptionFrame,
    auth_string: &[u8],
    local_is_incoming: bool,
    private_certs: &[PrivateCertificate],
    public_certs: &[PublicCertificate],
    active_qr: Option<&QrCodeSession>,
) -> (i32, bool, bool) {
    // Check QR ECDSA-P256 handshake signature first
    if let (Some(qr), Some(remote_sig)) = (active_qr, remote.qr_code_handshake_data.as_deref()) {
        if qr.verify_handshake_auth(auth_string, remote_sig) {
            return (PairedKeyResultFrame::STATUS_SUCCESS, false, true);
        }
    }

    // 1. Check whether peer proved possession of our public certificate via `secret_id_hash`
    let peer_proved_our_cert = remote.secret_id_hash.as_deref().is_some_and(|hash| {
        private_certs
            .iter()
            .any(|c| c.verify_secret_id_hash(auth_string, hash))
    });

    // 2. Verify peer's `signed_data` / `optional_signed_data` against known public certificates
    let sig_candidates = [
        remote.signed_data.as_deref(),
        remote.optional_signed_data.as_deref(),
    ];
    for cert in public_certs {
        let sig_ok = sig_candidates.iter().flatten().any(|sig| {
            cert.verify_auth_token_signature(auth_string, sig, local_is_incoming)
                || cert.verify_signature(auth_string, sig)
        });
        if sig_ok {
            return (
                PairedKeyResultFrame::STATUS_SUCCESS,
                cert.for_self_share,
                false,
            );
        }
    }

    if peer_proved_our_cert {
        let matched_self = remote.secret_id_hash.as_deref().is_some_and(|hash| {
            private_certs
                .iter()
                .any(|c| c.visibility == Visibility::YourDevices && c.verify_secret_id_hash(auth_string, hash))
        });
        return (PairedKeyResultFrame::STATUS_SUCCESS, matched_self, false);
    }

    (PairedKeyResultFrame::STATUS_UNABLE, false, false)
}

/// Runs a complete incoming Quick Share receiver session over an accepted TCP stream.
pub async fn handle_incoming_session(
    stream: TcpStream,
    target_id: i64,
    config: IncomingSessionConfig,
    event_tx: mpsc::UnboundedSender<SessionEvent>,
    decision_rx: oneshot::Receiver<LocalDecision>,
    cancel_rx: oneshot::Receiver<()>,
) -> Result<TransferMetadata, TransportError> {
    let _ = stream.set_nodelay(true);
    let peer_addr = stream.peer_addr().ok();
    handle_incoming_session_on_stream(
        stream,
        peer_addr.map(|a| a.ip().to_string()),
        peer_addr.map(|a| a.port()),
        "WIFI_LAN",
        target_id,
        config,
        event_tx,
        decision_rx,
        cancel_rx,
    )
    .await
}

/// Runs a complete incoming Quick Share receiver session over any async byte stream
/// (TCP Wi-Fi LAN or Bluetooth Classic RFCOMM).
#[allow(clippy::too_many_arguments)]
pub async fn handle_incoming_session_on_stream<S: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    stream: S,
    peer_ip_or_addr: Option<String>,
    peer_port: Option<u16>,
    medium: &str,
    target_id: i64,
    config: IncomingSessionConfig,
    event_tx: mpsc::UnboundedSender<SessionEvent>,
    decision_rx: oneshot::Receiver<LocalDecision>,
    mut cancel_rx: oneshot::Receiver<()>,
) -> Result<TransferMetadata, TransportError> {
    let mut stream = SessionStream::Primary(stream);

    // 1. Read ConnectionRequestFrame
    let req_frame = timeout(HANDSHAKE_TIMEOUT, read_offline_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for CONNECTION_REQUEST".into()))??;

    let conn_req = req_frame
        .v1
        .and_then(|v1| v1.connection_request)
        .ok_or_else(|| TransportError::Protocol("missing connection_request".into()))?;

    let remote_eid = conn_req.endpoint_id.unwrap_or_else(|| "PEER".into());
    let mut remote_name = conn_req.endpoint_name.unwrap_or_else(|| "Nearby Device".into());
    let mut remote_type = DeviceType::Unknown;
    let mut remote_full_name = None;
    let mut remote_image_url = None;
    let mut for_self_share = false;
    let mut is_known = false;
    let mut matched_peer_cert: Option<&PublicCertificate> = None;

    if let Some(ep_info_bytes) = conn_req.endpoint_info.as_deref() {
        if let Some(adv) = SharingAdvertisement::from_bytes(ep_info_bytes) {
            remote_type = adv.device_type;
            if let Some(name) = adv.device_name {
                remote_name = name;
            }
            for cert in &config.public_certs {
                if let Ok(Some(dec)) =
                    cert.try_decrypt_advertisement(&adv.salt, &adv.encrypted_metadata_key)
                {
                    remote_name = dec.device_name;
                    remote_full_name = dec.full_name;
                    remote_image_url = dec.icon_url;
                    for_self_share = dec.for_self_share;
                    is_known = true;
                    matched_peer_cert = Some(cert);
                    break;
                }
            }
        }
    }

    // 2. UKEY2 Server Handshake
    let client_init_raw = timeout(HANDSHAKE_TIMEOUT, read_raw_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for UKEY2 CLIENT_INIT".into()))??;
    let (ukey_server, server_init_raw) = Ukey2Server::handle_client_init(&client_init_raw)?;
    write_raw_frame(&mut stream, &server_init_raw).await?;

    let client_finish_raw = timeout(HANDSHAKE_TIMEOUT, read_raw_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for UKEY2 CLIENT_FINISH".into()))??;
    let mut ctx = ukey_server.handle_client_finish(&client_finish_raw)?;

    // 3. Exchange ConnectionResponseFrame (client sends right after UKEY2 ClientFinish,
    //    server reads client's ConnectionResponse and replies with its own ConnectionResponse).
    let client_conn_resp = timeout(HANDSHAKE_TIMEOUT, read_offline_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for CONNECTION_RESPONSE".into()))??;
    let _ = client_conn_resp;

    let server_conn_resp = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_CONNECTION_RESPONSE),
            connection_response: Some(OfflineConnectionResponseFrame {
                status: Some(0),
                handshake_data: None,
                response: Some(OfflineConnectionResponseFrame::RESPONSE_ACCEPT),
                os_info: Some(OsInfo {
                    r#type: Some(local_os_type()),
                }),
                multiplex_socket_bitmask: None,
                nearby_status: None,
            }),
            ..Default::default()
        }),
    };
    write_offline_frame(&mut stream, &server_conn_resp).await?;

    // 4. Encrypted PairedKeyEncryptionFrame exchange
    let my_paired = build_paired_key_frame(
        &ctx.auth_string,
        true,
        config.local_visibility,
        &config.private_certs,
        matched_peer_cert,
        None,
    );
    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_ENCRYPTION),
            paired_key_encryption: Some(my_paired),
            ..Default::default()
        },
    )
    .await?;

    let remote_paired_frame = timeout(
        HANDSHAKE_TIMEOUT,
        read_sharing_frame(
            &mut stream,
            &mut ctx,
            &config.local_endpoint_id,
            "PAIRED_KEY_ENCRYPTION",
        ),
    )
    .await
    .map_err(|_| TransportError::Protocol("timeout waiting for PAIRED_KEY_ENCRYPTION".into()))??;
    let (pk_status, pk_self_share, pk_qr_verified) = match remote_paired_frame.paired_key_encryption {
        Some(ref pk) => verify_paired_key_frame(
            pk,
            &ctx.auth_string,
            true,
            &config.private_certs,
            &config.public_certs,
            config.active_qr.as_ref(),
        ),
        None => (PairedKeyResultFrame::STATUS_UNABLE, false, false),
    };
    if pk_self_share {
        for_self_share = true;
        is_known = true;
    }

    // 5. Exchange PairedKeyResultFrame
    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_RESULT),
            paired_key_result: Some(PairedKeyResultFrame {
                status: Some(pk_status),
                os_type: None,
            }),
            ..Default::default()
        },
    )
    .await?;

    let _remote_pk_result = timeout(
        HANDSHAKE_TIMEOUT,
        read_sharing_frame(
            &mut stream,
            &mut ctx,
            &config.local_endpoint_id,
            "PAIRED_KEY_RESULT",
        ),
    )
    .await
    .map_err(|_| TransportError::Protocol("timeout waiting for PAIRED_KEY_RESULT".into()))??;

    // 5b. If connected over Bluetooth RFCOMM and we have a LAN IP, proactively offer a fast
    //     Wi-Fi LAN Bandwidth Upgrade before payload transfer begins.
    if medium == "BLUETOOTH" && !stream.is_upgraded() {
        try_initiate_wifi_lan_bwu(&mut stream, &mut ctx, &remote_eid).await;
    }

    // 6. Read IntroductionFrame
    let intro_v1 = timeout(
        HANDSHAKE_TIMEOUT,
        read_sharing_frame(
            &mut stream,
            &mut ctx,
            &config.local_endpoint_id,
            "INTRODUCTION",
        ),
    )
    .await
    .map_err(|_| TransportError::Protocol("timeout waiting for INTRODUCTION".into()))??;
    let intro = intro_v1
        .introduction
        .ok_or_else(|| TransportError::Protocol("expected IntroductionFrame".into()))?;

    let mut attachments = Vec::new();
    let mut payload_map: HashMap<i64, usize> = HashMap::new();
    let mut total_bytes: u64 = 0;

    for fm in intro.file_metadata {
        let size = fm.size.unwrap_or(0).max(0) as u64;
        total_bytes = total_bytes.saturating_add(size);
        let pid = fm.payload_id.unwrap_or(0);
        let mime = fm.mime_type.unwrap_or_else(|| "application/octet-stream".into());
        let ftype = fm
            .r#type
            .map(FileType::from_i32)
            .unwrap_or_else(|| FileType::from_mime(&mime));
        let idx = attachments.len();
        attachments.push(Attachment::File {
            id: fm.id.unwrap_or(pid),
            file_name: fm.name.unwrap_or_else(|| "file".into()),
            mime_type: mime,
            file_type: ftype,
            size,
            file_path: None,
            parent_folder: fm.parent_folder,
        });
        payload_map.insert(pid, idx);
    }

    for tm in intro.text_metadata {
        let size = tm.size.unwrap_or(0).max(0) as u64;
        total_bytes = total_bytes.saturating_add(size);
        let pid = tm.payload_id.unwrap_or(0);
        let idx = attachments.len();
        attachments.push(Attachment::Text {
            id: tm.id.unwrap_or(pid),
            text_title: tm.text_title.unwrap_or_else(|| "Text".into()),
            text_body: String::new(),
            text_type: TextType::from_i32(tm.r#type.unwrap_or(1)),
            mime_type: "text/plain".into(),
            size,
        });
        payload_map.insert(pid, idx);
    }

    for wm in intro.wifi_credentials_metadata {
        let pid = wm.payload_id.unwrap_or(0);
        let idx = attachments.len();
        attachments.push(Attachment::WifiCredentials {
            id: wm.id.unwrap_or(pid),
            ssid: wm.ssid.unwrap_or_default(),
            password: None,
            security_type: WifiSecurityType::from_i32(wm.security_type.unwrap_or(0)),
            hidden_ssid: false,
        });
        payload_map.insert(pid, idx);
    }

    if attachments.is_empty() {
        let _ = write_sharing_frame(
            &mut stream,
            &mut ctx,
            SharingV1Frame {
                r#type: Some(SharingV1Frame::TYPE_RESPONSE),
                connection_response: Some(SharingConnectionResponseFrame {
                    status: Some(SharingConnectionResponseFrame::STATUS_UNSUPPORTED_ATTACHMENT_TYPE),
                }),
                ..Default::default()
            },
        )
        .await;
        return Err(TransportError::Protocol("no supported attachments".into()));
    }

    let target = ShareTarget {
        id: target_id,
        device_name: remote_name,
        full_name: remote_full_name,
        image_url: remote_image_url,
        device_id: None,
        device_type: remote_type,
        is_known,
        is_incoming: true,
        for_self_share,
        vendor_id: 0,
        receive_disabled: false,
        endpoint_id: remote_eid,
        ip_address: peer_ip_or_addr,
        port: peer_port,
        medium: medium.into(),
    };

    let verified_trusted =
        for_self_share || pk_qr_verified || pk_status == PairedKeyResultFrame::STATUS_SUCCESS;
    let auto_accept = (for_self_share && config.auto_accept_self_share) || pk_qr_verified;

    let effective_save_dir = if config.organize_by_device {
        config
            .save_dir
            .join(sanitize_device_folder_name(&target.device_name))
    } else {
        config.save_dir.clone()
    };
    let _ = tokio::fs::create_dir_all(&effective_save_dir).await;

    // Pre-flight disk space check before accepting files (prevents filling disk at 50%).
    if total_bytes > 0 {
        if let Some(avail) = crate::file_lock::available_disk_space(&effective_save_dir) {
            if avail < total_bytes.saturating_add(MIN_FREE_DISK_HEADROOM_BYTES) {
                let _ = write_sharing_frame(
                    &mut stream,
                    &mut ctx,
                    SharingV1Frame {
                        r#type: Some(SharingV1Frame::TYPE_RESPONSE),
                        connection_response: Some(SharingConnectionResponseFrame {
                            status: Some(SharingConnectionResponseFrame::STATUS_NOT_ENOUGH_SPACE),
                        }),
                        ..Default::default()
                    },
                )
                .await;
                let failed = TransferMetadata {
                    share_target_id: target_id,
                    status: TransferStatus::NotEnoughSpace,
                    progress: 0.0,
                    token: None,
                    is_original: true,
                    is_final_status: true,
                    is_self_share: for_self_share,
                    transferred_bytes: 0,
                    total_bytes,
                    transfer_speed: 0,
                    estimated_time_remaining: 0,
                    destination_directory: Some(effective_save_dir.to_string_lossy().to_string()),
                    binding_id: None,
                    error_message: Some(format!("DISK_FULL|{total_bytes}|{avail}")),
                    attachments,
                };
                let _ = event_tx.send(SessionEvent::TransferUpdate {
                    target,
                    metadata: failed.clone(),
                });
                return Ok(failed);
            }
        }
    }

    let mut metadata = TransferMetadata {
        share_target_id: target_id,
        status: if auto_accept {
            TransferStatus::InProgress
        } else {
            TransferStatus::AwaitingLocalConfirmation
        },
        progress: 0.0,
        // Android Quick Share never displays a PIN for verified own devices, contacts, or QR sessions.
        token: if verified_trusted {
            None
        } else {
            Some(ctx.pin_token.clone())
        },
        is_original: true,
        is_final_status: false,
        is_self_share: for_self_share,
        transferred_bytes: 0,
        total_bytes,
        transfer_speed: 0,
        estimated_time_remaining: 0,
        destination_directory: Some(effective_save_dir.to_string_lossy().to_string()),
        binding_id: None,
        error_message: None,
        attachments: attachments.clone(),
    };

    if auto_accept {
        let _ = event_tx.send(SessionEvent::TransferUpdate {
            target: target.clone(),
            metadata: metadata.clone(),
        });
    } else {
        let _ = event_tx.send(SessionEvent::IncomingRequest {
            target: target.clone(),
            metadata: metadata.clone(),
        });
    }

    // 7. Await local user decision (or auto-accept for self-share / QR),
    //    while continuing to ACK peer KEEP_ALIVE frames and handle remote cancel/disconnect.
    let decision = if auto_accept {
        LocalDecision::Accept
    } else {
        let mut decision_rx = decision_rx;
        let deadline = tokio::time::Instant::now() + ACCEPT_TIMEOUT;
        let mut timed_out = false;
        let mut chosen = None;
        while chosen.is_none() {
            let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
            if rem.is_zero() {
                timed_out = true;
                break;
            }
            tokio::select! {
                res = &mut decision_rx => {
                    chosen = Some(res.unwrap_or(LocalDecision::Reject));
                }
                frame_res = timeout(rem, read_encrypted_offline_frame(&mut stream, &mut ctx)) => {
                    match frame_res {
                        Err(_) => {
                            timed_out = true;
                            break;
                        }
                        Ok(Err(_)) => {
                            chosen = Some(LocalDecision::Cancel);
                        }
                        Ok(Ok(offline)) => {
                            if let Some(v1) = offline.v1 {
                                match v1.r#type {
                                    Some(OfflineV1Frame::TYPE_KEEP_ALIVE) => {
                                        if let Some(ack) =
                                            build_keep_alive_ack(v1.keep_alive.as_ref())
                                        {
                                            let _ = write_encrypted_offline_frame(
                                                &mut stream,
                                                &mut ctx,
                                                &ack,
                                            )
                                            .await;
                                        }
                                    }
                                    Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION) => {
                                        let _ = handle_bwu_frame(
                                            &mut stream,
                                            &mut ctx,
                                            &config.local_endpoint_id,
                                            v1.bandwidth_upgrade_negotiation.as_ref(),
                                        )
                                        .await;
                                    }
                                    Some(OfflineV1Frame::TYPE_DISCONNECTION) => {
                                        chosen = Some(LocalDecision::Cancel);
                                    }
                                    _ => {}
                                }
                            }
                        }
                    }
                }
            }
        }
        if timed_out {
            metadata.status = TransferStatus::TimedOut;
            metadata.is_final_status = true;
            let _ = write_sharing_frame(
                &mut stream,
                &mut ctx,
                SharingV1Frame {
                    r#type: Some(SharingV1Frame::TYPE_RESPONSE),
                    connection_response: Some(SharingConnectionResponseFrame {
                        status: Some(SharingConnectionResponseFrame::STATUS_TIMED_OUT),
                    }),
                    ..Default::default()
                },
            )
            .await;
            let _ = event_tx.send(SessionEvent::TransferUpdate {
                target: target.clone(),
                metadata: metadata.clone(),
            });
            return Ok(metadata);
        }
        chosen.unwrap_or(LocalDecision::Reject)
    };

    if decision != LocalDecision::Accept {
        let resp_status = if decision == LocalDecision::Reject {
            metadata.status = TransferStatus::Rejected;
            SharingConnectionResponseFrame::STATUS_REJECT
        } else {
            metadata.status = TransferStatus::Cancelled;
            SharingConnectionResponseFrame::STATUS_REJECT
        };
        metadata.is_final_status = true;
        let _ = write_sharing_frame(
            &mut stream,
            &mut ctx,
            SharingV1Frame {
                r#type: Some(SharingV1Frame::TYPE_RESPONSE),
                connection_response: Some(SharingConnectionResponseFrame {
                    status: Some(resp_status),
                }),
                ..Default::default()
            },
        )
        .await;
        let _ = event_tx.send(SessionEvent::TransferUpdate {
            target,
            metadata: metadata.clone(),
        });
        return Ok(metadata);
    }

    // 8. Send ACCEPT response
    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_RESPONSE),
            connection_response: Some(SharingConnectionResponseFrame {
                status: Some(SharingConnectionResponseFrame::STATUS_ACCEPT),
            }),
            ..Default::default()
        },
    )
    .await?;

    metadata.status = TransferStatus::InProgress;
    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target: target.clone(),
        metadata: metadata.clone(),
    });

    // 9. Receive all payloads
    let mut open_files: HashMap<i64, (File, PathBuf)> = HashMap::new();
    let mut byte_buffers: HashMap<i64, Vec<u8>> = HashMap::new();
    let mut completed_payloads: usize = 0;
    let expected_payloads = payload_map.len();
    let started_at = Instant::now();
    let mut transferred_bytes: u64 = 0;
    let mut last_emit = Instant::now();

    while completed_payloads < expected_payloads {
        let offline = tokio::select! {
            _ = &mut cancel_rx => {
                let _ = write_sharing_frame(
                    &mut stream,
                    &mut ctx,
                    SharingV1Frame {
                        r#type: Some(SharingV1Frame::TYPE_CANCEL),
                        ..Default::default()
                    },
                ).await;
                metadata.status = TransferStatus::Cancelled;
                metadata.is_final_status = true;
                let _ = event_tx.send(SessionEvent::TransferUpdate { target, metadata: metadata.clone() });
                return Ok(metadata);
            }
            frame = timeout(
                TRANSFER_STALL_TIMEOUT,
                read_encrypted_offline_frame(&mut stream, &mut ctx),
            ) => match frame {
                Ok(res) => res?,
                Err(_) => {
                    metadata.status = TransferStatus::TimedOut;
                    metadata.is_final_status = true;
                    metadata.error_message = Some("TRANSFER_STALLED".into());
                    let _ = event_tx.send(SessionEvent::TransferUpdate {
                        target,
                        metadata: metadata.clone(),
                    });
                    return Ok(metadata);
                }
            },
        };

        let Some(v1) = offline.v1 else { continue };
        match v1.r#type {
            Some(OfflineV1Frame::TYPE_KEEP_ALIVE) => {
                if let Some(ack) = build_keep_alive_ack(v1.keep_alive.as_ref()) {
                    write_encrypted_offline_frame(&mut stream, &mut ctx, &ack).await?;
                }
            }
            Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION) => {
                handle_bwu_frame(
                    &mut stream,
                    &mut ctx,
                    &config.local_endpoint_id,
                    v1.bandwidth_upgrade_negotiation.as_ref(),
                )
                .await?;
            }
            Some(OfflineV1Frame::TYPE_DISCONNECTION) => {
                metadata.status = TransferStatus::IncompletePayloads;
                metadata.is_final_status = true;
                let _ = event_tx.send(SessionEvent::TransferUpdate {
                    target,
                    metadata: metadata.clone(),
                });
                return Ok(metadata);
            }
            Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER) => {
                let Some(pt) = v1.payload_transfer else { continue };
                if pt.packet_type == Some(PayloadTransferFrame::PACKET_TYPE_CONTROL) {
                    if let Some(ctrl) = pt.control_message {
                        if ctrl.event == Some(ControlMessage::EVENT_PAYLOAD_CANCELED) {
                            metadata.status = TransferStatus::Cancelled;
                            metadata.is_final_status = true;
                            let _ = event_tx.send(SessionEvent::TransferUpdate {
                                target,
                                metadata: metadata.clone(),
                            });
                            return Ok(metadata);
                        }
                    }
                    continue;
                }
                let Some(header) = pt.payload_header else { continue };
                let Some(pid) = header.id else { continue };
                let Some(chunk) = pt.payload_chunk else { continue };
                let body = chunk.body.unwrap_or_default();
                let is_last = (chunk.flags.unwrap_or(0) & PayloadChunk::FLAG_LAST_CHUNK) != 0;

                // Check if this is a SharingFrame cancel
                if !payload_map.contains_key(&pid) {
                    if let Ok(sf) = SharingFrame::decode(body.as_slice()) {
                        if sf.v1.and_then(|s| s.r#type) == Some(SharingV1Frame::TYPE_CANCEL) {
                            metadata.status = TransferStatus::Cancelled;
                            metadata.is_final_status = true;
                            let _ = event_tx.send(SessionEvent::TransferUpdate {
                                target,
                                metadata: metadata.clone(),
                            });
                            return Ok(metadata);
                        }
                    }
                    continue;
                }

                let att_idx = payload_map[&pid];
                match &mut attachments[att_idx] {
                    Attachment::File {
                        file_name,
                        parent_folder,
                        file_path,
                        ..
                    } => {
                        if let Entry::Vacant(entry) = open_files.entry(pid) {
                            let rel = sanitize_relative_path(parent_folder.as_deref(), file_name);
                            let dest = unique_destination_path(&effective_save_dir, &rel).await?;
                            let file = File::create(&dest).await?;
                            *file_path = Some(dest.to_string_lossy().to_string());
                            entry.insert((file, dest));
                        }
                        if !body.is_empty() {
                            if let Some((file, _)) = open_files.get_mut(&pid) {
                                file.write_all(&body).await?;
                            }
                            transferred_bytes = transferred_bytes.saturating_add(body.len() as u64);
                        }
                        if is_last {
                            if let Some((mut file, _)) = open_files.remove(&pid) {
                                file.flush().await?;
                            }
                            completed_payloads += 1;
                        }
                    }
                    Attachment::Text { text_body, .. } => {
                        let buf = byte_buffers.entry(pid).or_default();
                        buf.extend_from_slice(&body);
                        transferred_bytes = transferred_bytes.saturating_add(body.len() as u64);
                        if is_last {
                            if let Some(full) = byte_buffers.remove(&pid) {
                                *text_body = String::from_utf8_lossy(&full).to_string();
                            }
                            completed_payloads += 1;
                        }
                    }
                    Attachment::WifiCredentials {
                        password,
                        hidden_ssid,
                        ..
                    } => {
                        let buf = byte_buffers.entry(pid).or_default();
                        buf.extend_from_slice(&body);
                        transferred_bytes = transferred_bytes.saturating_add(body.len() as u64);
                        if is_last {
                            if let Some(full) = byte_buffers.remove(&pid) {
                                if let Ok(wc) = WifiCredentialsPayload::decode(full.as_slice()) {
                                    *password = wc.password;
                                    *hidden_ssid = wc.hidden_ssid.unwrap_or(false);
                                }
                            }
                            completed_payloads += 1;
                        }
                    }
                }

                if is_last || last_emit.elapsed() >= Duration::from_millis(120) {
                    update_transfer_stats(&mut metadata, transferred_bytes, total_bytes, started_at);
                    metadata.attachments = attachments.clone();
                    let _ = event_tx.send(SessionEvent::TransferUpdate {
                        target: target.clone(),
                        metadata: metadata.clone(),
                    });
                    last_emit = Instant::now();
                }
            }
            _ => {}
        }
    }

    update_transfer_stats(&mut metadata, total_bytes.max(transferred_bytes), total_bytes, started_at);
    metadata.progress = 1.0;
    metadata.status = TransferStatus::Complete;
    metadata.is_final_status = true;
    metadata.attachments = attachments;

    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target,
        metadata: metadata.clone(),
    });

    let _ = write_encrypted_offline_frame(
        &mut stream,
        &mut ctx,
        &OfflineFrame {
            version: Some(OfflineFrame::VERSION_V1),
            v1: Some(OfflineV1Frame {
                r#type: Some(OfflineV1Frame::TYPE_DISCONNECTION),
                disconnection: Some(DisconnectionFrame {
                    request_safe_to_disconnect: Some(true),
                    ack_safe_to_disconnect: Some(true),
                }),
                ..Default::default()
            }),
        },
    )
    .await;

    // Wait briefly for the sender's DISCONNECTION / EOF so the OS closes TCP cleanly
    // (FIN instead of RST) and Android Quick Share releases the endpoint immediately.
    let _ = timeout(
        Duration::from_millis(800),
        read_encrypted_offline_frame(&mut stream, &mut ctx),
    )
    .await;
    let _ = stream.shutdown().await;

    Ok(metadata)
}

/// Runs a complete outgoing Quick Share sender session over TCP (Wi-Fi LAN)
/// or Bluetooth Classic RFCOMM (when `target.medium == "BLUETOOTH"`).
pub async fn run_outgoing_session(
    config: OutgoingSessionConfig,
    event_tx: mpsc::UnboundedSender<SessionEvent>,
    cancel_rx: oneshot::Receiver<()>,
) -> Result<TransferMetadata, TransportError> {
    let ip = config
        .target
        .ip_address
        .clone()
        .ok_or_else(|| TransportError::Protocol("target has no IP address".into()))?;
    let port = config
        .target
        .port
        .ok_or_else(|| TransportError::Protocol("target has no TCP port".into()))?;

    let stream = timeout(HANDSHAKE_TIMEOUT, TcpStream::connect((ip.as_str(), port)))
        .await
        .map_err(|_| TransportError::Protocol("TCP connect timed out".into()))??;
    let _ = stream.set_nodelay(true);
    run_outgoing_session_on_stream(stream, config, event_tx, cancel_rx).await
}

/// Runs a complete outgoing Quick Share sender session over any connected async stream
/// (TCP Wi-Fi LAN or Bluetooth Classic RFCOMM).
pub async fn run_outgoing_session_on_stream<S: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    stream: S,
    config: OutgoingSessionConfig,
    event_tx: mpsc::UnboundedSender<SessionEvent>,
    mut cancel_rx: oneshot::Receiver<()>,
) -> Result<TransferMetadata, TransportError> {
    let mut stream = SessionStream::Primary(stream);
    let total_bytes: u64 = config.attachments.iter().map(Attachment::size).sum();
    let mut metadata = TransferMetadata {
        share_target_id: config.target.id,
        status: TransferStatus::Connecting,
        progress: 0.0,
        token: None,
        is_original: true,
        is_final_status: false,
        is_self_share: config.target.for_self_share,
        transferred_bytes: 0,
        total_bytes,
        transfer_speed: 0,
        estimated_time_remaining: 0,
        destination_directory: None,
        binding_id: None,
        error_message: None,
        attachments: config.attachments.clone(),
    };
    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target: config.target.clone(),
        metadata: metadata.clone(),
    });

    // 1. Send OfflineConnectionRequestFrame
    let req_cert = config
        .private_certs
        .iter()
        .find(|c| c.visibility == config.local_visibility)
        .or_else(|| {
            config
                .private_certs
                .iter()
                .find(|c| c.visibility == Visibility::YourDevices)
        })
        .or_else(|| config.private_certs.first());
    let (salt, enc_key) = if let Some(cert) = req_cert {
        cert.encrypt_metadata_key().unwrap_or(([0u8; 2], [0u8; 14]))
    } else {
        let mut s = [0u8; 2];
        let mut k = [0u8; 14];
        OsRng.fill(&mut s);
        OsRng.fill(&mut k);
        (s, k)
    };
    let adv = SharingAdvertisement {
        version: 0,
        has_device_name: true,
        device_type: config.local_device_type,
        salt,
        encrypted_metadata_key: enc_key,
        device_name: Some(config.local_device_name.clone()),
        qr_code_data: None,
        vendor_id: 0,
    };

    let conn_req = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_CONNECTION_REQUEST),
            connection_request: Some(OfflineConnectionRequestFrame {
                endpoint_id: Some(config.local_endpoint_id.clone()),
                endpoint_name: Some(config.local_device_name.clone()),
                handshake_data: None,
                nonce: Some(OsRng.gen()),
                mediums: vec![MEDIUM_WIFI_LAN],
                endpoint_info: Some(adv.to_bytes()),
                keep_alive_interval_millis: Some(5000),
                keep_alive_timeout_millis: Some(30000),
            }),
            ..Default::default()
        }),
    };
    write_offline_frame(&mut stream, &conn_req).await?;

    // 2. UKEY2 Client Handshake
    let (ukey_client, client_init_raw) = Ukey2Client::start();
    write_raw_frame(&mut stream, &client_init_raw).await?;

    let server_init_raw = timeout(HANDSHAKE_TIMEOUT, read_raw_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for UKEY2 SERVER_INIT".into()))??;
    let (client_finish_raw, mut ctx) = ukey_client.handle_server_init(&server_init_raw)?;
    write_raw_frame(&mut stream, &client_finish_raw).await?;

    // 3. Exchange ConnectionResponseFrame
    let client_conn_resp = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_CONNECTION_RESPONSE),
            connection_response: Some(OfflineConnectionResponseFrame {
                status: Some(0),
                handshake_data: None,
                response: Some(OfflineConnectionResponseFrame::RESPONSE_ACCEPT),
                os_info: Some(OsInfo {
                    r#type: Some(local_os_type()),
                }),
                multiplex_socket_bitmask: None,
                nearby_status: None,
            }),
            ..Default::default()
        }),
    };
    write_offline_frame(&mut stream, &client_conn_resp).await?;

    let server_conn_resp = timeout(HANDSHAKE_TIMEOUT, read_offline_frame(&mut stream))
        .await
        .map_err(|_| TransportError::Protocol("timeout waiting for server CONNECTION_RESPONSE".into()))??;
    let accepted = server_conn_resp
        .v1
        .and_then(|v| v.connection_response)
        .is_some_and(|r| {
            r.response == Some(OfflineConnectionResponseFrame::RESPONSE_ACCEPT)
                || (r.response.is_none() && r.status == Some(0))
        });
    if !accepted {
        metadata.status = TransferStatus::Rejected;
        metadata.is_final_status = true;
        let _ = event_tx.send(SessionEvent::TransferUpdate {
            target: config.target,
            metadata: metadata.clone(),
        });
        return Ok(metadata);
    }

    metadata.token = Some(ctx.pin_token.clone());

    // 4. Encrypted PairedKeyEncryptionFrame exchange
    let my_paired = build_paired_key_frame(
        &ctx.auth_string,
        false,
        config.local_visibility,
        &config.private_certs,
        config.target_public_cert.as_ref(),
        config.active_qr.as_ref(),
    );
    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_ENCRYPTION),
            paired_key_encryption: Some(my_paired),
            ..Default::default()
        },
    )
    .await?;

    let remote_paired = timeout(
        HANDSHAKE_TIMEOUT,
        read_sharing_frame(
            &mut stream,
            &mut ctx,
            &config.local_endpoint_id,
            "remote PAIRED_KEY_ENCRYPTION",
        ),
    )
    .await
    .map_err(|_| TransportError::Protocol("timeout waiting for remote PAIRED_KEY_ENCRYPTION".into()))??;
    let (pk_status, pk_self_share, pk_qr_verified) = match remote_paired.paired_key_encryption {
        Some(ref pk) => verify_paired_key_frame(
            pk,
            &ctx.auth_string,
            false,
            &config.private_certs,
            &config.public_certs,
            config.active_qr.as_ref(),
        ),
        None => (PairedKeyResultFrame::STATUS_UNABLE, false, false),
    };
    if pk_self_share
        || pk_qr_verified
        || config.target.for_self_share
        || pk_status == PairedKeyResultFrame::STATUS_SUCCESS
    {
        metadata.token = None;
    }

    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_RESULT),
            paired_key_result: Some(PairedKeyResultFrame {
                status: Some(pk_status),
                os_type: None,
            }),
            ..Default::default()
        },
    )
    .await?;
    let _remote_pk_res = timeout(
        HANDSHAKE_TIMEOUT,
        read_sharing_frame(
            &mut stream,
            &mut ctx,
            &config.local_endpoint_id,
            "remote PAIRED_KEY_RESULT",
        ),
    )
    .await
    .map_err(|_| TransportError::Protocol("timeout waiting for remote PAIRED_KEY_RESULT".into()))??;

    // 5. Build and send IntroductionFrame
    let mut intro = IntroductionFrame {
        start_transfer: Some(true),
        use_case: Some(IntroductionFrame::USE_CASE_NEARBY_SHARE),
        ..Default::default()
    };
    let mut payload_ids: Vec<(i64, usize)> = Vec::new();
    for (idx, att) in config.attachments.iter().enumerate() {
        let pid: i64 = OsRng.gen_range(1..i64::MAX);
        payload_ids.push((pid, idx));
        match att {
            Attachment::File {
                id,
                file_name,
                mime_type,
                file_type,
                size,
                parent_folder,
                ..
            } => {
                intro.file_metadata.push(FileMetadata {
                    name: Some(file_name.clone()),
                    r#type: Some(*file_type as i32),
                    payload_id: Some(pid),
                    size: Some(*size as i64),
                    mime_type: Some(mime_type.clone()),
                    id: Some(*id),
                    parent_folder: parent_folder.clone(),
                });
            }
            Attachment::Text {
                id,
                text_title,
                text_type,
                size,
                ..
            } => {
                intro.text_metadata.push(TextMetadata {
                    text_title: Some(text_title.clone()),
                    r#type: Some(*text_type as i32),
                    payload_id: Some(pid),
                    size: Some(*size as i64),
                    id: Some(*id),
                });
            }
            Attachment::WifiCredentials {
                id,
                ssid,
                security_type,
                ..
            } => {
                intro.wifi_credentials_metadata.push(WifiCredentialsMetadata {
                    ssid: Some(ssid.clone()),
                    security_type: Some(*security_type as i32),
                    payload_id: Some(pid),
                    id: Some(*id),
                });
            }
        }
    }

    write_sharing_frame(
        &mut stream,
        &mut ctx,
        SharingV1Frame {
            r#type: Some(SharingV1Frame::TYPE_INTRODUCTION),
            introduction: Some(intro),
            ..Default::default()
        },
    )
    .await?;

    metadata.status = TransferStatus::AwaitingRemoteAcceptance;
    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target: config.target.clone(),
        metadata: metadata.clone(),
    });

    // 6. Wait for remote ACCEPT / REJECT (or local cancel)
    let resp_v1 = tokio::select! {
        _ = &mut cancel_rx => {
            let _ = write_sharing_frame(
                &mut stream,
                &mut ctx,
                SharingV1Frame {
                    r#type: Some(SharingV1Frame::TYPE_CANCEL),
                    ..Default::default()
                },
            ).await;
            metadata.status = TransferStatus::Cancelled;
            metadata.is_final_status = true;
            let _ = event_tx.send(SessionEvent::TransferUpdate { target: config.target, metadata: metadata.clone() });
            return Ok(metadata);
        }
        res = timeout(
            ACCEPT_TIMEOUT,
            read_sharing_frame(&mut stream, &mut ctx, &config.local_endpoint_id, "RESPONSE"),
        ) => {
            match res {
                Ok(r) => r?,
                Err(_) => {
                    metadata.status = TransferStatus::TimedOut;
                    metadata.is_final_status = true;
                    let _ = event_tx.send(SessionEvent::TransferUpdate { target: config.target, metadata: metadata.clone() });
                    return Ok(metadata);
                }
            }
        }
    };

    let resp_status = resp_v1
        .connection_response
        .and_then(|r| r.status)
        .unwrap_or(SharingConnectionResponseFrame::STATUS_REJECT);

    if resp_status != SharingConnectionResponseFrame::STATUS_ACCEPT {
        metadata.status = match resp_status {
            SharingConnectionResponseFrame::STATUS_NOT_ENOUGH_SPACE => TransferStatus::NotEnoughSpace,
            SharingConnectionResponseFrame::STATUS_UNSUPPORTED_ATTACHMENT_TYPE => {
                TransferStatus::UnsupportedAttachmentType
            }
            SharingConnectionResponseFrame::STATUS_TIMED_OUT => TransferStatus::TimedOut,
            _ => TransferStatus::Rejected,
        };
        metadata.is_final_status = true;
        let _ = event_tx.send(SessionEvent::TransferUpdate {
            target: config.target,
            metadata: metadata.clone(),
        });
        return Ok(metadata);
    }

    metadata.status = TransferStatus::InProgress;
    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target: config.target.clone(),
        metadata: metadata.clone(),
    });

    // 7. Stream every payload with a concurrent reader task so KEEP_ALIVE ACKs,
    //    BANDWIDTH_UPGRADE_NEGOTIATION rejections, CONTROL errors/cancels, and
    //    receiver-initiated DISCONNECTION frames are serviced continuously.
    enum PeerTransferSignal {
        Disconnected,
        Cancelled,
        PayloadError { payload_id: i64, offset: i64 },
        Error(String),
    }

    let (mut reader, writer_half) = tokio::io::split(stream);
    let (encoder, mut decoder) = ctx.into_split();
    let shared_writer: Arc<Mutex<(WriteHalf<SessionStream<S>>, D2dEncoder)>> =
        Arc::new(Mutex::new((writer_half, encoder)));
    let (peer_tx, mut peer_rx) = mpsc::unbounded_channel::<PeerTransferSignal>();

    let reader_writer = Arc::clone(&shared_writer);
    let reader_task = tokio::spawn(async move {
        let mut sharing_buffers: HashMap<i64, Vec<u8>> = HashMap::new();
        loop {
            match read_encrypted_offline_frame_dec(&mut reader, &mut decoder).await {
                Ok(offline) => {
                    let Some(v1) = offline.v1 else { continue };
                    match v1.r#type {
                        Some(OfflineV1Frame::TYPE_KEEP_ALIVE) => {
                            if let Some(ack) = build_keep_alive_ack(v1.keep_alive.as_ref()) {
                                let mut guard = reader_writer.lock().await;
                                let (ref mut w, ref mut enc) = *guard;
                                if let Err(e) =
                                    write_encrypted_offline_frame_enc(w, enc, &ack).await
                                {
                                    warn!("outgoing KEEP_ALIVE ACK write failed: {e}");
                                    let _ = peer_tx.send(PeerTransferSignal::Error(format!(
                                        "KEEP_ALIVE ACK write failed: {e}"
                                    )));
                                    return;
                                }
                            }
                        }
                        Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION) => {
                            debug!(
                                "outgoing reader received BWU event={:?}",
                                v1.bandwidth_upgrade_negotiation
                                    .as_ref()
                                    .and_then(|b| b.event_type)
                            );
                            if let Some(reply) = build_bwu_failure_reply(
                                v1.bandwidth_upgrade_negotiation.as_ref(),
                            ) {
                                let mut guard = reader_writer.lock().await;
                                let (ref mut w, ref mut enc) = *guard;
                                let _ = write_encrypted_offline_frame_enc(w, enc, &reply).await;
                            }
                        }
                        Some(OfflineV1Frame::TYPE_DISCONNECTION) => {
                            let req_safe = v1
                                .disconnection
                                .as_ref()
                                .and_then(|d| d.request_safe_to_disconnect)
                                .unwrap_or(false);
                            if req_safe {
                                let ack_frame = OfflineFrame {
                                    version: Some(OfflineFrame::VERSION_V1),
                                    v1: Some(OfflineV1Frame {
                                        r#type: Some(OfflineV1Frame::TYPE_DISCONNECTION),
                                        disconnection: Some(DisconnectionFrame {
                                            request_safe_to_disconnect: Some(false),
                                            ack_safe_to_disconnect: Some(true),
                                        }),
                                        ..Default::default()
                                    }),
                                };
                                let mut guard = reader_writer.lock().await;
                                let (ref mut w, ref mut enc) = *guard;
                                let _ =
                                    write_encrypted_offline_frame_enc(w, enc, &ack_frame).await;
                            }
                            let _ = peer_tx.send(PeerTransferSignal::Disconnected);
                            return;
                        }
                        Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER) => {
                            let Some(pt) = v1.payload_transfer else { continue };
                            match pt.packet_type {
                                Some(PayloadTransferFrame::PACKET_TYPE_CONTROL) => {
                                    let pid = pt
                                        .payload_header
                                        .as_ref()
                                        .and_then(|h| h.id)
                                        .unwrap_or(0);
                                    if let Some(ctrl) = pt.control_message {
                                        match ctrl.event {
                                            Some(ControlMessage::EVENT_PAYLOAD_CANCELED) => {
                                                let _ = peer_tx.send(PeerTransferSignal::Cancelled);
                                                return;
                                            }
                                            Some(ControlMessage::EVENT_PAYLOAD_ERROR) => {
                                                let _ = peer_tx.send(
                                                    PeerTransferSignal::PayloadError {
                                                        payload_id: pid,
                                                        offset: ctrl.offset.unwrap_or(0),
                                                    },
                                                );
                                                return;
                                            }
                                            _ => {}
                                        }
                                    }
                                }
                                Some(PayloadTransferFrame::PACKET_TYPE_DATA) => {
                                    let pid = pt
                                        .payload_header
                                        .as_ref()
                                        .and_then(|h| h.id)
                                        .unwrap_or(0);
                                    if let Some(chunk) = pt.payload_chunk {
                                        let body = chunk.body.unwrap_or_default();
                                        let is_last = (chunk.flags.unwrap_or(0)
                                            & PayloadChunk::FLAG_LAST_CHUNK)
                                            != 0;
                                        let buf = sharing_buffers.entry(pid).or_default();
                                        buf.extend_from_slice(&body);
                                        if is_last {
                                            let full =
                                                sharing_buffers.remove(&pid).unwrap_or_default();
                                            if let Ok(sf) = SharingFrame::decode(full.as_slice()) {
                                                if sf.v1.and_then(|s| s.r#type)
                                                    == Some(SharingV1Frame::TYPE_CANCEL)
                                                {
                                                    let _ =
                                                        peer_tx.send(PeerTransferSignal::Cancelled);
                                                    return;
                                                }
                                            }
                                        }
                                    }
                                }
                                _ => {}
                            }
                        }
                        _ => {}
                    }
                }
                Err(TransportError::Io(ref e))
                    if matches!(
                        e.kind(),
                        std::io::ErrorKind::UnexpectedEof
                            | std::io::ErrorKind::ConnectionReset
                            | std::io::ErrorKind::BrokenPipe
                    ) =>
                {
                    let _ = peer_tx.send(PeerTransferSignal::Disconnected);
                    return;
                }
                Err(e) => {
                    warn!("outgoing reader error: {e}");
                    let _ = peer_tx.send(PeerTransferSignal::Error(e.to_string()));
                    return;
                }
            }
        }
    });

    let started_at = Instant::now();
    let mut transferred_bytes: u64 = 0;
    let mut last_emit = Instant::now();

    macro_rules! handle_peer_mid_transfer {
        ($sig:expr, $offset:expr) => {
            match $sig {
                PeerTransferSignal::Cancelled => {
                    reader_task.abort();
                    metadata.status = TransferStatus::Cancelled;
                    metadata.is_final_status = true;
                    let _ = event_tx.send(SessionEvent::TransferUpdate {
                        target: config.target,
                        metadata: metadata.clone(),
                    });
                    return Ok(metadata);
                }
                PeerTransferSignal::PayloadError { payload_id, offset } => {
                    reader_task.abort();
                    return Err(TransportError::Protocol(format!(
                        "remote reported PAYLOAD_ERROR for payload {payload_id} at offset {offset}"
                    )));
                }
                PeerTransferSignal::Disconnected => {
                    reader_task.abort();
                    return Err(TransportError::Protocol(format!(
                        "peer disconnected during transfer at offset {}",
                        $offset
                    )));
                }
                PeerTransferSignal::Error(msg) => {
                    reader_task.abort();
                    return Err(TransportError::Protocol(format!(
                        "peer channel error at offset {}: {msg}",
                        $offset
                    )));
                }
            }
        };
    }

    for (pid, att_idx) in payload_ids {
        match &config.attachments[att_idx] {
            Attachment::File {
                file_name,
                size,
                file_path,
                parent_folder,
                ..
            } => {
                let path = file_path.as_deref().ok_or_else(|| {
                    reader_task.abort();
                    TransportError::Protocol("missing file_path for outgoing file".into())
                })?;
                let path_ref = Path::new(path);
                let mut file = match crate::file_lock::open_shared_read(path_ref) {
                    Ok(std_f) => File::from_std(std_f),
                    Err(e) => {
                        {
                            let mut guard = shared_writer.lock().await;
                            let (ref mut w, ref mut enc) = *guard;
                            let _ = send_cancel_control_enc(w, enc, pid).await;
                        }
                        reader_task.abort();
                        if crate::file_lock::is_lock_error(&e) {
                            let apps = crate::file_lock::find_locking_processes(path_ref);
                            return Err(TransportError::Protocol(
                                crate::file_lock::format_file_locked_error(path_ref, &apps),
                            ));
                        }
                        return Err(e.into());
                    }
                };
                let expected_size = *size as i64;
                let mut offset: i64 = 0;
                let mut chunk_index: i32 = 0;
                let mut buf = vec![0u8; CHUNK_SIZE];
                loop {
                    if cancel_rx.try_recv().is_ok() {
                        {
                            let mut guard = shared_writer.lock().await;
                            let (ref mut w, ref mut enc) = *guard;
                            let _ = send_cancel_control_enc(w, enc, pid).await;
                        }
                        reader_task.abort();
                        metadata.status = TransferStatus::Cancelled;
                        metadata.is_final_status = true;
                        let _ = event_tx.send(SessionEvent::TransferUpdate {
                            target: config.target,
                            metadata: metadata.clone(),
                        });
                        return Ok(metadata);
                    }
                    if let Ok(sig) = peer_rx.try_recv() {
                        handle_peer_mid_transfer!(sig, offset);
                    }

                    let remaining = (expected_size - offset).max(0) as usize;
                    let n = if remaining == 0 {
                        0
                    } else {
                        let to_read = remaining.min(buf.len());
                        match file.read(&mut buf[..to_read]).await {
                            Ok(n) => n,
                            Err(e) => {
                                {
                                    let mut guard = shared_writer.lock().await;
                                    let (ref mut w, ref mut enc) = *guard;
                                    let _ = send_cancel_control_enc(w, enc, pid).await;
                                }
                                reader_task.abort();
                                if crate::file_lock::is_lock_error(&e) {
                                    let apps = crate::file_lock::find_locking_processes(path_ref);
                                    return Err(TransportError::Protocol(
                                        crate::file_lock::format_file_locked_error(path_ref, &apps),
                                    ));
                                }
                                return Err(e.into());
                            }
                        }
                    };
                    if n == 0 && offset < expected_size {
                        {
                            let mut guard = shared_writer.lock().await;
                            let (ref mut w, ref mut enc) = *guard;
                            let _ = send_cancel_control_enc(w, enc, pid).await;
                        }
                        reader_task.abort();
                        let apps = crate::file_lock::find_locking_processes(path_ref);
                        return Err(TransportError::Protocol(
                            crate::file_lock::format_file_changed_error(path_ref, &apps),
                        ));
                    }
                    if n == 0 {
                        let end_frame = OfflineFrame {
                            version: Some(OfflineFrame::VERSION_V1),
                            v1: Some(OfflineV1Frame {
                                r#type: Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER),
                                payload_transfer: Some(PayloadTransferFrame {
                                    packet_type: Some(PayloadTransferFrame::PACKET_TYPE_DATA),
                                    payload_header: Some(PayloadHeader {
                                        id: Some(pid),
                                        r#type: Some(PayloadHeader::TYPE_FILE),
                                        total_size: Some(*size as i64),
                                        is_sensitive: Some(false),
                                        file_name: Some(file_name.clone()),
                                        parent_folder: parent_folder.clone(),
                                    }),
                                    payload_chunk: Some(PayloadChunk {
                                        flags: Some(PayloadChunk::FLAG_LAST_CHUNK),
                                        offset: Some(offset),
                                        body: None,
                                        index: Some(chunk_index),
                                    }),
                                    control_message: None,
                                }),
                                ..Default::default()
                            }),
                        };
                        let write_res = {
                            let mut guard = shared_writer.lock().await;
                            let (ref mut w, ref mut enc) = *guard;
                            write_encrypted_offline_frame_enc(w, enc, &end_frame).await
                        };
                        if let Err(e) = write_res {
                            if let Ok(Some(sig)) =
                                timeout(Duration::from_millis(150), peer_rx.recv()).await
                            {
                                handle_peer_mid_transfer!(sig, offset);
                            }
                            reader_task.abort();
                            return Err(e);
                        }
                        update_transfer_stats(
                            &mut metadata,
                            transferred_bytes,
                            total_bytes,
                            started_at,
                        );
                        let _ = event_tx.send(SessionEvent::TransferUpdate {
                            target: config.target.clone(),
                            metadata: metadata.clone(),
                        });
                        break;
                    }
                    let chunk_frame = OfflineFrame {
                        version: Some(OfflineFrame::VERSION_V1),
                        v1: Some(OfflineV1Frame {
                            r#type: Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER),
                            payload_transfer: Some(PayloadTransferFrame {
                                packet_type: Some(PayloadTransferFrame::PACKET_TYPE_DATA),
                                payload_header: Some(PayloadHeader {
                                    id: Some(pid),
                                    r#type: Some(PayloadHeader::TYPE_FILE),
                                    total_size: Some(*size as i64),
                                    is_sensitive: Some(false),
                                    file_name: Some(file_name.clone()),
                                    parent_folder: parent_folder.clone(),
                                }),
                                payload_chunk: Some(PayloadChunk {
                                    flags: Some(0),
                                    offset: Some(offset),
                                    body: Some(buf[..n].to_vec()),
                                    index: Some(chunk_index),
                                }),
                                control_message: None,
                            }),
                            ..Default::default()
                        }),
                    };
                    let write_res = {
                        let mut guard = shared_writer.lock().await;
                        let (ref mut w, ref mut enc) = *guard;
                        match timeout(
                            TRANSFER_STALL_TIMEOUT,
                            write_encrypted_offline_frame_enc(w, enc, &chunk_frame),
                        )
                        .await
                        {
                            Ok(res) => res,
                            Err(_) => Err(TransportError::Protocol("TRANSFER_STALLED".into())),
                        }
                    };
                    if let Err(e) = write_res {
                        if let Ok(Some(sig)) =
                            timeout(Duration::from_millis(150), peer_rx.recv()).await
                        {
                            handle_peer_mid_transfer!(sig, offset);
                        }
                        reader_task.abort();
                        return Err(e);
                    }
                    offset += n as i64;
                    chunk_index = chunk_index.saturating_add(1);
                    transferred_bytes = transferred_bytes.saturating_add(n as u64);

                    if last_emit.elapsed() >= Duration::from_millis(120) {
                        update_transfer_stats(
                            &mut metadata,
                            transferred_bytes,
                            total_bytes,
                            started_at,
                        );
                        let _ = event_tx.send(SessionEvent::TransferUpdate {
                            target: config.target.clone(),
                            metadata: metadata.clone(),
                        });
                        last_emit = Instant::now();
                    }
                }
            }
            Attachment::Text { text_body, .. } => {
                let bytes = text_body.as_bytes().to_vec();
                let write_res = {
                    let mut guard = shared_writer.lock().await;
                    let (ref mut w, ref mut enc) = *guard;
                    send_bytes_payload_enc(w, enc, pid, bytes.clone()).await
                };
                if let Err(e) = write_res {
                    if let Ok(Some(sig)) =
                        timeout(Duration::from_millis(150), peer_rx.recv()).await
                    {
                        handle_peer_mid_transfer!(sig, 0);
                    }
                    reader_task.abort();
                    return Err(e);
                }
                transferred_bytes = transferred_bytes.saturating_add(bytes.len() as u64);
            }
            Attachment::WifiCredentials {
                password,
                hidden_ssid,
                ..
            } => {
                let bytes = WifiCredentialsPayload {
                    password: password.clone(),
                    hidden_ssid: Some(*hidden_ssid),
                }
                .encode_to_vec();
                let write_res = {
                    let mut guard = shared_writer.lock().await;
                    let (ref mut w, ref mut enc) = *guard;
                    send_bytes_payload_enc(w, enc, pid, bytes.clone()).await
                };
                if let Err(e) = write_res {
                    if let Ok(Some(sig)) =
                        timeout(Duration::from_millis(150), peer_rx.recv()).await
                    {
                        handle_peer_mid_transfer!(sig, 0);
                    }
                    reader_task.abort();
                    return Err(e);
                }
                transferred_bytes = transferred_bytes.saturating_add(bytes.len() as u64);
            }
        }
    }

    // 8. DelayComplete (matches `google/nearby` `OutgoingShareSession::DelayComplete`):
    //    Keep the TCP channel alive until the receiver finishes saving all payloads and
    //    sends DISCONNECTION (or closes cleanly), preventing Winsock TCP RST on unread
    //    receiver frames and preventing premature channel teardown on Android.
    let wait_outcome = tokio::select! {
        _ = &mut cancel_rx => Some(PeerTransferSignal::Cancelled),
        res = timeout(OUTGOING_DISCONNECT_WAIT, peer_rx.recv()) => {
            match res {
                Ok(Some(sig)) => Some(sig),
                Ok(None) => Some(PeerTransferSignal::Disconnected),
                Err(_) => None,
            }
        }
    };

    match wait_outcome {
        Some(PeerTransferSignal::Cancelled) => {
            reader_task.abort();
            metadata.status = TransferStatus::Cancelled;
            metadata.is_final_status = true;
            let _ = event_tx.send(SessionEvent::TransferUpdate {
                target: config.target,
                metadata: metadata.clone(),
            });
            return Ok(metadata);
        }
        Some(PeerTransferSignal::PayloadError { payload_id, offset }) => {
            reader_task.abort();
            return Err(TransportError::Protocol(format!(
                "remote reported PAYLOAD_ERROR after EOF for payload {payload_id} at offset {offset}"
            )));
        }
        Some(PeerTransferSignal::Error(msg)) => {
            reader_task.abort();
            return Err(TransportError::Protocol(format!(
                "peer channel error while waiting for completion: {msg}"
            )));
        }
        Some(PeerTransferSignal::Disconnected) => {
            // Receiver confirmed completion by disconnecting cleanly.
        }
        None => {
            // Receiver stayed connected after receiving all bytes; initiate safe disconnection.
            {
                let mut guard = shared_writer.lock().await;
                let (ref mut w, ref mut enc) = *guard;
                let _ = write_encrypted_offline_frame_enc(
                    w,
                    enc,
                    &OfflineFrame {
                        version: Some(OfflineFrame::VERSION_V1),
                        v1: Some(OfflineV1Frame {
                            r#type: Some(OfflineV1Frame::TYPE_DISCONNECTION),
                            disconnection: Some(DisconnectionFrame {
                                request_safe_to_disconnect: Some(true),
                                ack_safe_to_disconnect: Some(false),
                            }),
                            ..Default::default()
                        }),
                    },
                )
                .await;
            }
            let _ = timeout(Duration::from_secs(1), peer_rx.recv()).await;
        }
    }

    {
        let mut guard = shared_writer.lock().await;
        let _ = guard.0.shutdown().await;
    }
    reader_task.abort();

    update_transfer_stats(&mut metadata, total_bytes.max(transferred_bytes), total_bytes, started_at);
    metadata.progress = 1.0;
    metadata.status = TransferStatus::Complete;
    metadata.is_final_status = true;
    let _ = event_tx.send(SessionEvent::TransferUpdate {
        target: config.target,
        metadata: metadata.clone(),
    });

    Ok(metadata)
}

async fn send_bytes_payload<S: AsyncWrite + Unpin>(
    stream: &mut S,
    ctx: &mut D2dConnectionContext,
    pid: i64,
    bytes: Vec<u8>,
) -> Result<(), TransportError> {
    let (data_frame, end_frame) = build_bytes_payload_frames(pid, bytes);
    write_encrypted_offline_frame(stream, ctx, &data_frame).await?;
    write_encrypted_offline_frame(stream, ctx, &end_frame).await
}

async fn send_bytes_payload_enc<W: tokio::io::AsyncWrite + Unpin>(
    writer: &mut W,
    encoder: &mut D2dEncoder,
    pid: i64,
    bytes: Vec<u8>,
) -> Result<(), TransportError> {
    let (data_frame, end_frame) = build_bytes_payload_frames(pid, bytes);
    write_encrypted_offline_frame_enc(writer, encoder, &data_frame).await?;
    write_encrypted_offline_frame_enc(writer, encoder, &end_frame).await
}

fn build_bytes_payload_frames(pid: i64, bytes: Vec<u8>) -> (OfflineFrame, OfflineFrame) {
    let total_len = bytes.len() as i64;
    let header = PayloadHeader {
        id: Some(pid),
        r#type: Some(PayloadHeader::TYPE_BYTES),
        total_size: Some(total_len),
        is_sensitive: Some(false),
        file_name: None,
        parent_folder: None,
    };
    // Android Quick Share expects 2 PayloadTransferFrames for BYTES:
    // 1) DATA chunk with flags=0 and full body (index=0)
    // 2) DATA chunk with flags=FLAG_LAST_CHUNK, offset=total_len, omitted body (index=1)
    let data_frame = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER),
            payload_transfer: Some(PayloadTransferFrame {
                packet_type: Some(PayloadTransferFrame::PACKET_TYPE_DATA),
                payload_header: Some(header.clone()),
                payload_chunk: Some(PayloadChunk {
                    flags: Some(0),
                    offset: Some(0),
                    body: Some(bytes),
                    index: Some(0),
                }),
                control_message: None,
            }),
            ..Default::default()
        }),
    };
    let end_frame = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER),
            payload_transfer: Some(PayloadTransferFrame {
                packet_type: Some(PayloadTransferFrame::PACKET_TYPE_DATA),
                payload_header: Some(header),
                payload_chunk: Some(PayloadChunk {
                    flags: Some(PayloadChunk::FLAG_LAST_CHUNK),
                    offset: Some(total_len),
                    body: None,
                    index: Some(1),
                }),
                control_message: None,
            }),
            ..Default::default()
        }),
    };
    (data_frame, end_frame)
}

async fn send_cancel_control_enc<W: tokio::io::AsyncWrite + Unpin>(
    writer: &mut W,
    encoder: &mut D2dEncoder,
    pid: i64,
) -> Result<(), TransportError> {
    let frame = OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER),
            payload_transfer: Some(PayloadTransferFrame {
                packet_type: Some(PayloadTransferFrame::PACKET_TYPE_CONTROL),
                payload_header: Some(PayloadHeader {
                    id: Some(pid),
                    r#type: Some(PayloadHeader::TYPE_FILE),
                    ..Default::default()
                }),
                payload_chunk: None,
                control_message: Some(ControlMessage {
                    event: Some(ControlMessage::EVENT_PAYLOAD_CANCELED),
                    offset: Some(0),
                }),
            }),
            ..Default::default()
        }),
    };
    write_encrypted_offline_frame_enc(writer, encoder, &frame).await
}

fn update_transfer_stats(
    meta: &mut TransferMetadata,
    transferred: u64,
    total: u64,
    started_at: Instant,
) {
    meta.transferred_bytes = transferred;
    meta.total_bytes = total;
    meta.progress = if total == 0 {
        1.0
    } else {
        (transferred as f32 / total as f32).clamp(0.0, 1.0)
    };
    let elapsed = started_at.elapsed().as_secs_f64().max(0.001);
    let speed = (transferred as f64 / elapsed) as u64;
    meta.transfer_speed = speed;
    meta.estimated_time_remaining = if speed > 0 && total > transferred {
        (total - transferred) / speed
    } else {
        0
    };
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[test]
    fn sanitize_blocks_path_traversal() {
        let p = sanitize_relative_path(Some("../../etc"), "../evil:name?.txt");
        assert_eq!(p, PathBuf::from("etc").join("evil_name_.txt"));

        // Windows reserved names & trailing dots/spaces
        let reserved = sanitize_relative_path(None, "CON.txt");
        assert_eq!(reserved, PathBuf::from("_CON.txt"));
        let trailing = sanitize_relative_path(None, "photo:2026*.jpg.. ");
        assert_eq!(trailing, PathBuf::from("photo_2026_.jpg"));

        // Very long filename preserves extension and stays within safe MAX_PATH segment limit
        let long_name = format!("{}.xlsx", "a".repeat(260));
        let cleaned = sanitize_relative_path(None, &long_name);
        let cleaned_str = cleaned.to_string_lossy();
        assert!(cleaned_str.len() <= 180);
        assert!(cleaned_str.ends_with(".xlsx"));
    }

    #[tokio::test]
    async fn full_loopback_file_text_and_wifi_transfer() {
        let tmp_src = tempfile::tempdir().unwrap();
        let tmp_dst = tempfile::tempdir().unwrap();

        let src_file = tmp_src.path().join("hello.bin");
        let payload_bytes: Vec<u8> = (0..400_000).map(|i| (i % 251) as u8).collect();
        fs::write(&src_file, &payload_bytes).await.unwrap();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();

        let (rx_ev_tx, mut rx_ev_rx) = mpsc::unbounded_channel();
        let (tx_ev_tx, _tx_ev_rx) = mpsc::unbounded_channel();
        let (decision_tx, decision_rx) = oneshot::channel();
        let (_rx_cancel_tx, rx_cancel_rx) = oneshot::channel();
        let (_tx_cancel_tx, tx_cancel_rx) = oneshot::channel();

        let save_dir = tmp_dst.path().to_path_buf();
        let server_task = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            handle_incoming_session(
                stream,
                1001,
                IncomingSessionConfig {
                    local_endpoint_id: "RECV".into(),
                    local_device_name: "Receiver PC".into(),
                    local_visibility: Visibility::Everyone,
                    save_dir,
                    organize_by_device: false,
                    auto_accept_self_share: false,
                    private_certs: vec![],
                    public_certs: vec![],
                    active_qr: None,
                },
                rx_ev_tx,
                decision_rx,
                rx_cancel_rx,
            )
            .await
            .unwrap()
        });

        // Auto-accept when IncomingRequest arrives
        let decider = tokio::spawn(async move {
            while let Some(ev) = rx_ev_rx.recv().await {
                if let SessionEvent::IncomingRequest { metadata, .. } = ev {
                    assert!(metadata.token.as_ref().is_some_and(|t| t.len() == 4));
                    let _ = decision_tx.send(LocalDecision::Accept);
                    break;
                }
            }
        });

        let target = ShareTarget {
            id: 2002,
            device_name: "Receiver PC".into(),
            full_name: None,
            image_url: None,
            device_id: None,
            device_type: DeviceType::Laptop,
            is_known: false,
            is_incoming: false,
            for_self_share: false,
            vendor_id: 0,
            receive_disabled: false,
            endpoint_id: "RECV".into(),
            ip_address: Some("127.0.0.1".into()),
            port: Some(port),
            medium: "WIFI_LAN".into(),
        };

        let attachments = vec![
            Attachment::File {
                id: 1,
                file_name: "hello.bin".into(),
                mime_type: "application/octet-stream".into(),
                file_type: FileType::Unknown,
                size: payload_bytes.len() as u64,
                file_path: Some(src_file.to_string_lossy().to_string()),
                parent_folder: Some("sub/dir".into()),
            },
            Attachment::Text {
                id: 2,
                text_title: "Link".into(),
                text_body: "https://example.com/quickshare".into(),
                text_type: TextType::Url,
                mime_type: "text/plain".into(),
                size: 30,
            },
            Attachment::WifiCredentials {
                id: 3,
                ssid: "Office5G".into(),
                password: Some("hunter2".into()),
                security_type: WifiSecurityType::Psk,
                hidden_ssid: true,
            },
        ];

        let tx_meta = run_outgoing_session(
            OutgoingSessionConfig {
                local_endpoint_id: "SEND".into(),
                local_device_name: "Sender PC".into(),
                local_device_type: DeviceType::Laptop,
                local_visibility: Visibility::Everyone,
                target,
                target_public_cert: None,
                attachments,
                private_certs: vec![],
                public_certs: vec![],
                active_qr: None,
            },
            tx_ev_tx,
            tx_cancel_rx,
        )
        .await
        .unwrap();

        let rx_meta = server_task.await.unwrap();
        decider.await.unwrap();

        assert_eq!(tx_meta.status, TransferStatus::Complete);
        assert_eq!(rx_meta.status, TransferStatus::Complete);
        assert_eq!(tx_meta.token, rx_meta.token);

        let saved_file = tmp_dst.path().join("sub").join("dir").join("hello.bin");
        let received_bytes = fs::read(&saved_file).await.unwrap();
        assert_eq!(received_bytes, payload_bytes);

        match &rx_meta.attachments[1] {
            Attachment::Text { text_body, .. } => {
                assert_eq!(text_body, "https://example.com/quickshare");
            }
            other => panic!("unexpected attachment: {other:?}"),
        }
        match &rx_meta.attachments[2] {
            Attachment::WifiCredentials {
                ssid,
                password,
                hidden_ssid,
                ..
            } => {
                assert_eq!(ssid, "Office5G");
                assert_eq!(password.as_deref(), Some("hunter2"));
                assert!(*hidden_ssid);
            }
            other => panic!("unexpected attachment: {other:?}"),
        }
    }

    #[tokio::test]
    async fn outgoing_handles_multichunk_keepalive_bwu_and_delay_complete() {
        use crate::proto::offline::UpgradePathInfo;

        let tmp_src = tempfile::tempdir().unwrap();
        let src_file = tmp_src.path().join("big.ipa");
        // >5 chunks at 64 KiB
        let payload_bytes: Vec<u8> = (0..350_000).map(|i| ((i * 31) % 251) as u8).collect();
        fs::write(&src_file, &payload_bytes).await.unwrap();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();

        // Mock Android receiver that injects BWU UPGRADE_PATH_AVAILABLE + KEEP_ALIVE mid-transfer
        // and verifies chunk indices, bytes, BWU UPGRADE_FAILURE reply, KEEP_ALIVE ACK, and DelayComplete.
        let receiver_task = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let _req = read_offline_frame(&mut stream).await.unwrap();

            let ci = read_raw_frame(&mut stream).await.unwrap();
            let (srv, si) = Ukey2Server::handle_client_init(&ci).unwrap();
            write_raw_frame(&mut stream, &si).await.unwrap();
            let cf = read_raw_frame(&mut stream).await.unwrap();
            let mut ctx = srv.handle_client_finish(&cf).unwrap();

            let _client_resp = read_offline_frame(&mut stream).await.unwrap();
            write_offline_frame(
                &mut stream,
                &OfflineFrame {
                    version: Some(OfflineFrame::VERSION_V1),
                    v1: Some(OfflineV1Frame {
                        r#type: Some(OfflineV1Frame::TYPE_CONNECTION_RESPONSE),
                        connection_response: Some(OfflineConnectionResponseFrame {
                            status: Some(0),
                            response: Some(OfflineConnectionResponseFrame::RESPONSE_ACCEPT),
                            ..Default::default()
                        }),
                        ..Default::default()
                    }),
                },
            )
            .await
            .unwrap();

            // PairedKeyEncryption + PairedKeyResult + Introduction
            let mut stream = SessionStream::Primary(stream);
            let _pk = read_sharing_frame(&mut stream, &mut ctx, "MOCK", "pk")
                .await
                .unwrap();
            write_sharing_frame(
                &mut stream,
                &mut ctx,
                SharingV1Frame {
                    r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_ENCRYPTION),
                    paired_key_encryption: Some(PairedKeyEncryptionFrame {
                        signed_data: Some(vec![1u8; 72]),
                        secret_id_hash: Some(vec![2u8; 6]),
                        ..Default::default()
                    }),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
            let _pkr = read_sharing_frame(&mut stream, &mut ctx, "MOCK", "pkr")
                .await
                .unwrap();
            write_sharing_frame(
                &mut stream,
                &mut ctx,
                SharingV1Frame {
                    r#type: Some(SharingV1Frame::TYPE_PAIRED_KEY_RESULT),
                    paired_key_result: Some(PairedKeyResultFrame {
                        status: Some(PairedKeyResultFrame::STATUS_UNABLE),
                        os_type: None,
                    }),
                    ..Default::default()
                },
            )
            .await
            .unwrap();

            let intro = read_sharing_frame(&mut stream, &mut ctx, "MOCK", "intro")
                .await
                .unwrap();
            let intro_frame = intro.introduction.unwrap();
            assert_eq!(intro_frame.start_transfer, Some(true));
            assert_eq!(
                intro_frame.use_case,
                Some(IntroductionFrame::USE_CASE_NEARBY_SHARE)
            );
            let expected_pid = intro_frame.file_metadata[0].payload_id.unwrap();

            // Send ACCEPT, then immediately send BWU UPGRADE_PATH_AVAILABLE and KEEP_ALIVE
            write_sharing_frame(
                &mut stream,
                &mut ctx,
                SharingV1Frame {
                    r#type: Some(SharingV1Frame::TYPE_RESPONSE),
                    connection_response: Some(SharingConnectionResponseFrame {
                        status: Some(SharingConnectionResponseFrame::STATUS_ACCEPT),
                    }),
                    ..Default::default()
                },
            )
            .await
            .unwrap();

            write_encrypted_offline_frame(
                &mut stream,
                &mut ctx,
                &OfflineFrame {
                    version: Some(OfflineFrame::VERSION_V1),
                    v1: Some(OfflineV1Frame {
                        r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
                        bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                            event_type: Some(
                                BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_PATH_AVAILABLE,
                            ),
                            upgrade_path_info: Some(UpgradePathInfo {
                                medium: Some(8),
                                ..Default::default()
                            }),
                            client_introduction: None,
                        }),
                        ..Default::default()
                    }),
                },
            )
            .await
            .unwrap();

            write_encrypted_offline_frame(
                &mut stream,
                &mut ctx,
                &OfflineFrame {
                    version: Some(OfflineFrame::VERSION_V1),
                    v1: Some(OfflineV1Frame {
                        r#type: Some(OfflineV1Frame::TYPE_KEEP_ALIVE),
                        keep_alive: Some(KeepAliveFrame {
                            ack: Some(false),
                            seq_num: Some(42),
                        }),
                        ..Default::default()
                    }),
                },
            )
            .await
            .unwrap();

            let mut received = Vec::new();
            let mut got_bwu_failure = false;
            let mut got_keep_alive_ack = false;
            let mut expected_chunk_idx = 0i32;
            let mut got_eof = false;

            while !(got_eof && got_bwu_failure && got_keep_alive_ack) {
                let frame = read_encrypted_offline_frame(&mut stream, &mut ctx)
                    .await
                    .unwrap();
                let v1 = frame.v1.unwrap();
                match v1.r#type {
                    Some(OfflineV1Frame::TYPE_KEEP_ALIVE) => {
                        let ka = v1.keep_alive.unwrap();
                        assert_eq!(ka.ack, Some(true));
                        assert_eq!(ka.seq_num, Some(42));
                        got_keep_alive_ack = true;
                    }
                    Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION) => {
                        let bwu = v1.bandwidth_upgrade_negotiation.unwrap();
                        assert_eq!(
                            bwu.event_type,
                            Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_FAILURE)
                        );
                        got_bwu_failure = true;
                    }
                    Some(OfflineV1Frame::TYPE_PAYLOAD_TRANSFER) => {
                        let pt = v1.payload_transfer.unwrap();
                        assert_eq!(pt.payload_header.as_ref().unwrap().id, Some(expected_pid));
                        let chunk = pt.payload_chunk.unwrap();
                        assert_eq!(chunk.index, Some(expected_chunk_idx));
                        expected_chunk_idx += 1;
                        if let Some(body) = chunk.body {
                            received.extend_from_slice(&body);
                        }
                        if (chunk.flags.unwrap_or(0) & PayloadChunk::FLAG_LAST_CHUNK) != 0 {
                            got_eof = true;
                        }
                    }
                    other => panic!("unexpected frame from sender: {other:?}"),
                }
            }

            // Simulate Android saving file before disconnecting (DelayComplete)
            tokio::time::sleep(Duration::from_millis(120)).await;
            write_encrypted_offline_frame(
                &mut stream,
                &mut ctx,
                &OfflineFrame {
                    version: Some(OfflineFrame::VERSION_V1),
                    v1: Some(OfflineV1Frame {
                        r#type: Some(OfflineV1Frame::TYPE_DISCONNECTION),
                        disconnection: Some(DisconnectionFrame {
                            request_safe_to_disconnect: Some(true),
                            ack_safe_to_disconnect: Some(false),
                        }),
                        ..Default::default()
                    }),
                },
            )
            .await
            .unwrap();

            received
        });

        let (tx_ev_tx, _tx_ev_rx) = mpsc::unbounded_channel();
        let (_tx_cancel_tx, tx_cancel_rx) = oneshot::channel();
        let target = ShareTarget {
            id: 3003,
            device_name: "Mock Android".into(),
            full_name: None,
            image_url: None,
            device_id: None,
            device_type: DeviceType::Phone,
            is_known: false,
            is_incoming: false,
            for_self_share: false,
            vendor_id: 0,
            receive_disabled: false,
            endpoint_id: "ANDR".into(),
            ip_address: Some("127.0.0.1".into()),
            port: Some(port),
            medium: "WIFI_LAN".into(),
        };

        let tx_meta = run_outgoing_session(
            OutgoingSessionConfig {
                local_endpoint_id: "SEND".into(),
                local_device_name: "Sender PC".into(),
                local_device_type: DeviceType::Laptop,
                local_visibility: Visibility::Everyone,
                target,
                target_public_cert: None,
                attachments: vec![Attachment::File {
                    id: 1,
                    file_name: "big.ipa".into(),
                    mime_type: "application/octet-stream".into(),
                    file_type: FileType::Unknown,
                    size: payload_bytes.len() as u64,
                    file_path: Some(src_file.to_string_lossy().to_string()),
                    parent_folder: None,
                }],
                private_certs: vec![],
                public_certs: vec![],
                active_qr: None,
            },
            tx_ev_tx,
            tx_cancel_rx,
        )
        .await
        .unwrap();

        let received = receiver_task.await.unwrap();
        assert_eq!(tx_meta.status, TransferStatus::Complete);
        assert_eq!(received, payload_bytes);
    }
}
