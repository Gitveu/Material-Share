use std::net::{IpAddr, Ipv4Addr, UdpSocket};

use chrono::Utc;

use crate::models::{AppSettings, RadioStatus, SystemHealth};

pub const APP_VERSION: &str = env!("CARGO_PKG_VERSION");

const VIRTUAL_IFACE_SUBSTRINGS: &[&str] = &[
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
    "radmin",
    "nordlynx",
    "npcap",
    "loopback",
    "virbr",
    "br-",
];

const VIRTUAL_IFACE_PREFIXES: &[&str] = &["wg", "utun", "tun", "tap"];

fn is_virtual_interface_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    VIRTUAL_IFACE_SUBSTRINGS.iter().any(|p| lower.contains(p))
        || VIRTUAL_IFACE_PREFIXES
            .iter()
            .any(|p| lower.starts_with(p))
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

/// Returns all IP addresses assigned to any interface on this host (used to filter out
/// self-hosted services such as official Google Quick Share running on the same PC).
pub fn get_all_local_ips() -> Vec<IpAddr> {
    let mut out = Vec::new();
    if let Ok(addrs) = if_addrs::get_if_addrs() {
        for iface in addrs {
            let ip = iface.ip();
            if !out.contains(&ip) {
                out.push(ip);
            }
        }
    }
    if let Some(def) = detect_default_route_ipv4() {
        let ip = IpAddr::V4(def);
        if !out.contains(&ip) {
            out.push(ip);
        }
    }
    out
}

/// Detects the Linux desktop environment from standard XDG/session variables.
pub fn detect_linux_desktop_environment() -> Option<String> {
    #[cfg(target_os = "linux")]
    {
        let xdg = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
        let session = std::env::var("DESKTOP_SESSION").unwrap_or_default();
        let combined = format!("{xdg} {session}").to_ascii_lowercase();
        if combined.contains("kde")
            || combined.contains("plasma")
            || std::env::var_os("KDE_FULL_SESSION").is_some()
        {
            return Some("KDE".to_string());
        }
        if combined.contains("gnome")
            || combined.contains("ubuntu")
            || combined.contains("pantheon")
            || combined.contains("cinnamon")
        {
            return Some("GNOME".to_string());
        }
        if combined.contains("hyprland")
            || std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
        {
            return Some("Hyprland".to_string());
        }
        let raw = if !xdg.trim().is_empty() {
            xdg.trim().to_string()
        } else {
            session.trim().to_string()
        };
        if raw.is_empty() {
            Some("Unsupported".to_string())
        } else {
            Some(format!("Unsupported ({raw})"))
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        None
    }
}

#[derive(Debug, Clone, Default)]
pub struct BluetoothAdapterInfo {
    pub present: bool,
    pub enabled: bool,
    pub extended_advertising: bool,
    pub mac_address: Option<[u8; 6]>,
}

pub fn format_bt_mac(mac: [u8; 6]) -> String {
    format!(
        "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
        mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]
    )
}

pub fn parse_bt_mac(s: &str) -> Option<[u8; 6]> {
    let parts: Vec<&str> = s.trim().split(':').collect();
    if parts.len() != 6 {
        return None;
    }
    let mut out = [0u8; 6];
    for (i, part) in parts.iter().enumerate() {
        out[i] = u8::from_str_radix(part, 16).ok()?;
    }
    if out == [0u8; 6] {
        return None;
    }
    Some(out)
}

pub fn local_bluetooth_mac() -> Option<[u8; 6]> {
    probe_bluetooth_adapter().mac_address
}

pub fn probe_radio_status(listening_port: u16) -> RadioStatus {
    let local_ips = get_local_lan_ips();
    let wifi_lan_enabled = !local_ips.is_empty();
    let bt = probe_bluetooth_adapter();

    RadioStatus {
        bluetooth_present: bt.present,
        bluetooth_enabled: bt.enabled,
        wifi_lan_enabled,
        ble_extended_advertising: bt.extended_advertising,
        local_ips,
        listening_port,
    }
}

