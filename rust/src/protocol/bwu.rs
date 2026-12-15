use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::time::Duration;

use tokio::net::TcpStream;
use tokio::time::{sleep, timeout};
use tracing::{debug, info};

use crate::proto::offline::{
    BandwidthUpgradeNegotiationFrame, ClientIntroduction, OfflineFrame, OfflineV1Frame,
    UpgradePathInfo,
};
use crate::protocol::transport::{read_offline_frame, write_offline_frame};

const BWU_LAN_TIMEOUT: Duration = Duration::from_secs(5);
const BWU_HOTSPOT_CONNECT_TIMEOUT: Duration = Duration::from_secs(12);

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
}

/// Extracts a supported `BwuTarget` (`WIFI_LAN`, `WIFI_HOTSPOT`, or `WIFI_DIRECT`)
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
        _ => None,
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

/// Connects to an advertised BWU endpoint, sends `CLIENT_INTRODUCTION`, and optionally waits
/// for `CLIENT_INTRODUCTION_ACK`.
pub async fn connect_bwu_target(
    target: &BwuTarget,
    local_endpoint_id: &str,
    expect_ack: bool,
) -> Result<TcpStream, String> {
    let mut stream = match target {
        BwuTarget::WifiLan { ip, port } => {
            info!("BWU: connecting to Wi-Fi LAN upgrade endpoint {ip}:{port}");
            let s = timeout(BWU_LAN_TIMEOUT, TcpStream::connect((*ip, *port)))
                .await
                .map_err(|_| format!("BWU Wi-Fi LAN connect to {ip}:{port} timed out"))?
                .map_err(|e| format!("BWU Wi-Fi LAN connect failed: {e}"))?;
            let _ = s.set_nodelay(true);
            s
        }
        BwuTarget::WifiHotspot {
            ssid,
            password,
            gateway,
            port,
        } => {
            info!("BWU: joining temporary Wi-Fi hotspot '{ssid}' -> {gateway}:{port}");
            join_temporary_wifi(ssid, password).await?;
            let deadline = tokio::time::Instant::now() + BWU_HOTSPOT_CONNECT_TIMEOUT;
            let mut last_err = String::from("hotspot TCP unreachable");
            loop {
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
            }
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
    Ok(stream)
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

#[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
async fn join_temporary_wifi(_ssid: &str, _password: &str) -> Result<(), String> {
    Err("Temporary Wi-Fi hotspot join is not supported on this OS".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::offline::{WifiDirectCredentials, WifiHotspotCredentials, WifiLanSocket};
    use tokio::net::TcpListener;

    #[test]
    fn parses_wifi_lan_and_hotspot_upgrade_paths() {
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
    }

    #[tokio::test]
    async fn bwu_wifi_lan_connects_and_exchanges_client_introduction_ack() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let intro = read_offline_frame(&mut sock).await.unwrap();
            let bwu = intro
                .v1
                .unwrap()
                .bandwidth_upgrade_negotiation
                .unwrap();
            assert_eq!(
                bwu.event_type,
                Some(BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION)
            );
            assert_eq!(
                bwu.client_introduction.unwrap().endpoint_id.as_deref(),
                Some("ABCD")
            );
            let ack = OfflineFrame {
                version: Some(OfflineFrame::VERSION_V1),
                v1: Some(OfflineV1Frame {
                    r#type: Some(OfflineV1Frame::TYPE_BANDWIDTH_UPGRADE_NEGOTIATION),
                    bandwidth_upgrade_negotiation: Some(BandwidthUpgradeNegotiationFrame {
                        event_type: Some(
                            BandwidthUpgradeNegotiationFrame::EVENT_CLIENT_INTRODUCTION_ACK,
                        ),
                        upgrade_path_info: None,
                        client_introduction: None,
                    }),
                    ..Default::default()
                }),
            };
            write_offline_frame(&mut sock, &ack).await.unwrap();
        });

        let target = BwuTarget::WifiLan {
            ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            port,
        };
        let _upgraded = connect_bwu_target(&target, "ABCD", true).await.unwrap();
        server.await.unwrap();
    }
}
