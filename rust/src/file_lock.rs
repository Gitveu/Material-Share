use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
};

use tracing::{debug, info};

/// Maximum file size eligible for automatic copy-on-send snapshotting when a file is open in
/// another application (e.g. Excel / Word) with shared-read access.
const MAX_SNAPSHOT_BYTES: u64 = 128 * 1024 * 1024;
const PROBE_CHUNK_BYTES: usize = 4096;

/// RAII guard that removes a temporary snapshot file once the transfer finishes or fails.
#[derive(Debug)]
pub struct TempSnapshotGuard {
    path: PathBuf,
}

impl Drop for TempSnapshotGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

/// Prepared outgoing file ready for safe transfer (either the original path or a consistent
/// point-in-time snapshot when another application currently holds the file open).
#[derive(Debug)]
pub struct PreparedOutgoingFile {
    pub effective_path: PathBuf,
    pub size: u64,
    pub snapshot_guard: Option<TempSnapshotGuard>,
}

/// Opens a file for reading with full Windows sharing flags
/// (`FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE`) so files open in Excel/Word/editors
/// can still be read whenever the owning process allows shared readers.
pub fn open_shared_read(path: &Path) -> io::Result<File> {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::fs::OpenOptionsExt;
        // FILE_SHARE_READ (0x1) | FILE_SHARE_WRITE (0x2) | FILE_SHARE_DELETE (0x4)
        OpenOptions::new().read(true).share_mode(0x7).open(path)
    }
    #[cfg(not(target_os = "windows"))]
    {
        OpenOptions::new().read(true).open(path)
    }
}

/// Returns true if an `io::Error` indicates an OS file-sharing or byte-range lock conflict
/// (Windows `ERROR_SHARING_VIOLATION` = 32, `ERROR_LOCK_VIOLATION` = 33).
pub fn is_lock_error(err: &io::Error) -> bool {
    #[cfg(target_os = "windows")]
    if matches!(err.raw_os_error(), Some(32) | Some(33)) {
        return true;
    }
    matches!(err.kind(), io::ErrorKind::PermissionDenied)
}

/// Returns available free bytes on the filesystem containing `dir` (or its existing ancestor).
pub fn available_disk_space(dir: &Path) -> Option<u64> {
    let mut probe = dir.to_path_buf();
    while !probe.exists() {
        if !probe.pop() {
            return None;
        }
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::ffi::OsStrExt;
        #[link(name = "kernel32")]
        extern "system" {
            fn GetDiskFreeSpaceExW(
                lp_directory_name: *const u16,
                lp_free_bytes_available_to_caller: *mut u64,
                lp_total_number_of_bytes: *mut u64,
                lp_total_number_of_free_bytes: *mut u64,
            ) -> i32;
        }
        let wide: Vec<u16> = probe
            .as_os_str()
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();
        let mut avail: u64 = 0;
        let mut total: u64 = 0;
        let mut free: u64 = 0;
        let ok = unsafe {
            GetDiskFreeSpaceExW(wide.as_ptr(), &mut avail, &mut total, &mut free)
        };
        if ok != 0 {
            Some(avail)
        } else {
            None
        }
    }
    #[cfg(unix)]
    {
        use std::ffi::CString;
        use std::os::unix::ffi::OsStrExt;
        let c_path = CString::new(probe.as_os_str().as_bytes()).ok()?;
        let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
        let rc = unsafe { libc::statvfs(c_path.as_ptr(), &mut stat) };
        if rc == 0 {
            Some((stat.f_bavail as u64).saturating_mul(stat.f_frsize as u64))
        } else {
            None
        }
    }
    #[cfg(not(any(target_os = "windows", unix)))]
    {
        None
    }
}

