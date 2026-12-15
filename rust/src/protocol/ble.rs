use std::sync::Arc;

use rand::{rngs::OsRng, RngCore};
use tracing::{debug, info, warn};

use crate::protocol::endpoint_info::{
    service_id_hash, EndpointInfo, SharingAdvertisement, NEARBY_SHARING_SERVICE_ID,
};

/// 16-bit BLE Service UUID for Google Fast Initiation (`0xFE2C`).
pub const FAST_INIT_SERVICE_UUID: u16 = 0xFE2C;
/// 16-bit BLE Service UUID for Google Nearby Connections (`0xFEF3`).
pub const NEARBY_CONNECTIONS_BLE_UUID: u16 = 0xFEF3;

/// Peer discovered via Nearby Connections BLE (`0xFEF3`) Service Data.
#[derive(Debug, Clone)]
pub struct BleDiscoveredPeer {
    pub endpoint_info: EndpointInfo,
    pub bluetooth_mac: Option<[u8; 6]>,
    pub rssi: i16,
}

/// Parses a BLE `0x16` Service Data section (`[uuid16_le:2][payload...]`) for Google Nearby
/// Connections (`0xFEF3`) BLE v2 extended or direct fast advertisements.
pub fn parse_nearby_ble_service_data(section_bytes: &[u8], rssi: i16) -> Option<BleDiscoveredPeer> {
    if section_bytes.len() < 12 {
        return None;
    }
    let uuid = u16::from_le_bytes([section_bytes[0], section_bytes[1]]);
    if uuid != NEARBY_CONNECTIONS_BLE_UUID {
        return None;
    }
    let payload = &section_bytes[2..];
    if payload.is_empty() {
        return None;
    }

    let expected_hash = service_id_hash(NEARBY_SHARING_SERVICE_ID);

    // Outer BLE v2 Advertisement wrapper:
    // [header(0x48..):1][service_hash:3][inner_len:4 BE][inner...][dev_token:2]
    let inner = if (payload[0] >> 5) == 2 && payload.len() >= 10 {
        let hash = &payload[1..4];
        if hash != expected_hash {
            return None;
        }
        let inner_len = u32::from_be_bytes([payload[4], payload[5], payload[6], payload[7]]) as usize;
        if inner_len == 0 || 8 + inner_len > payload.len() {
            return None;
        }
        &payload[8..8 + inner_len]
    } else {
        payload
    };

    // Inner Connections BLE advertisement:
    // [version_pcp:1][service_id_hash:3][endpoint_id:4][adv_len:1][sharing_adv...][optional_bt_mac:6]
    if inner.len() < 10 {
        return None;
    }
    if inner[1..4] != expected_hash {
        return None;
    }
    let endpoint_id = String::from_utf8_lossy(&inner[4..8]).to_string();
    let adv_len = inner[8] as usize;
    if adv_len == 0 || 9 + adv_len > inner.len() {
        return None;
    }
    let adv_bytes = &inner[9..9 + adv_len];
    let advertisement = SharingAdvertisement::from_bytes(adv_bytes)?;

    // Optional trailing 6-byte Bluetooth Classic MAC address
    let tail = &inner[9 + adv_len..];
    let bluetooth_mac = if tail.len() >= 6 {
        let mut mac = [0u8; 6];
        mac.copy_from_slice(&tail[..6]);
        if mac != [0u8; 6] {
            Some(mac)
        } else {
            None
        }
    } else {
        None
    };

    Some(BleDiscoveredPeer {
        endpoint_info: EndpointInfo::new(endpoint_id, advertisement),
        bluetooth_mac,
        rssi,
    })
}

/// Parses a BLE `0x16` Service Data section (`[uuid16_le:2][payload...]`) for Google Fast Initiation
/// (`0xFE2C`, model ID `0xFC 0x12 0x8E`). Returns `Some(silent)` if it matches.
pub fn parse_fast_initiation_service_data(section_bytes: &[u8]) -> Option<bool> {
    if section_bytes.len() < 6 {
        return None;
    }
    let uuid = u16::from_le_bytes([section_bytes[0], section_bytes[1]]);
    if uuid != FAST_INIT_SERVICE_UUID {
        return None;
    }
    // Google Fast Initiation model ID: 0xFC, 0x12, 0x8E
    if section_bytes[2] != 0xFC || section_bytes[3] != 0x12 || section_bytes[4] != 0x8E {
        return None;
    }
    // Metadata byte 0: [version:3][type:3 (0=Notify, 1=Silent)][uwb:1][sender_cert:1]
    let meta = section_bytes[5];
    let fast_init_type = (meta >> 2) & 0x07;
    Some(fast_init_type == 1)
}

