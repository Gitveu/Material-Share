use aes::cipher::{KeyIvInit, StreamCipher};
use aes_gcm::{aead::Aead, Aes256Gcm, KeyInit, Nonce};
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
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use thiserror::Error;

use crate::{
    models::Visibility,
    proto::wire::{EncryptedMetadata, ProtoTimestamp, PublicCertificateProto},
};

type Aes256Ctr = ctr::Ctr128BE<aes::Aes256>;
type HmacSha256 = Hmac<Sha256>;

pub const SECRET_ID_LEN: usize = 32;
pub const METADATA_ENCRYPTION_KEY_LEN: usize = 14;
pub const SALT_LEN: usize = 2;
pub const SECRET_KEY_LEN: usize = 32;
pub const AUTH_TOKEN_HASH_LEN: usize = 6;
pub const CERT_VALIDITY_MS: i64 = 72 * 3600 * 1000; // 72h (`kNearbyShareCertificateValidityPeriod`)
/// Public certificate validity tolerance (`kNearbySharePublicCertificateValidityBoundOffsetTolerance`).
pub const PUBLIC_CERT_TOLERANCE_MS: i64 = 30 * 60 * 1000;
/// `kNearbyShareSenderVerificationPrefix` (`sharing/certificates/constants.h`).
pub const SENDER_VERIFICATION_PREFIX: u8 = 0x01;
/// `kNearbyShareReceiverVerificationPrefix` (`sharing/certificates/constants.h`).
pub const RECEIVER_VERIFICATION_PREFIX: u8 = 0x02;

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
    #[serde(default)]
    pub binding_id: String,
}

#[derive(Debug, Clone)]
pub struct DecryptedPeerMetadata {
    pub device_name: String,
    pub full_name: Option<String>,
    pub icon_url: Option<String>,
    pub account_name: Option<String>,
    pub bluetooth_mac_address: Option<[u8; 6]>,
    pub for_self_share: bool,
    pub secret_id: Vec<u8>,
}

/// `DeriveNearbyShareKey` (`sharing/certificates/common.cc`):
/// `HKDF-SHA256(salt = [], ikm = key, info = [], len = new_num_bytes)`.
fn derive_nearby_share_key(key: &[u8], out: &mut [u8]) -> Result<(), CertError> {
    let hk = Hkdf::<Sha256>::new(None, key);
    hk.expand(&[], out)
        .map_err(|_| CertError::Crypto("hkdf derive_nearby_share_key failed".into()))
}

/// `CreateMetadataEncryptionKeyTag` / `VerifyMetadataEncryptionKeyTag`:
/// `HMAC-SHA256(key = [0u8; 32], data = metadata_encryption_key)`.
fn compute_metadata_encryption_key_tag(metadata_encryption_key: &[u8]) -> Result<Vec<u8>, CertError> {
    let zero_key = [0u8; 32];
    let mut mac = <HmacSha256 as Mac>::new_from_slice(&zero_key)
        .map_err(|_| CertError::Crypto("hmac init".into()))?;
    mac.update(metadata_encryption_key);
    Ok(mac.finalize().into_bytes().to_vec())
}

/// `CreateCertificateIdFromSecretKey` (`nearby_share_private_certificate.cc`):
/// `SHA-256(secret_key)`.
fn compute_certificate_id(secret_key: &[u8]) -> Vec<u8> {
    Sha256::digest(secret_key).to_vec()
}

/// `ComputeAuthenticationTokenHash` (`sharing/certificates/common.cc`):
/// `HKDF-SHA256(salt = secret_key, ikm = auth_token, info = [], len = 6)`.
pub fn compute_authentication_token_hash(
    auth_token: &[u8],
    secret_key: &[u8],
) -> Result<Vec<u8>, CertError> {
    let hk = Hkdf::<Sha256>::new(Some(secret_key), auth_token);
    let mut out = [0u8; AUTH_TOKEN_HASH_LEN];
    hk.expand(&[], &mut out)
        .map_err(|_| CertError::Crypto("hkdf auth token hash".into()))?;
    Ok(out.to_vec())
}

