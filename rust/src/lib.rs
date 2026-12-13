pub mod cloud;
pub mod crypto;
pub mod diagnostics;
pub mod models;
pub mod proto;
pub mod protocol;
pub mod service;
pub mod storage;

use std::{
    ffi::{CStr, CString},
    os::raw::c_char,
    path::PathBuf,
    sync::Mutex,
};

use once_cell::sync::Lazy;
use serde::Serialize;

use crate::{
    models::{AppSettings, BackupSettings, SendRequest, Visibility},
    service::NearbyService,
};

static GLOBAL_SERVICE: Lazy<Mutex<Option<NearbyService>>> = Lazy::new(|| Mutex::new(None));

#[derive(Serialize)]
struct FfiEnvelope<T: Serialize> {
    ok: bool,
    data: Option<T>,
    error: Option<String>,
}

fn ok_json<T: Serialize>(data: T) -> *mut c_char {
    let json = serde_json::to_string(&FfiEnvelope {
        ok: true,
        data: Some(data),
        error: None,
    })
    .unwrap_or_else(|e| format!("{{\"ok\":false,\"data\":null,\"error\":\"{e}\"}}"));
    CString::new(json).unwrap_or_default().into_raw()
}

fn err_json(msg: impl Into<String>) -> *mut c_char {
    let json = serde_json::to_string(&FfiEnvelope::<()> {
        ok: false,
        data: None,
        error: Some(msg.into()),
    })
    .unwrap_or_else(|_| "{\"ok\":false,\"data\":null,\"error\":\"serialization error\"}".into());
    CString::new(json).unwrap_or_default().into_raw()
}

unsafe fn read_c_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok().map(str::to_string)
}

fn with_service<T: Serialize>(f: impl FnOnce(&NearbyService) -> Result<T, String>) -> *mut c_char {
    let guard = GLOBAL_SERVICE.lock().unwrap();
    match guard.as_ref() {
        Some(svc) => match f(svc) {
            Ok(data) => ok_json(data),
            Err(e) => err_json(e),
        },
        None => err_json("Nearby core service is not initialized"),
    }
}

/// Frees a UTF-8 C string returned by any `nearby_core_*` function.
///
/// # Safety
/// `ptr` must be null or a pointer previously returned by this library.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

/// Initializes the global Quick Share Rust core.
///
/// # Safety
/// `data_dir` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_init(data_dir: *const c_char) -> *mut c_char {
    let mut guard = GLOBAL_SERVICE.lock().unwrap();
    if guard.is_some() {
        return ok_json(true);
    }
    let dir = read_c_str(data_dir)
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from);
    match NearbyService::start(dir) {
        Ok(svc) => {
            *guard = Some(svc);
            ok_json(true)
        }
        Err(e) => err_json(e),
    }
}

#[no_mangle]
pub extern "C" fn nearby_core_close() -> *mut c_char {
    let mut guard = GLOBAL_SERVICE.lock().unwrap();
    *guard = None;
    ok_json(true)
}

#[no_mangle]
pub extern "C" fn nearby_core_poll_events() -> *mut c_char {
    with_service(|svc| Ok(svc.poll_events()))
}

#[no_mangle]
pub extern "C" fn nearby_core_get_settings() -> *mut c_char {
    with_service(|svc| Ok(svc.get_settings()))
}

/// # Safety
/// `settings_json` must be a valid NUL-terminated UTF-8 JSON string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_update_settings(settings_json: *const c_char) -> *mut c_char {
    let Some(raw) = read_c_str(settings_json) else {
        return err_json("null settings_json");
    };
    let parsed: AppSettings = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => return err_json(format!("invalid settings json: {e}")),
    };
    with_service(|svc| svc.update_settings(parsed))
}

/// # Safety
/// `name` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_set_device_name(name: *const c_char) -> *mut c_char {
    let Some(s) = read_c_str(name) else {
        return err_json("null device name");
    };
    with_service(|svc| svc.set_device_name(s))
}

/// # Safety
/// `path` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_set_save_path(path: *const c_char) -> *mut c_char {
    let Some(s) = read_c_str(path) else {
        return err_json("null save path");
    };
    with_service(|svc| svc.set_custom_save_path(s))
}

#[no_mangle]
pub extern "C" fn nearby_core_set_visibility(
    visibility_code: i32,
    temporary_seconds: i64,
) -> *mut c_char {
    let vis = Visibility::from_i32(visibility_code);
    let temp = if temporary_seconds > 0 {
        Some(temporary_seconds as u64)
    } else {
        None
    };
    with_service(|svc| svc.set_visibility(vis, temp))
}

#[no_mangle]
pub extern "C" fn nearby_core_get_radio_status() -> *mut c_char {
    with_service(|svc| Ok(svc.get_radio_status()))
}

#[no_mangle]
pub extern "C" fn nearby_core_get_system_health() -> *mut c_char {
    with_service(|svc| Ok(svc.get_system_health()))
}

