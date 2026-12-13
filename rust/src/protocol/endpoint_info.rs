use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use rand::{distributions::Alphanumeric, rngs::OsRng, Rng};
use sha2::{Digest, Sha256};

use crate::{
    crypto::certificates::{METADATA_ENCRYPTION_KEY_LEN, SALT_LEN},
    models::DeviceType,
};

pub const NEARBY_SHARING_SERVICE_ID: &str = "NearbySharing";
/// `_FC9F5ED42C8A._tcp.local.` — SHA-256("NearbySharing")[0..6] upper-hex.
pub const MDNS_SERVICE_TYPE: &str = "_FC9F5ED42C8A._tcp.local.";
pub const MDNS_AWARE_SERVICE_TYPE: &str = "_qs-aware._tcp.local.";

const PCP_P2P_CLUSTER: u8 = 2;
const ENDPOINT_INFO_VERSION: u8 = 0;

/// Compute the 3-byte service_id_hash for Nearby Connections EndpointInfo.
pub fn service_id_hash(service_id: &str) -> [u8; 3] {
    let digest = Sha256::digest(service_id.as_bytes());
    [digest[0], digest[1], digest[2]]
}

/// Generate a random 4-character alphanumeric endpoint_id (matching Nearby Connections).
pub fn generate_endpoint_id() -> String {
    OsRng
        .sample_iter(&Alphanumeric)
        .take(4)
        .map(char::from)
        .collect::<String>()
        .to_uppercase()
}

/// Nearby Sharing Advertisement carried inside Nearby Connections `EndpointInfo`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SharingAdvertisement {
    pub version: u8,
    pub has_device_name: bool,
    pub device_type: DeviceType,
    pub salt: [u8; SALT_LEN],
    pub encrypted_metadata_key: [u8; METADATA_ENCRYPTION_KEY_LEN],
    pub device_name: Option<String>,
    pub vendor_id: u8,
}

impl SharingAdvertisement {
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(1 + SALT_LEN + METADATA_ENCRYPTION_KEY_LEN + 32);
        // Byte 0: [version:3][has_device_name:1][device_type:3][reserved:1]
        let has_name_bit: u8 = if self.device_name.is_some() { 0 } else { 1 };
        // Note: in Google Nearby Sharing wire spec, bit 4 (0x10) is `has_device_name == 0` (0 means device name IS present, 1 means hidden/contacts-only).
        let header = ((self.version & 0x07) << 5)
            | ((has_name_bit & 0x01) << 4)
            | ((self.device_type.as_u8() & 0x07) << 1);
        out.push(header);
        out.extend_from_slice(&self.salt);
        out.extend_from_slice(&self.encrypted_metadata_key);
        if let Some(ref name) = self.device_name {
            let name_bytes = name.as_bytes();
            let truncated_len = name_bytes.len().min(255);
            out.push(truncated_len as u8);
            out.extend_from_slice(&name_bytes[..truncated_len]);
        }
        // Optional vendor_id TLV (type=1, len=1, value=vendor_id) when non-zero
        if self.vendor_id != 0 {
            out.push(0x01);
            out.push(0x01);
            out.push(self.vendor_id);
        }
        out
    }

    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        let min_len = 1 + SALT_LEN + METADATA_ENCRYPTION_KEY_LEN;
        if bytes.len() < min_len {
            return None;
        }
        let header = bytes[0];
        let version = (header >> 5) & 0x07;
        let device_name_hidden = ((header >> 4) & 0x01) != 0;
        let device_type = DeviceType::from_u8((header >> 1) & 0x07);

        let mut salt = [0u8; SALT_LEN];
        salt.copy_from_slice(&bytes[1..1 + SALT_LEN]);

        let mut encrypted_metadata_key = [0u8; METADATA_ENCRYPTION_KEY_LEN];
        encrypted_metadata_key
            .copy_from_slice(&bytes[1 + SALT_LEN..1 + SALT_LEN + METADATA_ENCRYPTION_KEY_LEN]);

        let mut cursor = min_len;
        let device_name = if !device_name_hidden && cursor < bytes.len() {
            let name_len = bytes[cursor] as usize;
            cursor += 1;
            if cursor + name_len <= bytes.len() {
                let s = String::from_utf8_lossy(&bytes[cursor..cursor + name_len]).to_string();
                cursor += name_len;
                Some(s)
            } else {
                None
            }
        } else {
            None
        };

        let mut vendor_id = 0u8;
        if cursor + 3 <= bytes.len() && bytes[cursor] == 0x01 && bytes[cursor + 1] == 0x01 {
            vendor_id = bytes[cursor + 2];
        }

        Some(Self {
            version,
            has_device_name: device_name.is_some(),
            device_type,
            salt,
            encrypted_metadata_key,
            device_name,
            vendor_id,
        })
    }
}

