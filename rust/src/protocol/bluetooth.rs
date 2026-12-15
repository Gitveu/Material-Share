use tokio::io::DuplexStream;

/// Standard Google Nearby Connections RFCOMM Service UUID for `"NEARBY_SHARING"`
/// (`UUID.nameUUIDFromBytes("NEARBY_SHARING")`, RFC 4122 UUIDv3):
/// `cec61566-dc19-30a3-b66c-1de5cdc9a323`.
pub const NEARBY_SHARING_RFCOMM_UUID_U128: u128 = 0xcec6_1566_dc19_30a3_b66c_1de5_cdc9_a323;

pub struct IncomingBluetoothConnection {
    pub stream: DuplexStream,
    pub peer_mac: Option<String>,
}

pub fn bt_mac_to_u64(mac: [u8; 6]) -> u64 {
    u64::from_be_bytes([0, 0, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]])
}

#[cfg(target_os = "windows")]
mod platform {
    use std::sync::Arc;

    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    use tokio::runtime::Handle;
    use tokio::sync::mpsc;
    use tracing::{debug, info};
    use windows::{
        core::GUID,
        Devices::Bluetooth::{
            BluetoothDevice,
            Rfcomm::{RfcommServiceId, RfcommServiceProvider},
        },
        Foundation::{EventRegistrationToken, TypedEventHandler},
        Networking::Sockets::{
            StreamSocket, StreamSocketListener, StreamSocketListenerConnectionReceivedEventArgs,
        },
        Storage::Streams::{DataReader, DataWriter, InputStreamOptions},
    };

    use super::{bt_mac_to_u64, IncomingBluetoothConnection, NEARBY_SHARING_RFCOMM_UUID_U128};

    const BRIDGE_BUF_SIZE: usize = 64 * 1024;
    const DUPLEX_CAPACITY: usize = 256 * 1024;

    fn nearby_rfcomm_service_id() -> Result<RfcommServiceId, String> {
        let guid = GUID::from_u128(NEARBY_SHARING_RFCOMM_UUID_U128);
        RfcommServiceId::FromUuid(guid).map_err(|e| format!("RfcommServiceId::FromUuid: {e}"))
    }

    struct SendSocket(StreamSocket);
    unsafe impl Send for SendSocket {}
    unsafe impl Sync for SendSocket {}

    /// Bridges a WinRT `StreamSocket` (RFCOMM) into an async `tokio::io::DuplexStream`.
    fn bridge_winrt_socket(socket: StreamSocket, rt: Handle) -> Result<DuplexStream, String> {
        let (app_side, bridge_side) = tokio::io::duplex(DUPLEX_CAPACITY);
        let (mut bridge_read, mut bridge_write) = tokio::io::split(bridge_side);

        let sock_in = Arc::new(SendSocket(socket));
        let sock_out = Arc::clone(&sock_in);

        // Reader thread: WinRT InputStream -> tokio DuplexStream
        let rt_in = rt.clone();
        std::thread::Builder::new()
            .name("bt-rfcomm-in".into())
            .spawn(move || {
                let Ok(input) = sock_in.0.InputStream() else {
                    return;
                };
                let Ok(reader) = DataReader::CreateDataReader(&input) else {
                    return;
                };
                let _ = reader.SetInputStreamOptions(InputStreamOptions::Partial);
                loop {
                    let Ok(load_op) = reader.LoadAsync(BRIDGE_BUF_SIZE as u32) else {
                        break;
                    };
                    let Ok(loaded) = load_op.get() else {
                        break;
                    };
                    if loaded == 0 {
                        break;
                    }
                    let mut buf = vec![0u8; loaded as usize];
                    if reader.ReadBytes(&mut buf).is_err() {
                        break;
                    }
                    if rt_in.block_on(bridge_write.write_all(&buf)).is_err() {
                        break;
                    }
                }
                let _ = rt_in.block_on(bridge_write.shutdown());
            })
            .map_err(|e| format!("spawn bt-rfcomm-in: {e}"))?;

        // Writer thread: tokio DuplexStream -> WinRT OutputStream
        std::thread::Builder::new()
            .name("bt-rfcomm-out".into())
            .spawn(move || {
                let Ok(output) = sock_out.0.OutputStream() else {
                    return;
                };
                let Ok(writer) = DataWriter::CreateDataWriter(&output) else {
                    return;
                };
                let mut buf = vec![0u8; BRIDGE_BUF_SIZE];
                loop {
                    let n = match rt.block_on(bridge_read.read(&mut buf)) {
                        Ok(0) | Err(_) => break,
                        Ok(n) => n,
                    };
                    if writer.WriteBytes(&buf[..n]).is_err() {
                        break;
                    }
                    let Ok(store_op) = writer.StoreAsync() else {
                        break;
                    };
                    if store_op.get().is_err() {
                        break;
                    }
                }
            })
            .map_err(|e| format!("spawn bt-rfcomm-out: {e}"))?;

        Ok(app_side)
    }

