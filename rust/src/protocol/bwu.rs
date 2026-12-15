use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::time::Duration;

use tokio::net::{TcpListener, TcpStream};
use tokio::time::{sleep, timeout};
use tracing::{debug, info};

use crate::proto::offline::{
    BandwidthUpgradeNegotiationFrame, ClientIntroduction, OfflineFrame, OfflineV1Frame,
    UpgradePathInfo, WifiLanSocket,
};
use crate::protocol::transport::{read_offline_frame, write_offline_frame};

const BWU_LAN_TIMEOUT: Duration = Duration::from_secs(5);
const BWU_HOTSPOT_CONNECT_TIMEOUT: Duration = Duration::from_secs(12);

/// RAII guard that cleans up temporary Wi-Fi Hotspot / Wi-Fi Direct profiles created during
/// a BWU upgrade once the upgraded transfer session finishes or is cancelled.
pub struct BwuWifiGuard {
    ssid: String,
}

impl BwuWifiGuard {
    pub fn new(ssid: String) -> Self {
        Self { ssid }
    }
}

impl Drop for BwuWifiGuard {
    fn drop(&mut self) {
        let ssid = self.ssid.clone();
        if ssid.is_empty() {
            return;
        }
        std::thread::spawn(move || {
            cleanup_temporary_wifi(&ssid);
        });
    }
}

/// Parsed upgrade target advertised by a peer via `EVENT_UPGRADE_PATH_AVAILABLE`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BwuTarget {
    WifiLan {
        ip: IpAddr,
        port: u16,
    },
    WifiHotspot {
        ssid: String,
        password: String,
        gateway: String,
        port: u16,
    },
    WebRtc {
        peer_id: String,
        location: Option<String>,
    },
}

/// Extracts a supported `BwuTarget` (`WIFI_LAN`, `WIFI_HOTSPOT`, `WIFI_DIRECT`, or `WEB_RTC`)
/// from an incoming `UpgradePathInfo`.
pub fn parse_upgrade_path_info(info: &UpgradePathInfo) -> Option<BwuTarget> {
    match info.medium {
        Some(UpgradePathInfo::MEDIUM_WIFI_LAN) => {
            let sock = info.wifi_lan_socket.as_ref()?;
            let ip_bytes = sock.ip_address.as_deref()?;
            let port = sock.wifi_port.filter(|&p| p > 0 && p <= 65535)? as u16;
            let ip = match ip_bytes.len() {
                4 => IpAddr::V4(Ipv4Addr::new(
                    ip_bytes[0],
                    ip_bytes[1],
                    ip_bytes[2],
                    ip_bytes[3],
                )),
                16 => {
                    let mut octets = [0u8; 16];
                    octets.copy_from_slice(ip_bytes);
                    IpAddr::V6(Ipv6Addr::from(octets))
                }
                _ => return None,
            };
            Some(BwuTarget::WifiLan { ip, port })
        }
        Some(UpgradePathInfo::MEDIUM_WIFI_HOTSPOT) => {
            let creds = info.wifi_hotspot_credentials.as_ref()?;
            let ssid = creds.ssid.as_deref()?.trim().to_string();
            let password = creds.password.clone().unwrap_or_default();
            let port = creds.port.filter(|&p| p > 0 && p <= 65535)? as u16;
            if ssid.is_empty() {
                return None;
            }
            let gateway = creds
                .gateway
                .as_deref()
                .map(str::trim)
                .filter(|g| !g.is_empty())
                .unwrap_or("192.168.43.1")
                .to_string();
            Some(BwuTarget::WifiHotspot {
                ssid,
                password,
                gateway,
                port,
            })
        }
        Some(UpgradePathInfo::MEDIUM_WIFI_DIRECT) => {
            let creds = info.wifi_direct_credentials.as_ref()?;
            let ssid = creds.ssid.as_deref()?.trim().to_string();
            let password = creds.password.clone().unwrap_or_default();
            let port = creds.port.filter(|&p| p > 0 && p <= 65535)? as u16;
            if ssid.is_empty() {
                return None;
            }
            let gateway = creds
                .gateway
                .as_deref()
                .map(str::trim)
                .filter(|g| !g.is_empty())
                .unwrap_or("192.168.49.1")
                .to_string();
            Some(BwuTarget::WifiHotspot {
                ssid,
                password,
                gateway,
                port,
            })
        }
        Some(UpgradePathInfo::MEDIUM_WEB_RTC) => {
            let creds = info.web_rtc_credentials.as_ref()?;
            let peer_id = creds.peer_id.as_deref()?.trim().to_string();
            if peer_id.is_empty() {
                return None;
            }
            let location = creds
                .location_hint
                .as_ref()
                .and_then(|l| l.location.clone())
                .filter(|s| !s.trim().is_empty());
            Some(BwuTarget::WebRtc { peer_id, location })
        }
        _ => None,
    }
}