/// `PadPrefix` (`sharing/paired_key_verification_runner.cc`):
/// prepends `0x01` (sender) or `0x02` (receiver) to the 32-byte UKEY2 auth token.
pub fn pad_verification_prefix(prefix: u8, auth_token: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(1 + auth_token.len());
    out.push(prefix);
    out.extend_from_slice(auth_token);
    out
}

/// `CreateNearbyShareCtrEncryptor`:
/// `AES-256-CTR(key = secret_key[32], iv = DeriveNearbyShareKey(salt[2], 16))`.
fn aes_ctr_metadata_key(
    secret_key: &[u8],
    salt: &[u8; SALT_LEN],
    input: &[u8],
) -> Result<Vec<u8>, CertError> {
    if secret_key.len() != SECRET_KEY_LEN {
        return Err(CertError::Crypto(format!(
            "invalid secret_key length {}",
            secret_key.len()
        )));
    }
    let mut key = [0u8; 32];
    key.copy_from_slice(secret_key);
    let mut iv = [0u8; 16];
    derive_nearby_share_key(salt, &mut iv)?;
    let mut buf = input.to_vec();
    let mut cipher = Aes256Ctr::new(&key.into(), &iv.into());
    cipher.apply_keystream(&mut buf);
    Ok(buf)
}

/// `NearbySharePrivateCertificate::EncryptMetadata`:
/// `AES-256-GCM(key = DeriveNearbyShareKey(mek, 32), nonce = DeriveNearbyShareKey(secret_key, 12), aad = [])`.
fn encrypt_metadata_gcm(
    metadata_encryption_key: &[u8],
    secret_key: &[u8],
    plaintext: &[u8],
) -> Result<Vec<u8>, CertError> {
    let mut gcm_key = [0u8; 32];
    derive_nearby_share_key(metadata_encryption_key, &mut gcm_key)?;
    let mut nonce_bytes = [0u8; 12];
    derive_nearby_share_key(secret_key, &mut nonce_bytes)?;

    let cipher = Aes256Gcm::new_from_slice(&gcm_key)
        .map_err(|_| CertError::Crypto("aes-256-gcm key".into()))?;
    cipher
        .encrypt(Nonce::from_slice(&nonce_bytes), plaintext)
        .map_err(|_| CertError::Crypto("aes-256-gcm encrypt failed".into()))
}

