#![cfg_attr(windows, windows_subsystem = "windows")]

use std::{
    env,
    fs::{self, File},
    io::{self, Cursor},
    os::windows::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
};

use zip::ZipArchive;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const APP_VERSION: &str = "1.0.2757.0";
const PAYLOAD_ZIP: &[u8] = include_bytes!("../payload.zip");

fn main() {
    let args: Vec<String> = env::args().collect();
    let silent = args
        .iter()
        .any(|a| a.eq_ignore_ascii_case("/S") || a.eq_ignore_ascii_case("--silent"));
    let uninstall = args
        .iter()
        .any(|a| a.eq_ignore_ascii_case("/uninstall") || a.eq_ignore_ascii_case("--uninstall"));

    let install_dir = args
        .iter()
        .find_map(|a| a.strip_prefix("--dir=").map(PathBuf::from))
        .unwrap_or_else(default_install_dir);

    if uninstall {
        if !silent
            && !confirm_box(
                "Удаление Quick Share",
                "Удалить Quick Share и его ярлыки с компьютера?\n\nВаши полученные файлы в папке «Загрузки» останутся нетронутыми.",
            )
        {
            return;
        }
        match run_uninstall(&install_dir) {
            Ok(()) => {
                if !silent {
                    info_box("Quick Share", "Quick Share успешно удалён.");
                }
            }
            Err(e) => {
                if !silent {
                    error_box("Ошибка удаления Quick Share", &e);
                }
                std::process::exit(1);
            }
        }
        return;
    }

    if !silent {
        let prompt = format!(
            "Установить Quick Share {APP_VERSION}?\n\n\
             Папка установки:\n{}\n\n\
             Будут созданы ярлыки в меню «Пуск» и на рабочем столе, а также пункт «Отправить через Quick Share» в контекстном меню Проводника.",
            install_dir.display()
        );
        if !confirm_box("Установка Quick Share", &prompt) {
            return;
        }
    }

    match run_install(&install_dir, silent) {
        Ok(()) => {}
        Err(e) => {
            if !silent {
                error_box("Ошибка установки Quick Share", &e);
            }
            std::process::exit(1);
        }
    }
}

fn default_install_dir() -> PathBuf {
    if let Ok(local_app_data) = env::var("LOCALAPPDATA") {
        PathBuf::from(local_app_data).join("QuickShare")
    } else {
        PathBuf::from(r"C:\QuickShare")
    }
}

fn stop_running_app() {
    let _ = Command::new("taskkill")
        .args(["/F", "/IM", "nearby_share.exe"])
        .creation_flags(CREATE_NO_WINDOW)
        .status();
    std::thread::sleep(std::time::Duration::from_millis(350));
}