    pub struct BluetoothRfcommServer {
        provider: RfcommServiceProvider,
        listener: StreamSocketListener,
        token: EventRegistrationToken,
    }

    // WinRT Agile COM objects are safe to move/drop across threads.
    unsafe impl Send for BluetoothRfcommServer {}
    unsafe impl Sync for BluetoothRfcommServer {}

    impl BluetoothRfcommServer {
        pub fn start(
            rt: Handle,
        ) -> Result<(Self, mpsc::UnboundedReceiver<IncomingBluetoothConnection>), String> {
            // Run WinRT `.get()` calls on a fresh MTA worker thread to avoid STA UI deadlocks.
            std::thread::spawn(move || {
                let service_id = nearby_rfcomm_service_id()?;
                let provider = RfcommServiceProvider::CreateAsync(&service_id)
                    .map_err(|e| format!("RfcommServiceProvider::CreateAsync: {e}"))?
                    .get()
                    .map_err(|e| format!("RfcommServiceProvider::CreateAsync::get: {e}"))?;

                let listener = StreamSocketListener::new()
                    .map_err(|e| format!("StreamSocketListener::new: {e}"))?;

                let (tx, rx) = mpsc::unbounded_channel();
                let handler = TypedEventHandler::<
                    StreamSocketListener,
                    StreamSocketListenerConnectionReceivedEventArgs,
                >::new(move |_sender, args| {
                    let Some(args) = args.as_ref() else {
                        return Ok(());
                    };
                    let Ok(socket) = args.Socket() else {
                        return Ok(());
                    };
                    let peer_mac = socket
                        .Information()
                        .ok()
                        .and_then(|info| info.RemoteHostName().ok())
                        .and_then(|hn| hn.CanonicalName().ok())
                        .map(|s| s.to_string());
                    match bridge_winrt_socket(socket, rt.clone()) {
                        Ok(stream) => {
                            let _ = tx.send(IncomingBluetoothConnection { stream, peer_mac });
                        }
                        Err(e) => {
                            debug!("Failed to bridge incoming RFCOMM socket: {e}");
                        }
                    }
                    Ok(())
                });

                let token = listener
                    .ConnectionReceived(&handler)
                    .map_err(|e| format!("Listener::ConnectionReceived: {e}"))?;

                let svc_name = provider
                    .ServiceId()
                    .and_then(|id| id.AsString())
                    .map_err(|e| format!("ServiceId::AsString: {e}"))?;
                listener
                    .BindServiceNameAsync(&svc_name)
                    .map_err(|e| format!("BindServiceNameAsync: {e}"))?
                    .get()
                    .map_err(|e| format!("BindServiceNameAsync::get: {e}"))?;

                provider
                    .StartAdvertising(&listener)
                    .map_err(|e| format!("RfcommServiceProvider::StartAdvertising: {e}"))?;

                info!("Bluetooth Classic RFCOMM server listening (NEARBY_SHARING)");
                Ok((
                    Self {
                        provider,
                        listener,
                        token,
                    },
                    rx,
                ))
            })
            .join()
            .map_err(|_| "RFCOMM start worker panicked".to_string())?
        }

        pub fn stop(&mut self) {
            let _ = self.provider.StopAdvertising();
            let _ = self.listener.RemoveConnectionReceived(self.token);
            let _ = self.listener.Close();
        }
    }

    impl Drop for BluetoothRfcommServer {
        fn drop(&mut self) {
            self.stop();
        }
    }