/// `DecryptMetadataPayload` (`nearby_share_decrypted_public_certificate.cc`).
fn decrypt_metadata_gcm(
    metadata_encryption_key: &[u8],
    secret_key: &[u8],
    ciphertext: &[u8],
) -> Result<Vec<u8>, CertError> {
    let mut gcm_key = [0u8; 32];
    derive_nearby_share_key(metadata_encryption_key, &mut gcm_key)?;
    let mut nonce_bytes = [0u8; 12];
    derive_nearby_share_key(secret_key, &mut nonce_bytes)?;

    let cipher = Aes256Gcm::new_from_slice(&gcm_key)
        .map_err(|_| CertError::Crypto("aes-256-gcm key".into()))?;
    cipher
        .decrypt(Nonce::from_slice(&nonce_bytes), ciphertext)
        .map_err(|_| CertError::Crypto("aes-256-gcm decrypt failed".into()))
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

        let mut secret_key = vec![0u8; SECRET_KEY_LEN];
        OsRng.fill_bytes(&mut secret_key);

        let mut metadata_encryption_key = vec![0u8; METADATA_ENCRYPTION_KEY_LEN];
        OsRng.fill_bytes(&mut metadata_encryption_key);

        let id = compute_certificate_id(&secret_key);

        let metadata = EncryptedMetadata {
            device_name: Some(device_name.to_string()),
            full_name: full_name.map(str::to_string),
            icon_url: icon_url.map(str::to_string),
            bluetooth_mac_address: crate::diagnostics::local_bluetooth_mac().map(|m| m.to_vec()),
            obfuscated_gaia_id: None,
            account_name: account_name.map(str::to_string),
            model_name: None,
            vendor_id: None,
            icon_token: None,
        };
        let metadata_bytes = metadata.encode_to_vec();

        let encrypted_metadata_bytes =
            encrypt_metadata_gcm(&metadata_encryption_key, &secret_key, &metadata_bytes)?;
        let metadata_encryption_key_tag =
            compute_metadata_encryption_key_tag(&metadata_encryption_key)?;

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

    /// Checks whether this persisted private certificate matches the exact Google Quick Share
    /// cryptographic format (automatically invalidates legacy pre-fix cached certificates).
    pub fn has_valid_crypto_format(&self) -> bool {
        if self.secret_key.len() != SECRET_KEY_LEN
            || self.metadata_encryption_key.len() != METADATA_ENCRYPTION_KEY_LEN
            || self.id.len() != SECRET_ID_LEN
        {
            return false;
        }
        let expected_id = compute_certificate_id(&self.secret_key);
        if self.id.ct_eq(&expected_id).unwrap_u8() != 1 {
            return false;
        }
        let Ok(expected_tag) = compute_metadata_encryption_key_tag(&self.metadata_encryption_key)
        else {
            return false;
        };
        self.metadata_encryption_key_tag
            .ct_eq(&expected_tag)
            .unwrap_u8()
            == 1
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
            binding_id: String::new(),
        }
    }

    /// Converts to `nearby.sharing.proto.PublicCertificate` for uploading via `PublishDevice`.
    pub fn to_public_certificate_proto(&self) -> PublicCertificateProto {
        PublicCertificateProto {
            secret_id: self.id.clone(),
            secret_key: self.secret_key.clone(),
            public_key: self.public_key_spki.clone(),
            start_time: Some(ProtoTimestamp {
                seconds: (self.not_before_ms / 1000) - 900,
                nanos: 0,
            }),
            end_time: Some(ProtoTimestamp {
                seconds: (self.not_after_ms / 1000) + 900,
                nanos: 0,
            }),
            for_selected_contacts: self.visibility == Visibility::SelectedContacts,
            metadata_encryption_key: self.metadata_encryption_key.clone(),
            encrypted_metadata_bytes: self.encrypted_metadata_bytes.clone(),
            metadata_encryption_key_tag: self.metadata_encryption_key_tag.clone(),
            for_self_share: self.visibility == Visibility::YourDevices,
            binding_id: String::new(),
        }
    }

    /// Stable 64-bit credential ID for `SharedCredential.id`.
    pub fn shared_credential_id(&self) -> i64 {
        let digest = Sha256::digest(&self.id);
        i64::from_le_bytes([
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
        ])
    }

    /// Encrypts the 14-byte `metadata_encryption_key` with a random 2-byte salt
    /// for inclusion in a Nearby Sharing Advertisement (`AES-256-CTR`).
    pub fn encrypt_metadata_key(
        &self,
    ) -> Result<([u8; SALT_LEN], [u8; METADATA_ENCRYPTION_KEY_LEN]), CertError> {
        let mut salt = [0u8; SALT_LEN];
        OsRng.fill_bytes(&mut salt);
        let enc = aes_ctr_metadata_key(&self.secret_key, &salt, &self.metadata_encryption_key)?;
        let mut out = [0u8; METADATA_ENCRYPTION_KEY_LEN];
        out.copy_from_slice(&enc[..METADATA_ENCRYPTION_KEY_LEN]);
        Ok((salt, out))
    }

    /// Signs `payload` directly with this certificate's P-256 ECDSA private key (DER-encoded).
    pub fn sign(&self, payload: &[u8]) -> Result<Vec<u8>, CertError> {
        let signing_key = SigningKey::from_pkcs8_der(&self.private_key_pkcs8)
            .map_err(|e| CertError::Key(e.to_string()))?;
        let sig: Signature = signing_key.sign(payload);
        Ok(sig.to_der().as_bytes().to_vec())
    }

    /// Signs a UKEY2 authentication token with the Nearby Sharing role prefix
    /// (`0x01` when sending, `0x02` when receiving).
    pub fn sign_auth_token(&self, auth_token: &[u8], is_incoming: bool) -> Result<Vec<u8>, CertError> {
        let prefix = if is_incoming {
            RECEIVER_VERIFICATION_PREFIX
        } else {
            SENDER_VERIFICATION_PREFIX
        };
        let padded = pad_verification_prefix(prefix, auth_token);
        self.sign(&padded)
    }

    /// Derives the 6-byte `secret_id_hash` (`HKDF-SHA256(salt=secret_key, ikm=auth_token, len=6)`).
    pub fn hash_authentication_token(&self, auth_token: &[u8]) -> Result<Vec<u8>, CertError> {
        compute_authentication_token_hash(auth_token, &self.secret_key)
    }

    /// Verifies that a remote peer's `secret_id_hash` matches our own private certificate.
    pub fn verify_secret_id_hash(&self, auth_token: &[u8], remote_hash: &[u8]) -> bool {
        if remote_hash.len() != AUTH_TOKEN_HASH_LEN {
            return false;
        }
        let Ok(expected) = compute_authentication_token_hash(auth_token, &self.secret_key) else {
            return false;
        };
        expected.ct_eq(remote_hash).unwrap_u8() == 1
    }

    pub fn is_valid_at(&self, now_ms: i64) -> bool {
        now_ms >= self.not_before_ms && now_ms <= self.not_after_ms
    }
}

