use std::{collections::HashMap, net::IpAddr};
#[cfg(target_os = "linux")]
use std::{
    io::{BufRead, BufReader},
    path::Path,
    process::{Child, Command, Stdio},
    sync::{Arc, Mutex},
};

use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

use crate::{
    diagnostics::{get_all_local_ips, get_local_lan_ipv4s, get_virtual_interface_ips},
    protocol::endpoint_info::{EndpointInfo, MDNS_SERVICE_TYPE},
};

#[cfg(target_os = "linux")]
const AVAHI_SERVICE_TYPE: &str = "_FC9F5ED42C8A._tcp";

#[derive(Debug, Clone)]
pub enum MdnsDiscoveryEvent {
    Resolved {
        fullname: String,
        endpoint_info: EndpointInfo,
        ip: IpAddr,
        port: u16,
    },
    Removed {
        fullname: String,
    },
}

pub struct MdnsManager {
    daemon: Option<ServiceDaemon>,
    advertised_fullname: Option<String>,
    local_endpoint_id: String,
    #[cfg(target_os = "linux")]
    use_avahi: bool,
    #[cfg(target_os = "linux")]
    avahi_publish_child: Option<Child>,
    #[cfg(target_os = "linux")]
    avahi_last_spec: Option<(String, String, u16)>,
    #[cfg(target_os = "linux")]
    avahi_browse_child: Arc<Mutex<Option<Child>>>,
}

impl MdnsManager {
    pub fn new(local_endpoint_id: String) -> Self {
        #[cfg(target_os = "linux")]
        let use_avahi = is_avahi_cli_available();
        #[cfg(not(target_os = "linux"))]
        let use_avahi = false;

        let daemon = if use_avahi {
            info!("Using native Linux Avahi backend for mDNS advertising & browsing");
            None
        } else {
            match ServiceDaemon::new() {
                Ok(d) => {
                    // Quick Share / Nearby Sharing mDNS runs over IPv4 multicast (224.0.0.251:5353).
                    // Disabling IPv6 avoids broken link-local multicast resolution on Linux/Arch.
                    if let Err(e) = d.disable_interface(IfKind::IPv6) {
                        debug!("could not disable IPv6 mDNS interface: {e}");
                    }
                    // Exclude virtual adapters (VMware/VirtualBox/Hyper-V/WSL/VPN) so mDNS
                    // broadcasts go over the real LAN/Wi-Fi NIC and advertise reachable IPs.
                    for vip in get_virtual_interface_ips() {
                        if let Err(e) = d.disable_interface(IfKind::Addr(vip)) {
                            debug!("could not disable virtual mDNS interface {vip}: {e}");
                        }
                    }
                    Some(d)
                }
                Err(e) => {
                    warn!("mDNS daemon failed to initialize: {e}");
                    None
                }
            }
        };

        Self {
            daemon,
            advertised_fullname: None,
            local_endpoint_id,
            #[cfg(target_os = "linux")]
            use_avahi,
            #[cfg(target_os = "linux")]
            avahi_publish_child: None,
            #[cfg(target_os = "linux")]
            avahi_last_spec: None,
            #[cfg(target_os = "linux")]
            avahi_browse_child: Arc::new(Mutex::new(None)),
        }
    }

    pub fn is_available(&self) -> bool {
        #[cfg(target_os = "linux")]
        if self.use_avahi {
            return true;
        }
        self.daemon.is_some()
    }

