use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes128Gcm, Nonce,
};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use hkdf::Hkdf;
use p256::ecdsa::{
    signature::{Signer, Verifier},
    Signature, SigningKey, VerifyingKey,
};
use rand::{rngs::OsRng, RngCore};
use sha2::Sha256;
use subtle::ConstantTimeEq;
use url::Url;

/// Official Android Quick Share QR code URL prefix recognized by Google Play Services.
/// Verified against `NearDrop/PROTOCOL.md` & Android Quick Share App Link intent filters.
pub const QR_CODE_BASE_URL: &str = "https://quickshare.google/qrcode";

/// Role of this device in an active Quick Share QR session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QrSessionRole {
    /// This PC generated the QR code (sender) and waits for an Android receiver to scan it
    /// and advertise TLV type 1 (`kQrCode`) over mDNS.
    Sender,
    /// This PC scanned/pasted a remote sender's QR URL and advertises TLV type 1 (`kQrCode`)
    /// so the remote sender discovers and connects to us automatically.
    Receiver,
}

#[derive(Debug, Clone)]
pub struct QrCodeSession {
    pub role: QrSessionRole,
    /// Raw 35-byte `#key=` payload: `[0x00, 0x00, 0x02|0x03, X_coord:32]`.
    pub key_data: Vec<u8>,
    /// 16-byte `HKDF-SHA256(ikm=key_data, salt="", info="advertisingContext")`.
    pub advertising_token: [u8; 16],
    /// 16-byte `HKDF-SHA256(ikm=key_data, salt="", info="encryptionKey")`.
    pub name_encryption_key: [u8; 16],
    /// Present when `role == Sender` (used to sign UKEY2 auth_string into `qr_code_handshake_data`).
    signing_key_bytes: Option<[u8; 32]>,
    /// SEC1 compressed verifying key (33 bytes) extracted from `key_data[2..35]`.
    pub verifying_key_sec1: Vec<u8>,
    /// Full shareable QR URL (`https://quickshare.google/qrcode#key=...`).
    pub url: String,
}

impl QrCodeSession {
    /// Generates a new Quick Share sender QR session (`https://quickshare.google/qrcode#key=...`)
    /// using an ephemeral NIST P-256 ECDSA key pair.
    pub fn generate_sender() -> Self {
        let signing_key = SigningKey::random(&mut OsRng);
        let verifying_key = VerifyingKey::from(&signing_key);
        let compressed = verifying_key.to_encoded_point(true);
        let sec1 = compressed.as_bytes(); // 33 bytes: [0x02|0x03, X:32]

        // Format: 2-byte version prefix [0x00, 0x00] + 33-byte compressed P-256 public key
        let mut key_data = Vec::with_capacity(2 + sec1.len());
        key_data.extend_from_slice(&[0x00, 0x00]);
        key_data.extend_from_slice(sec1);

        let (advertising_token, name_encryption_key) = derive_qr_keys(&key_data);
        let key_b64 = URL_SAFE_NO_PAD.encode(&key_data);
        let url = format!("{QR_CODE_BASE_URL}#key={key_b64}");

        let mut sk_bytes = [0u8; 32];
        sk_bytes.copy_from_slice(&signing_key.to_bytes());

        Self {
            role: QrSessionRole::Sender,
            key_data,
            advertising_token,
            name_encryption_key,
            signing_key_bytes: Some(sk_bytes),
            verifying_key_sec1: sec1.to_vec(),
            url,
        }
    }

