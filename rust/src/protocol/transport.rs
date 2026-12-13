use prost::Message;
use thiserror::Error;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::{
    crypto::ukey2::{D2dConnectionContext, D2dDecoder, D2dEncoder, Ukey2Error},
    proto::offline::OfflineFrame,
};

/// Maximum single frame size (8 MiB) to guard against malformed length prefixes.
pub const MAX_FRAME_LEN: usize = 8 * 1024 * 1024;

#[derive(Debug, Error)]
pub enum TransportError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("frame too large: {0} bytes")]
    FrameTooLarge(usize),
    #[error("protobuf decode error: {0}")]
    Decode(#[from] prost::DecodeError),
    #[error("UKEY2 crypto error: {0}")]
    Crypto(#[from] Ukey2Error),
    #[error("protocol error: {0}")]
    Protocol(String),
}

pub async fn write_raw_frame<W: AsyncWrite + Unpin>(
    writer: &mut W,
    data: &[u8],
) -> Result<(), TransportError> {
    if data.len() > MAX_FRAME_LEN {
        return Err(TransportError::FrameTooLarge(data.len()));
    }
    let len_be = (data.len() as u32).to_be_bytes();
    writer.write_all(&len_be).await?;
    writer.write_all(data).await?;
    writer.flush().await?;
    Ok(())
}

pub async fn read_raw_frame<R: AsyncRead + Unpin>(reader: &mut R) -> Result<Vec<u8>, TransportError> {
    let mut len_buf = [0u8; 4];
    reader.read_exact(&mut len_buf).await?;
    let len = u32::from_be_bytes(len_buf) as usize;
    if len > MAX_FRAME_LEN {
        return Err(TransportError::FrameTooLarge(len));
    }
    let mut buf = vec![0u8; len];
    reader.read_exact(&mut buf).await?;
    Ok(buf)
}

pub async fn write_offline_frame<W: AsyncWrite + Unpin>(
    writer: &mut W,
    frame: &OfflineFrame,
) -> Result<(), TransportError> {
    write_raw_frame(writer, &frame.encode_to_vec()).await
}

pub async fn read_offline_frame<R: AsyncRead + Unpin>(
    reader: &mut R,
) -> Result<OfflineFrame, TransportError> {
    let raw = read_raw_frame(reader).await?;
    Ok(OfflineFrame::decode(raw.as_slice())?)
}

pub async fn write_encrypted_offline_frame<W: AsyncWrite + Unpin>(
    writer: &mut W,
    ctx: &mut D2dConnectionContext,
    frame: &OfflineFrame,
) -> Result<(), TransportError> {
    let plaintext = frame.encode_to_vec();
    let encrypted = ctx.encrypt(&plaintext)?;
    write_raw_frame(writer, &encrypted).await
}

pub async fn read_encrypted_offline_frame<R: AsyncRead + Unpin>(
    reader: &mut R,
    ctx: &mut D2dConnectionContext,
) -> Result<OfflineFrame, TransportError> {
    let encrypted = read_raw_frame(reader).await?;
    let plaintext = ctx.decrypt(&encrypted)?;
    Ok(OfflineFrame::decode(plaintext.as_slice())?)
}

pub async fn write_encrypted_offline_frame_enc<W: AsyncWrite + Unpin>(
    writer: &mut W,
    encoder: &mut D2dEncoder,
    frame: &OfflineFrame,
) -> Result<(), TransportError> {
    let plaintext = frame.encode_to_vec();
    let encrypted = encoder.encrypt(&plaintext)?;
    write_raw_frame(writer, &encrypted).await
}

pub async fn read_encrypted_offline_frame_dec<R: AsyncRead + Unpin>(
    reader: &mut R,
    decoder: &mut D2dDecoder,
) -> Result<OfflineFrame, TransportError> {
    let encrypted = read_raw_frame(reader).await?;
    let plaintext = decoder.decrypt(&encrypted)?;
    Ok(OfflineFrame::decode(plaintext.as_slice())?)
}