impl PublicCertificate {
    pub fn from_proto(proto: PublicCertificateProto) -> Option<Self> {
        if proto.secret_id.len() != SECRET_ID_LEN
            || proto.secret_key.len() != SECRET_KEY_LEN
            || proto.public_key.is_empty()
            || proto.encrypted_metadata_bytes.is_empty()
            || proto.metadata_encryption_key_tag.len() != 32
        {
            return None;
        }
        let not_before_ms = proto
            .start_time
            .as_ref()
            .map(|t| t.seconds.saturating_mul(1000))
            .unwrap_or(0);
        let not_after_ms = proto
            .end_time
            .as_ref()
            .map(|t| t.seconds.saturating_mul(1000))
            .unwrap_or(i64::MAX);
        if not_before_ms >= not_after_ms {
            return None;
        }
        Some(Self {
            secret_id: proto.secret_id,
            authenticity_key: proto.secret_key,
            public_key_spki: proto.public_key,
            not_before_ms,
            not_after_ms,
            encrypted_metadata_bytes: proto.encrypted_metadata_bytes,
            metadata_encryption_key_tag: proto.metadata_encryption_key_tag,
            for_self_share: proto.for_self_share,
            binding_id: proto.binding_id,
        })
    }

    pub fn is_valid_at(&self, now_ms: i64) -> bool {
        now_ms >= self.not_before_ms.saturating_sub(PUBLIC_CERT_TOLERANCE_MS)
            && now_ms < self.not_after_ms.saturating_add(PUBLIC_CERT_TOLERANCE_MS)
    }