    pub async fn connect_rfcomm(mac: [u8; 6]) -> Result<DuplexStream, String> {
        let rt = Handle::current();
        let rt_for_bridge = rt.clone();
        tokio::task::spawn_blocking(move || {
            let addr = bt_mac_to_u64(mac);
            let device = BluetoothDevice::FromBluetoothAddressAsync(addr)
                .map_err(|e| format!("FromBluetoothAddressAsync: {e}"))?
                .get()
                .map_err(|e| format!("FromBluetoothAddressAsync::get: {e}"))?;

            let service_id = nearby_rfcomm_service_id()?;
            let services_res = device
                .GetRfcommServicesForIdAsync(&service_id)
                .map_err(|e| format!("GetRfcommServicesForIdAsync: {e}"))?
                .get()
                .map_err(|e| format!("GetRfcommServicesForIdAsync::get: {e}"))?;

            let services = services_res
                .Services()
                .map_err(|e| format!("RfcommServices::Services: {e}"))?;
            if services.Size().unwrap_or(0) == 0 {
                return Err("Peer does not advertise Quick Share RFCOMM service".into());
            }
            let svc = services
                .GetAt(0)
                .map_err(|e| format!("RfcommServices::GetAt(0): {e}"))?;
            let host = svc
                .ConnectionHostName()
                .map_err(|e| format!("ConnectionHostName: {e}"))?;
            let svc_name = svc
                .ConnectionServiceName()
                .map_err(|e| format!("ConnectionServiceName: {e}"))?;

            let socket = StreamSocket::new().map_err(|e| format!("StreamSocket::new: {e}"))?;
            socket
                .ConnectAsync(&host, &svc_name)
                .map_err(|e| format!("StreamSocket::ConnectAsync: {e}"))?
                .get()
                .map_err(|e| format!("StreamSocket::ConnectAsync::get: {e}"))?;

            bridge_winrt_socket(socket, rt_for_bridge)
        })
        .await
        .map_err(|e| format!("RFCOMM connect task failed: {e}"))?
    }
}