pub fn probe_bluetooth_adapter() -> BluetoothAdapterInfo {
    #[cfg(target_os = "windows")]
    {
        // Run WinRT async `.get()` on a fresh MTA worker thread with a strict timeout
        // so an unresponsive Bluetooth stack can never block FFI or UI calls.
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            use windows::Devices::{Bluetooth::BluetoothAdapter, Radios::RadioState};
            let info = (|| {
                let adapter = BluetoothAdapter::GetDefaultAsync().ok()?.get().ok()?;
                let raw_mac = adapter.BluetoothAddress().unwrap_or(0);
                let mac_address = if raw_mac != 0 {
                    let b = raw_mac.to_be_bytes();
                    Some([b[2], b[3], b[4], b[5], b[6], b[7]])
                } else {
                    None
                };
                let extended_advertising = adapter.IsExtendedAdvertisingSupported().unwrap_or(false);
                let enabled = adapter
                    .GetRadioAsync()
                    .ok()
                    .and_then(|r| r.get().ok())
                    .and_then(|radio| radio.State().ok())
                    .map(|st| st == RadioState::On)
                    .unwrap_or(true);
                Some(BluetoothAdapterInfo {
                    present: true,
                    enabled,
                    extended_advertising,
                    mac_address,
                })
            })()
            .unwrap_or_default();
            let _ = tx.send(info);
        });
        rx.recv_timeout(std::time::Duration::from_millis(1200))
            .unwrap_or_default()
    }
    #[cfg(target_os = "linux")]
    {
        let bt_dir = std::path::Path::new("/sys/class/bluetooth");
        let Ok(entries) = std::fs::read_dir(bt_dir) else {
            return BluetoothAdapterInfo::default();
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            if !name_str.starts_with("hci") {
                continue;
            }
            let hci_path = entry.path();
            let mac_address = std::fs::read_to_string(hci_path.join("address"))
                .ok()
                .and_then(|s| parse_bt_mac(&s));
            let mut enabled = true;
            if let Ok(sub) = std::fs::read_dir(&hci_path) {
                for rf in sub.flatten() {
                    if rf.file_name().to_string_lossy().starts_with("rfkill") {
                        if let Ok(st) = std::fs::read_to_string(rf.path().join("state")) {
                            enabled = st.trim() == "1";
                        }
                    }
                }
            }
            return BluetoothAdapterInfo {
                present: true,
                enabled,
                extended_advertising: enabled,
                mac_address,
            };
        }
        BluetoothAdapterInfo::default()
    }
    #[cfg(target_os = "macos")]
    {
        let mut present = false;
        let mut enabled = false;
        let mut mac_address = None;

        if let Ok(out) = std::process::Command::new("system_profiler")
            .arg("SPBluetoothDataType")
            .output()
        {
            if out.status.success() {
                let text = String::from_utf8_lossy(&out.stdout);
                for line in text.lines() {
                    let trimmed = line.trim();
                    if let Some(rest) = trimmed.strip_prefix("Address:") {
                        if let Some(mac) = parse_bt_mac(&rest.trim().replace('-', ":")) {
                            mac_address = Some(mac);
                            present = true;
                        }
                    } else if let Some(rest) = trimmed.strip_prefix("State:") {
                        present = true;
                        let val = rest.trim().to_ascii_lowercase();
                        enabled = val == "attrib_on" || val == "on" || val == "true";
                    }
                }
            }
        }

        if !present {
            let out = std::process::Command::new("defaults")
                .args([
                    "read",
                    "/Library/Preferences/com.apple.Bluetooth",
                    "ControllerPowerState",
                ])
                .output()
                .ok();
            enabled = out
                .as_ref()
                .map(|o| String::from_utf8_lossy(&o.stdout).trim() == "1")
                .unwrap_or(false);
            present = enabled;
        }

        BluetoothAdapterInfo {
            present,
            enabled,
            extended_advertising: false,
            mac_address,
        }
    }
    #[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
    {
        BluetoothAdapterInfo::default()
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
#[allow(clippy::too_many_arguments)]
pub fn generate_dump_report(
    settings: &AppSettings,
    radio: &RadioStatus,
    discovered_count: usize,
    active_transfers: usize,
    signed_in_email: Option<&str>,
    cert_count: usize,
    mdns_backend: &str,
) -> String {
    let now = Utc::now().format("%Y-%m-%d %H:%M:%S UTC");
    let de_line = detect_linux_desktop_environment()
        .map(|de| format!("Desktop Environment: {de}\n"))
        .unwrap_or_default();
    format!(
        "Material Share Diagnostic Dump\n\
         Time: {now}\n\
         Version: {APP_VERSION}\n\
         OS: {} ({})\n\
         {de_line}\
         Device Name: {}\n\
         Visibility: {:?}\n\
         Save Path: {}\n\
         Analytics Enabled: {}\n\
         Account: {}\n\
         Public Certificates Cached: {cert_count}\n\
         Radio Status:\n\
           Wi-Fi/LAN Enabled: {}\n\
           Local IPs: {:?}\n\
           TCP Listening Port: {}\n\
           mDNS Backend: {mdns_backend}\n\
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
        let dump = generate_dump_report(
            &settings,
            &radio,
            3,
            0,
            Some("user@example.com"),
            2,
            "mdns-sd",
        );
        assert!(dump.contains(APP_VERSION));
        assert!(dump.contains("Account: Signed in"));
        assert!(!dump.contains("user@example.com"));
        assert!(dump.contains("TCP Listening Port: 12345"));
        assert!(dump.contains("mDNS Backend: mdns-sd"));
    }

    #[test]
    fn virtual_interface_matching_avoids_false_positives() {
        assert!(is_virtual_interface_name("wg0"));
        assert!(is_virtual_interface_name("tun0"));
        assert!(is_virtual_interface_name("docker0"));
        assert!(is_virtual_interface_name("vEthernet (WSL)"));
        assert!(!is_virtual_interface_name("wlp0s20f3"));
        assert!(!is_virtual_interface_name("wlan0"));
        assert!(!is_virtual_interface_name("enp5s0"));
    }
}
