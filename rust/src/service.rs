use std::{
    collections::{HashMap, VecDeque},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicI64, Ordering},
        Arc, Mutex,
    },
};

use chrono::Utc;
use rand::{rngs::OsRng, Rng};
use tokio::{
    net::TcpListener,
    runtime::Runtime,
    sync::{mpsc, oneshot},
    task::JoinHandle,
    time::{sleep, Duration},
};
use tracing::{error, info, warn};

use crate::{
    cloud::{
        oauth::{refresh_access_token, start_pkce_login, OAuthClientConfig, StoredOAuthTokens},
        rpc::NearbyIdentityClient,
    },
    crypto::certificates::{PrivateCertificate, PublicCertificate},
    diagnostics::{
        collect_system_health, format_bt_mac, generate_dump_report, parse_bt_mac,
        probe_radio_status,
    },
    models::{
        AccountInfo, AppSettings, Attachment, CoreEvent, DeviceType, FileType, RadioStatus,
        SendRequest, ShareTarget, SystemHealth, TransferHistoryItem, TransferMetadata,
        TransferStatus, Visibility,
    },
    protocol::{
        ble::BleManager,
        bluetooth::{connect_rfcomm, BluetoothRfcommServer},
        endpoint_info::{generate_endpoint_id, EndpointInfo, SharingAdvertisement},
        mdns::{MdnsDiscoveryEvent, MdnsManager},
        qr::{QrCodeSession, QrSessionRole},
        session::{
            handle_incoming_session, handle_incoming_session_on_stream, run_outgoing_session,
            run_outgoing_session_on_stream, IncomingSessionConfig, LocalDecision,
            OutgoingSessionConfig, SessionEvent,
        },
    },
    storage::{AppStorage, CertificateStoreData},
};

struct ActiveSessionControl {
    decision_tx: Option<oneshot::Sender<LocalDecision>>,
    cancel_tx: Option<oneshot::Sender<()>>,
}

struct CoreState {
    settings: AppSettings,
    tokens: Option<StoredOAuthTokens>,
    certs: CertificateStoreData,
    history: Vec<TransferHistoryItem>,
    discovered_targets: HashMap<i64, ShareTarget>,
    discovered_endpoints: HashMap<i64, EndpointInfo>,
    target_public_certs: HashMap<i64, PublicCertificate>,
    fullname_to_target_id: HashMap<String, i64>,
    active_transfers: HashMap<i64, TransferMetadata>,
    session_controls: HashMap<i64, ActiveSessionControl>,
    events: VecDeque<CoreEvent>,
    send_surface_registered: bool,
    receive_surface_registered: bool,
    active_qr: Option<QrCodeSession>,
    listening_port: u16,
    local_endpoint_id: String,
    high_vis_cancel: Option<oneshot::Sender<()>>,
}

pub struct NearbyService {
    runtime: Runtime,
    storage: Arc<AppStorage>,
    state: Arc<Mutex<CoreState>>,
    mdns: Arc<Mutex<MdnsManager>>,
    ble: Arc<Mutex<BleManager>>,
    next_target_id: Arc<AtomicI64>,
    server_task: Mutex<Option<JoinHandle<()>>>,
    rfcomm_server: Arc<Mutex<Option<BluetoothRfcommServer>>>,
    rfcomm_task: Mutex<Option<JoinHandle<()>>>,
    browser_task: Mutex<Option<JoinHandle<()>>>,
    event_bridge_tx: mpsc::UnboundedSender<SessionEvent>,
}

impl NearbyService {
    pub fn start(custom_data_dir: Option<PathBuf>) -> Result<Self, String> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("nearby-core")
            .build()
            .map_err(|e| format!("failed to build tokio runtime: {e}"))?;

        let storage = Arc::new(AppStorage::open(custom_data_dir));
        let mut settings = storage.load_settings();
        let tokens = storage.load_oauth_tokens();
        let mut certs = storage.load_certificates();
        let history = storage.load_history();

        // Ensure valid private certificates exist
        ensure_private_certificates(
            &mut certs,
            &settings.device_name,
            tokens.as_ref().map(|t| &t.account),
        );
        let _ = storage.save_certificates(&certs);

        // Expire stale temporary high-visibility if app restarted after expiration
        if let Some(exp) = settings.high_visibility_expiration_ms {
            if Utc::now().timestamp_millis() >= exp {
                settings.visibility = settings.fallback_visibility;
                settings.high_visibility_expiration_ms = None;
                let _ = storage.save_settings(&settings);
            }
        }

        let local_endpoint_id = generate_endpoint_id();

        // Bind TCP listener on ephemeral port
        let listener = runtime
            .block_on(TcpListener::bind("0.0.0.0:0"))
            .map_err(|e| format!("failed to bind Quick Share TCP listener: {e}"))?;
        let listening_port = listener
            .local_addr()
            .map_err(|e| e.to_string())?
            .port();

        let state = Arc::new(Mutex::new(CoreState {
            settings,
            tokens,
            certs,
            history,
            discovered_targets: HashMap::new(),
            discovered_endpoints: HashMap::new(),
            target_public_certs: HashMap::new(),
            fullname_to_target_id: HashMap::new(),
            active_transfers: HashMap::new(),
            session_controls: HashMap::new(),
            events: VecDeque::new(),
            send_surface_registered: false,
            receive_surface_registered: false,
            active_qr: None,
            listening_port,
            local_endpoint_id: local_endpoint_id.clone(),
            high_vis_cancel: None,
        }));

        let mdns = Arc::new(Mutex::new(MdnsManager::new(local_endpoint_id)));
        let ble = Arc::new(Mutex::new(BleManager::new()));
        let next_target_id = Arc::new(AtomicI64::new(1000));
        let (event_bridge_tx, mut event_bridge_rx) = mpsc::unbounded_channel::<SessionEvent>();

        // Bridge session events into CoreState + transfer history
        {
            let state_ev = Arc::clone(&state);
            let storage_ev = Arc::clone(&storage);
            runtime.spawn(async move {
                while let Some(ev) = event_bridge_rx.recv().await {
                    let mut st = state_ev.lock().unwrap();
                    match ev {
                        SessionEvent::IncomingRequest { target, metadata } => {
                            st.active_transfers.insert(target.id, metadata.clone());
                            st.events.push_back(CoreEvent::IncomingTarget { target, metadata });
                        }
                        SessionEvent::TransferUpdate { target, metadata } => {
                            if metadata.is_final_status {
                                st.active_transfers.remove(&target.id);
                                st.session_controls.remove(&target.id);
                                let item = TransferHistoryItem {
                                    id: uuid::Uuid::new_v4().to_string(),
                                    timestamp_ms: Utc::now().timestamp_millis(),
                                    is_incoming: target.is_incoming,
                                    peer_name: target.device_name.clone(),
                                    peer_device_type: target.device_type,
                                    status: metadata.status,
                                    total_bytes: metadata.total_bytes,
                                    destination_directory: metadata.destination_directory.clone(),
                                    attachments: metadata.attachments.clone(),
                                };
                                st.history.insert(0, item.clone());
                                st.history.truncate(200);
                                let _ = storage_ev.save_history(&st.history);
                                st.events.push_back(CoreEvent::HistoryUpdated { item });
                            } else {
                                st.active_transfers.insert(target.id, metadata.clone());
                            }
                            st.events
                                .push_back(CoreEvent::TransferUpdate { target, metadata });
                        }
                    }
                }
            });
        }