/// Builds the 24-byte Google Fast Initiation BLE Service Data payload (after the 2-byte `0xFE2C` UUID).
/// Matches `third_party/nearby/sharing/internal/api/fast_init_ble_beacon.h` and `NearDrop/PROTOCOL.md`.
pub fn build_fast_init_service_data(silent: bool) -> [u8; 24] {
    let mut data = [0u8; 24];
    // Model ID: 0xFC, 0x12, 0x8E
    data[0] = 0xFC;
    data[1] = 0x12;
    data[2] = 0x8E;
    // FastInit V1 metadata byte 0:
    // [version:3=0][type:3 (0=Notify, 1=Silent)][uwb:1=0][sender_cert:1=1]
    data[3] = if silent { 0x05 } else { 0x01 };
    // Adjusted TX power
    data[4] = 0x42;
    // Bytes 5..14: UWB metadata (1) + UWB address (8) = 9 zero bytes
    // Bytes 14..24: 10 random bytes (salt + secret_id_hash + flags)
    OsRng.fill_bytes(&mut data[14..24]);
    data
}

/// Builds the Google Nearby Connections BLE v2 extended advertisement payload carried
/// inside `0xFEF3` Service Data (`0x16`), matching `google/nearby` `ble_advertisement.cc`
/// and observed live in `nearby_share.exe` logs.
pub fn build_nearby_ble_v2_service_data(endpoint_info: &EndpointInfo) -> Vec<u8> {
    let sharing_adv = endpoint_info.advertisement.to_bytes();

    // Inner Connections BLE advertisement:
    // [0x23][service_id_hash:3][endpoint_id:4][adv_len:1][sharing_adv...]
    let mut inner = Vec::with_capacity(1 + 3 + 4 + 1 + sharing_adv.len());
    inner.push(0x23); // version=1, pcp=P2P_POINT_TO_POINT(3)
    inner.extend_from_slice(&endpoint_info.service_hash);
    let mut eid = endpoint_info.endpoint_id.as_bytes().to_vec();
    eid.resize(4, b'0');
    inner.extend_from_slice(&eid[..4]);
    inner.push(sharing_adv.len().min(255) as u8);
    inner.extend_from_slice(&sharing_adv[..sharing_adv.len().min(255)]);

    // Outer BLE v2 Advertisement wrapper (`ble_advertisement.cc`):
    // version = 2 (0b010 << 5 = 0x40), socket_version = 2 (0b010 << 2 = 0x08), fast = 0 -> 0x48
    let mut outer = Vec::with_capacity(1 + 3 + 4 + inner.len() + 2);
    outer.push(0x48);
    outer.extend_from_slice(&endpoint_info.service_hash);
    outer.extend_from_slice(&(inner.len() as u32).to_be_bytes());
    outer.extend_from_slice(&inner);
    // 2-byte random device token
    let mut dev_token = [0u8; 2];
    OsRng.fill_bytes(&mut dev_token);
    outer.extend_from_slice(&dev_token);
    outer
}

#[cfg(target_os = "windows")]
mod platform {
    use std::{
        sync::{Arc, Mutex},
        time::{Duration, Instant},
    };

    use windows::{
        Devices::Bluetooth::Advertisement::{
            BluetoothLEAdvertisement, BluetoothLEAdvertisementDataSection,
            BluetoothLEAdvertisementPublisher, BluetoothLEAdvertisementReceivedEventArgs,
            BluetoothLEAdvertisementWatcher, BluetoothLEScanningMode,
        },
        Foundation::{EventRegistrationToken, TypedEventHandler},
        Storage::Streams::{ByteOrder, DataReader, DataWriter},
    };

    use super::{
        parse_fast_initiation_service_data, parse_nearby_ble_service_data, BleDiscoveredPeer,
    };

    const AD_TYPE_SERVICE_DATA_UUID16: u8 = 0x16;

    pub struct PlatformBlePublisher {
        publisher: BluetoothLEAdvertisementPublisher,
    }

    // WinRT Agile COM objects (BluetoothLEAdvertisementPublisher) are thread-safe to move/drop.
    unsafe impl Send for PlatformBlePublisher {}
    unsafe impl Sync for PlatformBlePublisher {}