/// Formats a structured error string (`FILE_LOCKED|<file_name>|<apps>`) that the Flutter UI
/// parses and renders in the user's selected language (RU/EN).
pub fn format_file_locked_error(path: &Path, locking_apps: &[String]) -> String {
    let name = path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| path.display().to_string());
    let apps = locking_apps.join(", ");
    format!("FILE_LOCKED|{name}|{apps}")
}

/// Formats a structured error when an open file changed size or became unreadable mid-transfer.
pub fn format_file_changed_error(path: &Path, locking_apps: &[String]) -> String {
    if !locking_apps.is_empty() {
        return format_file_locked_error(path, locking_apps);
    }
    let name = path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| path.display().to_string());
    format!("FILE_CHANGED|{name}")
}

/// Returns human-readable names of applications currently holding an open handle to `path`
/// (e.g. `["Microsoft Excel"]`).
pub fn find_locking_processes(path: &Path) -> Vec<String> {
    #[cfg(target_os = "windows")]
    {
        win32_restart_manager_holders(path)
    }
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    {
        unix_lsof_holders(path)
    }
    #[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
    {
        let _ = path;
        Vec::new()
    }
}

/// Validates that `path` can be opened and read without sharing/byte-range lock errors before
/// starting a Quick Share transfer (preventing 1% / 99% stalls).
///
/// If another process currently holds the file open (e.g. Microsoft Excel with `FILE_SHARE_READ`)
/// and the file is readable and `<= 128 MB`, creates a temporary point-in-time snapshot so the
/// transfer completes reliably even if the user keeps editing or saving the file.
pub fn prepare_outgoing_file(path: &Path) -> Result<PreparedOutgoingFile, String> {
    let mut file = match open_shared_read(path) {
        Ok(f) => f,
        Err(e) if is_lock_error(&e) => {
            let apps = find_locking_processes(path);
            return Err(format_file_locked_error(path, &apps));
        }
        Err(e) => return Err(format!("Cannot open {}: {e}", path.display())),
    };

    let meta = file
        .metadata()
        .map_err(|e| format!("Cannot read metadata for {}: {e}", path.display()))?;
    let size = meta.len();

    // Probe head and tail bytes to catch Windows byte-range locks (`ERROR_LOCK_VIOLATION`)
    // before sending IntroductionFrame to the phone.
    if size > 0 {
        let mut probe = [0u8; PROBE_CHUNK_BYTES];
        let head_len = (size as usize).min(PROBE_CHUNK_BYTES);
        if let Err(e) = file.read(&mut probe[..head_len]) {
            if is_lock_error(&e) {
                let apps = find_locking_processes(path);
                return Err(format_file_locked_error(path, &apps));
            }
            return Err(format!("Cannot read {}: {e}", path.display()));
        }
        if size > PROBE_CHUNK_BYTES as u64 {
            let tail_start = size.saturating_sub(PROBE_CHUNK_BYTES as u64);
            if file.seek(SeekFrom::Start(tail_start)).is_ok() {
                if let Err(e) = file.read(&mut probe) {
                    if is_lock_error(&e) {
                        let apps = find_locking_processes(path);
                        return Err(format_file_locked_error(path, &apps));
                    }
                    return Err(format!("Cannot read tail of {}: {e}", path.display()));
                }
            }
        }
    }

    // If another application currently has this file open and it is <= 128 MB, take a consistent
    // temporary snapshot so concurrent saves in Excel/Word cannot change the file size mid-transfer.
    let holders = find_locking_processes(path);
    if !holders.is_empty() && size <= MAX_SNAPSHOT_BYTES && file.seek(SeekFrom::Start(0)).is_ok() {
        match create_snapshot(&mut file, path) {
            Ok((snap_path, snap_size)) => {
                info!(
                    "Created temporary snapshot for open file '{}' (held by {:?}, {} bytes)",
                    path.display(),
                    holders,
                    snap_size
                );
                return Ok(PreparedOutgoingFile {
                    effective_path: snap_path.clone(),
                    size: snap_size,
                    snapshot_guard: Some(TempSnapshotGuard { path: snap_path }),
                });
            }
            Err(e) if is_lock_error(&e) => {
                return Err(format_file_locked_error(path, &holders));
            }
            Err(e) => {
                debug!("Snapshot fallback skipped for {}: {e}", path.display());
            }
        }
    }

    Ok(PreparedOutgoingFile {
        effective_path: path.to_path_buf(),
        size,
        snapshot_guard: None,
    })
}