        // Spawn incoming TCP accept loop
        let server_task = {
            let state_srv = Arc::clone(&state);
            let next_id = Arc::clone(&next_target_id);
            let bridge_tx = event_bridge_tx.clone();
            runtime.spawn(async move {
                info!("Quick Share TCP server listening on port {listening_port}");
                loop {
                    match listener.accept().await {
                        Ok((stream, _peer)) => {
                            let target_id = next_id.fetch_add(1, Ordering::Relaxed);
                            let (decision_tx, decision_rx) = oneshot::channel();
                            let (cancel_tx, cancel_rx) = oneshot::channel();

                            let cfg = {
                                let mut st = state_srv.lock().unwrap();
                                if st.settings.visibility == Visibility::NoOne
                                    && st.active_qr.is_none()
                                {
                                    continue;
                                }
                                st.session_controls.insert(
                                    target_id,
                                    ActiveSessionControl {
                                        decision_tx: Some(decision_tx),
                                        cancel_tx: Some(cancel_tx),
                                    },
                                );
                                IncomingSessionConfig {
                                    local_endpoint_id: st.local_endpoint_id.clone(),
                                    local_device_name: st.settings.device_name.clone(),
                                    local_visibility: st.settings.visibility,
                                    save_dir: PathBuf::from(&st.settings.custom_save_path),
                                    organize_by_device: st.settings.organize_by_device,
                                    auto_accept_self_share: st.settings.auto_accept_self_share,
                                    private_certs: st.certs.private_certs.clone(),
                                    public_certs: st.certs.public_certs.clone(),
                                    active_qr: st
                                        .active_qr
                                        .as_ref()
                                        .filter(|q| q.role == QrSessionRole::Receiver)
                                        .cloned(),
                                }
                            };

                            let tx = bridge_tx.clone();
                            let state_cleanup = Arc::clone(&state_srv);
                            tokio::spawn(async move {
                                if let Err(e) = handle_incoming_session(
                                    stream,
                                    target_id,
                                    cfg,
                                    tx,
                                    decision_rx,
                                    cancel_rx,
                                )
                                .await
                                {
                                    warn!("incoming session {target_id} ended with error: {e}");
                                    let mut st = state_cleanup.lock().unwrap();
                                    st.active_transfers.remove(&target_id);
                                    st.session_controls.remove(&target_id);
                                }
                            });
                        }
                        Err(e) => {
                            error!("TCP accept error: {e}");
                            sleep(Duration::from_millis(200)).await;
                        }
                    }
                }
            })
        };

        // Start incoming Bluetooth Classic RFCOMM server on a detached OS thread so neither
        // FFI startup nor `tokio::Runtime::drop` can ever block on the OS Bluetooth stack.
        let rfcomm_server: Arc<Mutex<Option<BluetoothRfcommServer>>> = Arc::new(Mutex::new(None));
        let rfcomm_task = {
            let rt_handle = runtime.handle().clone();
            let state_bt = Arc::clone(&state);
            let bridge_bt = event_bridge_tx.clone();
            let next_id_bt = Arc::clone(&next_target_id);
            let rfcomm_slot = Arc::clone(&rfcomm_server);
            runtime.spawn(async move {
                let (init_tx, init_rx) = oneshot::channel();
                std::thread::Builder::new()
                    .name("bt-rfcomm-init".into())
                    .spawn(move || {
                        let res = BluetoothRfcommServer::start(rt_handle);
                        let _ = init_tx.send(res);
                    })
                    .ok();
                let (srv, mut rx) = match init_rx.await {
                    Ok(Ok(pair)) => pair,
                    Ok(Err(e)) => {
                        info!("Bluetooth Classic RFCOMM server unavailable: {e}");
                        return;
                    }
                    Err(_) => {
                        return;
                    }
                };
                *rfcomm_slot.lock().unwrap() = Some(srv);
                while let Some(conn) = rx.recv().await {
                    let target_id = next_id_bt.fetch_add(1, Ordering::Relaxed);
                    let (decision_tx, decision_rx) = oneshot::channel();
                    let (cancel_tx, cancel_rx) = oneshot::channel();
                    let cfg = {
                        let mut st = state_bt.lock().unwrap();
                        if st.settings.visibility == Visibility::NoOne && st.active_qr.is_none() {
                            continue;
                        }
                        st.session_controls.insert(
                            target_id,
                            ActiveSessionControl {
                                decision_tx: Some(decision_tx),
                                cancel_tx: Some(cancel_tx),
                            },
                        );
                        IncomingSessionConfig {
                            local_endpoint_id: st.local_endpoint_id.clone(),
                            local_device_name: st.settings.device_name.clone(),
                            local_visibility: st.settings.visibility,
                            save_dir: PathBuf::from(&st.settings.custom_save_path),
                            organize_by_device: st.settings.organize_by_device,
                            auto_accept_self_share: st.settings.auto_accept_self_share,
                            private_certs: st.certs.private_certs.clone(),
                            public_certs: st.certs.public_certs.clone(),
                            active_qr: st
                                .active_qr
                                .as_ref()
                                .filter(|q| q.role == QrSessionRole::Receiver)
                                .cloned(),
                        }
                    };
                    let tx = bridge_bt.clone();
                    let state_cleanup = Arc::clone(&state_bt);
                    tokio::spawn(async move {
                        if let Err(e) = handle_incoming_session_on_stream(
                            conn.stream,
                            conn.peer_mac,
                            None,
                            "BLUETOOTH",
                            target_id,
                            cfg,
                            tx,
                            decision_rx,
                            cancel_rx,
                        )
                        .await
                        {
                            warn!(
                                "incoming Bluetooth session {target_id} ended with error: {e}"
                            );
                            let mut st = state_cleanup.lock().unwrap();
                            st.active_transfers.remove(&target_id);
                            st.session_controls.remove(&target_id);
                        }
                    });
                }
            })
        };

        let svc = Self {
            runtime,
            storage,
            state,
            mdns,
            ble,
            next_target_id,
            server_task: Mutex::new(Some(server_task)),
            rfcomm_server,
            rfcomm_task: Mutex::new(Some(rfcomm_task)),
            browser_task: Mutex::new(None),
            event_bridge_tx,
        };