    impl PlatformBlePublisher {
        pub fn start(
            service_uuid16: u16,
            payload: &[u8],
            extended: bool,
        ) -> Result<Self, String> {
            let writer = DataWriter::new().map_err(|e| format!("DataWriter::new: {e}"))?;
            writer
                .SetByteOrder(ByteOrder::LittleEndian)
                .map_err(|e| format!("SetByteOrder: {e}"))?;
            writer
                .WriteUInt16(service_uuid16)
                .map_err(|e| format!("WriteUInt16: {e}"))?;
            writer
                .WriteBytes(payload)
                .map_err(|e| format!("WriteBytes: {e}"))?;
            let buffer = writer
                .DetachBuffer()
                .map_err(|e| format!("DetachBuffer: {e}"))?;

            let section = BluetoothLEAdvertisementDataSection::Create(
                AD_TYPE_SERVICE_DATA_UUID16,
                &buffer,
            )
            .map_err(|e| format!("DataSection::Create: {e}"))?;

            let adv = BluetoothLEAdvertisement::new()
                .map_err(|e| format!("BluetoothLEAdvertisement::new: {e}"))?;
            adv.DataSections()
                .map_err(|e| format!("DataSections: {e}"))?
                .Append(&section)
                .map_err(|e| format!("DataSections::Append: {e}"))?;

            let publisher = BluetoothLEAdvertisementPublisher::Create(&adv)
                .map_err(|e| format!("Publisher::Create: {e}"))?;
            if extended {
                let _ = publisher.SetUseExtendedAdvertisement(true);
            }
            publisher
                .Start()
                .map_err(|e| format!("Publisher::Start(0x{service_uuid16:04X}): {e}"))?;

            Ok(Self { publisher })
        }

        pub fn stop(&mut self) {
            let _ = self.publisher.Stop();
        }
    }

    impl Drop for PlatformBlePublisher {
        fn drop(&mut self) {
            self.stop();
        }
    }

    pub struct PlatformBleWatcher {
        watcher: BluetoothLEAdvertisementWatcher,
        token: EventRegistrationToken,
    }

    unsafe impl Send for PlatformBleWatcher {}
    unsafe impl Sync for PlatformBleWatcher {}

    impl PlatformBleWatcher {
        pub fn start(on_fast_init: Arc<dyn Fn(bool, i16) + Send + Sync>) -> Result<Self, String> {
            let watcher = BluetoothLEAdvertisementWatcher::new()
                .map_err(|e| format!("Watcher::new: {e}"))?;
            let _ = watcher.SetScanningMode(BluetoothLEScanningMode::Passive);

            let last_fired = Arc::new(Mutex::new(Option::<Instant>::None));
            let handler = TypedEventHandler::<
                BluetoothLEAdvertisementWatcher,
                BluetoothLEAdvertisementReceivedEventArgs,
            >::new(move |_sender, args| {
                let Some(args) = args.as_ref() else {
                    return Ok(());
                };
                let rssi = args.RawSignalStrengthInDBm().unwrap_or(-127);
                if rssi < -65 {
                    return Ok(());
                }
                let Ok(adv) = args.Advertisement() else {
                    return Ok(());
                };
                let Ok(sections) = adv.DataSections() else {
                    return Ok(());
                };
                let count = sections.Size().unwrap_or(0);
                for idx in 0..count {
                    let Ok(sec) = sections.GetAt(idx) else {
                        continue;
                    };
                    if sec.DataType().unwrap_or(0) != AD_TYPE_SERVICE_DATA_UUID16 {
                        continue;
                    }
                    let Ok(buf) = sec.Data() else {
                        continue;
                    };
                    let Ok(len) = buf.Length() else {
                        continue;
                    };
                    if !(6..=64).contains(&len) {
                        continue;
                    }
                    let Ok(reader) = DataReader::FromBuffer(&buf) else {
                        continue;
                    };
                    let mut raw = vec![0u8; len as usize];
                    if reader.ReadBytes(&mut raw).is_err() {
                        continue;
                    }
                    if let Some(silent) = parse_fast_initiation_service_data(&raw) {
                        // Only surface user-facing Fast Initiation (notify mode) and throttle
                        // to at most once every 5 minutes to prevent notification spam.
                        if !silent {
                            let mut guard = last_fired.lock().unwrap();
                            let should_fire = guard
                                .map(|t| t.elapsed() >= Duration::from_secs(300))
                                .unwrap_or(true);
                            if should_fire {
                                *guard = Some(Instant::now());
                                drop(guard);
                                on_fast_init(silent, rssi);
                            }
                        }
                        break;
                    }
                }
                Ok(())
            });

            let token = watcher
                .Received(&handler)
                .map_err(|e| format!("Watcher::Received: {e}"))?;
            watcher
                .Start()
                .map_err(|e| format!("Watcher::Start: {e}"))?;

            Ok(Self { watcher, token })
        }

        pub fn stop(&mut self) {
            let _ = self.watcher.RemoveReceived(self.token);
            let _ = self.watcher.Stop();
        }
    }

    impl Drop for PlatformBleWatcher {
        fn drop(&mut self) {
            self.stop();
        }
    }

    pub struct PlatformBleNearbyScanner {
        watcher: BluetoothLEAdvertisementWatcher,
        token: EventRegistrationToken,
    }

    unsafe impl Send for PlatformBleNearbyScanner {}
    unsafe impl Sync for PlatformBleNearbyScanner {}

