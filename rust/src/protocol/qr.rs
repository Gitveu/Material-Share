use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use hmac::{Hmac, Mac};
use rand::{rngs::OsRng, RngCore};
use sha2::Sha256;
use subtle::ConstantTimeEq;
use url::Url;

type HmacSha256 = Hmac<Sha256>;

/// Exact base URL extracted from `nearby_share.exe` (`0x1424...`: `https://near.by/qrcode`).
pub const QR_CODE_BASE_URL: &str = "https://near.by/qrcode";

#[derive(Debug, Clone)]
pub struct QrCodeSession {
    pub shared_key: [u8; 32],
    pub endpoint_id: String,
    pub ip: Option<String>,
    pub port: Option<u16>,
    pub url: String,
}

impl QrCodeSession {
    pub fn generate(endpoint_id: &str, ip: Option<&str>, port: Option<u16>) -> Self {
        let mut shared_key = [0u8; 32];
        OsRng.fill_bytes(&mut shared_key);
        let key_b64 = URL_SAFE_NO_PAD.encode(shared_key);

        let mut url = Url::parse(QR_CODE_BASE_URL).expect("valid base url");
        {
            let mut pairs = url.query_pairs_mut();
            pairs.append_pair("key", &key_b64);
            pairs.append_pair("eid", endpoint_id);
            if let (Some(addr), Some(p)) = (ip, port) {
                pairs.append_pair("addr", &format!("{addr}:{p}"));
            }
        }

        Self {
            shared_key,
            endpoint_id: endpoint_id.to_string(),
            ip: ip.map(str::to_string),
            port,
            url: url.to_string(),
        }
    }

    pub fn parse_url(raw_url: &str) -> Option<Self> {
        let parsed = Url::parse(raw_url).ok()?;
        if parsed.scheme() != "https" {
            return None;
        }
        let host = parsed.host_str()?;
        if host != "near.by" && host != "quickshare.google" && host != "nearby.google.com" {
            return None;
        }

        let mut key_b64 = None;
        let mut endpoint_id = None;
        let mut ip = None;
        let mut port = None;

        for (k, v) in parsed.query_pairs() {
            match k.as_ref() {
                "key" => key_b64 = Some(v.into_owned()),
                "eid" => endpoint_id = Some(v.into_owned()),
                "addr" => {
                    if let Some((h, p_str)) = v.rsplit_once(':') {
                        if let Ok(p) = p_str.parse::<u16>() {
                            ip = Some(h.trim_matches(|c| c == '[' || c == ']').to_string());
                            port = Some(p);
                        }
                    }
                }
                _ => {}
            }
        }

        let key_bytes = URL_SAFE_NO_PAD.decode(key_b64?.as_bytes()).ok()?;
        if key_bytes.len() != 32 {
            return None;
        }
        let mut shared_key = [0u8; 32];
        shared_key.copy_from_slice(&key_bytes);

        Some(Self {
            shared_key,
            endpoint_id: endpoint_id.unwrap_or_default(),
            ip,
            port,
            url: raw_url.to_string(),
        })
    }

    /// Computes `qr_code_handshake_data` placed in `PairedKeyEncryptionFrame`.
    pub fn compute_handshake_tag(&self, auth_string: &[u8]) -> Vec<u8> {
        let mut mac = HmacSha256::new_from_slice(&self.shared_key).expect("32-byte key");
        mac.update(b"NEARBY_QR_HANDSHAKE_V1");
        mac.update(auth_string);
        mac.finalize().into_bytes().to_vec()
    }

    pub fn verify_handshake_tag(&self, auth_string: &[u8], remote_tag: &[u8]) -> bool {
        let expected = self.compute_handshake_tag(auth_string);
        expected.ct_eq(remote_tag).unwrap_u8() == 1
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qr_url_and_handshake_roundtrip() {
        let session = QrCodeSession::generate("AB12", Some("192.168.1.10"), Some(45678));
        assert!(session.url.starts_with("https://near.by/qrcode?"));
        let parsed = QrCodeSession::parse_url(&session.url).unwrap();
        assert_eq!(parsed.shared_key, session.shared_key);
        assert_eq!(parsed.endpoint_id, "AB12");
        assert_eq!(parsed.ip.as_deref(), Some("192.168.1.10"));
        assert_eq!(parsed.port, Some(45678));

        let tag = session.compute_handshake_tag(b"ukey2-auth");
        assert!(parsed.verify_handshake_tag(b"ukey2-auth", &tag));
        assert!(!parsed.verify_handshake_tag(b"wrong", &tag));
    }
}