        // Start advertising if visibility != NoOne
        svc.refresh_advertising();
        // Start passive BLE Fast Initiation (0xFE2C) watcher if enabled in settings
        svc.refresh_fast_initiation_watcher();
        // Auto-sync certificates with nearby.googleapis.com when already signed in
        if svc.state.lock().unwrap().tokens.is_some() {
            svc.spawn_cloud_sync();
        }
        Ok(svc)
    }

    pub fn poll_events(&self) -> Vec<CoreEvent> {
        let mut st = self.state.lock().unwrap();
        st.events.drain(..).collect()
    }

    pub fn get_settings(&self) -> AppSettings {
        self.state.lock().unwrap().settings.clone()
    }

    pub fn update_settings(&self, mut new_settings: AppSettings) -> Result<AppSettings, String> {
        if new_settings.device_name.trim().is_empty() {
            return Err("Device name cannot be empty".into());
        }
        if new_settings.device_name.len() > 64 {
            new_settings.device_name.truncate(64);
        }
        let should_sync = {
            let mut st = self.state.lock().unwrap();
            let name_changed = st.settings.device_name != new_settings.device_name;
            st.settings = new_settings.clone();
            if name_changed {
                let account = st.tokens.as_ref().map(|t| t.account.clone());
                regenerate_private_certificates(
                    &mut st.certs,
                    &new_settings.device_name,
                    account.as_ref(),
                );
                let _ = self.storage.save_certificates(&st.certs);
            }
            self.storage.save_settings(&st.settings)?;
            let settings_snapshot = st.settings.clone();
            st.events.push_back(CoreEvent::SettingsChanged {
                settings: settings_snapshot,
            });
            name_changed && st.tokens.is_some()
        };
        self.refresh_advertising();
        self.refresh_fast_initiation_watcher();
        if should_sync {
            self.spawn_cloud_sync();
        }
        Ok(new_settings)
    }

    pub fn set_device_name(&self, name: String) -> Result<AppSettings, String> {
        let mut settings = self.get_settings();
        settings.device_name = name.trim().to_string();
        self.update_settings(settings)
    }

    pub fn set_custom_save_path(&self, path: String) -> Result<AppSettings, String> {
        if path.trim().is_empty() {
            return Err("Save path cannot be empty".into());
        }
        std::fs::create_dir_all(&path).map_err(|e| format!("Invalid save directory: {e}"))?;
        let mut settings = self.get_settings();
        settings.custom_save_path = path;
        self.update_settings(settings)
    }

    pub fn set_visibility(
        &self,
        visibility: Visibility,
        temporary_duration_secs: Option<u64>,
    ) -> Result<AppSettings, String> {
        let (settings_out, prev_cancel) = {
            let mut st = self.state.lock().unwrap();
            let prev_cancel = st.high_vis_cancel.take();

            if let Some(secs) = temporary_duration_secs {
                if visibility == Visibility::Everyone {
                    if st.settings.visibility != Visibility::Everyone {
                        st.settings.fallback_visibility = st.settings.visibility;
                    }
                    let exp = Utc::now().timestamp_millis() + (secs as i64) * 1000;
                    st.settings.visibility = Visibility::Everyone;
                    st.settings.high_visibility_expiration_ms = Some(exp);
                    st.events.push_back(CoreEvent::HighVisibilityChanged {
                        enabled: true,
                        expiration_ms: Some(exp),
                    });
                } else {
                    st.settings.visibility = visibility;
                    st.settings.high_visibility_expiration_ms = None;
                    st.events.push_back(CoreEvent::HighVisibilityChanged {
                        enabled: false,
                        expiration_ms: None,
                    });
                }
            } else {
                st.settings.visibility = visibility;
                st.settings.high_visibility_expiration_ms = None;
                if visibility != Visibility::Everyone {
                    st.settings.fallback_visibility = visibility;
                }
                st.events.push_back(CoreEvent::HighVisibilityChanged {
                    enabled: visibility == Visibility::Everyone,
                    expiration_ms: None,
                });
            }

            self.storage.save_settings(&st.settings)?;
            let settings_snapshot = st.settings.clone();
            st.events.push_back(CoreEvent::SettingsChanged {
                settings: settings_snapshot,
            });
            (st.settings.clone(), prev_cancel)
        };

        if let Some(tx) = prev_cancel {
            let _ = tx.send(());
        }

        if let Some(secs) = temporary_duration_secs {
            if visibility == Visibility::Everyone {
                let (cancel_tx, cancel_rx) = oneshot::channel();
                {
                    self.state.lock().unwrap().high_vis_cancel = Some(cancel_tx);
                }
                let state_clone = Arc::clone(&self.state);
                let storage_clone = Arc::clone(&self.storage);
                let mdns_clone = Arc::clone(&self.mdns);
                let ble_clone = Arc::clone(&self.ble);
                self.runtime.spawn(async move {
                    tokio::select! {
                        _ = cancel_rx => {}
                        _ = sleep(Duration::from_secs(secs)) => {
                            let (ep_info, port, should_adv) = {
                                let mut st = state_clone.lock().unwrap();
                                st.settings.visibility = st.settings.fallback_visibility;
                                st.settings.high_visibility_expiration_ms = None;
                                let _ = storage_clone.save_settings(&st.settings);
                                st.events.push_back(CoreEvent::HighVisibilityChanged {
                                    enabled: false,
                                    expiration_ms: None,
                                });
                                let settings_snapshot = st.settings.clone();
                                st.events.push_back(CoreEvent::SettingsChanged {
                                    settings: settings_snapshot,
                                });
                                (build_local_endpoint_info(&st), st.listening_port, st.settings.visibility.is_advertising())
                            };
                            let mut mdns_guard = mdns_clone.lock().unwrap();
                            let mut ble_guard = ble_clone.lock().unwrap();
                            if should_adv {
                                let _ = mdns_guard.start_advertising(&ep_info, port);
                                ble_guard.start_nearby_advertising(&ep_info);
                            } else {
                                mdns_guard.stop_advertising();
                                ble_guard.stop_nearby_advertising();
                            }
                        }
                    }
                });
            }
        }

        self.refresh_advertising();
        Ok(settings_out)
    }

    pub fn get_radio_status(&self) -> RadioStatus {
        let port = self.state.lock().unwrap().listening_port;
        probe_radio_status(port)
    }

    pub fn get_system_health(&self) -> SystemHealth {
        let port = self.state.lock().unwrap().listening_port;
        collect_system_health(port)
    }

    pub fn register_receive_surface(&self) {
        {
            self.state.lock().unwrap().receive_surface_registered = true;
        }
        self.refresh_advertising();
    }

    pub fn unregister_receive_surface(&self) {
        {
            self.state.lock().unwrap().receive_surface_registered = false;
        }
        self.refresh_advertising();
    }

    pub fn register_send_surface(&self) -> Result<(), String> {
        {
            let mut st = self.state.lock().unwrap();
            if st.send_surface_registered {
                return Ok(());
            }
            st.send_surface_registered = true;
        }

        let rx = self.mdns.lock().unwrap().start_browsing()?;
        // Broadcast silent BLE Fast Initiation (0xFE2C) so nearby Android phones wake up
        // Quick Share discovery, and scan BLE 0xFEF3 for peers reachable via Bluetooth RFCOMM.
        {
            let mut ble_guard = self.ble.lock().unwrap();
            ble_guard.start_fast_initiation(true);
            let state_ble = Arc::clone(&self.state);
            let next_id_ble = Arc::clone(&self.next_target_id);
            ble_guard.start_nearby_scanning(Arc::new(move |peer| {
                let mut st = state_ble.lock().unwrap();
                if !st.send_surface_registered {
                    return;
                }
                if peer.endpoint_info.endpoint_id == st.local_endpoint_id {
                    return;
                }
                // If this endpoint is already discovered over faster Wi-Fi LAN, keep Wi-Fi LAN.
                let already_on_wifi = st.discovered_targets.values().any(|t| {
                    t.endpoint_id == peer.endpoint_info.endpoint_id && t.medium != "BLUETOOTH"
                });
                if already_on_wifi {
                    return;
                }

                let (
                    device_name,
                    full_name,
                    image_url,
                    is_known,
                    for_self_share,
                    matched_cert,
                ) = resolve_target_identity(&peer.endpoint_info, &st.certs.public_certs);

                let cert_mac = matched_cert.as_ref().and_then(|c| {
                    c.try_decrypt_advertisement(
                        &peer.endpoint_info.advertisement.salt,
                        &peer.endpoint_info.advertisement.encrypted_metadata_key,
                    )
                    .ok()
                    .flatten()
                    .and_then(|m| m.bluetooth_mac_address)
                });
                let Some(bt_mac) = peer.bluetooth_mac.or(cert_mac) else {
                    return;
                };

                let ble_key = format!("ble:{}", peer.endpoint_info.endpoint_id);
                let is_update;
                let target_id = if let Some(&existing_id) = st.fullname_to_target_id.get(&ble_key) {
                    is_update = true;
                    existing_id
                } else {
                    is_update = false;
                    let id = next_id_ble.fetch_add(1, Ordering::Relaxed);
                    st.fullname_to_target_id.insert(ble_key, id);
                    id
                };

                let target = ShareTarget {
                    id: target_id,
                    device_name,
                    full_name,
                    image_url,
                    device_id: Some(peer.endpoint_info.endpoint_id.clone()),
                    device_type: peer.endpoint_info.advertisement.device_type,
                    is_known,
                    is_incoming: false,
                    for_self_share,
                    vendor_id: peer.endpoint_info.advertisement.vendor_id,
                    receive_disabled: false,
                    endpoint_id: peer.endpoint_info.endpoint_id.clone(),
                    ip_address: Some(format_bt_mac(bt_mac)),
                    port: None,
                    medium: "BLUETOOTH".into(),
                };

                st.discovered_endpoints
                    .insert(target_id, peer.endpoint_info);
                if let Some(cert) = matched_cert {
                    st.target_public_certs.insert(target_id, cert);
                } else {
                    st.target_public_certs.remove(&target_id);
                }
                st.discovered_targets.insert(target_id, target.clone());
                if is_update {
                    st.events
                        .push_back(CoreEvent::ShareTargetUpdated { target });
                } else {
                    st.events
                        .push_back(CoreEvent::ShareTargetDiscovered { target });
                }
            }));
        }
        let state_clone = Arc::clone(&self.state);
        let next_id = Arc::clone(&self.next_target_id);

        let handle = self.runtime.spawn(async move {
            let mut rx = rx;
            while let Some(ev) = rx.recv().await {
                match ev {
                    MdnsDiscoveryEvent::Resolved {
                        fullname,
                        endpoint_info,
                        ip,
                        port,
                    } => {
                        let mut st = state_clone.lock().unwrap();
                        let (
                            mut device_name,
                            full_name,
                            image_url,
                            mut is_known,
                            for_self_share,
                            matched_cert,
                        ) = resolve_target_identity(&endpoint_info, &st.certs.public_certs);

                        let mut medium = "WIFI_LAN".to_string();
                        // Match QR code TLV type 1 when a remote receiver scanned our QR code
                        if let (Some(qr_tlv), Some(active_qr)) = (
                            endpoint_info.advertisement.qr_code_data.as_deref(),
                            st.active_qr.as_ref().filter(|q| q.role == QrSessionRole::Sender),
                        ) {
                            if let Some(decrypted_name_opt) = active_qr.match_peer_qr_tlv(qr_tlv) {
                                if let Some(decrypted_name) = decrypted_name_opt {
                                    device_name = decrypted_name;
                                }
                                is_known = true;
                                medium = "QR_WIFI_LAN".to_string();
                            }
                        }

                        // If this peer was previously discovered over BLE/Bluetooth, upgrade it by
                        // removing the slower BLE entry now that Wi-Fi LAN is available.
                        let ble_key = format!("ble:{}", endpoint_info.endpoint_id);
                        if let Some(ble_target_id) = st.fullname_to_target_id.remove(&ble_key) {
                            st.discovered_targets.remove(&ble_target_id);
                            st.discovered_endpoints.remove(&ble_target_id);
                            st.target_public_certs.remove(&ble_target_id);
                            st.events.push_back(CoreEvent::ShareTargetLost {
                                target_id: ble_target_id,
                            });
                        }

                        let is_update;
                        let target_id = if let Some(&existing_id) =
                            st.fullname_to_target_id.get(&fullname)
                        {
                            is_update = true;
                            existing_id
                        } else {
                            is_update = false;
                            let id = next_id.fetch_add(1, Ordering::Relaxed);
                            st.fullname_to_target_id.insert(fullname.clone(), id);
                            id
                        };

                        let target = ShareTarget {
                            id: target_id,
                            device_name,
                            full_name,
                            image_url,
                            device_id: Some(endpoint_info.endpoint_id.clone()),
                            device_type: endpoint_info.advertisement.device_type,
                            is_known,
                            is_incoming: false,
                            for_self_share,
                            vendor_id: endpoint_info.advertisement.vendor_id,
                            receive_disabled: false,
                            endpoint_id: endpoint_info.endpoint_id.clone(),
                            ip_address: Some(ip.to_string()),
                            port: Some(port),
                            medium,
                        };

                        st.discovered_endpoints.insert(target_id, endpoint_info);
                        if let Some(cert) = matched_cert {
                            st.target_public_certs.insert(target_id, cert);
                        } else {
                            st.target_public_certs.remove(&target_id);
                        }
                        st.discovered_targets.insert(target_id, target.clone());
                        if is_update {
                            st.events.push_back(CoreEvent::ShareTargetUpdated {
                                target: target.clone(),
                            });
                        } else {
                            st.events.push_back(CoreEvent::ShareTargetDiscovered {
                                target: target.clone(),
                            });
                        }
                    }
                    MdnsDiscoveryEvent::Removed { fullname } => {
                        let mut st = state_clone.lock().unwrap();
                        if let Some(target_id) = st.fullname_to_target_id.remove(&fullname) {
                            st.discovered_targets.remove(&target_id);
                            st.discovered_endpoints.remove(&target_id);
                            st.target_public_certs.remove(&target_id);
                            st.events
                                .push_back(CoreEvent::ShareTargetLost { target_id });
                        }
                    }
                }
            }
        });

        *self.browser_task.lock().unwrap() = Some(handle);
        Ok(())
    }

    pub fn unregister_send_surface(&self) {
        {
            let mut st = self.state.lock().unwrap();
            st.send_surface_registered = false;
            st.discovered_targets.clear();
            st.discovered_endpoints.clear();
            st.target_public_certs.clear();
            st.fullname_to_target_id.clear();
        }
        self.mdns.lock().unwrap().stop_browsing();
        {
            let mut ble_guard = self.ble.lock().unwrap();
            ble_guard.stop_fast_initiation();
            ble_guard.stop_nearby_scanning();
        }
        if let Some(h) = self.browser_task.lock().unwrap().take() {
            h.abort();
        }
    }

    pub fn get_discovered_targets(&self) -> Vec<ShareTarget> {
        self.state
            .lock()
            .unwrap()
            .discovered_targets
            .values()
            .cloned()
            .collect()
    }

    pub fn get_qr_code_url(&self) -> String {
        let qr = QrCodeSession::generate_sender();
        let url = qr.url.clone();
        {
            let mut st = self.state.lock().unwrap();
            st.active_qr = Some(qr);
        }
        // Ensure mDNS browser is active so when Android scans our QR code and starts
        // advertising TLV type 1 (`kQrCode`), we discover it immediately.
        let _ = self.register_send_surface();
        self.refresh_advertising();
        url
    }

    /// Joins a remote sender's Quick Share QR session (`https://quickshare.google/qrcode#key=...`).
    /// Starts advertising our mDNS/BLE service with TLV type 1 (`kQrCode`) derived from the QR key
    /// so the Android sender discovers this PC and initiates the transfer automatically without PIN.
    pub fn send_to_qr_url(
        &self,
        qr_url: &str,
        _file_paths: Vec<String>,
        _text: Option<crate::models::SendTextPayload>,
        _wifi: Option<crate::models::SendWifiPayload>,
    ) -> Result<i64, String> {
        let qr = QrCodeSession::parse_url(qr_url).ok_or_else(|| {
            "Invalid Quick Share QR URL (expected https://quickshare.google/qrcode#key=...)"
                .to_string()
        })?;
        {
            let mut st = self.state.lock().unwrap();
            st.active_qr = Some(qr);
        }
        self.refresh_advertising();
        Ok(0)
    }

    pub fn send_attachments(&self, req: SendRequest) -> Result<(), String> {
        let (attachments, snapshot_guards) = collect_outgoing_attachments(&req)?;
        if attachments.is_empty() {
            return Err("No attachments selected to send".into());
        }

        let (cancel_tx, cancel_rx) = oneshot::channel();
        let cfg = {
            let mut st = self.state.lock().unwrap();
            let target = st
                .discovered_targets
                .get(&req.target_id)
                .cloned()
                .ok_or_else(|| format!("Target {} not found", req.target_id))?;

            st.session_controls.insert(
                req.target_id,
                ActiveSessionControl {
                    decision_tx: None,
                    cancel_tx: Some(cancel_tx),
                },
            );

            let active_qr = if target.medium == "QR_WIFI_LAN" {
                st.active_qr
                    .as_ref()
                    .filter(|q| q.role == QrSessionRole::Sender)
                    .cloned()
            } else {
                None
            };

            let target_public_cert = st.target_public_certs.get(&req.target_id).cloned();

            OutgoingSessionConfig {
                local_endpoint_id: st.local_endpoint_id.clone(),
                local_device_name: st.settings.device_name.clone(),
                local_device_type: DeviceType::Laptop,
                local_visibility: st.settings.visibility,
                target,
                target_public_cert,
                attachments,
                private_certs: st.certs.private_certs.clone(),
                public_certs: st.certs.public_certs.clone(),
                active_qr,
            }
        };

        let tx = self.event_bridge_tx.clone();
        let target_clone = cfg.target.clone();
        let state_err = Arc::clone(&self.state);
        self.runtime.spawn(async move {
            let _snapshot_guards = snapshot_guards;
            let outcome = if cfg.target.medium == "BLUETOOTH" {
                match cfg
                    .target
                    .ip_address
                    .as_deref()
                    .and_then(parse_bt_mac)
                {
                    Some(mac) => match connect_rfcomm(mac).await {
                        Ok(stream) => {
                            run_outgoing_session_on_stream(stream, cfg, tx.clone(), cancel_rx)
                                .await
                                .map_err(|e| e.to_string())
                        }
                        Err(e) => Err(e),
                    },
                    None => Err("Bluetooth target has no valid MAC address".into()),
                }
            } else {
                run_outgoing_session(cfg, tx.clone(), cancel_rx)
                    .await
                    .map_err(|e| e.to_string())
            };
            if let Err(e) = outcome {
                warn!("outgoing session failed: {e}");
                let failed = TransferMetadata {
                    share_target_id: target_clone.id,
                    status: TransferStatus::Failed,
                    progress: 0.0,
                    token: None,
                    is_original: true,
                    is_final_status: true,
                    is_self_share: target_clone.for_self_share,
                    transferred_bytes: 0,
                    total_bytes: 0,
                    transfer_speed: 0,
                    estimated_time_remaining: 0,
                    destination_directory: None,
                    binding_id: None,
                    error_message: Some(e),
                    attachments: vec![],
                };
                let _ = tx.send(SessionEvent::TransferUpdate {
                    target: target_clone.clone(),
                    metadata: failed,
                });
                state_err
                    .lock()
                    .unwrap()
                    .session_controls
                    .remove(&target_clone.id);
            }
        });

        Ok(())
    }

    pub fn accept(&self, target_id: i64) -> Result<(), String> {
        let mut st = self.state.lock().unwrap();
        let ctrl = st
            .session_controls
            .get_mut(&target_id)
            .ok_or_else(|| format!("No pending transfer for target {target_id}"))?;
        if let Some(tx) = ctrl.decision_tx.take() {
            let _ = tx.send(LocalDecision::Accept);
            Ok(())
        } else {
            Err("Transfer already decided".into())
        }
    }

    pub fn reject(&self, target_id: i64) -> Result<(), String> {
        let mut st = self.state.lock().unwrap();
        let ctrl = st
            .session_controls
            .get_mut(&target_id)
            .ok_or_else(|| format!("No pending transfer for target {target_id}"))?;
        if let Some(tx) = ctrl.decision_tx.take() {
            let _ = tx.send(LocalDecision::Reject);
            Ok(())
        } else {
            Err("Transfer already decided".into())
        }
    }

    pub fn cancel(&self, target_id: i64) -> Result<(), String> {
        let mut st = self.state.lock().unwrap();
        if let Some(ctrl) = st.session_controls.remove(&target_id) {
            if let Some(tx) = ctrl.decision_tx {
                let _ = tx.send(LocalDecision::Cancel);
            }
            if let Some(tx) = ctrl.cancel_tx {
                let _ = tx.send(());
            }
            Ok(())
        } else {
            Err(format!("No active transfer for target {target_id}"))
        }
    }

    // ---- Account & Cloud RPCs ----

    pub fn get_current_account(&self) -> Option<AccountInfo> {
        self.state
            .lock()
            .unwrap()
            .tokens
            .as_ref()
            .map(|t| t.account.clone())
    }

    /// Initiates Google OAuth 2.0 PKCE sign-in and returns the URL to open in system browser.
    pub fn start_login(&self) -> Result<String, String> {
        let settings = self.get_settings();
        let cfg = OAuthClientConfig::resolve(
            settings.oauth_client_id.as_deref(),
            settings.oauth_client_secret.as_deref(),
            Some(self.storage.data_dir()),
        )
        .map_err(|e| e.to_string())?;

        let (auth_url, handle) = self
            .runtime
            .block_on(start_pkce_login(cfg))
            .map_err(|e| e.to_string())?;

        let state_clone = Arc::clone(&self.state);
        let storage_clone = Arc::clone(&self.storage);
        let mdns_clone = Arc::clone(&self.mdns);
        let ble_clone = Arc::clone(&self.ble);
        self.runtime.spawn(async move {
            match handle.await {
                Ok(Ok(mut tokens)) => {
                    // Best-effort cloud enrichment via nearby.googleapis.com
                    if let Ok(rpc) = NearbyIdentityClient::new() {
                        if let Ok(Some(info)) = rpc.get_account_info(&tokens.access_token).await {
                            if !info.current_dusi.is_empty() {
                                tokens.account.current_dusi = Some(info.current_dusi);
                            }
                        }
                    }
                    let account = tokens.account.clone();
                    {
                        let mut st = state_clone.lock().unwrap();
                        let dev_name = st.settings.device_name.clone();
                        regenerate_private_certificates(
                            &mut st.certs,
                            &dev_name,
                            Some(&account),
                        );
                        let _ = storage_clone.save_certificates(&st.certs);
                        let _ = storage_clone.save_oauth_tokens(Some(&tokens));
                        st.tokens = Some(tokens);
                        st.events.push_back(CoreEvent::AccountChanged {
                            account: Some(account),
                        });
                    }
                    // Immediately publish our certificates and download peer certificates
                    // so "Your Devices" and "Contacts" modes work right after sign-in.
                    match run_cloud_sync(state_clone, storage_clone, mdns_clone, ble_clone).await {
                        Ok(summary) => info!("Post-login cloud sync completed: {summary}"),
                        Err(e) => warn!("Post-login cloud sync failed: {e}"),
                    }
                }
                Ok(Err(e)) => {
                    let mut st = state_clone.lock().unwrap();
                    st.events.push_back(CoreEvent::CredentialError {
                        message: e.to_string(),
                    });
                }
                Err(e) => {
                    let mut st = state_clone.lock().unwrap();
                    st.events.push_back(CoreEvent::CredentialError {
                        message: format!("OAuth task failed: {e}"),
                    });
                }
            }
        });

        Ok(auth_url)
    }

    fn spawn_cloud_sync(&self) {
        let state = Arc::clone(&self.state);
        let storage = Arc::clone(&self.storage);
        let mdns = Arc::clone(&self.mdns);
        let ble = Arc::clone(&self.ble);
        self.runtime.spawn(async move {
            match run_cloud_sync(state, storage, mdns, ble).await {
                Ok(summary) => info!("Background cloud sync completed: {summary}"),
                Err(e) => warn!("Background cloud sync failed: {e}"),
            }
        });
    }

    pub fn logout(&self) -> Result<(), String> {
        {
            let mut st = self.state.lock().unwrap();
            st.tokens = None;
            st.certs.public_certs.clear();
            let _ = self.storage.save_oauth_tokens(None);
            let _ = self.storage.save_certificates(&st.certs);
            st.events
                .push_back(CoreEvent::AccountChanged { account: None });
        }
        self.refresh_advertising();
        Ok(())
    }

    /// Synchronizes local private certificates to `nearby.googleapis.com` (`PublishDevice`)
    /// and downloads shared contact / own-device credentials (`QuerySharedCredentials`) & bindings.
    pub fn sync_cloud_credentials(&self) -> Result<String, String> {
        let state = Arc::clone(&self.state);
        let storage = Arc::clone(&self.storage);
        let mdns = Arc::clone(&self.mdns);
        let ble = Arc::clone(&self.ble);
        self.runtime
            .block_on(run_cloud_sync(state, storage, mdns, ble))
    }

    // ---- History & Diagnostics ----

    pub fn get_history(&self) -> Vec<TransferHistoryItem> {
        self.state.lock().unwrap().history.clone()
    }

    pub fn clear_history(&self) -> Result<(), String> {
        let mut st = self.state.lock().unwrap();
        st.history.clear();
        self.storage.save_history(&st.history)
    }

    pub fn dump_diagnostics(&self) -> String {
        let st = self.state.lock().unwrap();
        let radio = probe_radio_status(st.listening_port);
        let mdns_backend = self.mdns.lock().unwrap().backend_name();
        generate_dump_report(
            &st.settings,
            &radio,
            st.discovered_targets.len(),
            st.active_transfers.len(),
            st.tokens.as_ref().map(|t| t.account.email.as_str()),
            st.certs.public_certs.len(),
            mdns_backend,
        )
    }

    fn refresh_advertising(&self) {
        let (ep_info, port, should_adv) = {
            let st = self.state.lock().unwrap();
            let should_adv = st.settings.visibility.is_advertising()
                || st
                    .active_qr
                    .as_ref()
                    .is_some_and(|q| q.role == QrSessionRole::Receiver);
            (build_local_endpoint_info(&st), st.listening_port, should_adv)
        };
        let mut mdns_guard = self.mdns.lock().unwrap();
        let mut ble_guard = self.ble.lock().unwrap();
        if should_adv {
            if let Err(e) = mdns_guard.start_advertising(&ep_info, port) {
                warn!("mDNS advertising update failed: {e}");
            }
            ble_guard.start_nearby_advertising(&ep_info);
        } else {
            mdns_guard.stop_advertising();
            ble_guard.stop_nearby_advertising();
        }
    }

    fn refresh_fast_initiation_watcher(&self) {
        let enabled = self.state.lock().unwrap().settings.fast_initiation_notification;
        let mut ble_guard = self.ble.lock().unwrap();
        if enabled {
            let state_clone = Arc::clone(&self.state);
            ble_guard.start_fast_initiation_watcher(Arc::new(move |silent, rssi| {
                let mut st = state_clone.lock().unwrap();
                st.events
                    .push_back(CoreEvent::FastInitiationDetected { silent, rssi });
            }));
        } else {
            ble_guard.stop_fast_initiation_watcher();
        }
    }
}