#[cfg(target_os = "linux")]
mod platform {
    use std::io::{Read, Write};
    use std::os::fd::FromRawFd;
    use std::sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    };

    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    use tokio::runtime::Handle;
    use tokio::sync::mpsc;
    use tracing::{debug, info};

    use super::IncomingBluetoothConnection;
    use crate::diagnostics::format_bt_mac;

    const AF_BLUETOOTH: libc::c_int = 31;
    const BTPROTO_RFCOMM: libc::c_int = 3;
    const BRIDGE_BUF_SIZE: usize = 64 * 1024;
    const DUPLEX_CAPACITY: usize = 256 * 1024;
    const NEARBY_UUID_STR: &str = "cec61566-dc19-30a3-b66c-1de5cdc9a323";

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct SockAddrRc {
        rc_family: libc::sa_family_t,
        rc_bdaddr: [u8; 6],
        rc_channel: u8,
    }

    fn bridge_fd(fd: libc::c_int, rt: Handle) -> Result<DuplexStream, String> {
        let dup_fd = unsafe { libc::dup(fd) };
        if dup_fd < 0 {
            unsafe { libc::close(fd) };
            return Err("dup(rfcomm fd) failed".into());
        }
        let mut reader_file = unsafe { std::fs::File::from_raw_fd(fd) };
        let mut writer_file = unsafe { std::fs::File::from_raw_fd(dup_fd) };

        let (app_side, bridge_side) = tokio::io::duplex(DUPLEX_CAPACITY);
        let (mut bridge_read, mut bridge_write) = tokio::io::split(bridge_side);

        let rt_in = rt.clone();
        std::thread::Builder::new()
            .name("bt-rfcomm-linux-in".into())
            .spawn(move || {
                let mut buf = vec![0u8; BRIDGE_BUF_SIZE];
                loop {
                    match reader_file.read(&mut buf) {
                        Ok(0) | Err(_) => break,
                        Ok(n) => {
                            if rt_in.block_on(bridge_write.write_all(&buf[..n])).is_err() {
                                break;
                            }
                        }
                    }
                }
                let _ = rt_in.block_on(bridge_write.shutdown());
            })
            .map_err(|e| format!("spawn bt-rfcomm-linux-in: {e}"))?;

        std::thread::Builder::new()
            .name("bt-rfcomm-linux-out".into())
            .spawn(move || {
                let mut buf = vec![0u8; BRIDGE_BUF_SIZE];
                loop {
                    let n = match rt.block_on(bridge_read.read(&mut buf)) {
                        Ok(0) | Err(_) => break,
                        Ok(n) => n,
                    };
                    if writer_file.write_all(&buf[..n]).is_err() {
                        break;
                    }
                }
            })
            .map_err(|e| format!("spawn bt-rfcomm-linux-out: {e}"))?;

        Ok(app_side)
    }

    pub struct BluetoothRfcommServer {
        listen_fd: libc::c_int,
        stop_flag: Arc<AtomicBool>,
    }

    impl BluetoothRfcommServer {
        pub fn start(
            rt: Handle,
        ) -> Result<(Self, mpsc::UnboundedReceiver<IncomingBluetoothConnection>), String> {
            let fd = unsafe { libc::socket(AF_BLUETOOTH, libc::SOCK_STREAM, BTPROTO_RFCOMM) };
            if fd < 0 {
                return Err(format!(
                    "AF_BLUETOOTH RFCOMM socket failed: {}",
                    std::io::Error::last_os_error()
                ));
            }

            let addr = SockAddrRc {
                rc_family: AF_BLUETOOTH as libc::sa_family_t,
                rc_bdaddr: [0u8; 6],
                rc_channel: 0, // kernel picks an available RFCOMM channel
            };
            let bind_res = unsafe {
                libc::bind(
                    fd,
                    &addr as *const SockAddrRc as *const libc::sockaddr,
                    std::mem::size_of::<SockAddrRc>() as libc::socklen_t,
                )
            };
            if bind_res < 0 {
                let err = std::io::Error::last_os_error();
                unsafe { libc::close(fd) };
                return Err(format!("RFCOMM bind failed: {err}"));
            }

            let mut bound = addr;
            let mut len = std::mem::size_of::<SockAddrRc>() as libc::socklen_t;
            unsafe {
                libc::getsockname(
                    fd,
                    &mut bound as *mut SockAddrRc as *mut libc::sockaddr,
                    &mut len,
                );
            }
            if unsafe { libc::listen(fd, 8) } < 0 {
                let err = std::io::Error::last_os_error();
                unsafe { libc::close(fd) };
                return Err(format!("RFCOMM listen failed: {err}"));
            }

            // Best-effort SDP registration via sdptool if available
            let _ = std::process::Command::new("sdptool")
                .args(["add", &format!("--channel={}", bound.rc_channel), "SP"])
                .output();

            let (tx, rx) = mpsc::unbounded_channel();
            let stop_flag = Arc::new(AtomicBool::new(false));
            let stop_clone = Arc::clone(&stop_flag);
            std::thread::Builder::new()
                .name("bt-rfcomm-linux-accept".into())
                .spawn(move || {
                    while !stop_clone.load(Ordering::Relaxed) {
                        let mut peer = SockAddrRc {
                            rc_family: 0,
                            rc_bdaddr: [0u8; 6],
                            rc_channel: 0,
                        };
                        let mut plen = std::mem::size_of::<SockAddrRc>() as libc::socklen_t;
                        let client_fd = unsafe {
                            libc::accept(
                                fd,
                                &mut peer as *mut SockAddrRc as *mut libc::sockaddr,
                                &mut plen,
                            )
                        };
                        if client_fd < 0 {
                            if stop_clone.load(Ordering::Relaxed) {
                                break;
                            }
                            std::thread::sleep(std::time::Duration::from_millis(200));
                            continue;
                        }
                        let mut mac = peer.rc_bdaddr;
                        mac.reverse();
                        let peer_mac = Some(format_bt_mac(mac));
                        match bridge_fd(client_fd, rt.clone()) {
                            Ok(stream) => {
                                let _ = tx.send(IncomingBluetoothConnection { stream, peer_mac });
                            }
                            Err(e) => {
                                debug!("Failed to bridge incoming Linux RFCOMM socket: {e}");
                            }
                        }
                    }
                })
                .map_err(|e| format!("spawn bt-rfcomm-linux-accept: {e}"))?;

            info!(
                "Linux Bluetooth Classic RFCOMM server listening on channel {}",
                bound.rc_channel
            );
            Ok((
                Self {
                    listen_fd: fd,
                    stop_flag,
                },
                rx,
            ))
        }

        pub fn stop(&mut self) {
            if !self.stop_flag.swap(true, Ordering::Relaxed) {
                unsafe {
                    libc::shutdown(self.listen_fd, libc::SHUT_RDWR);
                    libc::close(self.listen_fd);
                }
            }
        }
    }

    impl Drop for BluetoothRfcommServer {
        fn drop(&mut self) {
            self.stop();
        }
    }

    fn resolve_peer_rfcomm_channel(mac: [u8; 6]) -> Option<u8> {
        let mac_str = format_bt_mac(mac);
        let out = std::process::Command::new("sdptool")
            .args(["search", "--bdaddr", &mac_str, NEARBY_UUID_STR])
            .output()
            .ok()?;
        if !out.status.success() {
            return None;
        }
        let text = String::from_utf8_lossy(&out.stdout);
        for line in text.lines() {
            let trimmed = line.trim();
            if let Some(rest) = trimmed.strip_prefix("Channel:") {
                if let Ok(ch) = rest.trim().parse::<u8>() {
                    if ch > 0 {
                        return Some(ch);
                    }
                }
            }
        }
        None
    }

    pub async fn connect_rfcomm(mac: [u8; 6]) -> Result<DuplexStream, String> {
        let rt = Handle::current();
        tokio::task::spawn_blocking(move || {
            let channel = resolve_peer_rfcomm_channel(mac).ok_or_else(|| {
                "Peer does not advertise Quick Share RFCOMM service (sdptool search)".to_string()
            })?;
            let fd = unsafe { libc::socket(AF_BLUETOOTH, libc::SOCK_STREAM, BTPROTO_RFCOMM) };
            if fd < 0 {
                return Err(format!(
                    "AF_BLUETOOTH socket failed: {}",
                    std::io::Error::last_os_error()
                ));
            }
            let mut bdaddr = mac;
            bdaddr.reverse(); // Linux BlueZ bdaddr_t is little-endian
            let addr = SockAddrRc {
                rc_family: AF_BLUETOOTH as libc::sa_family_t,
                rc_bdaddr: bdaddr,
                rc_channel: channel,
            };
            let res = unsafe {
                libc::connect(
                    fd,
                    &addr as *const SockAddrRc as *const libc::sockaddr,
                    std::mem::size_of::<SockAddrRc>() as libc::socklen_t,
                )
            };
            if res < 0 {
                let err = std::io::Error::last_os_error();
                unsafe { libc::close(fd) };
                return Err(format!("RFCOMM connect failed: {err}"));
            }
            bridge_fd(fd, rt)
        })
        .await
        .map_err(|e| format!("RFCOMM connect task failed: {e}"))?
    }
}