/// Complete Nearby Connections mDNS `EndpointInfo` payload (`n` TXT record + instance name).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EndpointInfo {
    pub endpoint_id: String,
    pub service_hash: [u8; 3],
    pub advertisement: SharingAdvertisement,
}

impl EndpointInfo {
    pub fn new(endpoint_id: String, advertisement: SharingAdvertisement) -> Self {
        Self {
            endpoint_id,
            service_hash: service_id_hash(NEARBY_SHARING_SERVICE_ID),
            advertisement,
        }
    }

    /// Encode the mDNS instance name prefix (base64url of `[ver|pcp][endpoint_id:4][service_hash:3][0,0]`).
    pub fn encode_instance_name(&self) -> String {
        let mut raw = Vec::with_capacity(10);
        raw.push(((ENDPOINT_INFO_VERSION & 0x07) << 5) | (PCP_P2P_CLUSTER & 0x1F));
        let mut eid = self.endpoint_id.as_bytes().to_vec();
        eid.resize(4, b'0');
        raw.extend_from_slice(&eid[..4]);
        raw.extend_from_slice(&self.service_hash);
        raw.push(0x00);
        raw.push(0x00);
        URL_SAFE_NO_PAD.encode(raw)
    }

    /// Encode the TXT `n` record value (base64url of `SharingAdvertisement`).
    pub fn encode_txt_n(&self) -> String {
        URL_SAFE_NO_PAD.encode(self.advertisement.to_bytes())
    }

    /// Decode from mDNS instance name + TXT `n` record value.
    pub fn decode_from_mdns(instance_name: &str, txt_n: &str) -> Option<Self> {
        let inst_raw = URL_SAFE_NO_PAD.decode(instance_name).ok()?;
        if inst_raw.len() < 8 {
            return None;
        }
        let endpoint_id = String::from_utf8_lossy(&inst_raw[1..5]).to_string();
        let mut service_hash = [0u8; 3];
        service_hash.copy_from_slice(&inst_raw[5..8]);
        let adv_raw = URL_SAFE_NO_PAD.decode(txt_n).ok()?;
        let advertisement = SharingAdvertisement::from_bytes(&adv_raw)?;
        Some(Self {
            endpoint_id,
            service_hash,
            advertisement,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn service_id_hash_matches_nearby_sharing() {
        let digest = Sha256::digest(NEARBY_SHARING_SERVICE_ID.as_bytes());
        assert_eq!(hex::encode_upper(&digest[..6]), "FC9F5ED42C8A");
    }

    #[test]
    fn endpoint_info_mdns_roundtrip() {
        let adv = SharingAdvertisement {
            version: 0,
            has_device_name: true,
            device_type: DeviceType::Laptop,
            salt: [0x12, 0x34],
            encrypted_metadata_key: [0xAB; METADATA_ENCRYPTION_KEY_LEN],
            device_name: Some("Matveu PC".to_string()),
            vendor_id: 0,
        };
        let ep = EndpointInfo::new("ABCD".to_string(), adv.clone());
        let inst = ep.encode_instance_name();
        let txt_n = ep.encode_txt_n();

        let decoded = EndpointInfo::decode_from_mdns(&inst, &txt_n).unwrap();
        assert_eq!(decoded.endpoint_id, "ABCD");
        assert_eq!(decoded.advertisement.device_name.as_deref(), Some("Matveu PC"));
        assert_eq!(decoded.advertisement.device_type, DeviceType::Laptop);
        assert_eq!(decoded.advertisement.salt, [0x12, 0x34]);
    }
}