    pub fn backend_name(&self) -> &'static str {
        #[cfg(target_os = "linux")]
        if self.use_avahi {
            return "avahi";
        }
        if self.daemon.is_some() {
            "mdns-sd"
        } else {
            "unavailable"
        }
    }

    pub fn start_advertising(&mut self, endpoint_info: &EndpointInfo, port: u16) -> Result<(), String> {
        let instance_name = endpoint_info.encode_instance_name();
        let txt_n = endpoint_info.encode_txt_n();

        #[cfg(target_os = "linux")]
        if self.use_avahi {
            let spec = (instance_name.clone(), txt_n.clone(), port);
            if self.avahi_last_spec.as_ref() == Some(&spec) {
                if let Some(child) = self.avahi_publish_child.as_mut() {
                    if matches!(child.try_wait(), Ok(None)) {
                        return Ok(());
                    }
                }
            }
            self.stop_advertising();
            let child = Command::new("avahi-publish-service")
                .args([
                    &instance_name,
                    AVAHI_SERVICE_TYPE,
                    &port.to_string(),
                    &format!("n={txt_n}"),
                ])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .map_err(|e| format!("failed to start avahi-publish-service: {e}"))?;
            let fullname = format!("{instance_name}.{MDNS_SERVICE_TYPE}");
            info!("Avahi advertising started: {fullname} on port {port}");
            self.avahi_publish_child = Some(child);
            self.avahi_last_spec = Some(spec);
            self.advertised_fullname = Some(fullname);
            return Ok(());
        }

        let Some(daemon) = &self.daemon else {
            return Err("mDNS daemon unavailable".into());
        };

        let host_base = hostname::get()
            .ok()
            .and_then(|s| s.into_string().ok())
            .unwrap_or_else(|| "nearby-host".to_string());
        let host_clean: String = host_base
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
            .collect();
        // Use an instance-scoped `.local.` hostname so we never conflict with
        // system mDNS responders (`avahi-daemon` / `systemd-resolved` on Linux
        // or Windows mDNS responder) that already own `<hostname>.local.`.
        let eid_slug = endpoint_info.endpoint_id.to_ascii_lowercase();
        let host_prefix = if host_clean.is_empty() {
            "nearby"
        } else {
            &host_clean
        };
        let host_name = format!("ms-{host_prefix}-{eid_slug}.local.");

        let mut properties = HashMap::new();
        properties.insert("n".to_string(), txt_n);

        let lan_ips: Vec<IpAddr> = get_local_lan_ipv4s()
            .into_iter()
            .map(IpAddr::V4)
            .collect();

        let service_info = if lan_ips.is_empty() {
            ServiceInfo::new(
                MDNS_SERVICE_TYPE,
                &instance_name,
                &host_name,
                "",
                port,
                Some(properties),
            )
            .map_err(|e| format!("failed to build mDNS ServiceInfo: {e}"))?
            .enable_addr_auto()
        } else {
            ServiceInfo::new(
                MDNS_SERVICE_TYPE,
                &instance_name,
                &host_name,
                lan_ips.as_slice(),
                port,
                Some(properties),
            )
            .map_err(|e| format!("failed to build mDNS ServiceInfo: {e}"))?
        };

        let fullname = service_info.get_fullname().to_string();
        // Per mdns-sd docs: calling `register()` directly updates an existing service
        // without triggering RFC 6762 probe conflicts (`(2)` suffix) against router caches.
        // Only unregister when the fullname itself actually changed.
        if let Some(prev) = self.advertised_fullname.as_deref() {
            if prev != fullname {
                let _ = daemon.unregister(prev);
            }
        }
        daemon
            .register(service_info)
            .map_err(|e| format!("failed to register mDNS service: {e}"))?;

        info!(
            "mDNS advertising registered: {fullname} on port {port} (IPs: {:?})",
            lan_ips
        );
        self.advertised_fullname = Some(fullname);
        Ok(())
    }

    pub fn stop_advertising(&mut self) {
        #[cfg(target_os = "linux")]
        if let Some(mut child) = self.avahi_publish_child.take() {
            let _ = child.kill();
            let _ = child.wait();
            self.avahi_last_spec = None;
            self.advertised_fullname = None;
            debug!("Avahi advertising stopped");
            return;
        }
        if let (Some(daemon), Some(fullname)) = (&self.daemon, self.advertised_fullname.take()) {
            let _ = daemon.unregister(&fullname);
            debug!("mDNS advertising stopped: {fullname}");
        }
    }

    pub fn start_browsing(&self) -> Result<mpsc::UnboundedReceiver<MdnsDiscoveryEvent>, String> {
        #[cfg(target_os = "linux")]
        if self.use_avahi {
            return self.start_avahi_browsing();
        }

        let Some(daemon) = &self.daemon else {
            return Err("mDNS daemon unavailable".into());
        };
        let receiver = daemon
            .browse(MDNS_SERVICE_TYPE)
            .map_err(|e| format!("mDNS browse failed: {e}"))?;

        let (tx, rx) = mpsc::unbounded_channel();
        let local_eid = self.local_endpoint_id.clone();

        std::thread::Builder::new()
            .name("nearby-mdns-browser".into())
            .spawn(move || {
                while let Ok(event) = receiver.recv() {
                    match event {
                        ServiceEvent::ServiceResolved(info) => {
                            let fullname = info.get_fullname().to_string();
                            let instance_name = extract_instance_name(&fullname);
                            let Some(txt_n) = info.get_property_val_str("n") else {
                                continue;
                            };
                            let Some(ep_info) = EndpointInfo::decode_from_mdns(instance_name, txt_n)
                            else {
                                continue;
                            };
                            if ep_info.endpoint_id == local_eid {
                                continue;
                            }
                            let service_ips: Vec<IpAddr> = info
                                .get_addresses_v4()
                                .into_iter()
                                .map(|v4| IpAddr::V4(*v4))
                                .chain(info.get_addresses().iter().copied())
                                .collect();
                            let local_ips = get_all_local_ips();
                            if is_self_host_addresses(&service_ips, &local_ips) {
                                debug!(
                                    "ignoring self-hosted mDNS peer {} ({:?})",
                                    ep_info.endpoint_id, service_ips
                                );
                                continue;
                            }
                            let ip = service_ips
                                .iter()
                                .copied()
                                .find(|a| a.is_ipv4() && !a.is_loopback() && !local_ips.contains(a))
                                .or_else(|| {
                                    service_ips
                                        .iter()
                                        .copied()
                                        .find(|a| !a.is_loopback() && !local_ips.contains(a))
                                });
                            if let Some(ip) = ip {
                                if tx
                                    .send(MdnsDiscoveryEvent::Resolved {
                                        fullname,
                                        endpoint_info: ep_info,
                                        ip,
                                        port: info.get_port(),
                                    })
                                    .is_err()
                                {
                                    break;
                                }
                            }
                        }
                        ServiceEvent::ServiceRemoved(_, fullname) => {
                            if tx.send(MdnsDiscoveryEvent::Removed { fullname }).is_err() {
                                break;
                            }
                        }
                        _ => {}
                    }
                }
            })
            .map_err(|e| format!("failed to spawn mDNS browser thread: {e}"))?;

        Ok(rx)
    }

    #[cfg(target_os = "linux")]
    fn start_avahi_browsing(&self) -> Result<mpsc::UnboundedReceiver<MdnsDiscoveryEvent>, String> {
        self.stop_browsing();
        let mut child = Command::new("avahi-browse")
            .args(["-r", "-p", AVAHI_SERVICE_TYPE])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("failed to start avahi-browse: {e}"))?;

        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| "avahi-browse stdout unavailable".to_string())?;
        *self.avahi_browse_child.lock().unwrap() = Some(child);

        let (tx, rx) = mpsc::unbounded_channel();
        let local_eid = self.local_endpoint_id.clone();

        std::thread::Builder::new()
            .name("nearby-avahi-browser".into())
            .spawn(move || {
                let reader = BufReader::new(stdout);
                for line in reader.lines().map_while(Result::ok) {
                    let Some(ev) = parse_avahi_browse_line(&line) else {
                        continue;
                    };
                    match ev {
                        AvahiParsedEvent::Resolved {
                            fullname,
                            endpoint_info,
                            ip,
                            port,
                        } => {
                            if endpoint_info.endpoint_id == local_eid {
                                continue;
                            }
                            let local_ips = get_all_local_ips();
                            if is_self_host_addresses(&[ip], &local_ips) {
                                continue;
                            }
                            if tx
                                .send(MdnsDiscoveryEvent::Resolved {
                                    fullname,
                                    endpoint_info,
                                    ip,
                                    port,
                                })
                                .is_err()
                            {
                                break;
                            }
                        }
                        AvahiParsedEvent::Removed { fullname } => {
                            if tx.send(MdnsDiscoveryEvent::Removed { fullname }).is_err() {
                                break;
                            }
                        }
                    }
                }
            })
            .map_err(|e| format!("failed to spawn avahi-browse reader thread: {e}"))?;

        Ok(rx)
    }

    pub fn stop_browsing(&self) {
        #[cfg(target_os = "linux")]
        if let Ok(mut guard) = self.avahi_browse_child.lock() {
            if let Some(mut child) = guard.take() {
                let _ = child.kill();
                let _ = child.wait();
            }
        }
        if let Some(daemon) = &self.daemon {
            let _ = daemon.stop_browse(MDNS_SERVICE_TYPE);
        }
    }
}

