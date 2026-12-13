use aes::cipher::{block_padding::Pkcs7, BlockDecryptMut, BlockEncryptMut, KeyIvInit};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use p256::{
    ecdh::EphemeralSecret,
    elliptic_curve::sec1::{FromEncodedPoint, ToEncodedPoint},
    EncodedPoint, PublicKey,
};
use prost::Message;
use rand::{rngs::OsRng, RngCore};
use sha2::{Digest, Sha256, Sha512};
use subtle::ConstantTimeEq;
use thiserror::Error;

use crate::proto::ukey::{
    CipherCommitment, DeviceToDeviceMessage, EcP256PublicKey, GcmMetadata, GenericPublicKey,
    HeaderAndBody, SecureHeader, SecureMessage, Ukey2ClientFinished, Ukey2ClientInit, Ukey2Message,
    Ukey2ServerInit, ENC_SCHEME_AES_256_CBC, GCM_TYPE_DEVICE_TO_DEVICE_MESSAGE,
    HANDSHAKE_CIPHER_P256_SHA512, PUBLIC_KEY_TYPE_EC_P256, SIG_SCHEME_HMAC_SHA256,
};

type Aes256CbcEnc = cbc::Encryptor<aes::Aes256>;
type Aes256CbcDec = cbc::Decryptor<aes::Aes256>;
type HmacSha256 = Hmac<Sha256>;

pub const UKEY2_NEXT_PROTOCOL: &str = "AES_256_CBC-HMAC_SHA256";
const UKEY2_VERSION: i32 = 1;
const AUTH_STRING_LEN: usize = 32;

#[derive(Debug, Error)]
pub enum Ukey2Error {
    #[error("protobuf decode error: {0}")]
    Decode(#[from] prost::DecodeError),
    #[error("invalid message type: expected {expected}, got {got:?}")]
    InvalidMessageType { expected: i32, got: Option<i32> },
    #[error("unsupported cipher or protocol: {0}")]
    Unsupported(String),
    #[error("invalid public key: {0}")]
    InvalidPublicKey(String),
    #[error("commitment verification failed")]
    CommitmentMismatch,
    #[error("HMAC verification failed")]
    HmacMismatch,
    #[error("AES decryption failed")]
    DecryptFailed,
    #[error("unexpected sequence number: expected {expected}, got {got}")]
    BadSequenceNumber { expected: i32, got: i32 },
    #[error("HKDF error")]
    HkdfError,
}

/// Encodes a P-256 public key into Google's `GenericPublicKey` protobuf bytes
/// (matching `third_party/ukey2` two's-complement big-endian coordinate format).
pub fn encode_generic_public_key(pk: &PublicKey) -> Vec<u8> {
    let ep = pk.to_encoded_point(false);
    let x_raw = ep.x().expect("uncompressed point has x");
    let y_raw = ep.y().expect("uncompressed point has y");

    let x = to_signed_big_endian(x_raw.as_slice());
    let y = to_signed_big_endian(y_raw.as_slice());

    let gpk = GenericPublicKey {
        r#type: PUBLIC_KEY_TYPE_EC_P256,
        ec_p256_public_key: Some(EcP256PublicKey { x, y }),
    };
    gpk.encode_to_vec()
}

pub fn decode_generic_public_key(bytes: &[u8]) -> Result<PublicKey, Ukey2Error> {
    let gpk = GenericPublicKey::decode(bytes)?;
    if gpk.r#type != PUBLIC_KEY_TYPE_EC_P256 {
        return Err(Ukey2Error::InvalidPublicKey(format!(
            "unsupported key type {}",
            gpk.r#type
        )));
    }
    let ec = gpk
        .ec_p256_public_key
        .ok_or_else(|| Ukey2Error::InvalidPublicKey("missing ec_p256_public_key".into()))?;
    let x = from_signed_big_endian(&ec.x)?;
    let y = from_signed_big_endian(&ec.y)?;
    let ep = EncodedPoint::from_affine_coordinates(&x.into(), &y.into(), false);
    Option::from(PublicKey::from_encoded_point(&ep))
        .ok_or_else(|| Ukey2Error::InvalidPublicKey("point not on P-256 curve".into()))
}

fn to_signed_big_endian(raw32: &[u8]) -> Vec<u8> {
    if raw32.first().copied().unwrap_or(0) & 0x80 != 0 {
        let mut out = Vec::with_capacity(33);
        out.push(0x00);
        out.extend_from_slice(raw32);
        out
    } else {
        raw32.to_vec()
    }
}