impl Drop for NearbyService {
    fn drop(&mut self) {
        self.unregister_send_surface();
        self.mdns.lock().unwrap().stop_advertising();
        let mut ble = self.ble.lock().unwrap();
        ble.stop_nearby_advertising();
        ble.stop_fast_initiation_watcher();
        ble.stop_nearby_scanning();
        drop(ble);
        if let Some(mut srv) = self.rfcomm_server.lock().unwrap().take() {
            srv.stop();
        }
        if let Some(h) = self.rfcomm_task.lock().unwrap().take() {
            h.abort();
        }
        if let Some(h) = self.server_task.lock().unwrap().take() {
            h.abort();
        }
    }
}

fn build_local_endpoint_info(st: &CoreState) -> EndpointInfo {
    let qr_receiver = st
        .active_qr
        .as_ref()
        .filter(|q| q.role == QrSessionRole::Receiver);
    let include_name = st.settings.visibility.includes_device_name();
    let (salt, enc_key) = if let Some(cert) = st
        .certs
        .private_certs
        .iter()
        .find(|c| c.visibility == st.settings.visibility)
        .or_else(|| st.certs.private_certs.first())
    {
        cert.encrypt_metadata_key().unwrap_or(([0u8; 2], [0u8; 14]))
    } else {
        let mut s = [0u8; 2];
        let mut k = [0u8; 14];
        OsRng.fill(&mut s);
        OsRng.fill(&mut k);
        (s, k)
    };

    let qr_code_data = qr_receiver.and_then(|qr| {
        if include_name {
            qr.build_receiver_qr_tlv(None)
        } else {
            qr.build_receiver_qr_tlv(Some(&st.settings.device_name))
        }
    });

    let adv = SharingAdvertisement {
        version: 0,
        has_device_name: include_name,
        device_type: DeviceType::Laptop,
        salt,
        encrypted_metadata_key: enc_key,
        device_name: if include_name {
            Some(st.settings.device_name.clone())
        } else {
            None
        },
        qr_code_data,
        vendor_id: 0,
    };
    EndpointInfo::new(st.local_endpoint_id.clone(), adv)
}