    impl PlatformBleNearbyScanner {
        pub fn start(
            on_peer: Arc<dyn Fn(BleDiscoveredPeer) + Send + Sync>,
        ) -> Result<Self, String> {
            let watcher = BluetoothLEAdvertisementWatcher::new()
                .map_err(|e| format!("NearbyWatcher::new: {e}"))?;
            let _ = watcher.SetScanningMode(BluetoothLEScanningMode::Active);
            let _ = watcher.SetAllowExtendedAdvertisements(true);

            let handler = TypedEventHandler::<
                BluetoothLEAdvertisementWatcher,
                BluetoothLEAdvertisementReceivedEventArgs,
            >::new(move |_sender, args| {
                let Some(args) = args.as_ref() else {
                    return Ok(());
                };
                let rssi = args.RawSignalStrengthInDBm().unwrap_or(-127);
                let Ok(adv) = args.Advertisement() else {
                    return Ok(());
                };
                let Ok(sections) = adv.DataSections() else {
                    return Ok(());
                };
                let count = sections.Size().unwrap_or(0);
                for idx in 0..count {
                    let Ok(sec) = sections.GetAt(idx) else {
                        continue;
                    };
                    if sec.DataType().unwrap_or(0) != AD_TYPE_SERVICE_DATA_UUID16 {
                        continue;
                    }
                    let Ok(buf) = sec.Data() else {
                        continue;
                    };
                    let Ok(len) = buf.Length() else {
                        continue;
                    };
                    if !(12..=255).contains(&len) {
                        continue;
                    }
                    let Ok(reader) = DataReader::FromBuffer(&buf) else {
                        continue;
                    };
                    let mut raw = vec![0u8; len as usize];
                    if reader.ReadBytes(&mut raw).is_err() {
                        continue;
                    }
                    if let Some(peer) = parse_nearby_ble_service_data(&raw, rssi) {
                        on_peer(peer);
                        break;
                    }
                }
                Ok(())
            });

            let token = watcher
                .Received(&handler)
                .map_err(|e| format!("NearbyWatcher::Received: {e}"))?;
            watcher
                .Start()
                .map_err(|e| format!("NearbyWatcher::Start: {e}"))?;

            Ok(Self { watcher, token })
        }

        pub fn stop(&mut self) {
            let _ = self.watcher.RemoveReceived(self.token);
            let _ = self.watcher.Stop();
        }
    }

    impl Drop for PlatformBleNearbyScanner {
        fn drop(&mut self) {
            self.stop();
        }
    }
}