fn from_signed_big_endian(bytes: &[u8]) -> Result<[u8; 32], Ukey2Error> {
    let trimmed = if bytes.len() == 33 && bytes[0] == 0x00 {
        &bytes[1..]
    } else {
        bytes
    };
    if trimmed.len() > 32 {
        return Err(Ukey2Error::InvalidPublicKey(format!(
            "coordinate too long: {}",
            trimmed.len()
        )));
    }
    let mut out = [0u8; 32];
    let start = 32 - trimmed.len();
    out[start..].copy_from_slice(trimmed);
    Ok(out)
}

/// Derives the 4-digit human-readable PIN shown in Quick Share UI from the UKEY2 auth string,
/// matching `third_party/nearby/sharing/nearby_sharing_util.cc` (`ToFourDigitString`).
pub fn derive_four_digit_token(auth_string: &[u8]) -> String {
    let mut hash: i32 = 0;
    let mut multiplier: i32 = 1;
    for &b in auth_string {
        // Signed C++/Java/Swift remainder matching Nearby Sharing `ToFourDigitString`
        let signed = b as i8 as i32;
        hash = (hash + signed * multiplier) % 9973;
        multiplier = (multiplier * 31) % 9973;
    }
    format!("{:04}", hash.abs())
}

/// Directional D2D outbound encoder (`AES-256-CBC` + `HMAC-SHA256`).
pub struct D2dEncoder {
    enc_key: [u8; 32],
    sig_key: [u8; 32],
    seq: i32,
}

impl D2dEncoder {
    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, Ukey2Error> {
        self.seq += 1;
        let d2d = DeviceToDeviceMessage {
            message: Some(plaintext.to_vec()),
            sequence_number: Some(self.seq),
        };
        let d2d_bytes = d2d.encode_to_vec();

        let mut iv = [0u8; 16];
        OsRng.fill_bytes(&mut iv);

        let ciphertext = Aes256CbcEnc::new(&self.enc_key.into(), &iv.into())
            .encrypt_padded_vec_mut::<Pkcs7>(&d2d_bytes);

        let gcm_meta = GcmMetadata {
            r#type: GCM_TYPE_DEVICE_TO_DEVICE_MESSAGE,
            version: Some(1),
        }
        .encode_to_vec();

        let header = SecureHeader {
            signature_scheme: SIG_SCHEME_HMAC_SHA256,
            encryption_scheme: ENC_SCHEME_AES_256_CBC,
            verification_key_id: None,
            decryption_key_id: None,
            iv: Some(iv.to_vec()),
            public_metadata: Some(gcm_meta),
            associated_data_length: None,
        };

        let hab = HeaderAndBody {
            header,
            body: ciphertext,
        }
        .encode_to_vec();

        let mut mac =
            HmacSha256::new_from_slice(&self.sig_key).map_err(|_| Ukey2Error::HkdfError)?;
        mac.update(&hab);
        let signature = mac.finalize().into_bytes().to_vec();

        Ok(SecureMessage {
            header_and_body: hab,
            signature,
        }
        .encode_to_vec())
    }
}

/// Directional D2D inbound decoder (`AES-256-CBC` + `HMAC-SHA256`).
pub struct D2dDecoder {
    enc_key: [u8; 32],
    sig_key: [u8; 32],
    seq: i32,
}

impl D2dDecoder {
    pub fn decrypt(&mut self, wire_bytes: &[u8]) -> Result<Vec<u8>, Ukey2Error> {
        let msg = SecureMessage::decode(wire_bytes)?;

        let mut mac =
            HmacSha256::new_from_slice(&self.sig_key).map_err(|_| Ukey2Error::HkdfError)?;
        mac.update(&msg.header_and_body);
        let expected_sig = mac.finalize().into_bytes();
        if msg.signature.ct_eq(expected_sig.as_slice()).unwrap_u8() != 1 {
            return Err(Ukey2Error::HmacMismatch);
        }

        let hab = HeaderAndBody::decode(msg.header_and_body.as_slice())?;
        let iv_vec = hab.header.iv.ok_or(Ukey2Error::DecryptFailed)?;
        if iv_vec.len() != 16 {
            return Err(Ukey2Error::DecryptFailed);
        }
        let mut iv = [0u8; 16];
        iv.copy_from_slice(&iv_vec);

        let plaintext = Aes256CbcDec::new(&self.enc_key.into(), &iv.into())
            .decrypt_padded_vec_mut::<Pkcs7>(&hab.body)
            .map_err(|_| Ukey2Error::DecryptFailed)?;

        let d2d = DeviceToDeviceMessage::decode(plaintext.as_slice())?;
        let seq = d2d.sequence_number.unwrap_or(0);
        let expected_seq = self.seq + 1;
        if seq != expected_seq {
            return Err(Ukey2Error::BadSequenceNumber {
                expected: expected_seq,
                got: seq,
            });
        }
        self.seq = seq;

        Ok(d2d.message.unwrap_or_default())
    }
}