fn run_install(install_dir: &Path, silent: bool) -> Result<(), String> {
    stop_running_app();

    fs::create_dir_all(install_dir)
        .map_err(|e| format!("Не удалось создать папку {}: {e}", install_dir.display()))?;

    extract_payload(install_dir)?;

    let exe_path = install_dir.join("nearby_share.exe");
    if !exe_path.exists() {
        return Err("В архиве установки не найден nearby_share.exe".into());
    }

    // Copy installer itself as Uninstall.exe for Windows Settings -> Apps
    let uninstall_exe = install_dir.join("Uninstall.exe");
    if let Ok(current_exe) = env::current_exe() {
        if current_exe != uninstall_exe {
            let _ = fs::copy(&current_exe, &uninstall_exe);
        }
    }

    // Create Start Menu & Desktop shortcuts
    if let Ok(appdata) = env::var("APPDATA") {
        let start_menu = PathBuf::from(appdata)
            .join(r"Microsoft\Windows\Start Menu\Programs\Quick Share.lnk");
        let _ = create_shortcut(&start_menu, &exe_path, install_dir);
    }
    if let Ok(profile) = env::var("USERPROFILE") {
        let desktop = PathBuf::from(profile).join(r"Desktop\Quick Share.lnk");
        let _ = create_shortcut(&desktop, &exe_path, install_dir);
    }

    // Register Uninstall entry in HKCU (no admin/UAC required)
    let uninstall_key = r"HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\QuickShare";
    let exe_str = exe_path.to_string_lossy().to_string();
    let dir_str = install_dir.to_string_lossy().to_string();
    let uninst_cmd = format!("\"{}\" /uninstall", uninstall_exe.display());
    reg_add(uninstall_key, Some("DisplayName"), "Quick Share")?;
    reg_add(uninstall_key, Some("DisplayVersion"), APP_VERSION)?;
    reg_add(uninstall_key, Some("Publisher"), "Quick Share Cross-Platform")?;
    reg_add(uninstall_key, Some("InstallLocation"), &dir_str)?;
    reg_add(uninstall_key, Some("DisplayIcon"), &format!("\"{exe_str}\",0"))?;
    reg_add(uninstall_key, Some("UninstallString"), &uninst_cmd)?;
    let _ = reg_add_dword(uninstall_key, "NoModify", 1);
    let _ = reg_add_dword(uninstall_key, "NoRepair", 1);

    // Register Windows Explorer context menu for files & folders (HKCU, no admin)
    for root in [
        r"HKCU\Software\Classes\*\shell\QuickShare",
        r"HKCU\Software\Classes\Directory\shell\QuickShare",
    ] {
        let _ = reg_add(root, None, "Отправить через Quick Share");
        let _ = reg_add(root, Some("Icon"), &format!("\"{exe_str}\",0"));
        let _ = reg_add(
            &format!(r"{root}\command"),
            None,
            &format!("\"{exe_str}\" \"%1\""),
        );
    }

    // Register autostart (--minimized)
    let _ = reg_add(
        r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
        Some("QuickShare"),
        &format!("\"{exe_str}\" --minimized"),
    );

    // Launch Quick Share after installation
    let _ = Command::new(&exe_path)
        .current_dir(install_dir)
        .spawn();

    if !silent {
        info_box(
            "Установка завершена",
            "Quick Share успешно установлен и запущен!\n\nВы можете отправлять файлы перетаскиванием в окно или через пункт «Отправить через Quick Share» в Проводнике.",
        );
    }

    Ok(())
}