    /// Attempts to decrypt a peer's Advertisement (`salt`, `encrypted_metadata_key`)
    /// using this public certificate (`AES-256-CTR` + `HMAC-SHA256([0;32])` + `AES-256-GCM`).
    pub fn try_decrypt_advertisement(
        &self,
        salt: &[u8; SALT_LEN],
        encrypted_metadata_key: &[u8; METADATA_ENCRYPTION_KEY_LEN],
    ) -> Result<Option<DecryptedPeerMetadata>, CertError> {
        if self.authenticity_key.len() != SECRET_KEY_LEN
            || self.metadata_encryption_key_tag.len() != 32
        {
            return Ok(None);
        }
        let candidate_key =
            aes_ctr_metadata_key(&self.authenticity_key, salt, encrypted_metadata_key)?;
        let candidate_tag = compute_metadata_encryption_key_tag(&candidate_key)?;
        if candidate_tag
            .ct_eq(&self.metadata_encryption_key_tag)
            .unwrap_u8()
            != 1
        {
            return Ok(None);
        }

        let plain = decrypt_metadata_gcm(
            &candidate_key,
            &self.authenticity_key,
            &self.encrypted_metadata_bytes,
        )?;
        let meta = EncryptedMetadata::decode(plain.as_slice())?;
        let bluetooth_mac_address = meta
            .bluetooth_mac_address
            .as_deref()
            .and_then(|b| <[u8; 6]>::try_from(b).ok())
            .filter(|m| *m != [0u8; 6]);
        Ok(Some(DecryptedPeerMetadata {
            device_name: meta.device_name.unwrap_or_else(|| "Nearby Device".into()),
            full_name: meta.full_name,
            icon_url: meta.icon_url,
            account_name: meta.account_name,
            bluetooth_mac_address,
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

    /// Verifies a peer's `PairedKeyEncryptionFrame.signed_data` against the role-prefixed auth token.
    /// `local_is_incoming == true` means peer is the sender (`0x01`); `false` means peer is receiver (`0x02`).
    pub fn verify_auth_token_signature(
        &self,
        auth_token: &[u8],
        signature_der: &[u8],
        local_is_incoming: bool,
    ) -> bool {
        let peer_prefix = if local_is_incoming {
            SENDER_VERIFICATION_PREFIX
        } else {
            RECEIVER_VERIFICATION_PREFIX
        };
        let padded = pad_verification_prefix(peer_prefix, auth_token);
        self.verify_signature(&padded, signature_der)
    }

    /// Computes the 6-byte `secret_id_hash` to send to this peer in `PairedKeyEncryptionFrame`.
    pub fn hash_authentication_token(&self, auth_token: &[u8]) -> Result<Vec<u8>, CertError> {
        compute_authentication_token_hash(auth_token, &self.authenticity_key)
    }

    pub fn verify_secret_id_hash(&self, auth_token: &[u8], remote_hash: &[u8]) -> bool {
        if remote_hash.len() != AUTH_TOKEN_HASH_LEN {
            return false;
        }
        let Ok(expected) = compute_authentication_token_hash(auth_token, &self.authenticity_key)
        else {
            return false;
        };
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
        assert!(priv_cert.has_valid_crypto_format());
        assert_eq!(priv_cert.id, Sha256::digest(&priv_cert.secret_key).to_vec());

        // Round-trip through protobuf wire format (`PublicCertificateProto`)
        let proto = priv_cert.to_public_certificate_proto();
        let encoded = proto.encode_to_vec();
        let decoded = PublicCertificateProto::decode(encoded.as_slice()).unwrap();
        let pub_cert = PublicCertificate::from_proto(decoded).expect("valid public cert proto");

        let (salt, enc_key) = priv_cert.encrypt_metadata_key().unwrap();
        let decrypted = pub_cert
            .try_decrypt_advertisement(&salt, &enc_key)
            .unwrap()
            .expect("should match certificate");
        assert_eq!(decrypted.device_name, "Workstation");
        assert_eq!(decrypted.full_name.as_deref(), Some("Test User"));
        assert_eq!(decrypted.account_name.as_deref(), Some("user@example.com"));
        assert!(decrypted.for_self_share);

        // Sender signs with prefix 0x01; receiver verifies with local_is_incoming=true
        let auth_token = [0x42u8; 32];
        let sender_sig = priv_cert.sign_auth_token(&auth_token, false).unwrap();
        assert!(pub_cert.verify_auth_token_signature(&auth_token, &sender_sig, true));
        assert!(!pub_cert.verify_auth_token_signature(&auth_token, &sender_sig, false));

        // Peer hashes auth_token with receiver's public cert; receiver verifies with private cert
        let id_hash = pub_cert.hash_authentication_token(&auth_token).unwrap();
        assert_eq!(id_hash.len(), 6);
        assert!(priv_cert.verify_secret_id_hash(&auth_token, &id_hash));
    }
}