#[cfg(target_os = "macos")]
mod platform {
    use std::ffi::c_void;
    use std::sync::Mutex;

    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    use tokio::runtime::Handle;
    use tokio::sync::mpsc;

    use super::IncomingBluetoothConnection;

    type RfcommDataCb = extern "C" fn(*const u8, usize, *mut c_void);
    type RfcommClosedCb = extern "C" fn(*mut c_void);

    extern "C" {
        fn ms_macos_rfcomm_connect(
            mac: *const u8,
            on_data: RfcommDataCb,
            on_closed: RfcommClosedCb,
            ctx: *mut c_void,
        ) -> *mut c_void;
        fn ms_macos_rfcomm_write(handle: *mut c_void, data: *const u8, len: usize) -> i32;
        fn ms_macos_rfcomm_close(handle: *mut c_void);
    }

    struct RfcommCtx {
        tx: Mutex<Option<mpsc::UnboundedSender<Vec<u8>>>>,
    }

    extern "C" fn on_rfcomm_data(data: *const u8, len: usize, ctx: *mut c_void) {
        if data.is_null() || len == 0 || ctx.is_null() {
            return;
        }
        let bytes = unsafe { std::slice::from_raw_parts(data, len) }.to_vec();
        let ctx_ref = unsafe { &*(ctx as *const RfcommCtx) };
        if let Some(tx) = ctx_ref.tx.lock().unwrap().as_ref() {
            let _ = tx.send(bytes);
        }
    }

    extern "C" fn on_rfcomm_closed(ctx: *mut c_void) {
        if ctx.is_null() {
            return;
        }
        let ctx_ref = unsafe { &*(ctx as *const RfcommCtx) };
        ctx_ref.tx.lock().unwrap().take();
    }