fn run_uninstall(install_dir: &Path) -> Result<(), String> {
    stop_running_app();

    // Remove shortcuts
    if let Ok(appdata) = env::var("APPDATA") {
        let _ = fs::remove_file(
            PathBuf::from(appdata).join(r"Microsoft\Windows\Start Menu\Programs\Quick Share.lnk"),
        );
    }
    if let Ok(profile) = env::var("USERPROFILE") {
        let _ = fs::remove_file(PathBuf::from(profile).join(r"Desktop\Quick Share.lnk"));
    }

    // Remove Registry entries
    reg_delete(r"HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\QuickShare");
    reg_delete_value(
        r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
        "QuickShare",
    );
    reg_delete(r"HKCU\Software\Classes\*\shell\QuickShare");
    reg_delete(r"HKCU\Software\Classes\Directory\shell\QuickShare");

    // Schedule delayed folder removal if running from inside install_dir
    let dir_str = install_dir.to_string_lossy().to_string();
    if install_dir.exists() {
        let _ = Command::new("cmd")
            .args([
                "/C",
                &format!("ping 127.0.0.1 -n 3 > nul & rmdir /S /Q \"{dir_str}\""),
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }

    Ok(())
}

fn extract_payload(dest: &Path) -> Result<(), String> {
    let reader = Cursor::new(PAYLOAD_ZIP);
    let mut archive =
        ZipArchive::new(reader).map_err(|e| format!("Повреждён встроенный архив: {e}"))?;

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| format!("Ошибка чтения элемента архива #{i}: {e}"))?;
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

fn create_shortcut(lnk_path: &Path, target: &Path, work_dir: &Path) -> Result<(), String> {
    let esc = |p: &Path| p.to_string_lossy().replace('\'', "''");
    let script = format!(
        "$s=(New-Object -COM WScript.Shell).CreateShortcut('{}');\
         $s.TargetPath='{}';\
         $s.WorkingDirectory='{}';\
         $s.IconLocation='{},0';\
         $s.Save()",
        esc(lnk_path),
        esc(target),
        esc(work_dir),
        esc(target),
    );
    let status = Command::new("powershell")
        .args(["-NoProfile", "-WindowStyle", "Hidden", "-Command", &script])
        .creation_flags(CREATE_NO_WINDOW)
        .status()
        .map_err(|e| e.to_string())?;
    if status.success() {
        Ok(())
    } else {
        Err("Не удалось создать ярлык".into())
    }
}

fn reg_add(key: &str, value_name: Option<&str>, data: &str) -> Result<(), String> {
    let mut cmd = Command::new("reg");
    cmd.arg("add").arg(key);
    match value_name {
        Some(name) => {
            cmd.args(["/v", name]);
        }
        None => {
            cmd.arg("/ve");
        }
    }
    let status = cmd
        .args(["/t", "REG_SZ", "/d", data, "/f"])
        .creation_flags(CREATE_NO_WINDOW)
        .status()
        .map_err(|e| format!("reg add: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("reg add failed for {key}"))
    }
}

fn reg_add_dword(key: &str, value_name: &str, data: u32) -> Result<(), String> {
    let status = Command::new("reg")
        .args([
            "add",
            key,
            "/v",
            value_name,
            "/t",
            "REG_DWORD",
            "/d",
            &data.to_string(),
            "/f",
        ])
        .creation_flags(CREATE_NO_WINDOW)
        .status()
        .map_err(|e| format!("reg add dword: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("reg add dword failed for {key}"))
    }
}

fn reg_delete(key: &str) {
    let _ = Command::new("reg")
        .args(["delete", key, "/f"])
        .creation_flags(CREATE_NO_WINDOW)
        .status();
}

fn reg_delete_value(key: &str, value_name: &str) {
    let _ = Command::new("reg")
        .args(["delete", key, "/v", value_name, "/f"])
        .creation_flags(CREATE_NO_WINDOW)
        .status();
}

#[cfg(windows)]
fn to_wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

#[cfg(windows)]
fn confirm_box(title: &str, text: &str) -> bool {
    use windows::{
        core::PCWSTR,
        Win32::UI::WindowsAndMessaging::{MessageBoxW, IDYES, MB_ICONQUESTION, MB_YESNO},
    };
    let t = to_wide(title);
    let b = to_wide(text);
    unsafe { MessageBoxW(None, PCWSTR(b.as_ptr()), PCWSTR(t.as_ptr()), MB_YESNO | MB_ICONQUESTION) == IDYES }
}

#[cfg(windows)]
fn info_box(title: &str, text: &str) {
    use windows::{
        core::PCWSTR,
        Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONINFORMATION, MB_OK},
    };
    let t = to_wide(title);
    let b = to_wide(text);
    unsafe {
        let _ = MessageBoxW(
            None,
            PCWSTR(b.as_ptr()),
            PCWSTR(t.as_ptr()),
            MB_OK | MB_ICONINFORMATION,
        );
    }
}

#[cfg(windows)]
fn error_box(title: &str, text: &str) {
    use windows::{
        core::PCWSTR,
        Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, MB_OK},
    };
    let t = to_wide(title);
    let b = to_wide(text);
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
fn confirm_box(_title: &str, _text: &str) -> bool {
    true
}

#[cfg(not(windows))]
fn info_box(_title: &str, _text: &str) {}

#[cfg(not(windows))]
fn error_box(_title: &str, _text: &str) {}