impl Drop for MdnsManager {
    fn drop(&mut self) {
        self.stop_browsing();
        self.stop_advertising();
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
    }
}

#[cfg(target_os = "linux")]
fn is_avahi_cli_available() -> bool {
    let socket_exists = Path::new("/run/avahi-daemon/socket").exists()
        || Path::new("/var/run/avahi-daemon/socket").exists();
    if !socket_exists {
        return false;
    }
    let has_publish = Command::new("which")
        .arg("avahi-publish-service")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success());
    let has_browse = Command::new("which")
        .arg("avahi-browse")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success());
    has_publish && has_browse
}

/// Extracts the base64url mDNS instance label regardless of DNS service-type casing
/// or RFC 6762 conflict suffixes like `" (2)"`.
pub fn extract_instance_name(fullname: &str) -> &str {
    let label = fullname.split('.').next().unwrap_or(fullname);
    label.split(' ').next().unwrap_or(label)
}

/// Returns `true` when every advertised IP belongs to this machine or loopback
/// (filters out official Google Quick Share or a second local instance on the same host).
pub fn is_self_host_addresses(service_ips: &[IpAddr], local_ips: &[IpAddr]) -> bool {
    if service_ips.is_empty() {
        return false;
    }
    service_ips
        .iter()
        .all(|ip| ip.is_loopback() || local_ips.contains(ip))
}