pub fn build_upgrade_path_available_wifi_lan(ip: IpAddr, port: u16) -> OfflineFrame {
    let ip_bytes = match ip {
        IpAddr::V4(v4) => v4.octets().to_vec(),
        IpAddr::V6(v6) => v6.octets().to_vec(),
    };
    OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
            bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                event_type: Some(BandwidthUpgradeNegotiationFrame::EVENT_UPGRADE_PATH_AVAILABLE),
                upgrade_path_info: Some(UpgradePathInfo {
                    medium: Some(UpgradePathInfo::MEDIUM_WIFI_LAN),
                    wifi_lan_socket: Some(WifiLanSocket {
                        ip_address: Some(ip_bytes),
                        wifi_port: Some(port as i32),
                    }),
                    supports_disabling_encryption: Some(false),
                    supports_client_introduction_ack: Some(true),
                    ..Default::default()
                }),
                client_introduction: None,
            }),
            ..Default::default()
        }),
    }
}

pub fn build_client_introduction_frame(local_endpoint_id: &str) -> OfflineFrame {
    OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
            bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                event_type: Some(BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION),
                upgrade_path_info: None,
                client_introduction: Some(ClientIntroduction {
                    endpoint_id: Some(local_endpoint_id.to_string()),
                    supports_disabling_encryption: Some(false),
                }),
            }),
            ..Default::default()
        }),
    }
}

pub fn build_client_introduction_ack_frame() -> OfflineFrame {
    OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
            bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                event_type: Some(BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION_ACK),
                upgrade_path_info: None,
                client_introduction: None,
            }),
            ..Default::default()
        }),
    }
}

pub fn build_last_write_frame() -> OfflineFrame {
    OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
            bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                event_type: Some(
                    BandwidthUpgradeNegotiationFrame::EVENT_LAST_WRITE_TO_PRIOR_CHANNEL,
                ),
                upgrade_path_info: None,
                client_introduction: None,
            }),
            ..Default::default()
        }),
    }
}

pub fn build_safe_to_close_frame() -> OfflineFrame {
    OfflineFrame {
        version: Some(OfflineFrame::VERSION_V1),
        v1: Some(OfflineV1Frame {
            r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
            bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                event_type: Some(
                    BandwidthUpgradeNegotiationFrame::EVENT_SAFE_TO_CLOSE_PRIOR_CHANNEL,
                ),
                upgrade_path_info: None,
                client_introduction: None,
            }),
            ..Default::default()
        }),
    }
}

/// Accepts an incoming BWU TCP connection initiated by us (`EVENT_UPGRADE_PATH_AVAILABLE`),
/// validates the peer's `CLIENT_INTRODUCTION`, and replies with `CLIENT_INTRODUCTION_ACK`.
pub async fn accept_bwu_client_introduction(
    listener: &TcpListener,
    expected_remote_endpoint_id: &str,
) -> Result<TcpStream, String> {
    let (mut sock, addr) = timeout(BWU_LAN_TIMEOUT, listener.accept())
        .await
        .map_err(|_| "BWU initiator accept timed out".to_string())?
        .map_err(|e| format!("BWU initiator accept failed: {e}"))?;
    let _ = sock.set_nodelay(true);

    let intro = timeout(BWU_LAN_TIMEOUT, read_offline_frame(&mut sock))
        .await
        .map_err(|_| "BWU CLIENT_INTRODUCTION read timed out".to_string())?
        .map_err(|e| format!("BWU CLIENT_INTRODUCTION read failed: {e}"))?;
    let bwu = intro
        .v1
        .and_then(|v| v.bandwidth_upgrade_negotiation)
        .ok_or_else(|| "missing BWU frame on upgraded socket".to_string())?;
    if bwu.event_type != Some(BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION) {
        return Err(format!("unexpected BWU event on upgraded socket: {:?}", bwu.event_type));
    }
    let got_eid = bwu
        .client_introduction
        .and_then(|c| c.endpoint_id)
        .unwrap_or_default();
    if !expected_remote_endpoint_id.is_empty() && got_eid != expected_remote_endpoint_id {
        return Err(format!(
            "BWU endpoint mismatch: expected {expected_remote_endpoint_id}, got {got_eid}"
        ));
    }

    let ack = build_client_introduction_ack_frame();
    timeout(BWU_LAN_TIMEOUT, write_offline_frame(&mut sock, &ack))
        .await
        .map_err(|_| "BWU CLIENT_INTRODUCTION_ACK write timed out".to_string())?
        .map_err(|e| format!("BWU CLIENT_INTRODUCTION_ACK write failed: {e}"))?;

    info!("BWU initiator accepted upgraded TCP connection from {addr} (eid={got_eid})");
    Ok(sock)
}