    /// Parses an Android/Quick Share QR URL (`https://quickshare.google/qrcode#key=...`
    /// or `https://near.by/qrcode#key=...` / `?key=...`) to join a remote sender's QR session.
    pub fn parse_url(raw_url: &str) -> Option<Self> {
        let parsed = Url::parse(raw_url.trim()).ok()?;
        if parsed.scheme() != "https" {
            return None;
        }
        let host = parsed.host_str()?;
        if host != "quickshare.google" && host != "near.by" && host != "nearby.google.com" {
            return None;
        }

        // Official Android Quick Share puts `key=...` in the URL fragment (`#key=XXX`);
        // also accept query `?key=XXX` for flexibility.
        let mut key_b64: Option<String> = None;
        if let Some(frag) = parsed.fragment() {
            for part in frag.split('&') {
                if let Some(val) = part.strip_prefix("key=") {
                    key_b64 = Some(val.to_string());
                    break;
                }
            }
        }
        if key_b64.is_none() {
            for (k, v) in parsed.query_pairs() {
                if k == "key" {
                    key_b64 = Some(v.into_owned());
                    break;
                }
            }
        }

        let b64 = key_b64?;
        let trimmed = b64.trim_end_matches('=');
        let key_data = URL_SAFE_NO_PAD.decode(trimmed.as_bytes()).ok()?;

        // Expected: [0x00, 0x00, 0x02|0x03, X:32] (35 bytes)
        if key_data.len() != 35 || key_data[0] != 0x00 || key_data[1] != 0x00 {
            return None;
        }
        let sec1 = key_data[2..].to_vec();
        if sec1[0] != 0x02 && sec1[0] != 0x03 {
            return None;
        }
        // Validate curve point
        let _vk = VerifyingKey::from_sec1_bytes(&sec1).ok()?;
        let (advertising_token, name_encryption_key) = derive_qr_keys(&key_data);

        Some(Self {
            role: QrSessionRole::Receiver,
            key_data,
            advertising_token,
            name_encryption_key,
            signing_key_bytes: None,
            verifying_key_sec1: sec1,
            url: raw_url.trim().to_string(),
        })
    }

    /// Checks whether a discovered peer's TLV type 1 (`qr_code_data`) matches this sender QR session.
    /// Returns:
    /// - `Some(None)` if the peer is visible and its TLV equals `advertising_token`.
    /// - `Some(Some(decrypted_name))` if the peer is hidden and AES-128-GCM decryption succeeds.
    /// - `None` if the peer does not belong to this QR session.
    pub fn match_peer_qr_tlv(&self, qr_tlv: &[u8]) -> Option<Option<String>> {
        if qr_tlv.len() == self.advertising_token.len()
            && qr_tlv.ct_eq(&self.advertising_token).unwrap_u8() == 1
        {
            return Some(None);
        }

        // Hidden device: [12-byte IV][ciphertext][16-byte GCM tag], AAD = advertising_token
        if qr_tlv.len() > 12 + 16 {
            let cipher = Aes128Gcm::new_from_slice(&self.name_encryption_key).ok()?;
            let nonce = Nonce::from_slice(&qr_tlv[..12]);
            let plaintext = cipher
                .decrypt(
                    nonce,
                    Payload {
                        msg: &qr_tlv[12..],
                        aad: &self.advertising_token,
                    },
                )
                .ok()?;
            let name = String::from_utf8(plaintext).ok()?;
            return Some(Some(name));
        }

        None
    }

    /// Builds the TLV type 1 (`kQrCode`) payload to embed in our mDNS `SharingAdvertisement`
    /// when this device is acting as a QR Receiver (`role == Receiver`).
    pub fn build_receiver_qr_tlv(&self, visible_name: Option<&str>) -> Option<Vec<u8>> {
        if let Some(name) = visible_name {
            // Hidden mode: encrypt name with AES-128-GCM(iv:12, aad=advertising_token)
            let cipher = Aes128Gcm::new_from_slice(&self.name_encryption_key).ok()?;
            let mut iv = [0u8; 12];
            OsRng.fill_bytes(&mut iv);
            let nonce = Nonce::from_slice(&iv);
            let ct = cipher
                .encrypt(
                    nonce,
                    Payload {
                        msg: name.as_bytes(),
                        aad: &self.advertising_token,
                    },
                )
                .ok()?;
            let mut out = Vec::with_capacity(12 + ct.len());
            out.extend_from_slice(&iv);
            out.extend_from_slice(&ct);
            Some(out)
        } else {
            // Visible mode: send raw 16-byte advertising_token
            Some(self.advertising_token.to_vec())
        }
    }

