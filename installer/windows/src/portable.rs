#![cfg_attr(windows, windows_subsystem = "windows")]

use std::{
    env,
    fs::{self, File},
    io::{self, Cursor},
    path::{Path, PathBuf},
    process::Command,
};

use zip::ZipArchive;

const PAYLOAD_ZIP: &[u8] = include_bytes!("../payload.zip");

fn main() {
    if let Err(e) = launch_portable() {
        error_box("Ошибка запуска Quick Share", &e);
        std::process::exit(1);
    }
}

fn launch_portable() -> Result<(), String> {
    let cache_dir = resolve_cache_dir();
    let ready_marker = cache_dir.join(".ready");
    let exe_path = cache_dir.join("nearby_share.exe");

    if !ready_marker.exists() || !exe_path.exists() {
        if cache_dir.exists() {
            let _ = fs::remove_dir_all(&cache_dir);
        }
        fs::create_dir_all(&cache_dir)
            .map_err(|e| format!("Не удалось создать папку кэша {}: {e}", cache_dir.display()))?;
        extract_payload(&cache_dir)?;
        fs::write(&ready_marker, b"ok")
            .map_err(|e| format!("Не удалось записать маркер кэша: {e}"))?;
    }

    if !exe_path.exists() {
        return Err("В портативном образе не найден nearby_share.exe".into());
    }

    let args: Vec<_> = env::args_os().skip(1).collect();
    Command::new(&exe_path)
        .args(args)
        .current_dir(&cache_dir)
        .spawn()
        .map_err(|e| format!("Не удалось запустить Quick Share: {e}"))?;

    Ok(())
}

fn resolve_cache_dir() -> PathBuf {
    let hash = fnv1a_64(PAYLOAD_ZIP);
    let base = env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir);
    base.join("QuickShare-Portable")
        .join(format!("app-{hash:016x}"))
}

fn fnv1a_64(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

fn extract_payload(dest: &Path) -> Result<(), String> {
    let reader = Cursor::new(PAYLOAD_ZIP);
    let mut archive =
        ZipArchive::new(reader).map_err(|e| format!("Повреждён встроенный архив: {e}"))?;

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| format!("Ошибка чтения файла #{i}: {e}"))?;
        let Some(rel_path) = entry.enclosed_name() else {
            continue;
        };
        let out_path = dest.join(rel_path);
        if entry.is_dir() {
            fs::create_dir_all(&out_path)
                .map_err(|e| format!("Не удалось создать папку {}: {e}", out_path.display()))?;
        } else {
            if let Some(parent) = out_path.parent() {
                fs::create_dir_all(parent)
                    .map_err(|e| format!("Не удалось создать папку {}: {e}", parent.display()))?;
            }
            let mut out_file = File::create(&out_path)
                .map_err(|e| format!("Не удалось записать {}: {e}", out_path.display()))?;
            io::copy(&mut entry, &mut out_file)
                .map_err(|e| format!("Ошибка распаковки {}: {e}", out_path.display()))?;
        }
    }
    Ok(())
}

#[cfg(windows)]
fn error_box(title: &str, text: &str) {
    use windows::{
        core::PCWSTR,
        Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, MB_OK},
    };
    let t: Vec<u16> = title.encode_utf16().chain(std::iter::once(0)).collect();
    let b: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    unsafe {
        let _ = MessageBoxW(
            None,
            PCWSTR(b.as_ptr()),
            PCWSTR(t.as_ptr()),
            MB_OK | MB_ICONERROR,
        );
    }
}

#[cfg(not(windows))]
fn error_box(_title: &str, _text: &str) {}