async fn run_cloud_sync(
    state: Arc<Mutex<CoreState>>,
    storage: Arc<AppStorage>,
    mdns: Arc<Mutex<MdnsManager>>,
    ble: Arc<Mutex<BleManager>>,
) -> Result<String, String> {
    let (mut tokens, settings, certs) = {
        let mut st = state.lock().unwrap();
        let tokens = st
            .tokens
            .clone()
            .ok_or_else(|| "Not signed in to a Google account".to_string())?;
        let dev_name = st.settings.device_name.clone();
        ensure_private_certificates(&mut st.certs, &dev_name, Some(&tokens.account));
        let _ = storage.save_certificates(&st.certs);
        (tokens, st.settings.clone(), st.certs.clone())
    };

    if tokens.is_expired() {
        let cfg = OAuthClientConfig::resolve(
            settings.oauth_client_id.as_deref(),
            settings.oauth_client_secret.as_deref(),
            Some(storage.data_dir()),
        )
        .map_err(|e| e.to_string())?;
        tokens = refresh_access_token(&cfg, &tokens)
            .await
            .map_err(|e| e.to_string())?;
        let _ = storage.save_oauth_tokens(Some(&tokens));
        state.lock().unwrap().tokens = Some(tokens.clone());
    }

    if !tokens.scope.is_empty() && !tokens.scope.contains("nearbysharing-pa") {
        return Ok(
            "Google profile synced locally (nearbysharing-pa cloud RPC requires Quick Share OAuth scopes)."
                .to_string(),
        );
    }

    let rpc = NearbyIdentityClient::new().map_err(|e| e.to_string())?;
    let mut notes = Vec::new();

    match rpc
        .publish_device_certificates(
            &tokens.access_token,
            &certs.device_id,
            &settings.device_name,
            &certs.private_certs,
            true,
        )
        .await
    {
        Ok(_) => notes.push(format!(
            "Published {} device certificates",
            certs.private_certs.len()
        )),
        Err(e) => notes.push(format!("PublishDevice: {e}")),
    }

    match rpc
        .download_public_certificates(&tokens.access_token, &certs.device_id)
        .await
    {
        Ok(downloaded) => {
            let total = downloaded.len();
            let self_count = downloaded.iter().filter(|c| c.for_self_share).count();
            let (ep_info, port, should_adv) = {
                let mut st = state.lock().unwrap();
                st.certs.public_certs = downloaded;
                let _ = storage.save_certificates(&st.certs);

                // Immediately re-resolve any already-discovered mDNS targets using new certificates
                let endpoints_snapshot: Vec<(i64, EndpointInfo)> = st
                    .discovered_endpoints
                    .iter()
                    .map(|(&id, ep)| (id, ep.clone()))
                    .collect();
                for (tid, ep) in endpoints_snapshot {
                    let (dev_name, full_name, image_url, is_known, for_self_share, matched_cert) =
                        resolve_target_identity(&ep, &st.certs.public_certs);
                    if let Some(cert) = matched_cert {
                        st.target_public_certs.insert(tid, cert);
                    }
                    if let Some(existing) = st.discovered_targets.get_mut(&tid) {
                        let changed = existing.device_name != dev_name
                            || existing.is_known != is_known
                            || existing.for_self_share != for_self_share;
                        existing.device_name = dev_name;
                        existing.full_name = full_name;
                        existing.image_url = image_url;
                        existing.is_known = is_known;
                        existing.for_self_share = for_self_share;
                        let updated = existing.clone();
                        if changed {
                            st.events.push_back(CoreEvent::ShareTargetUpdated {
                                target: updated,
                            });
                        }
                    }
                }

                let should_adv = st.settings.visibility.is_advertising()
                    || st
                        .active_qr
                        .as_ref()
                        .is_some_and(|q| q.role == QrSessionRole::Receiver);
                (build_local_endpoint_info(&st), st.listening_port, should_adv)
            };

            if should_adv {
                let mut mdns_guard = mdns.lock().unwrap();
                let mut ble_guard = ble.lock().unwrap();
                let _ = mdns_guard.start_advertising(&ep_info, port);
                ble_guard.start_nearby_advertising(&ep_info);
            }

            notes.push(format!(
                "Downloaded {total} certificates ({self_count} own devices)"
            ));
        }
        Err(e) => notes.push(format!("QuerySharedCredentials: {e}")),
    }

    Ok(notes.join("; "))
}