#[derive(Debug, PartialEq, Eq)]
pub enum AvahiParsedEvent {
    Resolved {
        fullname: String,
        endpoint_info: EndpointInfo,
        ip: IpAddr,
        port: u16,
    },
    Removed {
        fullname: String,
    },
}

/// Decodes Avahi's decimal escape sequences (e.g. `\032` -> space) in parsable (`-p`) output.
pub fn unescape_avahi_field(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\\' && i + 3 < bytes.len() {
            if let Ok(s) = std::str::from_utf8(&bytes[i + 1..i + 4]) {
                if s.bytes().all(|b| b.is_ascii_digit()) {
                    if let Ok(val) = s.parse::<u8>() {
                        out.push(val);
                        i += 4;
                        continue;
                    }
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

/// Parses a single line from `avahi-browse -r -p _FC9F5ED42C8A._tcp`.
pub fn parse_avahi_browse_line(line: &str) -> Option<AvahiParsedEvent> {
    let fields: Vec<&str> = line.split(';').collect();
    match fields.first().copied()? {
        "=" => {
            if fields.len() < 10 {
                return None;
            }
            if fields[2] != "IPv4" {
                return None;
            }
            let raw_name = unescape_avahi_field(fields[3]);
            let instance_name = extract_instance_name(&raw_name);
            let ip: IpAddr = fields[7].parse().ok()?;
            let port: u16 = fields[8].parse().ok()?;
            let txt_raw = fields[9..].join(";");
            let txt_n = extract_avahi_txt_n(&txt_raw)?;
            let endpoint_info = EndpointInfo::decode_from_mdns(instance_name, &txt_n)?;
            let fullname = format!("{raw_name}.{MDNS_SERVICE_TYPE}");
            Some(AvahiParsedEvent::Resolved {
                fullname,
                endpoint_info,
                ip,
                port,
            })
        }
        "-" => {
            if fields.len() < 4 || fields[2] != "IPv4" {
                return None;
            }
            let raw_name = unescape_avahi_field(fields[3]);
            Some(AvahiParsedEvent::Removed {
                fullname: format!("{raw_name}.{MDNS_SERVICE_TYPE}"),
            })
        }
        _ => None,
    }
}

fn extract_avahi_txt_n(txt_field: &str) -> Option<String> {
    for token in txt_field.split_whitespace() {
        let trimmed = token.trim_matches('"');
        if let Some(val) = trimmed.strip_prefix("n=") {
            if !val.is_empty() {
                return Some(val.to_string());
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use std::net::Ipv4Addr;

    use super::*;
    use crate::{
        crypto::certificates::METADATA_ENCRYPTION_KEY_LEN,
        models::DeviceType,
        protocol::endpoint_info::SharingAdvertisement,
    };

    #[test]
    fn extract_instance_name_handles_casing_and_conflict_suffix() {
        assert_eq!(
            extract_instance_name("IzNRSlH8n14AAA._FC9F5ED42C8A._tcp.local."),
            "IzNRSlH8n14AAA"
        );
        assert_eq!(
            extract_instance_name("IzNRSlH8n14AAA._fc9f5ed42c8a._tcp.local."),
            "IzNRSlH8n14AAA"
        );
        assert_eq!(
            extract_instance_name("I0o1QUn8n14AAA (2)._FC9F5ED42C8A._tcp.local."),
            "I0o1QUn8n14AAA"
        );
    }

    #[test]
    fn self_host_filter_blocks_same_pc_quick_share_and_allows_remote_peers() {
        let local = vec![
            IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1)),
            IpAddr::V4(Ipv4Addr::new(192, 168, 10, 50)),
        ];
        assert!(is_self_host_addresses(
            &[IpAddr::V4(Ipv4Addr::new(192, 168, 10, 50))],
            &local
        ));
        assert!(is_self_host_addresses(
            &[IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1))],
            &local
        ));
        assert!(!is_self_host_addresses(
            &[IpAddr::V4(Ipv4Addr::new(192, 168, 10, 191))],
            &local
        ));
    }

    #[test]
    fn parse_avahi_browse_line_decodes_resolved_and_removed_events() {
        let adv = SharingAdvertisement {
            version: 0,
            has_device_name: true,
            device_type: DeviceType::Laptop,
            salt: [0x11, 0x22],
            encrypted_metadata_key: [0x33; METADATA_ENCRYPTION_KEY_LEN],
            device_name: Some("CyberPC".to_string()),
            qr_code_data: None,
            vendor_id: 0,
        };
        let ep = EndpointInfo::new("J5AI".to_string(), adv);
        let inst = ep.encode_instance_name();
        let txt_n = ep.encode_txt_n();

        // Includes Avahi's `\032` escape for space in conflict suffix `" (2)"`
        let line = format!(
            "=;wlp0s20f3;IPv4;{inst}\\032(2);_FC9F5ED42C8A._tcp;local;ms-cyberpc.local;192.168.10.11;3595;\"n={txt_n}\""
        );
        let parsed = parse_avahi_browse_line(&line).expect("should parse resolved line");
        match parsed {
            AvahiParsedEvent::Resolved {
                endpoint_info,
                ip,
                port,
                ..
            } => {
                assert_eq!(endpoint_info.endpoint_id, "J5AI");
                assert_eq!(endpoint_info.advertisement.device_name.as_deref(), Some("CyberPC"));
                assert_eq!(ip, IpAddr::V4(Ipv4Addr::new(192, 168, 10, 11)));
                assert_eq!(port, 3595);
            }
            _ => panic!("expected Resolved"),
        }

        let removed = parse_avahi_browse_line(&format!(
            "-;wlp0s20f3;IPv4;{inst};_FC9F5ED42C8A._tcp;local"
        ));
        assert!(matches!(removed, Some(AvahiParsedEvent::Removed { .. })));
    }
}