#[no_mangle]
pub extern "C" fn nearby_core_register_send_surface() -> *mut c_char {
    with_service(|svc| {
        svc.register_send_surface()?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_unregister_send_surface() -> *mut c_char {
    with_service(|svc| {
        svc.unregister_send_surface();
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_register_receive_surface() -> *mut c_char {
    with_service(|svc| {
        svc.register_receive_surface();
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_unregister_receive_surface() -> *mut c_char {
    with_service(|svc| {
        svc.unregister_receive_surface();
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_get_discovered_targets() -> *mut c_char {
    with_service(|svc| Ok(svc.get_discovered_targets()))
}

/// # Safety
/// `request_json` must be a valid NUL-terminated UTF-8 JSON string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_send_attachments(request_json: *const c_char) -> *mut c_char {
    let Some(raw) = read_c_str(request_json) else {
        return err_json("null request_json");
    };
    let req: SendRequest = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => return err_json(format!("invalid send request json: {e}")),
    };
    with_service(|svc| {
        svc.send_attachments(req)?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_accept(target_id: i64) -> *mut c_char {
    with_service(|svc| {
        svc.accept(target_id)?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_reject(target_id: i64) -> *mut c_char {
    with_service(|svc| {
        svc.reject(target_id)?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_cancel(target_id: i64) -> *mut c_char {
    with_service(|svc| {
        svc.cancel(target_id)?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_get_qr_code_url() -> *mut c_char {
    with_service(|svc| Ok(svc.get_qr_code_url()))
}

/// # Safety
/// `qr_url` and `request_json` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_send_to_qr_url(
    qr_url: *const c_char,
    request_json: *const c_char,
) -> *mut c_char {
    let Some(url) = read_c_str(qr_url) else {
        return err_json("null qr_url");
    };
    let Some(raw) = read_c_str(request_json) else {
        return err_json("null request_json");
    };
    let req: SendRequest = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => return err_json(format!("invalid send request json: {e}")),
    };
    with_service(|svc| svc.send_to_qr_url(&url, req.file_paths, req.text, req.wifi))
}

#[no_mangle]
pub extern "C" fn nearby_core_get_account() -> *mut c_char {
    with_service(|svc| Ok(svc.get_current_account()))
}

#[no_mangle]
pub extern "C" fn nearby_core_start_login() -> *mut c_char {
    with_service(|svc| svc.start_login())
}

#[no_mangle]
pub extern "C" fn nearby_core_logout() -> *mut c_char {
    with_service(|svc| {
        svc.logout()?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_sync_cloud() -> *mut c_char {
    with_service(|svc| svc.sync_cloud_credentials())
}

#[no_mangle]
pub extern "C" fn nearby_core_get_backup_settings() -> *mut c_char {
    with_service(|svc| Ok(svc.get_backup_settings()))
}

/// # Safety
/// `backup_json` must be a valid NUL-terminated UTF-8 JSON string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_save_backup_settings(
    backup_json: *const c_char,
) -> *mut c_char {
    let Some(raw) = read_c_str(backup_json) else {
        return err_json("null backup_json");
    };
    let parsed: BackupSettings = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => return err_json(format!("invalid backup_settings json: {e}")),
    };
    with_service(|svc| svc.save_backup_settings(parsed))
}

#[no_mangle]
pub extern "C" fn nearby_core_start_pairing_client() -> *mut c_char {
    with_service(|svc| {
        svc.start_pairing_client()?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_stop_pairing_client() -> *mut c_char {
    with_service(|svc| {
        svc.stop_pairing_client();
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_initiate_pairing(target_id: i64) -> *mut c_char {
    with_service(|svc| svc.initiate_pairing(target_id))
}

/// # Safety
/// `binding_id` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_delete_backup_binding(
    binding_id: *const c_char,
) -> *mut c_char {
    let Some(id) = read_c_str(binding_id) else {
        return err_json("null binding_id");
    };
    with_service(|svc| {
        svc.delete_backup_binding(&id)?;
        Ok(true)
    })
}

/// # Safety
/// `binding_id` and `save_path` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn nearby_core_update_backup_save_path(
    binding_id: *const c_char,
    save_path: *const c_char,
) -> *mut c_char {
    let Some(id) = read_c_str(binding_id) else {
        return err_json("null binding_id");
    };
    let Some(path) = read_c_str(save_path) else {
        return err_json("null save_path");
    };
    with_service(|svc| {
        svc.update_backup_save_path(&id, path)?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_get_history() -> *mut c_char {
    with_service(|svc| Ok(svc.get_history()))
}

#[no_mangle]
pub extern "C" fn nearby_core_clear_history() -> *mut c_char {
    with_service(|svc| {
        svc.clear_history()?;
        Ok(true)
    })
}

#[no_mangle]
pub extern "C" fn nearby_core_dump_diagnostics() -> *mut c_char {
    with_service(|svc| Ok(svc.dump_diagnostics()))
}