fn resolve_target_identity(
    ep: &EndpointInfo,
    public_certs: &[PublicCertificate],
) -> (
    String,
    Option<String>,
    Option<String>,
    bool,
    bool,
    Option<PublicCertificate>,
) {
    let now_ms = Utc::now().timestamp_millis();
    for cert in public_certs {
        if !cert.is_valid_at(now_ms) {
            continue;
        }
        if let Ok(Some(dec)) = cert.try_decrypt_advertisement(
            &ep.advertisement.salt,
            &ep.advertisement.encrypted_metadata_key,
        ) {
            return (
                dec.device_name,
                dec.full_name,
                dec.icon_url,
                true,
                dec.for_self_share,
                Some(cert.clone()),
            );
        }
    }
    if let Some(ref name) = ep.advertisement.device_name {
        return (name.clone(), None, None, false, false, None);
    }
    (
        format!("Nearby Device ({})", ep.endpoint_id),
        None,
        None,
        false,
        false,
        None,
    )
}

fn ensure_private_certificates(
    store: &mut CertificateStoreData,
    device_name: &str,
    account: Option<&AccountInfo>,
) {
    // Normalize device_id to clean alphanumeric format matching `devices/{device}` resource rules
    if store.device_id.is_empty() || store.device_id.contains('-') {
        let cleaned: String = store
            .device_id
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .take(16)
            .collect();
        store.device_id = if cleaned.len() >= 8 {
            cleaned
        } else {
            uuid::Uuid::new_v4().simple().to_string()[..12].to_string()
        };
    }

    let now = Utc::now().timestamp_millis();
    store
        .private_certs
        .retain(|c| c.is_valid_at(now) && c.has_valid_crypto_format());
    let has_self = store
        .private_certs
        .iter()
        .any(|c| c.visibility == Visibility::YourDevices);
    let has_contacts = store
        .private_certs
        .iter()
        .any(|c| c.visibility == Visibility::AllContacts);
    if !has_self || !has_contacts {
        regenerate_private_certificates(store, device_name, account);
    }
}

