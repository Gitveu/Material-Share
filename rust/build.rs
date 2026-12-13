use std::{
    env, fs,
    path::{Path, PathBuf},
};

fn main() {
    println!("cargo:rerun-if-env-changed=NEARBY_OAUTH_CLIENT_ID");
    println!("cargo:rerun-if-env-changed=NEARBY_OAUTH_CLIENT_SECRET");
    println!("cargo:rerun-if-env-changed=NEARBY_OAUTH_USE_QUICKSHARE_SCOPES");

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap_or_default());
    let repo_root = manifest_dir
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| manifest_dir.clone());

    for rel in [".env", "oauth_client.json"] {
        let root_file = repo_root.join(rel);
        if root_file.exists() {
            println!("cargo:rerun-if-changed={}", root_file.display());
        }
        let crate_file = manifest_dir.join(rel);
        if crate_file.exists() {
            println!("cargo:rerun-if-changed={}", crate_file.display());
        }
    }

    if let Some((id, secret, quickshare_scopes)) = resolve_build_oauth(&manifest_dir, &repo_root) {
        println!("cargo:rustc-env=NEARBY_BUILD_OAUTH_CLIENT_ID={id}");
        if let Some(sec) = secret {
            println!("cargo:rustc-env=NEARBY_BUILD_OAUTH_CLIENT_SECRET={sec}");
        }
        println!(
            "cargo:rustc-env=NEARBY_BUILD_OAUTH_QUICKSHARE_SCOPES={}",
            if quickshare_scopes { "1" } else { "0" }
        );
    }
}

fn resolve_build_oauth(
    manifest_dir: &Path,
    repo_root: &Path,
) -> Option<(String, Option<String>, bool)> {
    let explicit_qs = env::var("NEARBY_OAUTH_USE_QUICKSHARE_SCOPES")
        .ok()
        .map(|v| matches!(v.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes"));

    // 1. Build-time environment variables (ideal for CI/CD on macOS, Linux, Windows)
    if let Ok(id) = env::var("NEARBY_OAUTH_CLIENT_ID") {
        let id = id.trim().to_string();
        if !id.is_empty() {
            let secret = env::var("NEARBY_OAUTH_CLIENT_SECRET")
                .ok()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            return Some((id, secret, explicit_qs.unwrap_or(false)));
        }
    }

    // 2. Local untracked `.env` or `oauth_client.json` in repo root or `rust/`
    for dir in [repo_root, manifest_dir] {
        if let Some(found) = read_oauth_json(&dir.join("oauth_client.json"), explicit_qs) {
            return Some(found);
        }
        if let Some(found) = read_dotenv(&dir.join(".env"), explicit_qs) {
            return Some(found);
        }
    }

    // 3. Local official Quick Share binary on the build machine (if present) so the
    //    compiled library works standalone on machines without any `.exe` installed.
    #[allow(unused_mut)]
    let mut bin_candidates = vec![repo_root.join("nearby_share.exe")];
    #[cfg(target_os = "windows")]
    {
        for var in ["ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA"] {
            if let Ok(base) = env::var(var) {
                bin_candidates.push(
                    PathBuf::from(base)
                        .join("Google")
                        .join("NearbyShare")
                        .join("nearby_share.exe"),
                );
            }
        }
    }

    for path in bin_candidates {
        let Ok(meta) = fs::metadata(&path) else {
            continue;
        };
        if meta.len() < 10_000_000 {
            continue;
        }
        let Ok(bytes) = fs::read(&path) else {
            continue;
        };
        if let Some((id, secret)) = extract_desktop_oauth_from_binary(&bytes) {
            return Some((id, secret, explicit_qs.unwrap_or(true)));
        }
    }

    None
}

fn read_oauth_json(
    path: &Path,
    explicit_qs: Option<bool>,
) -> Option<(String, Option<String>, bool)> {
    let content = fs::read_to_string(path).ok()?;
    let id = extract_json_string(&content, "client_id")?;
    let secret = extract_json_string(&content, "client_secret");
    let json_qs = content.contains("\"use_quickshare_scopes\":true")
        || content.contains("\"use_quickshare_scopes\": true");
    Some((id, secret, explicit_qs.unwrap_or(json_qs)))
}

fn extract_json_string(content: &str, key: &str) -> Option<String> {
    let needle = format!("\"{key}\"");
    let idx = content.find(&needle)?;
    let rest = &content[idx + needle.len()..];
    let colon = rest.find(':')?;
    let after_colon = rest[colon + 1..].trim_start();
    let quoted = after_colon.strip_prefix('"')?;
    let end = quoted.find('"')?;
    let val = quoted[..end].trim();
    if val.is_empty() {
        None
    } else {
        Some(val.to_string())
    }
}

fn read_dotenv(path: &Path, explicit_qs: Option<bool>) -> Option<(String, Option<String>, bool)> {
    let content = fs::read_to_string(path).ok()?;
    let mut id = None;
    let mut secret = None;
    let mut file_qs = None;
    for line in content.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            let v = v.trim().trim_matches('"').trim_matches('\'');
            match k.trim() {
                "NEARBY_OAUTH_CLIENT_ID" if !v.is_empty() => id = Some(v.to_string()),
                "NEARBY_OAUTH_CLIENT_SECRET" if !v.is_empty() => secret = Some(v.to_string()),
                "NEARBY_OAUTH_USE_QUICKSHARE_SCOPES" => {
                    file_qs = Some(matches!(v.to_ascii_lowercase().as_str(), "1" | "true" | "yes"));
                }
                _ => {}
            }
        }
    }
    Some((id?, secret, explicit_qs.or(file_qs).unwrap_or(false)))
}

fn extract_desktop_oauth_from_binary(data: &[u8]) -> Option<(String, Option<String>)> {
    let suffix = b".apps.googleusercontent.com\0";
    let mut search_from = 0;
    while let Some(rel) = find_subslice(&data[search_from..], suffix) {
        let end = search_from + rel + suffix.len() - 1;
        let mut start = search_from + rel;
        while start > 0 {
            let b = data[start - 1];
            if b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.' {
                start -= 1;
            } else {
                break;
            }
        }
        if let Ok(client_id) = std::str::from_utf8(&data[start..end]) {
            if client_id.len() >= 30 && client_id.contains('-') {
                let win_start = start.saturating_sub(256);
                let win_end = (end + 256).min(data.len());
                let window = &data[win_start..win_end];
                let secret = find_subslice(window, b"GOCSPX-").and_then(|pos| {
                    let s_start = win_start + pos;
                    let mut s_end = s_start;
                    while s_end < data.len() {
                        let b = data[s_end];
                        if b.is_ascii_alphanumeric() || b == b'-' || b == b'_' {
                            s_end += 1;
                        } else {
                            break;
                        }
                    }
                    std::str::from_utf8(&data[s_start..s_end])
                        .ok()
                        .filter(|s| s.len() >= 20)
                        .map(str::to_string)
                });
                return Some((client_id.to_string(), secret));
            }
        }
        search_from = end + 1;
    }
    None
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || needle.len() > haystack.len() {
        return None;
    }
    haystack.windows(needle.len()).position(|w| w == needle)
}