/// Connects to an advertised BWU endpoint, sends `CLIENT_INTRODUCTION`, and optionally waits
/// for `CLIENT_INTRODUCTION_ACK`. Returns the upgraded TCP stream and an optional RAII Wi-Fi
/// cleanup guard when a temporary hotspot profile was joined.
pub async fn connect_bwu_target(
    target: &BwuTarget,
    local_endpoint_id: &str,
    expect_ack: bool,
) -> Result<(TcpStream, Option<BwuWifiGuard>), String> {
    let (mut stream, wifi_guard) = match target {
        BwuTarget::WifiLan { ip, port } => {
            info!("BWU: connecting to Wi-Fi LAN upgrade endpoint {ip}:{port}");
            let s = timeout(BWU_LAN_TIMEOUT, TcpStream::connect((*ip, *port)))
                .await
                .map_err(|_| format!("BWU Wi-Fi LAN connect to {ip}:{port} timed out"))?
                .map_err(|e| format!("BWU Wi-Fi LAN connect failed: {e}"))?;
            let _ = s.set_nodelay(true);
            (s, None)
        }
        BwuTarget::WifiHotspot {
            ssid,
            password,
            gateway,
            port,
        } => {
            info!("BWU: joining temporary Wi-Fi hotspot '{ssid}' -> {gateway}:{port}");
            join_temporary_wifi(ssid, password).await?;
            let guard = BwuWifiGuard::new(ssid.clone());
            let deadline = tokio::time::Instant::now() + BWU_HOTSPOT_CONNECT_TIMEOUT;
            let mut last_err = String::from("hotspot TCP unreachable");
            let s = loop {
                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(format!(
                        "BWU Wi-Fi Hotspot connect to {gateway}:{port} timed out: {last_err}"
                    ));
                }
                let attempt_timeout = remaining.min(Duration::from_secs(2));
                match timeout(attempt_timeout, TcpStream::connect((gateway.as_str(), *port))).await {
                    Ok(Ok(s)) => {
                        let _ = s.set_nodelay(true);
                        break s;
                    }
                    Ok(Err(e)) => {
                        last_err = e.to_string();
                        sleep(Duration::from_millis(350)).await;
                    }
                    Err(_) => {
                        last_err = "connect attempt timed out".into();
                    }
                }
            };
            (s, Some(guard))
        }
        BwuTarget::WebRtc { peer_id, location } => {
            debug!(
                "BWU: peer advertised WebRTC upgrade (peer_id={peer_id}, location={location:?}); \
                 Tachyon WebRTC signaling requires Google Play Services attestation — falling back"
            );
            return Err(format!(
                "WebRTC Tachyon signaling unavailable for peer {peer_id}"
            ));
        }
    };

    let intro = build_client_introduction_frame(local_endpoint_id);
    timeout(BWU_LAN_TIMEOUT, write_offline_frame(&mut stream, &intro))
        .await
        .map_err(|_| "BWU CLIENT_INTRODUCTION write timed out".to_string())?
        .map_err(|e| format!("BWU CLIENT_INTRODUCTION write failed: {e}"))?;

    if expect_ack {
        let ack = timeout(BWU_LAN_TIMEOUT, read_offline_frame(&mut stream))
            .await
            .map_err(|_| "BWU CLIENT_INTRODUCTION_ACK timed out".to_string())?
            .map_err(|e| format!("BWU CLIENT_INTRODUCTION_ACK read failed: {e}"))?;
        let ev = ack
            .v1
            .and_then(|v| v.bandwidth_upgrade_negotiation)
            .and_then(|b| b.event_type);
        if ev != Some(BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION_ACK) {
            return Err(format!("Unexpected BWU ack event: {ev:?}"));
        }
    }

    debug!("BWU upgraded TCP channel established for endpoint {local_endpoint_id}");
    Ok((stream, wifi_guard))
}