fn regenerate_private_certificates(
    store: &mut CertificateStoreData,
    device_name: &str,
    account: Option<&AccountInfo>,
) {
    store.private_certs.clear();
    let full_name = account.map(|a| a.display_name.as_str());
    let icon_url = account.and_then(|a| a.picture_url.as_deref());
    let email = account.map(|a| a.email.as_str());

    for vis in [
        Visibility::YourDevices,
        Visibility::AllContacts,
        Visibility::SelectedContacts,
    ] {
        if let Ok(cert) =
            PrivateCertificate::generate(vis, device_name, full_name, icon_url, email)
        {
            store.private_certs.push(cert);
        }
    }
}

fn collect_outgoing_attachments(
    req: &SendRequest,
) -> Result<(Vec<Attachment>, Vec<crate::file_lock::TempSnapshotGuard>), String> {
    let mut out = Vec::new();
    let mut guards = Vec::new();
    let mut next_id: i64 = 1;

    for raw_path in &req.file_paths {
        let path = Path::new(raw_path);
        if path.is_dir() {
            let root_name = path
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| "Folder".into());
            collect_dir_files(path, &root_name, &mut next_id, &mut out, &mut guards)?;
        } else if path.is_file() {
            let prepared = crate::file_lock::prepare_outgoing_file(path)?;
            let file_name = path
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| "file".into());
            let mime = mime_guess::from_path(path)
                .first_or_octet_stream()
                .essence_str()
                .to_string();
            if let Some(guard) = prepared.snapshot_guard {
                guards.push(guard);
            }
            out.push(Attachment::File {
                id: next_id,
                file_name,
                file_type: FileType::from_mime(&mime),
                mime_type: mime,
                size: prepared.size,
                file_path: Some(prepared.effective_path.to_string_lossy().to_string()),
                parent_folder: None,
            });
            next_id += 1;
        }
    }

    if let Some(ref text) = req.text {
        out.push(Attachment::Text {
            id: next_id,
            text_title: if text.title.trim().is_empty() {
                "Shared text".into()
            } else {
                text.title.clone()
            },
            text_body: text.body.clone(),
            text_type: text.text_type,
            mime_type: "text/plain".into(),
            size: text.body.len() as u64,
        });
        next_id += 1;
    }

    if let Some(ref wifi) = req.wifi {
        out.push(Attachment::WifiCredentials {
            id: next_id,
            ssid: wifi.ssid.clone(),
            password: wifi.password.clone(),
            security_type: wifi.security_type,
            hidden_ssid: wifi.hidden_ssid,
        });
    }

    Ok((out, guards))
}