#[cfg(target_os = "macos")]
mod platform {
    use std::ffi::c_void;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};

    use super::{
        parse_fast_initiation_service_data, parse_nearby_ble_service_data, BleDiscoveredPeer,
        FAST_INIT_SERVICE_UUID, NEARBY_CONNECTIONS_BLE_UUID,
    };

    type BleCb = extern "C" fn(u16, *const u8, usize, i16, *mut c_void);

    extern "C" {
        fn ms_macos_ble_start_scan(uuid16: u16, cb: BleCb, ctx: *mut c_void) -> *mut c_void;
        fn ms_macos_ble_stop_scan(handle: *mut c_void);
        fn ms_macos_ble_start_adv(uuid16: u16) -> *mut c_void;
        fn ms_macos_ble_stop_adv(handle: *mut c_void);
    }

    pub struct PlatformBlePublisher {
        handle: *mut c_void,
    }

    unsafe impl Send for PlatformBlePublisher {}
    unsafe impl Sync for PlatformBlePublisher {}

    impl PlatformBlePublisher {
        pub fn start(
            service_uuid16: u16,
            _payload: &[u8],
            _extended: bool,
        ) -> Result<Self, String> {
            let handle = unsafe { ms_macos_ble_start_adv(service_uuid16) };
            if handle.is_null() {
                return Err("macOS CoreBluetooth peripheral advertising failed".into());
            }
            Ok(Self { handle })
        }

        pub fn stop(&mut self) {
            if !self.handle.is_null() {
                unsafe { ms_macos_ble_stop_adv(self.handle) };
                self.handle = std::ptr::null_mut();
            }
        }
    }

    impl Drop for PlatformBlePublisher {
        fn drop(&mut self) {
            self.stop();
        }
    }

    struct FastInitCtx {
        cb: Arc<dyn Fn(bool, i16) + Send + Sync>,
        last_fired: Mutex<Option<Instant>>,
    }

    extern "C" fn fast_init_trampoline(
        uuid16: u16,
        data: *const u8,
        len: usize,
        rssi: i16,
        ctx: *mut c_void,
    ) {
        if data.is_null() || len == 0 || ctx.is_null() || rssi < -65 {
            return;
        }
        let payload = unsafe { std::slice::from_raw_parts(data, len) };
        let mut section = Vec::with_capacity(2 + len);
        section.extend_from_slice(&uuid16.to_le_bytes());
        section.extend_from_slice(payload);
        if let Some(silent) = parse_fast_initiation_service_data(&section) {
            if !silent {
                let ctx_ref = unsafe { &*(ctx as *const FastInitCtx) };
                let mut guard = ctx_ref.last_fired.lock().unwrap();
                let should_fire = guard
                    .map(|t| t.elapsed() >= Duration::from_secs(300))
                    .unwrap_or(true);
                if should_fire {
                    *guard = Some(Instant::now());
                    drop(guard);
                    (ctx_ref.cb)(silent, rssi);
                }
            }
        }
    }

    pub struct PlatformBleWatcher {
        handle: *mut c_void,
        ctx_ptr: *mut FastInitCtx,
    }

    unsafe impl Send for PlatformBleWatcher {}
    unsafe impl Sync for PlatformBleWatcher {}

    impl PlatformBleWatcher {
        pub fn start(on_fast_init: Arc<dyn Fn(bool, i16) + Send + Sync>) -> Result<Self, String> {
            let ctx_ptr = Box::into_raw(Box::new(FastInitCtx {
                cb: on_fast_init,
                last_fired: Mutex::new(None),
            }));
            let handle = unsafe {
                ms_macos_ble_start_scan(
                    FAST_INIT_SERVICE_UUID,
                    fast_init_trampoline,
                    ctx_ptr as *mut c_void,
                )
            };
            if handle.is_null() {
                unsafe { drop(Box::from_raw(ctx_ptr)) };
                return Err("macOS CoreBluetooth Fast Initiation scanner failed".into());
            }
            Ok(Self { handle, ctx_ptr })
        }

        pub fn stop(&mut self) {
            if !self.handle.is_null() {
                unsafe { ms_macos_ble_stop_scan(self.handle) };
                self.handle = std::ptr::null_mut();
            }
            if !self.ctx_ptr.is_null() {
                unsafe { drop(Box::from_raw(self.ctx_ptr)) };
                self.ctx_ptr = std::ptr::null_mut();
            }
        }
    }

    impl Drop for PlatformBleWatcher {
        fn drop(&mut self) {
            self.stop();
        }
    }

    struct NearbyScanCtx {
        cb: Arc<dyn Fn(BleDiscoveredPeer) + Send + Sync>,
    }

    extern "C" fn nearby_scan_trampoline(
        uuid16: u16,
        data: *const u8,
        len: usize,
        rssi: i16,
        ctx: *mut c_void,
    ) {
        if data.is_null() || len == 0 || ctx.is_null() {
            return;
        }
        let payload = unsafe { std::slice::from_raw_parts(data, len) };
        let mut section = Vec::with_capacity(2 + len);
        section.extend_from_slice(&uuid16.to_le_bytes());
        section.extend_from_slice(payload);
        if let Some(peer) = parse_nearby_ble_service_data(&section, rssi) {
            let ctx_ref = unsafe { &*(ctx as *const NearbyScanCtx) };
            (ctx_ref.cb)(peer);
        }
    }

    pub struct PlatformBleNearbyScanner {
        handle: *mut c_void,
        ctx_ptr: *mut NearbyScanCtx,
    }

    unsafe impl Send for PlatformBleNearbyScanner {}
    unsafe impl Sync for PlatformBleNearbyScanner {}

    impl PlatformBleNearbyScanner {
        pub fn start(
            on_peer: Arc<dyn Fn(BleDiscoveredPeer) + Send + Sync>,
        ) -> Result<Self, String> {
            let ctx_ptr = Box::into_raw(Box::new(NearbyScanCtx { cb: on_peer }));
            let handle = unsafe {
                ms_macos_ble_start_scan(
                    NEARBY_CONNECTIONS_BLE_UUID,
                    nearby_scan_trampoline,
                    ctx_ptr as *mut c_void,
                )
            };
            if handle.is_null() {
                unsafe { drop(Box::from_raw(ctx_ptr)) };
                return Err("macOS CoreBluetooth 0xFEF3 scanner failed".into());
            }
            Ok(Self { handle, ctx_ptr })
        }

        pub fn stop(&mut self) {
            if !self.handle.is_null() {
                unsafe { ms_macos_ble_stop_scan(self.handle) };
                self.handle = std::ptr::null_mut();
            }
            if !self.ctx_ptr.is_null() {
                unsafe { drop(Box::from_raw(self.ctx_ptr)) };
                self.ctx_ptr = std::ptr::null_mut();
            }
        }
    }

    impl Drop for PlatformBleNearbyScanner {
        fn drop(&mut self) {
            self.stop();
        }
    }
}

#[cfg(not(any(target_os = "windows", target_os = "macos")))]
mod platform {
    use std::sync::Arc;

    use super::BleDiscoveredPeer;

    pub struct PlatformBlePublisher {
        #[cfg(target_os = "linux")]
        instance_id: Option<u8>,
    }