#[cfg(target_os = "windows")]
async fn join_temporary_wifi(ssid: &str, password: &str) -> Result<(), String> {
    let ssid_owned = ssid.to_string();
    let pass_owned = password.to_string();
    tokio::task::spawn_blocking(move || {
        fn escape_xml(s: &str) -> String {
            s.replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;")
                .replace('"', "&quot;")
                .replace('\'', "&apos;")
        }
        let esc_ssid = escape_xml(&ssid_owned);
        let esc_pass = escape_xml(&pass_owned);
        let hex_ssid: String = ssid_owned.bytes().map(|b| format!("{b:02X}")).collect();
        let xml = if pass_owned.is_empty() {
            format!(
                r#"<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
  <name>{esc_ssid}</name>
  <SSIDConfig><SSID><hex>{hex_ssid}</hex><name>{esc_ssid}</name></SSID></SSIDConfig>
  <connectionType>ESS</connectionType>
  <connectionMode>manual</connectionMode>
  <MSM><security><authEncryption><authentication>open</authentication><encryption>none</encryption><useOneX>false</useOneX></authEncryption></security></MSM>
</WLANProfile>"#
            )
        } else {
            format!(
                r#"<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
  <name>{esc_ssid}</name>
  <SSIDConfig><SSID><hex>{hex_ssid}</hex><name>{esc_ssid}</name></SSID></SSIDConfig>
  <connectionType>ESS</connectionType>
  <connectionMode>manual</connectionMode>
  <MSM><security><authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>{esc_pass}</keyMaterial></sharedKey></security></MSM>
</WLANProfile>"#
            )
        };
        let profile_path = std::env::temp_dir().join(format!(
            "material_share_bwu_{}.xml",
            uuid::Uuid::new_v4()
        ));
        std::fs::write(&profile_path, xml).map_err(|e| format!("write wlan profile: {e}"))?;
        let add_arg = format!("filename={}", profile_path.display());
        let add_res = std::process::Command::new("netsh")
            .args(["wlan", "add", "profile", &add_arg, "user=current"])
            .output();
        let _ = std::fs::remove_file(&profile_path);
        match add_res {
            Ok(o) if o.status.success() => {}
            Ok(o) => {
                return Err(format!(
                    "netsh wlan add profile failed: {}",
                    String::from_utf8_lossy(&o.stderr)
                ));
            }
            Err(e) => return Err(format!("netsh wlan add profile error: {e}")),
        }
        let name_arg = format!("name={ssid_owned}");
        let ssid_arg = format!("ssid={ssid_owned}");
        let conn = std::process::Command::new("netsh")
            .args(["wlan", "connect", &name_arg, &ssid_arg])
            .output()
            .map_err(|e| format!("netsh wlan connect error: {e}"))?;
        if !conn.status.success() {
            return Err(format!(
                "netsh wlan connect failed: {}",
                String::from_utf8_lossy(&conn.stderr)
            ));
        }
        Ok(())
    })
    .await
    .map_err(|e| format!("join_temporary_wifi task error: {e}"))?
}

#[cfg(target_os = "windows")]
fn cleanup_temporary_wifi(ssid: &str) {
    let _ = std::process::Command::new("netsh")
        .args(["wlan", "disconnect"])
        .output();
    let name_arg = format!("name={ssid}");
    let _ = std::process::Command::new("netsh")
        .args(["wlan", "delete", "profile", &name_arg])
        .output();
    debug!("BWU: cleaned up temporary Windows Wi-Fi profile '{ssid}'");
}

#[cfg(target_os = "linux")]
async fn join_temporary_wifi(ssid: &str, password: &str) -> Result<(), String> {
    let ssid_owned = ssid.to_string();
    let pass_owned = password.to_string();
    tokio::task::spawn_blocking(move || {
        let mut args = vec!["device", "wifi", "connect", &ssid_owned];
        if !pass_owned.is_empty() {
            args.push("password");
            args.push(&pass_owned);
        }
        let out = std::process::Command::new("nmcli")
            .args(&args)
            .output()
            .map_err(|e| format!("nmcli connect failed: {e}"))?;
        if !out.status.success() {
            return Err(format!(
                "nmcli wifi connect failed: {}",
                String::from_utf8_lossy(&out.stderr)
            ));
        }
        Ok(())
    })
    .await
    .map_err(|e| format!("join_temporary_wifi task error: {e}"))?
}

#[cfg(target_os = "linux")]
fn cleanup_temporary_wifi(ssid: &str) {
    let _ = std::process::Command::new("nmcli")
        .args(["connection", "delete", "id", ssid])
        .output();
    debug!("BWU: cleaned up temporary Linux NetworkManager profile '{ssid}'");
}