fn create_snapshot(src: &mut File, original_path: &Path) -> io::Result<(PathBuf, u64)> {
    let ext = original_path
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| format!(".{s}"))
        .unwrap_or_default();
    let snap_path = std::env::temp_dir().join(format!(
        "material_share_snap_{}{}",
        uuid::Uuid::new_v4(),
        ext
    ));
    let mut dst = File::create(&snap_path)?;
    let mut buf = vec![0u8; 64 * 1024];
    let mut total: u64 = 0;
    loop {
        match src.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                dst.write_all(&buf[..n])?;
                total += n as u64;
            }
            Err(e) => {
                drop(dst);
                let _ = std::fs::remove_file(&snap_path);
                return Err(e);
            }
        }
    }
    dst.flush()?;
    Ok((snap_path, total))
}

#[cfg(target_os = "windows")]
fn win32_restart_manager_holders(path: &Path) -> Vec<String> {
    use std::ffi::c_void;
    use std::os::windows::ffi::OsStrExt;

    const ERROR_MORE_DATA: u32 = 234;
    const CCH_RM_SESSION_KEY: usize = 32;
    const CCH_RM_MAX_APP_NAME: usize = 255;
    const CCH_RM_MAX_SVC_NAME: usize = 63;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FileTime {
        low: u32,
        high: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct RmUniqueProcess {
        dw_process_id: u32,
        process_start_time: FileTime,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct RmProcessInfo {
        process: RmUniqueProcess,
        str_app_name: [u16; CCH_RM_MAX_APP_NAME + 1],
        str_service_short_name: [u16; CCH_RM_MAX_SVC_NAME + 1],
        application_type: u32,
        app_status: u32,
        ts_session_id: u32,
        b_restartable: i32,
    }

    #[link(name = "rstrtmgr")]
    extern "system" {
        fn RmStartSession(
            p_session_handle: *mut u32,
            dw_session_flags: u32,
            str_session_key: *mut u16,
        ) -> u32;
        fn RmRegisterResources(
            dw_session_handle: u32,
            n_files: u32,
            rgs_file_names: *const *const u16,
            n_applications: u32,
            rg_applications: *const c_void,
            n_services: u32,
            rgs_service_names: *const *const u16,
        ) -> u32;
        fn RmGetList(
            dw_session_handle: u32,
            pn_proc_info_needed: *mut u32,
            pn_proc_info: *mut u32,
            rg_affected_apps: *mut RmProcessInfo,
            lpdw_reboot_reasons: *mut u32,
        ) -> u32;
        fn RmEndSession(dw_session_handle: u32) -> u32;
    }

    let wide_path: Vec<u16> = path
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let mut session: u32 = 0;
    let mut key = [0u16; CCH_RM_SESSION_KEY + 1];
    let rc = unsafe { RmStartSession(&mut session, 0, key.as_mut_ptr()) };
    if rc != 0 {
        return Vec::new();
    }

    let mut result = Vec::new();
    let file_ptr = wide_path.as_ptr();
    let reg_rc = unsafe {
        RmRegisterResources(
            session,
            1,
            &file_ptr,
            0,
            std::ptr::null(),
            0,
            std::ptr::null(),
        )
    };
    if reg_rc == 0 {
        let mut needed: u32 = 0;
        let mut count: u32 = 0;
        let mut reboot_reasons: u32 = 0;
        let list_rc = unsafe {
            RmGetList(
                session,
                &mut needed,
                &mut count,
                std::ptr::null_mut(),
                &mut reboot_reasons,
            )
        };
        if list_rc == ERROR_MORE_DATA && needed > 0 {
            let mut infos = vec![
                RmProcessInfo {
                    process: RmUniqueProcess {
                        dw_process_id: 0,
                        process_start_time: FileTime { low: 0, high: 0 },
                    },
                    str_app_name: [0u16; CCH_RM_MAX_APP_NAME + 1],
                    str_service_short_name: [0u16; CCH_RM_MAX_SVC_NAME + 1],
                    application_type: 0,
                    app_status: 0,
                    ts_session_id: 0,
                    b_restartable: 0,
                };
                needed as usize
            ];
            count = needed;
            let list_rc2 = unsafe {
                RmGetList(
                    session,
                    &mut needed,
                    &mut count,
                    infos.as_mut_ptr(),
                    &mut reboot_reasons,
                )
            };
            if list_rc2 == 0 {
                let current_pid = std::process::id();
                for info in infos.iter().take(count as usize) {
                    if info.process.dw_process_id == current_pid {
                        continue;
                    }
                    let end = info
                        .str_app_name
                        .iter()
                        .position(|&c| c == 0)
                        .unwrap_or(info.str_app_name.len());
                    let name = String::from_utf16_lossy(&info.str_app_name[..end])
                        .trim()
                        .to_string();
                    if !name.is_empty() && !result.contains(&name) {
                        result.push(name);
                    }
                }
            }
        }
    }

    unsafe {
        RmEndSession(session);
    }
    result
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn unix_lsof_holders(path: &Path) -> Vec<String> {
    let Ok(out) = std::process::Command::new("lsof")
        .args(["-F", "pc", "--"])
        .arg(path)
        .output()
    else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    let current_pid = std::process::id().to_string();
    let mut holders = Vec::new();
    let mut skip_current = false;
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        if let Some(pid) = line.strip_prefix('p') {
            skip_current = pid.trim() == current_pid;
        } else if let Some(cmd) = line.strip_prefix('c') {
            if !skip_current {
                let name = cmd.trim().to_string();
                if !name.is_empty() && !holders.contains(&name) {
                    holders.push(name);
                }
            }
        }
    }
    holders
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prepare_outgoing_file_reads_normal_file() {
        let dir = tempfile::tempdir().unwrap();
        let file_path = dir.path().join("report.xlsx");
        std::fs::write(&file_path, b"hello excel data").unwrap();

        let prepared = prepare_outgoing_file(&file_path).unwrap();
        assert_eq!(prepared.size, 16);
        assert!(prepared.effective_path.exists());
    }

    #[test]
    fn format_locked_error_encodes_name_and_apps() {
        let err = format_file_locked_error(
            Path::new("C:\\Docs\\budget.xlsx"),
            &["Microsoft Excel".into()],
        );
        assert_eq!(err, "FILE_LOCKED|budget.xlsx|Microsoft Excel");
    }

    #[test]
    fn available_disk_space_returns_positive_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let avail = available_disk_space(dir.path()).expect("disk space available");
        assert!(avail > 0);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn windows_exclusive_lock_is_detected_before_transfer() {
        use std::os::windows::fs::OpenOptionsExt;

        let dir = tempfile::tempdir().unwrap();
        let file_path = dir.path().join("locked_sheet.xlsx");
        std::fs::write(&file_path, b"spreadsheet bytes").unwrap();

        // Hold an exclusive lock (share_mode = 0), simulating Excel/Word exclusive lock.
        let _exclusive = OpenOptions::new()
            .read(true)
            .write(true)
            .share_mode(0)
            .open(&file_path)
            .unwrap();

        let err = prepare_outgoing_file(&file_path).unwrap_err();
        assert!(
            err.starts_with("FILE_LOCKED|locked_sheet.xlsx|"),
            "unexpected error: {err}"
        );
    }
}