    impl PlatformBlePublisher {
        pub fn start(
            service_uuid16: u16,
            payload: &[u8],
            _extended: bool,
        ) -> Result<Self, String> {
            #[cfg(target_os = "linux")]
            {
                // Best-effort Linux BlueZ `btmgmt add-adv` for 0xFE2C / 0xFEF3 Service Data
                let mut ad = Vec::with_capacity(4 + payload.len());
                ad.push((3 + payload.len()).min(255) as u8);
                ad.push(0x16); // Service Data - 16-bit UUID
                ad.extend_from_slice(&service_uuid16.to_le_bytes());
                ad.extend_from_slice(payload);
                let hex_ad: String = ad.iter().map(|b| format!("{b:02x}")).collect();
                let instance_id: u8 = if service_uuid16 == super::FAST_INIT_SERVICE_UUID {
                    2
                } else {
                    1
                };
                let out = std::process::Command::new("btmgmt")
                    .args(["add-adv", "-d", &hex_ad, &instance_id.to_string()])
                    .output();
                if let Ok(o) = out {
                    if o.status.success() {
                        return Ok(Self {
                            instance_id: Some(instance_id),
                        });
                    }
                }
            }
            let _ = (service_uuid16, payload);
            Err("BLE peripheral Service Data advertising is not available on this OS".into())
        }

        pub fn stop(&mut self) {
            #[cfg(target_os = "linux")]
            if let Some(id) = self.instance_id.take() {
                let _ = std::process::Command::new("btmgmt")
                    .args(["rm-adv", &id.to_string()])
                    .output();
            }
        }
    }

    #[cfg(target_os = "linux")]
    fn parse_hex_bytes(hex_str: &str) -> Option<Vec<u8>> {
        let cleaned: String = hex_str
            .chars()
            .filter(|c| c.is_ascii_hexdigit())
            .collect();
        if cleaned.len() < 4 || !cleaned.len().is_multiple_of(2) {
            return None;
        }
        let mut out = Vec::with_capacity(cleaned.len() / 2);
        let (chunks, _) = cleaned.as_bytes().as_chunks::<2>();
        for chunk in chunks {
            let s = std::str::from_utf8(chunk).ok()?;
            out.push(u8::from_str_radix(s, 16).ok()?);
        }
        Some(out)
    }

    pub struct PlatformBleWatcher {
        #[cfg(target_os = "linux")]
        child: Option<std::process::Child>,
    }

    impl PlatformBleWatcher {
        pub fn start(on_fast_init: Arc<dyn Fn(bool, i16) + Send + Sync>) -> Result<Self, String> {
            #[cfg(target_os = "linux")]
            {
                use std::io::{BufRead, BufReader};
                use std::process::{Command, Stdio};
                use std::time::{Duration, Instant};

                let mut child = Command::new("busctl")
                    .args([
                        "--system",
                        "monitor",
                        "--match",
                        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
                    ])
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .spawn()
                    .map_err(|e| format!("busctl monitor failed: {e}"))?;

                if let Some(stdout) = child.stdout.take() {
                    std::thread::Builder::new()
                        .name("ble-fastinit-linux".into())
                        .spawn(move || {
                            let reader = BufReader::new(stdout);
                            let mut seen_fe2c = false;
                            let mut last_fired: Option<Instant> = None;
                            for line in reader.lines().map_while(Result::ok) {
                                let lower = line.to_ascii_lowercase();
                                if lower.contains("0000fe2c-0000-1000-8000-00805f9b34fb") {
                                    seen_fe2c = true;
                                    continue;
                                }
                                if seen_fe2c {
                                    seen_fe2c = false;
                                    if let Some(payload) = parse_hex_bytes(&line) {
                                        let mut section = Vec::with_capacity(2 + payload.len());
                                        section.extend_from_slice(
                                            &super::FAST_INIT_SERVICE_UUID.to_le_bytes(),
                                        );
                                        section.extend_from_slice(&payload);
                                        if let Some(silent) =
                                            super::parse_fast_initiation_service_data(&section)
                                        {
                                            if !silent
                                                && last_fired
                                                    .map(|t| t.elapsed() >= Duration::from_secs(300))
                                                    .unwrap_or(true)
                                            {
                                                last_fired = Some(Instant::now());
                                                on_fast_init(silent, -55);
                                            }
                                        }
                                    }
                                }
                            }
                        })
                        .ok();
                }
                Ok(Self { child: Some(child) })
            }
            #[cfg(not(target_os = "linux"))]
            {
                let _ = on_fast_init;
                Err("BLE Fast Initiation scanning is not enabled on this OS".into())
            }
        }

        pub fn stop(&mut self) {
            #[cfg(target_os = "linux")]
            if let Some(mut c) = self.child.take() {
                let _ = c.kill();
                let _ = c.wait();
            }
        }
    }

    pub struct PlatformBleNearbyScanner {
        #[cfg(target_os = "linux")]
        child: Option<std::process::Child>,
    }