#[cfg(target_os = "macos")]
async fn join_temporary_wifi(ssid: &str, password: &str) -> Result<(), String> {
    let ssid_owned = ssid.to_string();
    let pass_owned = password.to_string();
    tokio::task::spawn_blocking(move || {
        let out = std::process::Command::new("networksetup")
            .args(["-setairportnetwork", "en0", &ssid_owned, &pass_owned])
            .output()
            .map_err(|e| format!("networksetup failed: {e}"))?;
        if !out.status.success() {
            return Err(format!(
                "networksetup -setairportnetwork failed: {}",
                String::from_utf8_lossy(&out.stderr)
            ));
        }
        Ok(())
    })
    .await
    .map_err(|e| format!("join_temporary_wifi task error: {e}"))?
}

#[cfg(target_os = "macos")]
fn cleanup_temporary_wifi(ssid: &str) {
    let _ = std::process::Command::new("networksetup")
        .args(["-removepreferredwirelessnetwork", "en0", ssid])
        .output();
    debug!("BWU: removed temporary macOS Wi-Fi network '{ssid}'");
}

#[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
async fn join_temporary_wifi(_ssid: &str, _password: &str) -> Result<(), String> {
    Err("Temporary Wi-Fi hotspot join is not supported on this OS".into())
}

#[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
fn cleanup_temporary_wifi(_ssid: &str) {}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::offline::{
        LocationHint, WebRtcCredentials, WifiDirectCredentials, WifiHotspotCredentials,
        WifiLanSocket,
    };

    #[test]
    fn parses_wifi_lan_hotspot_direct_and_webrtc_upgrade_paths() {
        let lan = UpgradePathInfo {
            medium: Some(UpgradePathInfo::MEDIUM_WIFI_LAN),
            wifi_lan_socket: Some(WifiLanSocket {
                ip_address: Some(vec![192, 168, 10, 42]),
                wifi_port: Some(43210),
            }),
            ..Default::default()
        };
        assert_eq!(
            parse_upgrade_path_info(&lan),
            Some(BwuTarget::WifiLan {
                ip: IpAddr::V4(Ipv4Addr::new(192, 168, 10, 42)),
                port: 43210,
            })
        );

        let hotspot = UpgradePathInfo {
            medium: Some(UpgradePathInfo::MEDIUM_WIFI_HOTSPOT),
            wifi_hotspot_credentials: Some(WifiHotspotCredentials {
                ssid: Some("DIRECT-QS-1234".into()),
                password: Some("pass1234".into()),
                port: Some(50001),
                gateway: Some("192.168.43.1".into()),
                frequency: Some(5180),
            }),
            ..Default::default()
        };
        assert_eq!(
            parse_upgrade_path_info(&hotspot),
            Some(BwuTarget::WifiHotspot {
                ssid: "DIRECT-QS-1234".into(),
                password: "pass1234".into(),
                gateway: "192.168.43.1".into(),
                port: 50001,
            })
        );

        let direct = UpgradePathInfo {
            medium: Some(UpgradePathInfo::MEDIUM_WIFI_DIRECT),
            wifi_direct_credentials: Some(WifiDirectCredentials {
                ssid: Some("DIRECT-AB-Phone".into()),
                password: Some("secret88".into()),
                port: Some(49152),
                frequency: None,
                gateway: None,
            }),
            ..Default::default()
        };
        assert_eq!(
            parse_upgrade_path_info(&direct),
            Some(BwuTarget::WifiHotspot {
                ssid: "DIRECT-AB-Phone".into(),
                password: "secret88".into(),
                gateway: "192.168.49.1".into(),
                port: 49152,
            })
        );

        let webrtc = UpgradePathInfo {
            medium: Some(UpgradePathInfo::MEDIUM_WEB_RTC),
            web_rtc_credentials: Some(WebRtcCredentials {
                peer_id: Some("peer-12345".into()),
                location_hint: Some(LocationHint {
                    location: Some("US".into()),
                    format: Some(2),
                }),
            }),
            ..Default::default()
        };
        assert_eq!(
            parse_upgrade_path_info(&webrtc),
            Some(BwuTarget::WebRtc {
                peer_id: "peer-12345".into(),
                location: Some("US".into()),
            })
        );
    }

    #[tokio::test]
    async fn bwu_initiator_and_responder_upgrade_handshake() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();

        let adv = build_upgrade_path_available_wifi_lan(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
        let info = adv
            .v1
            .unwrap()
            .bandwidth_upgrade_negotiation
            .unwrap()
            .upgrade_path_info
            .unwrap();
        let target = parse_upgrade_path_info(&info).unwrap();

        let server = tokio::spawn(async move {
            accept_bwu_client_introduction(&listener, "ABCD")
                .await
                .unwrap()
        });

        let (_client_stream, guard) = connect_bwu_target(&target, "ABCD", true).await.unwrap();
        assert!(guard.is_none());
        let _server_stream = server.await.unwrap();
    }
}