/// Post-handshake encrypted channel (`D2DConnectionContextV1` over AES-256-CBC + HMAC-SHA256).
pub struct D2dConnectionContext {
    encoder: D2dEncoder,
    decoder: D2dDecoder,
    pub auth_string: Vec<u8>,
    pub pin_token: String,
}

impl D2dConnectionContext {
    fn from_shared_secret(
        shared_secret: &[u8],
        client_init_raw: &[u8],
        server_init_raw: &[u8],
        is_server: bool,
    ) -> Result<Self, Ukey2Error> {
        let mut info = Vec::with_capacity(client_init_raw.len() + server_init_raw.len());
        info.extend_from_slice(client_init_raw);
        info.extend_from_slice(server_init_raw);

        // 1. Auth string: HKDF-SHA256(salt="UKEY2 v1 auth", ikm=SHA256(dh), info=m1||m2)
        let dh_hash = Sha256::digest(shared_secret);
        let hk_auth = Hkdf::<Sha256>::new(Some(b"UKEY2 v1 auth"), &dh_hash);
        let mut auth_string = vec![0u8; AUTH_STRING_LEN];
        hk_auth
            .expand(&info, &mut auth_string)
            .map_err(|_| Ukey2Error::HkdfError)?;

        // 2. Next protocol secret: HKDF-SHA256(salt="UKEY2 v1 next", ikm=SHA256(dh), info=m1||m2)
        let hk_next = Hkdf::<Sha256>::new(Some(b"UKEY2 v1 next"), &dh_hash);
        let mut next_secret = [0u8; 32];
        hk_next
            .expand(&info, &mut next_secret)
            .map_err(|_| Ukey2Error::HkdfError)?;

        // 3. Directional D2D keys: HKDF-SHA256(salt=SHA256("D2D"), ikm=next_secret, info="client"/"server")
        let d2d_salt = Sha256::digest(b"D2D");
        let hk_d2d = Hkdf::<Sha256>::new(Some(&d2d_salt), &next_secret);
        let mut d2d_client_key = [0u8; 32];
        let mut d2d_server_key = [0u8; 32];
        hk_d2d
            .expand(b"client", &mut d2d_client_key)
            .map_err(|_| Ukey2Error::HkdfError)?;
        hk_d2d
            .expand(b"server", &mut d2d_server_key)
            .map_err(|_| Ukey2Error::HkdfError)?;

        // 4. SecureMessage AES/HMAC keys:
        //    HKDF-SHA256(salt=SHA256("SecureMessage"), ikm=d2d_*_key, info="ENC:2"/"SIG:1")
        let sm_salt = Sha256::digest(b"SecureMessage");
        let hk_client = Hkdf::<Sha256>::new(Some(&sm_salt), &d2d_client_key);
        let mut client_enc = [0u8; 32];
        let mut client_sig = [0u8; 32];
        hk_client
            .expand(b"ENC:2", &mut client_enc)
            .map_err(|_| Ukey2Error::HkdfError)?;
        hk_client
            .expand(b"SIG:1", &mut client_sig)
            .map_err(|_| Ukey2Error::HkdfError)?;

        let hk_server = Hkdf::<Sha256>::new(Some(&sm_salt), &d2d_server_key);
        let mut server_enc = [0u8; 32];
        let mut server_sig = [0u8; 32];
        hk_server
            .expand(b"ENC:2", &mut server_enc)
            .map_err(|_| Ukey2Error::HkdfError)?;
        hk_server
            .expand(b"SIG:1", &mut server_sig)
            .map_err(|_| Ukey2Error::HkdfError)?;

        let (encode_enc_key, encode_sig_key, decode_enc_key, decode_sig_key) = if is_server {
            (server_enc, server_sig, client_enc, client_sig)
        } else {
            (client_enc, client_sig, server_enc, server_sig)
        };

        let pin_token = derive_four_digit_token(&auth_string);

        Ok(Self {
            encoder: D2dEncoder {
                enc_key: encode_enc_key,
                sig_key: encode_sig_key,
                seq: 0,
            },
            decoder: D2dDecoder {
                enc_key: decode_enc_key,
                sig_key: decode_sig_key,
                seq: 0,
            },
            auth_string,
            pin_token,
        })
    }

