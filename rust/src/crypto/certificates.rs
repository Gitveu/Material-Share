use aes::cipher::{KeyIvInit, StreamCipher};
use chrono::Utc;
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use p256::{
    ecdsa::{
        signature::{Signer, Verifier},
        Signature, SigningKey, VerifyingKey,
    },
    pkcs8::{DecodePrivateKey, DecodePublicKey, EncodePrivateKey, EncodePublicKey},
};
use prost::Message;
use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use subtle::ConstantTimeEq;
use thiserror::Error;

use crate::{models::Visibility, proto::wire::EncryptedMetadata};

type Aes256Ctr = ctr::Ctr128BE<aes::Aes256>;
type HmacSha256 = Hmac<Sha256>;

pub const SECRET_ID_LEN: usize = 32;
pub const METADATA_ENCRYPTION_KEY_LEN: usize = 14;
pub const SALT_LEN: usize = 2;
pub const AUTHENTICITY_KEY_LEN: usize = 32;
pub const CERT_VALIDITY_MS: i64 = 72 * 3600 * 1000; // 72h matching NearbySharePrivateCertificate

#[derive(Debug, Error)]
pub enum CertError {
    #[error("key encoding/decoding error: {0}")]
    Key(String),
    #[error("crypto error: {0}")]
    Crypto(String),
    #[error("protobuf error: {0}")]
    Proto(#[from] prost::DecodeError),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PrivateCertificate {
    pub id: Vec<u8>,
    pub visibility: Visibility,
    pub not_before_ms: i64,
    pub not_after_ms: i64,
    pub private_key_pkcs8: Vec<u8>,
    pub public_key_spki: Vec<u8>,
    pub secret_key: Vec<u8>,
    pub metadata_encryption_key: Vec<u8>,
    pub encrypted_metadata_bytes: Vec<u8>,
    pub metadata_encryption_key_tag: Vec<u8>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PublicCertificate {
    pub secret_id: Vec<u8>,
    pub authenticity_key: Vec<u8>,
    pub public_key_spki: Vec<u8>,
    pub not_before_ms: i64,
    pub not_after_ms: i64,
    pub encrypted_metadata_bytes: Vec<u8>,
    pub metadata_encryption_key_tag: Vec<u8>,
    pub for_self_share: bool,
}

#[derive(Debug, Clone)]
pub struct DecryptedPeerMetadata {
    pub device_name: String,
    pub full_name: Option<String>,
    pub icon_url: Option<String>,
    pub account_name: Option<String>,
    pub for_self_share: bool,
    pub secret_id: Vec<u8>,
}

fn derive_aes_key_and_iv(ikm: &[u8], salt: Option<&[u8]>) -> Result<([u8; 32], [u8; 16]), CertError> {
    let hk = Hkdf::<Sha256>::new(salt, ikm);
    let mut key = [0u8; 32];
    let mut iv = [0u8; 16];
    hk.expand(&[], &mut key)
        .map_err(|_| CertError::Crypto("hkdf key".into()))?;
    // Distinct info for IV derivation
    hk.expand(b"iv", &mut iv)
        .map_err(|_| CertError::Crypto("hkdf iv".into()))?;
    Ok((key, iv))
}

fn aes_ctr_xor(key: &[u8; 32], iv: &[u8; 16], input: &[u8]) -> Vec<u8> {
    let mut buf = input.to_vec();
    let mut cipher = Aes256Ctr::new(key.into(), iv.into());
    cipher.apply_keystream(&mut buf);
    buf
}

fn hmac_sha256(key: &[u8], data: &[u8]) -> Result<Vec<u8>, CertError> {
    let mut mac =
        HmacSha256::new_from_slice(key).map_err(|_| CertError::Crypto("invalid hmac key".into()))?;
    mac.update(data);
    Ok(mac.finalize().into_bytes().to_vec())
}

impl PrivateCertificate {
    pub fn generate(
        visibility: Visibility,
        device_name: &str,
        full_name: Option<&str>,
        icon_url: Option<&str>,
        account_name: Option<&str>,
    ) -> Result<Self, CertError> {
        let signing_key = SigningKey::random(&mut OsRng);
        let verifying_key = signing_key.verifying_key();

        let private_key_pkcs8 = signing_key
            .to_pkcs8_der()
            .map_err(|e| CertError::Key(e.to_string()))?
            .as_bytes()
            .to_vec();
        let public_key_spki = verifying_key
            .to_public_key_der()
            .map_err(|e| CertError::Key(e.to_string()))?
            .as_bytes()
            .to_vec();

        let mut secret_key = vec![0u8; AUTHENTICITY_KEY_LEN];
        OsRng.fill_bytes(&mut secret_key);

        let mut metadata_encryption_key = vec![0u8; METADATA_ENCRYPTION_KEY_LEN];
        OsRng.fill_bytes(&mut metadata_encryption_key);

        let id = hmac_sha256(&secret_key, &public_key_spki)?;

        let metadata = EncryptedMetadata {
            device_name: Some(device_name.to_string()),
            full_name: full_name.map(str::to_string),
            icon_url: icon_url.map(str::to_string),
            bluetooth_mac_address: None,
            obfuscated_gaia_id: None,
            account_name: account_name.map(str::to_string),
        };
        let metadata_bytes = metadata.encode_to_vec();

        let (key, iv) = derive_aes_key_and_iv(&metadata_encryption_key, Some(&secret_key))?;
        let encrypted_metadata_bytes = aes_ctr_xor(&key, &iv, &metadata_bytes);
        let metadata_encryption_key_tag = hmac_sha256(&secret_key, &metadata_encryption_key)?;

        let now = Utc::now().timestamp_millis();
        Ok(Self {
            id,
            visibility,
            not_before_ms: now,
            not_after_ms: now + CERT_VALIDITY_MS,
            private_key_pkcs8,
            public_key_spki,
            secret_key,
            metadata_encryption_key,
            encrypted_metadata_bytes,
            metadata_encryption_key_tag,
        })
    }

    pub fn to_public_certificate(&self, for_self_share: bool) -> PublicCertificate {
        PublicCertificate {
            secret_id: self.id.clone(),
            authenticity_key: self.secret_key.clone(),
            public_key_spki: self.public_key_spki.clone(),
            not_before_ms: self.not_before_ms,
            not_after_ms: self.not_after_ms,
            encrypted_metadata_bytes: self.encrypted_metadata_bytes.clone(),
            metadata_encryption_key_tag: self.metadata_encryption_key_tag.clone(),
            for_self_share,
        }
    }

    /// Encrypts the 14-byte `metadata_encryption_key` with a random 2-byte salt
    /// for inclusion in a Nearby Sharing Advertisement.
    pub fn encrypt_metadata_key(&self) -> Result<([u8; SALT_LEN], [u8; METADATA_ENCRYPTION_KEY_LEN]), CertError> {
        let mut salt = [0u8; SALT_LEN];
        OsRng.fill_bytes(&mut salt);
        let (key, iv) = derive_aes_key_and_iv(&self.secret_key, Some(&salt))?;
        let enc = aes_ctr_xor(&key, &iv, &self.metadata_encryption_key);
        let mut out = [0u8; METADATA_ENCRYPTION_KEY_LEN];
        out.copy_from_slice(&enc[..METADATA_ENCRYPTION_KEY_LEN]);
        Ok((salt, out))
    }

    pub fn sign(&self, payload: &[u8]) -> Result<Vec<u8>, CertError> {
        let signing_key = SigningKey::from_pkcs8_der(&self.private_key_pkcs8)
            .map_err(|e| CertError::Key(e.to_string()))?;
        let sig: Signature = signing_key.sign(payload);
        Ok(sig.to_der().as_bytes().to_vec())
    }

    /// Derives the 6-byte `secret_id_hash` placed in `PairedKeyEncryptionFrame`
    /// (`HKDF-SHA256(salt=secret_key, ikm=auth_token, info="", len=6)`).
    pub fn hash_authentication_token(&self, auth_token: &[u8]) -> Result<Vec<u8>, CertError> {
        let hk = Hkdf::<Sha256>::new(Some(&self.secret_key), auth_token);
        let mut out = [0u8; 6];
        hk.expand(&[], &mut out)
            .map_err(|_| CertError::Crypto("hkdf auth token hash".into()))?;
        Ok(out.to_vec())
    }

    pub fn is_valid_at(&self, now_ms: i64) -> bool {
        now_ms >= self.not_before_ms && now_ms <= self.not_after_ms
    }
}

impl PublicCertificate {
    /// Attempts to decrypt a peer's Advertisement (`salt`, `encrypted_metadata_key`)
    /// using this public certificate. Returns `Some(DecryptedPeerMetadata)` on match.
    pub fn try_decrypt_advertisement(
        &self,
        salt: &[u8; SALT_LEN],
        encrypted_metadata_key: &[u8; METADATA_ENCRYPTION_KEY_LEN],
    ) -> Result<Option<DecryptedPeerMetadata>, CertError> {
        let (key, iv) = derive_aes_key_and_iv(&self.authenticity_key, Some(salt))?;
        let candidate_key = aes_ctr_xor(&key, &iv, encrypted_metadata_key);
        let candidate_tag = hmac_sha256(&self.authenticity_key, &candidate_key)?;
        if candidate_tag
            .ct_eq(&self.metadata_encryption_key_tag)
            .unwrap_u8()
            != 1
        {
            return Ok(None);
        }

        let (meta_key, meta_iv) = derive_aes_key_and_iv(&candidate_key, Some(&self.authenticity_key))?;
        let plain = aes_ctr_xor(&meta_key, &meta_iv, &self.encrypted_metadata_bytes);
        let meta = EncryptedMetadata::decode(plain.as_slice())?;
        Ok(Some(DecryptedPeerMetadata {
            device_name: meta.device_name.unwrap_or_else(|| "Nearby Device".into()),
            full_name: meta.full_name,
            icon_url: meta.icon_url,
            account_name: meta.account_name,
            for_self_share: self.for_self_share,
            secret_id: self.secret_id.clone(),
        }))
    }

    pub fn verify_signature(&self, payload: &[u8], signature_der: &[u8]) -> bool {
        let Ok(verifying_key) = VerifyingKey::from_public_key_der(&self.public_key_spki) else {
            return false;
        };
        let Ok(sig) = Signature::from_der(signature_der) else {
            return false;
        };
        verifying_key.verify(payload, &sig).is_ok()
    }

    pub fn verify_secret_id_hash(&self, auth_token: &[u8], remote_hash: &[u8]) -> bool {
        if remote_hash.len() != 6 {
            return false;
        }
        let hk = Hkdf::<Sha256>::new(Some(&self.authenticity_key), auth_token);
        let mut expected = [0u8; 6];
        if hk.expand(&[], &mut expected).is_err() {
            return false;
        }
        expected.ct_eq(remote_hash).unwrap_u8() == 1
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn certificate_advertisement_and_signature_roundtrip() {
        let priv_cert = PrivateCertificate::generate(
            Visibility::YourDevices,
            "Workstation",
            Some("Test User"),
            None,
            Some("user@example.com"),
        )
        .unwrap();
        let pub_cert = priv_cert.to_public_certificate(true);

        let (salt, enc_key) = priv_cert.encrypt_metadata_key().unwrap();
        let decrypted = pub_cert
            .try_decrypt_advertisement(&salt, &enc_key)
            .unwrap()
            .expect("should match certificate");
        assert_eq!(decrypted.device_name, "Workstation");
        assert_eq!(decrypted.full_name.as_deref(), Some("Test User"));
        assert!(decrypted.for_self_share);

        let sig = priv_cert.sign(b"auth_token_bytes").unwrap();
        assert!(pub_cert.verify_signature(b"auth_token_bytes", &sig));
        assert!(!pub_cert.verify_signature(b"tampered", &sig));
    }
}