fn collect_dir_files(
    dir: &Path,
    rel_folder: &str,
    next_id: &mut i64,
    out: &mut Vec<Attachment>,
    guards: &mut Vec<crate::file_lock::TempSnapshotGuard>,
) -> Result<(), String> {
    let entries = std::fs::read_dir(dir)
        .map_err(|e| format!("Cannot read directory {}: {e}", dir.display()))?;
    for entry in entries.flatten() {
        let p = entry.path();
        if p.is_dir() {
            let sub = format!(
                "{rel_folder}/{}",
                entry.file_name().to_string_lossy()
            );
            collect_dir_files(&p, &sub, next_id, out, guards)?;
        } else if p.is_file() {
            let file_name = entry.file_name().to_string_lossy().to_string();
            // Skip hidden Office lock files and OS metadata junk when sending a folder
            let lower = file_name.to_ascii_lowercase();
            if file_name.starts_with("~$")
                || lower == "desktop.ini"
                || lower == "thumbs.db"
                || lower == ".ds_store"
            {
                continue;
            }
            let prepared = crate::file_lock::prepare_outgoing_file(&p)?;
            let mime = mime_guess::from_path(&p)
                .first_or_octet_stream()
                .essence_str()
                .to_string();
            if let Some(guard) = prepared.snapshot_guard {
                guards.push(guard);
            }
            out.push(Attachment::File {
                id: *next_id,
                file_name,
                file_type: FileType::from_mime(&mime),
                mime_type: mime,
                size: prepared.size,
                file_path: Some(prepared.effective_path.to_string_lossy().to_string()),
                parent_folder: Some(rel_folder.to_string()),
            });
            *next_id += 1;
        }
    }
    Ok(())
}
