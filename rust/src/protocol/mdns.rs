use std::{collections::HashMap, net::IpAddr};

use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

use crate::{
    diagnostics::{get_local_lan_ipv4s, get_virtual_interface_ips},
    protocol::endpoint_info::{EndpointInfo, MDNS_SERVICE_TYPE},
};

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
}

impl MdnsManager {
    pub fn new(local_endpoint_id: String) -> Self {
        let daemon = match ServiceDaemon::new() {
            Ok(d) => {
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
        };
        Self {
            daemon,
            advertised_fullname: None,
            local_endpoint_id,
        }
    }

    pub fn is_available(&self) -> bool {
        self.daemon.is_some()
    }

    pub fn start_advertising(&mut self, endpoint_info: &EndpointInfo, port: u16) -> Result<(), String> {
        if self.daemon.is_none() {
            return Err("mDNS daemon unavailable".into());
        }
        self.stop_advertising();
        let Some(daemon) = &self.daemon else {
            return Err("mDNS daemon unavailable".into());
        };

        let instance_name = endpoint_info.encode_instance_name();
        let txt_n = endpoint_info.encode_txt_n();

        let host_base = hostname::get()
            .ok()
            .and_then(|s| s.into_string().ok())
            .unwrap_or_else(|| "nearby-host".to_string());
        let host_clean: String = host_base
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
            .collect();
        let host_name = format!(
            "{}.local.",
            if host_clean.is_empty() {
                "nearby-host"
            } else {
                &host_clean
            }
        );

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
        if let (Some(daemon), Some(fullname)) = (&self.daemon, self.advertised_fullname.take()) {
            let _ = daemon.unregister(&fullname);
            debug!("mDNS advertising stopped: {fullname}");
        }
    }

    pub fn start_browsing(&self) -> Result<mpsc::UnboundedReceiver<MdnsDiscoveryEvent>, String> {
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
                            let instance_name = fullname
                                .strip_suffix(&format!(".{MDNS_SERVICE_TYPE}"))
                                .unwrap_or(&fullname);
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
                            let ip = info
                                .get_addresses_v4()
                                .into_iter()
                                .next()
                                .map(|v4| IpAddr::V4(*v4))
                                .or_else(|| info.get_addresses().iter().copied().next());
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

    pub fn stop_browsing(&self) {
        if let Some(daemon) = &self.daemon {
            let _ = daemon.stop_browse(MDNS_SERVICE_TYPE);
        }
    }
}

impl Drop for MdnsManager {
    fn drop(&mut self) {
        self.stop_advertising();
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
    }
}