    impl PlatformBleNearbyScanner {
        pub fn start(
            on_peer: Arc<dyn Fn(BleDiscoveredPeer) + Send + Sync>,
        ) -> Result<Self, String> {
            #[cfg(target_os = "linux")]
            {
                use std::io::{BufRead, BufReader};
                use std::process::{Command, Stdio};

                let _ = Command::new("busctl")
                    .args([
                        "--system",
                        "call",
                        "org.bluez",
                        "/org/bluez/hci0",
                        "org.bluez.Adapter1",
                        "StartDiscovery",
                    ])
                    .output();

                let mut child = Command::new("busctl")
                    .args([
                        "--system",
                        "monitor",
                        "--match",
                        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
                    ])
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .spawn()
                    .map_err(|e| format!("busctl monitor failed: {e}"))?;

                if let Some(stdout) = child.stdout.take() {
                    std::thread::Builder::new()
                        .name("ble-nearby-linux".into())
                        .spawn(move || {
                            let reader = BufReader::new(stdout);
                            let mut seen_fef3 = false;
                            for line in reader.lines().map_while(Result::ok) {
                                let lower = line.to_ascii_lowercase();
                                if lower.contains("0000fef3-0000-1000-8000-00805f9b34fb") {
                                    seen_fef3 = true;
                                    continue;
                                }
                                if seen_fef3 {
                                    seen_fef3 = false;
                                    if let Some(payload) = parse_hex_bytes(&line) {
                                        let mut section = Vec::with_capacity(2 + payload.len());
                                        section.extend_from_slice(
                                            &super::NEARBY_CONNECTIONS_BLE_UUID.to_le_bytes(),
                                        );
                                        section.extend_from_slice(&payload);
                                        if let Some(peer) =
                                            super::parse_nearby_ble_service_data(&section, -55)
                                        {
                                            on_peer(peer);
                                        }
                                    }
                                }
                            }
                        })
                        .ok();
                }
                Ok(Self { child: Some(child) })
            }
            #[cfg(not(target_os = "linux"))]
            {
                let _ = on_peer;
                Err("BLE 0xFEF3 active scanning is not enabled on this OS".into())
            }
        }

        pub fn stop(&mut self) {
            #[cfg(target_os = "linux")]
            {
                if let Some(mut c) = self.child.take() {
                    let _ = c.kill();
                    let _ = c.wait();
                }
                let _ = std::process::Command::new("busctl")
                    .args([
                        "--system",
                        "call",
                        "org.bluez",
                        "/org/bluez/hci0",
                        "org.bluez.Adapter1",
                        "StopDiscovery",
                    ])
                    .output();
            }
        }
    }
}

/// Cross-platform manager for Quick Share BLE advertising and Fast Initiation scanning:
/// 1. Nearby Connections BLE v2 (`0xFEF3`) when visible/receiving.
/// 2. Fast Initiation (`0xFE2C`) silent wake-up beacon when discovering peers.
/// 3. Passive BLE Fast Initiation (`0xFE2C`) watcher for nearby share notifications.
pub struct BleManager {
    nearby_publisher: Option<platform::PlatformBlePublisher>,
    fast_init_publisher: Option<platform::PlatformBlePublisher>,
    fast_init_watcher: Option<platform::PlatformBleWatcher>,
    nearby_scanner: Option<platform::PlatformBleNearbyScanner>,
}

impl BleManager {
    pub fn new() -> Self {
        Self {
            nearby_publisher: None,
            fast_init_publisher: None,
            fast_init_watcher: None,
            nearby_scanner: None,
        }
    }

    pub fn start_nearby_advertising(&mut self, endpoint_info: &EndpointInfo) {
        self.stop_nearby_advertising();
        let payload = build_nearby_ble_v2_service_data(endpoint_info);
        let extended = payload.len() + 2 > 27;
        match platform::PlatformBlePublisher::start(NEARBY_CONNECTIONS_BLE_UUID, &payload, extended)
        {
            Ok(pub_handle) => {
                info!(
                    "BLE 0xFEF3 advertising started (extended={extended}, {} bytes)",
                    payload.len()
                );
                self.nearby_publisher = Some(pub_handle);
            }
            Err(e) => {
                debug!("BLE 0xFEF3 advertising unavailable: {e}");
            }
        }
    }

    pub fn stop_nearby_advertising(&mut self) {
        if let Some(mut p) = self.nearby_publisher.take() {
            p.stop();
            debug!("BLE 0xFEF3 advertising stopped");
        }
    }

    pub fn start_fast_initiation(&mut self, silent: bool) {
        self.stop_fast_initiation();
        let payload = build_fast_init_service_data(silent);
        match platform::PlatformBlePublisher::start(FAST_INIT_SERVICE_UUID, &payload, false) {
            Ok(pub_handle) => {
                info!("BLE 0xFE2C Fast Initiation advertising started (silent={silent})");
                self.fast_init_publisher = Some(pub_handle);
            }
            Err(e) => {
                warn!("BLE 0xFE2C Fast Initiation unavailable: {e}");
            }
        }
    }