    struct RawHandle(*mut c_void);
    unsafe impl Send for RawHandle {}
    unsafe impl Sync for RawHandle {}

    pub struct BluetoothRfcommServer;

    impl BluetoothRfcommServer {
        pub fn start(
            _rt: Handle,
        ) -> Result<(Self, mpsc::UnboundedReceiver<IncomingBluetoothConnection>), String> {
            Err("macOS incoming RFCOMM server uses Wi-Fi LAN / BLE discovery".into())
        }

        pub fn stop(&mut self) {}
    }

    pub async fn connect_rfcomm(mac: [u8; 6]) -> Result<DuplexStream, String> {
        let rt = Handle::current();
        tokio::task::spawn_blocking(move || {
            let (in_tx, mut in_rx) = mpsc::unbounded_channel::<Vec<u8>>();
            let ctx_ptr = Box::into_raw(Box::new(RfcommCtx {
                tx: Mutex::new(Some(in_tx)),
            }));
            let raw = unsafe {
                ms_macos_rfcomm_connect(
                    mac.as_ptr(),
                    on_rfcomm_data,
                    on_rfcomm_closed,
                    ctx_ptr as *mut c_void,
                )
            };
            if raw.is_null() {
                unsafe { drop(Box::from_raw(ctx_ptr)) };
                return Err("macOS IOBluetooth RFCOMM connect failed".into());
            }

            let handle = RawHandle(raw);
            let ctx_holder = RawHandle(ctx_ptr as *mut c_void);
            let (app_side, bridge_side) = tokio::io::duplex(256 * 1024);
            let (mut bridge_read, mut bridge_write) = tokio::io::split(bridge_side);

            rt.spawn(async move {
                while let Some(chunk) = in_rx.recv().await {
                    if bridge_write.write_all(&chunk).await.is_err() {
                        break;
                    }
                }
                let _ = bridge_write.shutdown().await;
            });

            std::thread::Builder::new()
                .name("bt-rfcomm-macos-out".into())
                .spawn(move || {
                    let h = handle;
                    let c = ctx_holder;
                    let mut buf = vec![0u8; 32 * 1024];
                    loop {
                        let n = match rt.block_on(bridge_read.read(&mut buf)) {
                            Ok(0) | Err(_) => break,
                            Ok(n) => n,
                        };
                        let rc = unsafe { ms_macos_rfcomm_write(h.0, buf.as_ptr(), n) };
                        if rc != 0 {
                            break;
                        }
                    }
                    unsafe {
                        ms_macos_rfcomm_close(h.0);
                        drop(Box::from_raw(c.0 as *mut RfcommCtx));
                    }
                })
                .map_err(|e| format!("spawn bt-rfcomm-macos-out: {e}"))?;

            Ok(app_side)
        })
        .await
        .map_err(|e| format!("macOS RFCOMM connect task failed: {e}"))?
    }
}

#[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
mod platform {
    use tokio::io::DuplexStream;
    use tokio::runtime::Handle;
    use tokio::sync::mpsc;

    use super::IncomingBluetoothConnection;

    pub struct BluetoothRfcommServer;

    impl BluetoothRfcommServer {
        pub fn start(
            _rt: Handle,
        ) -> Result<(Self, mpsc::UnboundedReceiver<IncomingBluetoothConnection>), String> {
            Err("Bluetooth Classic RFCOMM server is not enabled on this OS".into())
        }

        pub fn stop(&mut self) {}
    }

    pub async fn connect_rfcomm(_mac: [u8; 6]) -> Result<DuplexStream, String> {
        Err("Bluetooth Classic RFCOMM transport is not enabled on this OS".into())
    }
}

pub use platform::{connect_rfcomm, BluetoothRfcommServer};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nearby_sharing_rfcomm_uuid_matches_uuidv3() {
        let u = uuid::Uuid::from_u128(NEARBY_SHARING_RFCOMM_UUID_U128);
        assert_eq!(u.to_string(), "cec61566-dc19-30a3-b66c-1de5cdc9a323");
    }

    #[test]
    fn bt_mac_converts_to_u64() {
        assert_eq!(
            bt_mac_to_u64([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]),
            0x0000_AABB_CCDD_EEFF
        );
    }
}