    pub fn into_split(self) -> (D2dEncoder, D2dDecoder) {
        (self.encoder, self.decoder)
    }

    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, Ukey2Error> {
        self.encoder.encrypt(plaintext)
    }

    pub fn decrypt(&mut self, wire_bytes: &[u8]) -> Result<Vec<u8>, Ukey2Error> {
        self.decoder.decrypt(wire_bytes)
    }
}

/// UKEY2 Initiator (Client / Sender).
pub struct Ukey2Client {
    secret: EphemeralSecret,
    client_init_raw: Vec<u8>,
    client_finish_raw: Vec<u8>,
}

impl Ukey2Client {
    pub fn start() -> (Self, Vec<u8>) {
        let secret = EphemeralSecret::random(&mut OsRng);
        let pk_bytes = encode_generic_public_key(&secret.public_key());

        let client_finish = Ukey2ClientFinished {
            public_key: Some(pk_bytes),
        };
        let client_finish_msg = Ukey2Message {
            message_type: Some(Ukey2Message::TYPE_CLIENT_FINISH),
            message_data: Some(client_finish.encode_to_vec()),
        };
        let client_finish_raw = client_finish_msg.encode_to_vec();

        // Commitment = SHA-512(serialized Ukey2Message(CLIENT_FINISH))
        let commitment = Sha512::digest(&client_finish_raw).to_vec();

        let mut random = vec![0u8; 32];
        OsRng.fill_bytes(&mut random);

        let client_init = Ukey2ClientInit {
            version: Some(UKEY2_VERSION),
            random: Some(random),
            cipher_commitments: vec![CipherCommitment {
                handshake_cipher: Some(HANDSHAKE_CIPHER_P256_SHA512),
                commitment: Some(commitment),
            }],
            next_protocol: Some(UKEY2_NEXT_PROTOCOL.to_string()),
        };

        let client_init_msg = Ukey2Message {
            message_type: Some(Ukey2Message::TYPE_CLIENT_INIT),
            message_data: Some(client_init.encode_to_vec()),
        };
        let client_init_raw = client_init_msg.encode_to_vec();

        (
            Self {
                secret,
                client_init_raw: client_init_raw.clone(),
                client_finish_raw,
            },
            client_init_raw,
        )
    }

    pub fn handle_server_init(
        self,
        server_init_raw: &[u8],
    ) -> Result<(Vec<u8>, D2dConnectionContext), Ukey2Error> {
        let msg = Ukey2Message::decode(server_init_raw)?;
        if msg.message_type != Some(Ukey2Message::TYPE_SERVER_INIT) {
            return Err(Ukey2Error::InvalidMessageType {
                expected: Ukey2Message::TYPE_SERVER_INIT,
                got: msg.message_type,
            });
        }
        let server_init = Ukey2ServerInit::decode(msg.message_data.unwrap_or_default().as_slice())?;
        if server_init.handshake_cipher != Some(HANDSHAKE_CIPHER_P256_SHA512) {
            return Err(Ukey2Error::Unsupported(format!(
                "cipher {:?}",
                server_init.handshake_cipher
            )));
        }
        let server_pk_bytes = server_init
            .public_key
            .ok_or_else(|| Ukey2Error::InvalidPublicKey("missing server public key".into()))?;
        let server_pk = decode_generic_public_key(&server_pk_bytes)?;

        let shared = self.secret.diffie_hellman(&server_pk);
        let ctx = D2dConnectionContext::from_shared_secret(
            shared.raw_secret_bytes().as_slice(),
            &self.client_init_raw,
            server_init_raw,
            false,
        )?;
        Ok((self.client_finish_raw, ctx))
    }
}