    pub fn stop_fast_initiation(&mut self) {
        if let Some(mut p) = self.fast_init_publisher.take() {
            p.stop();
            debug!("BLE 0xFE2C Fast Initiation stopped");
        }
    }

    pub fn start_fast_initiation_watcher(
        &mut self,
        on_detected: Arc<dyn Fn(bool, i16) + Send + Sync>,
    ) {
        if self.fast_init_watcher.is_some() {
            return;
        }
        match platform::PlatformBleWatcher::start(on_detected) {
            Ok(w) => {
                info!("BLE 0xFE2C Fast Initiation passive watcher started");
                self.fast_init_watcher = Some(w);
            }
            Err(e) => {
                debug!("BLE 0xFE2C Fast Initiation watcher unavailable: {e}");
            }
        }
    }

    pub fn stop_fast_initiation_watcher(&mut self) {
        if let Some(mut w) = self.fast_init_watcher.take() {
            w.stop();
            debug!("BLE 0xFE2C Fast Initiation watcher stopped");
        }
    }

    pub fn start_nearby_scanning(
        &mut self,
        on_peer: Arc<dyn Fn(BleDiscoveredPeer) + Send + Sync>,
    ) {
        if self.nearby_scanner.is_some() {
            return;
        }
        match platform::PlatformBleNearbyScanner::start(on_peer) {
            Ok(s) => {
                info!("BLE 0xFEF3 Nearby Connections active scanner started");
                self.nearby_scanner = Some(s);
            }
            Err(e) => {
                debug!("BLE 0xFEF3 scanner unavailable: {e}");
            }
        }
    }

    pub fn stop_nearby_scanning(&mut self) {
        if let Some(mut s) = self.nearby_scanner.take() {
            s.stop();
            debug!("BLE 0xFEF3 Nearby Connections scanner stopped");
        }
    }
}

impl Default for BleManager {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for BleManager {
    fn drop(&mut self) {
        self.stop_nearby_advertising();
        self.stop_fast_initiation();
        self.stop_fast_initiation_watcher();
        self.stop_nearby_scanning();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        crypto::certificates::METADATA_ENCRYPTION_KEY_LEN,
        models::DeviceType,
        protocol::endpoint_info::SharingAdvertisement,
    };

    #[test]
    fn fast_init_beacon_has_google_model_id() {
        let silent = build_fast_init_service_data(true);
        assert_eq!(&silent[0..3], &[0xFC, 0x12, 0x8E]);
        assert_eq!(silent[3], 0x05);
        assert_eq!(silent[4], 0x42);

        let notify = build_fast_init_service_data(false);
        assert_eq!(notify[3], 0x01);

        let mut section_notify = vec![0x2C, 0xFE];
        section_notify.extend_from_slice(&notify);
        assert_eq!(parse_fast_initiation_service_data(&section_notify), Some(false));

        let mut section_silent = vec![0x2C, 0xFE];
        section_silent.extend_from_slice(&silent);
        assert_eq!(parse_fast_initiation_service_data(&section_silent), Some(true));

        // Wrong UUID should return None
        assert_eq!(
            parse_fast_initiation_service_data(&[0xF3, 0xFE, 0xFC, 0x12, 0x8E, 0x01]),
            None
        );
    }

    #[test]
    fn ble_v2_payload_wraps_endpoint_info() {
        let adv = SharingAdvertisement {
            version: 0,
            has_device_name: true,
            device_type: DeviceType::Laptop,
            salt: [0x0e, 0x1b],
            encrypted_metadata_key: [0x13; METADATA_ENCRYPTION_KEY_LEN],
            device_name: Some("My PC".to_string()),
            qr_code_data: None,
            vendor_id: 0,
        };
        let ep = EndpointInfo::new("3QJQ".to_string(), adv);
        let data = build_nearby_ble_v2_service_data(&ep);
        assert_eq!(data[0], 0x48);
        assert_eq!(&data[1..4], &[0xFC, 0x9F, 0x5E]);
        assert_eq!(data[8], 0x23);
        assert_eq!(&data[9..12], &[0xFC, 0x9F, 0x5E]);
        assert_eq!(&data[12..16], b"3QJQ");

        let mut section = Vec::with_capacity(2 + data.len());
        section.extend_from_slice(&NEARBY_CONNECTIONS_BLE_UUID.to_le_bytes());
        section.extend_from_slice(&data);
        let parsed = parse_nearby_ble_service_data(&section, -52).expect("parse BLE v2");
        assert_eq!(parsed.endpoint_info.endpoint_id, "3QJQ");
        assert_eq!(
            parsed.endpoint_info.advertisement.device_name.as_deref(),
            Some("My PC")
        );
        assert_eq!(parsed.rssi, -52);
    }
}
