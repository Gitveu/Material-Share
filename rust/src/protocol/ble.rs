use rand::{rngs::OsRng, RngCore};
use tracing::{debug, info, warn};

use crate::protocol::endpoint_info::EndpointInfo;

/// 16-bit BLE Service UUID for Google Fast Initiation (`0xFE2C`).
pub const FAST_INIT_SERVICE_UUID: u16 = 0xFE2C;
/// 16-bit BLE Service UUID for Google Nearby Connections (`0xFEF3`).
pub const NEARBY_CONNECTIONS_BLE_UUID: u16 = 0xFEF3;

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
    use windows::{
        Devices::Bluetooth::Advertisement::{
            BluetoothLEAdvertisement, BluetoothLEAdvertisementDataSection,
            BluetoothLEAdvertisementPublisher,
        },
        Storage::Streams::{ByteOrder, DataWriter},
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
}

#[cfg(not(target_os = "windows"))]
mod platform {
    pub struct PlatformBlePublisher;

    impl PlatformBlePublisher {
        pub fn start(
            _service_uuid16: u16,
            _payload: &[u8],
            _extended: bool,
        ) -> Result<Self, String> {
            Err("BLE peripheral Service Data advertising is not supported on this OS".into())
        }

        pub fn stop(&mut self) {}
    }
}

/// Cross-platform manager for Quick Share BLE advertising:
/// 1. Nearby Connections BLE v2 (`0xFEF3`) when visible/receiving.
/// 2. Fast Initiation (`0xFE2C`) silent wake-up beacon when discovering peers.
pub struct BleManager {
    nearby_publisher: Option<platform::PlatformBlePublisher>,
    fast_init_publisher: Option<platform::PlatformBlePublisher>,
}

impl BleManager {
    pub fn new() -> Self {
        Self {
            nearby_publisher: None,
            fast_init_publisher: None,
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
    }
}