/// UKEY2 Responder (Server / Receiver).
pub struct Ukey2Server {
    secret: EphemeralSecret,
    commitment: Vec<u8>,
    client_init_raw: Vec<u8>,
    server_init_raw: Vec<u8>,
}

impl Ukey2Server {
    pub fn handle_client_init(client_init_raw: &[u8]) -> Result<(Self, Vec<u8>), Ukey2Error> {
        let msg = Ukey2Message::decode(client_init_raw)?;
        if msg.message_type != Some(Ukey2Message::TYPE_CLIENT_INIT) {
            return Err(Ukey2Error::InvalidMessageType {
                expected: Ukey2Message::TYPE_CLIENT_INIT,
                got: msg.message_type,
            });
        }
        let client_init = Ukey2ClientInit::decode(msg.message_data.unwrap_or_default().as_slice())?;
        let commitment = client_init
            .cipher_commitments
            .into_iter()
            .find(|c| c.handshake_cipher == Some(HANDSHAKE_CIPHER_P256_SHA512))
            .and_then(|c| c.commitment)
            .ok_or_else(|| Ukey2Error::Unsupported("missing P256_SHA512 commitment".into()))?;

        let secret = EphemeralSecret::random(&mut OsRng);
        let pk_bytes = encode_generic_public_key(&secret.public_key());

        let mut random = vec![0u8; 32];
        OsRng.fill_bytes(&mut random);

        let server_init = Ukey2ServerInit {
            version: Some(UKEY2_VERSION),
            random: Some(random),
            handshake_cipher: Some(HANDSHAKE_CIPHER_P256_SHA512),
            public_key: Some(pk_bytes),
        };
        let server_init_msg = Ukey2Message {
            message_type: Some(Ukey2Message::TYPE_SERVER_INIT),
            message_data: Some(server_init.encode_to_vec()),
        };
        let server_init_raw = server_init_msg.encode_to_vec();

        Ok((
            Self {
                secret,
                commitment,
                client_init_raw: client_init_raw.to_vec(),
                server_init_raw: server_init_raw.clone(),
            },
            server_init_raw,
        ))
    }

    pub fn handle_client_finish(
        self,
        client_finish_raw: &[u8],
    ) -> Result<D2dConnectionContext, Ukey2Error> {
        let actual_commitment = Sha512::digest(client_finish_raw);
        if self.commitment.ct_eq(actual_commitment.as_slice()).unwrap_u8() != 1 {
            return Err(Ukey2Error::CommitmentMismatch);
        }

        let msg = Ukey2Message::decode(client_finish_raw)?;
        if msg.message_type != Some(Ukey2Message::TYPE_CLIENT_FINISH) {
            return Err(Ukey2Error::InvalidMessageType {
                expected: Ukey2Message::TYPE_CLIENT_FINISH,
                got: msg.message_type,
            });
        }
        let client_finish =
            Ukey2ClientFinished::decode(msg.message_data.unwrap_or_default().as_slice())?;
        let client_pk_bytes = client_finish
            .public_key
            .ok_or_else(|| Ukey2Error::InvalidPublicKey("missing client public key".into()))?;
        let client_pk = decode_generic_public_key(&client_pk_bytes)?;

        let shared = self.secret.diffie_hellman(&client_pk);
        D2dConnectionContext::from_shared_secret(
            shared.raw_secret_bytes().as_slice(),
            &self.client_init_raw,
            &self.server_init_raw,
            true,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ukey2_handshake_and_d2d_roundtrip() {
        let (client, client_init) = Ukey2Client::start();
        let (server, server_init) = Ukey2Server::handle_client_init(&client_init).unwrap();
        let (client_finish, mut client_ctx) = client.handle_server_init(&server_init).unwrap();
        let mut server_ctx = server.handle_client_finish(&client_finish).unwrap();

        assert_eq!(client_ctx.auth_string, server_ctx.auth_string);
        assert_eq!(client_ctx.pin_token, server_ctx.pin_token);
        assert_eq!(client_ctx.pin_token.len(), 4);

        let ct1 = client_ctx.encrypt(b"hello nearby").unwrap();
        let pt1 = server_ctx.decrypt(&ct1).unwrap();
        assert_eq!(pt1, b"hello nearby");

        let ct2 = server_ctx.encrypt(b"accept transfer").unwrap();
        let pt2 = client_ctx.decrypt(&ct2).unwrap();
        assert_eq!(pt2, b"accept transfer");
    }
}
