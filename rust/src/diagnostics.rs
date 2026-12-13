use std::net::{IpAddr, Ipv4Addr, UdpSocket};

use chrono::Utc;

use crate::models::{AppSettings, RadioStatus, SystemHealth};

pub const APP_VERSION: &str = "1.0.0";

const VIRTUAL_IFACE_PATTERNS: &[&str] = &[
    "vmware",
    "vmnet",
    "virtualbox",
    "vbox",
    "vethernet",
    "hyper-v",
    "wsl",
    "docker",
    "tailscale",
    "zerotier",
    "hamachi",
    "wireguard",
    "wg",
    "utun",
    "tun",
    "tap",
    "radmin",
    "nordlynx",
    "npcap",
    "loopback",
];

fn is_virtual_interface_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    VIRTUAL_IFACE_PATTERNS.iter().any(|p| lower.contains(p))
}

/// Discovers the OS default-route local IPv4 address without sending any packets.
pub fn detect_default_route_ipv4() -> Option<Ipv4Addr> {
    let sock = UdpSocket::bind("0.0.0.0:0").ok()?;
    sock.connect("1.1.1.1:80").ok()?;
    match sock.local_addr().ok()?.ip() {
        IpAddr::V4(v4) if !v4.is_loopback() && !v4.is_link_local() && !v4.is_unspecified() => {
            Some(v4)
        }
        _ => None,
    }
}

/// Returns physical LAN IPv4 addresses prioritized with the OS default-route address first,
/// filtering out VMware/VirtualBox/Hyper-V/WSL/VPN virtual interfaces whenever physical NICs exist.
pub fn get_local_lan_ipv4s() -> Vec<Ipv4Addr> {
    let Ok(addrs) = if_addrs::get_if_addrs() else {
        return detect_default_route_ipv4().into_iter().collect();
    };

    let default_ip = detect_default_route_ipv4();
    let mut physical = Vec::new();
    let mut fallback = Vec::new();

    for iface in addrs {
        if iface.is_loopback() {
            continue;
        }
        if let IpAddr::V4(v4) = iface.ip() {
            if v4.is_link_local() || v4.is_unspecified() {
                continue;
            }
            if is_virtual_interface_name(&iface.name) {
                fallback.push(v4);
            } else if !physical.contains(&v4) {
                physical.push(v4);
            }
        }
    }

    let mut result = if !physical.is_empty() {
        physical
    } else {
        fallback
    };

    if let Some(def) = default_ip {
        result.retain(|ip| *ip != def);
        result.insert(0, def);
    }

    result
}

/// Returns IPv4 addresses belonging to virtual/VPN adapters so mDNS can exclude them.
pub fn get_virtual_interface_ips() -> Vec<IpAddr> {
    let Ok(addrs) = if_addrs::get_if_addrs() else {
        return vec![];
    };
    let default_ip = detect_default_route_ipv4();
    let mut out = Vec::new();
    for iface in addrs {
        if iface.is_loopback() {
            continue;
        }
        if is_virtual_interface_name(&iface.name) {
            let ip = iface.ip();
            if default_ip.map(IpAddr::V4) != Some(ip) && !out.contains(&ip) {
                out.push(ip);
            }
        }
    }
    out
}

pub fn get_local_lan_ips() -> Vec<String> {
    get_local_lan_ipv4s()
        .into_iter()
        .map(|ip| ip.to_string())
        .collect()
}

pub fn probe_radio_status(listening_port: u16) -> RadioStatus {
    let local_ips = get_local_lan_ips();
    let wifi_lan_enabled = !local_ips.is_empty();
    let (bluetooth_present, bluetooth_enabled) = probe_bluetooth_hint();

    RadioStatus {
        bluetooth_present,
        bluetooth_enabled,
        wifi_lan_enabled,
        ble_extended_advertising: bluetooth_enabled,
        local_ips,
        listening_port,
    }
}

fn probe_bluetooth_hint() -> (bool, bool) {
    #[cfg(target_os = "linux")]
    {
        let present = std::path::Path::new("/sys/class/bluetooth").exists()
            && std::fs::read_dir("/sys/class/bluetooth")
                .map(|mut d| d.next().is_some())
                .unwrap_or(false);
        (present, present)
    }
    #[cfg(not(target_os = "linux"))]
    {
        (true, true)
    }
}

pub fn collect_system_health(listening_port: u16) -> SystemHealth {
    let radio = probe_radio_status(listening_port);
    SystemHealth {
        bluetooth_present: radio.bluetooth_present,
        bluetooth_disabled: !radio.bluetooth_enabled,
        lan_disabled: !radio.wifi_lan_enabled,
        firewall_warning: false,
        notifications_disabled: false,
        focus_assist_active: false,
        admin_mode: false,
        os_name: std::env::consts::OS.to_string(),
        os_version: std::env::consts::ARCH.to_string(),
        app_version: APP_VERSION.to_string(),
    }
}

/// Generates a diagnostics dump matching `nearby_share_dump.%Y-%m-%d-%H-%M-%S.log`
/// observed in `nearby_share.exe`.
pub fn generate_dump_report(
    settings: &AppSettings,
    radio: &RadioStatus,
    discovered_count: usize,
    active_transfers: usize,
    signed_in_email: Option<&str>,
    cert_count: usize,
    binding_count: usize,
) -> String {
    let now = Utc::now().format("%Y-%m-%d %H:%M:%S UTC");
    format!(
        "Nearby Share Diagnostic Dump\n\
         Time: {now}\n\
         NearbyShare version: {APP_VERSION}\n\
         OS: {} ({})\n\
         Device Name: {}\n\
         Visibility: {:?}\n\
         Save Path: {}\n\
         Analytics Enabled: {}\n\
         Account: {}\n\
         Public Certificates Cached: {cert_count}\n\
         Sync Bindings: {binding_count}\n\
         Radio Status:\n\
           Wi-Fi/LAN Enabled: {}\n\
           Local IPs: {:?}\n\
           TCP Listening Port: {}\n\
           Bluetooth Present: {}\n\
           Bluetooth Enabled: {}\n\
         Runtime:\n\
           Discovered ShareTargets: {discovered_count}\n\
           Active Transfers: {active_transfers}\n",
        std::env::consts::OS,
        std::env::consts::ARCH,
        settings.device_name,
        settings.visibility,
        settings.custom_save_path,
        settings.analytics_enabled,
        if signed_in_email.is_some() {
            "Signed in"
        } else {
            "Signed out"
        },
        radio.wifi_lan_enabled,
        radio.local_ips,
        radio.listening_port,
        radio.bluetooth_present,
        radio.bluetooth_enabled,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::storage::AppStorage;

    #[test]
    fn system_health_and_dump_include_app_version() {
        let health = collect_system_health(12345);
        assert_eq!(health.app_version, APP_VERSION);
        assert!(!health.os_name.is_empty());

        let tmp = tempfile::tempdir().unwrap();
        let storage = AppStorage::open(Some(tmp.path().to_path_buf()));
        let settings = storage.load_settings();
        let radio = probe_radio_status(12345);
        let dump = generate_dump_report(&settings, &radio, 3, 0, Some("user@example.com"), 2, 1);
        assert!(dump.contains(APP_VERSION));
        assert!(dump.contains("Account: Signed in"));
        assert!(!dump.contains("user@example.com"));
        assert!(dump.contains("TCP Listening Port: 12345"));
    }
}