    /// Computes `qr_code_handshake_data` placed in `PairedKeyEncryptionFrame` by the sender:
    /// 64-byte IEEE P1363 (raw `R || S`) ECDSA-P256 signature of the 32-byte UKEY2 auth string.
    pub fn sign_handshake_auth(&self, auth_string: &[u8]) -> Option<Vec<u8>> {
        let sk_bytes = self.signing_key_bytes.as_ref()?;
        let sk = SigningKey::from_bytes(sk_bytes.into()).ok()?;
        let sig: Signature = sk.sign(auth_string);
        Some(sig.to_bytes().to_vec()) // p256 Signature::to_bytes() is 64-byte IEEE P1363 (R || S)
    }

    /// Verifies `qr_code_handshake_data` (64-byte IEEE P1363 ECDSA-P256 signature of UKEY2 auth string)
    /// against the public key carried in the QR URL.
    pub fn verify_handshake_auth(&self, auth_string: &[u8], remote_sig: &[u8]) -> bool {
        let Ok(vk) = VerifyingKey::from_sec1_bytes(&self.verifying_key_sec1) else {
            return false;
        };
        if let Ok(sig) = Signature::from_slice(remote_sig) {
            if vk.verify(auth_string, &sig).is_ok() {
                return true;
            }
        }
        if let Ok(sig) = Signature::from_der(remote_sig) {
            if vk.verify(auth_string, &sig).is_ok() {
                return true;
            }
        }
        false
    }
}

fn derive_qr_keys(key_data: &[u8]) -> ([u8; 16], [u8; 16]) {
    let hk = Hkdf::<Sha256>::new(Some(&[]), key_data);
    let mut advertising_token = [0u8; 16];
    let mut name_encryption_key = [0u8; 16];
    hk.expand(b"advertisingContext", &mut advertising_token)
        .expect("16 bytes HKDF output");
    hk.expand(b"encryptionKey", &mut name_encryption_key)
        .expect("16 bytes HKDF output");
    (advertising_token, name_encryption_key)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qr_url_matches_android_quick_share_format_and_crypto() {
        let sender = QrCodeSession::generate_sender();
        assert!(sender.url.starts_with("https://quickshare.google/qrcode#key="));
        assert_eq!(sender.key_data.len(), 35);
        assert_eq!(&sender.key_data[..2], &[0x00, 0x00]);
        assert!(sender.key_data[2] == 0x02 || sender.key_data[2] == 0x03);

        let receiver = QrCodeSession::parse_url(&sender.url).unwrap();
        assert_eq!(receiver.advertising_token, sender.advertising_token);
        assert_eq!(receiver.name_encryption_key, sender.name_encryption_key);

        // Visible device TLV matching
        let visible_tlv = receiver.build_receiver_qr_tlv(None).unwrap();
        assert_eq!(sender.match_peer_qr_tlv(&visible_tlv), Some(None));

        // Hidden device AES-128-GCM encrypted name matching
        let hidden_tlv = receiver.build_receiver_qr_tlv(Some("Pixel 9 Pro")).unwrap();
        assert_eq!(
            sender.match_peer_qr_tlv(&hidden_tlv),
            Some(Some("Pixel 9 Pro".to_string()))
        );

        // 64-byte IEEE P1363 ECDSA signature of UKEY2 auth string
        let auth = [0x42u8; 32];
        let sig = sender.sign_handshake_auth(&auth).unwrap();
        assert_eq!(sig.len(), 64);
        assert!(receiver.verify_handshake_auth(&auth, &sig));
        assert!(!receiver.verify_handshake_auth(&[0x99u8; 32], &sig));
    }
}
