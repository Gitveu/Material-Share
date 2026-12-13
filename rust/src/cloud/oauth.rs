use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use chrono::Utc;
use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpListener,
    time::timeout,
};
use tracing::info;
use url::Url;

use crate::models::AccountInfo;

pub const GOOGLE_AUTH_ENDPOINT: &str = "https://accounts.google.com/o/oauth2/auth";
pub const GOOGLE_TOKEN_ENDPOINT: &str = "https://oauth2.googleapis.com/token";
pub const GOOGLE_USERINFO_ENDPOINT: &str = "https://openidconnect.googleapis.com/v1/userinfo";

/// Exact OAuth scopes verified in `nearby_share.exe` (`sub_1406C2140`).
/// Accepted only by Google's first-party Quick Share desktop OAuth client.
pub const NEARBY_OAUTH_SCOPES: &[&str] = &[
    "email",
    "profile",
    "https://www.googleapis.com/auth/nearbysharing-pa",
    "https://www.googleapis.com/auth/experimentsandconfigs",
    "https://www.googleapis.com/auth/cloudplatformprojects",
];

/// Standard OpenID Connect scopes accepted by any user-created Google Cloud Console
/// Desktop OAuth 2.0 client (works identically on macOS, Linux, and Windows).
pub const STANDARD_OAUTH_SCOPES: &[&str] = &["openid", "email", "profile"];

#[derive(Debug, Error)]
pub enum OAuthError {
    #[error("OAuth client_id is not configured. Set NEARBY_OAUTH_CLIENT_ID or configure it in Account settings.")]
    MissingClientConfig,
    #[error("HTTP error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("OAuth error: {0}")]
    Flow(String),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StoredOAuthTokens {
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub expires_at_ms: i64,
    pub scope: String,
    pub account: AccountInfo,
}

impl StoredOAuthTokens {
    pub fn is_expired(&self) -> bool {
        Utc::now().timestamp_millis() + 60_000 >= self.expires_at_ms
    }
}

#[derive(Debug, Clone)]
pub struct OAuthClientConfig {
    pub client_id: String,
    pub client_secret: Option<String>,
    /// When `true`, requests first-party Quick Share scopes (`nearbysharing-pa`, etc.).
    /// When `false` (user-created Google Cloud Console Desktop client), requests standard
    /// `openid email profile` scopes so Google Sign-In succeeds without `400 invalid_scope`.
    pub use_quickshare_scopes: bool,
}

impl OAuthClientConfig {
    /// Returns the OAuth scopes to request for this client configuration.
    pub fn scopes(&self) -> Vec<String> {
        if let Ok(custom) = std::env::var("NEARBY_OAUTH_SCOPES") {
            let list: Vec<String> = custom
                .split_whitespace()
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .collect();
            if !list.is_empty() {
                return list;
            }
        }
        let defaults = if self.use_quickshare_scopes {
            NEARBY_OAUTH_SCOPES
        } else {
            STANDARD_OAUTH_SCOPES
        };
        defaults.iter().map(|s| (*s).to_string()).collect()
    }

    /// Resolves OAuth desktop client config in priority order (works on Windows, macOS,
    /// and Linux without requiring an installed `.exe`):
    /// 1. Explicitly saved settings (`oauth_client_id` / `oauth_client_secret`)
    /// 2. Runtime environment variables (`NEARBY_OAUTH_CLIENT_ID` / `NEARBY_OAUTH_CLIENT_SECRET`)
    /// 3. Local untracked `oauth_client.json` or `.env` (in app `data_dir`, `cwd`, or executable dir)
    /// 4. Compile-time embedded client injected by `rust/build.rs` (zero `.exe` required at runtime)
    /// 5. Fallback: locally installed official Google Quick Share binary (if present)
    pub fn resolve(
        saved_id: Option<&str>,
        saved_secret: Option<&str>,
        data_dir: Option<&Path>,
    ) -> Result<Self, OAuthError> {
        let explicit_qs = parse_bool_env("NEARBY_OAUTH_USE_QUICKSHARE_SCOPES");

        let env_id = std::env::var("NEARBY_OAUTH_CLIENT_ID")
            .ok()
            .filter(|s| !s.trim().is_empty());
        let env_secret = std::env::var("NEARBY_OAUTH_CLIENT_SECRET")
            .ok()
            .filter(|s| !s.trim().is_empty());

        if let Some(client_id) = saved_id
            .filter(|s| !s.trim().is_empty())
            .map(|s| s.trim().to_string())
            .or(env_id)
        {
            let client_secret = saved_secret
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.trim().to_string())
                .or(env_secret);
            return Ok(Self {
                client_id,
                client_secret,
                use_quickshare_scopes: explicit_qs.unwrap_or(false),
            });
        }

        if let Some(cfg) = discover_from_local_config_files(data_dir, explicit_qs) {
            return Ok(cfg);
        }

        if let Some(cfg) = resolve_build_embedded_config(explicit_qs) {
            info!("OAuth desktop client resolved from compile-time embedded config");
            return Ok(cfg);
        }

        if let Some(cfg) = discover_from_installed_quick_share(explicit_qs) {
            info!("OAuth desktop client resolved from local Quick Share installation");
            return Ok(cfg);
        }

        Err(OAuthError::MissingClientConfig)
    }
}

fn parse_bool_env(var: &str) -> Option<bool> {
    std::env::var(var)
        .ok()
        .map(|v| matches!(v.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes"))
}

fn resolve_build_embedded_config(explicit_qs: Option<bool>) -> Option<OAuthClientConfig> {
    let client_id = option_env!("NEARBY_BUILD_OAUTH_CLIENT_ID")
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_string();
    let client_secret = option_env!("NEARBY_BUILD_OAUTH_CLIENT_SECRET")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let build_qs = option_env!("NEARBY_BUILD_OAUTH_QUICKSHARE_SCOPES")
        .map(|v| matches!(v.trim(), "1" | "true"))
        .unwrap_or(false);
    Some(OAuthClientConfig {
        client_id,
        client_secret,
        use_quickshare_scopes: explicit_qs.unwrap_or(build_qs),
    })
}

fn discover_from_local_config_files(
    data_dir: Option<&Path>,
    explicit_qs: Option<bool>,
) -> Option<OAuthClientConfig> {
    let mut candidates = Vec::new();
    if let Some(dir) = data_dir {
        candidates.push(dir.join("oauth_client.json"));
        candidates.push(dir.join(".env"));
    }
    if let Ok(cwd) = std::env::current_dir() {
        candidates.push(cwd.join("oauth_client.json"));
        candidates.push(cwd.join(".env"));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join("oauth_client.json"));
            candidates.push(dir.join(".env"));
        }
    }

    for path in candidates {
        let Ok(content) = std::fs::read_to_string(&path) else {
            continue;
        };
        if path.extension().and_then(|s| s.to_str()) == Some("json") {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(&content) {
                let obj = v.get("installed").or_else(|| v.get("web")).unwrap_or(&v);
                if let Some(id) = obj.get("client_id").and_then(|s| s.as_str()) {
                    if !id.trim().is_empty() {
                        let secret = obj
                            .get("client_secret")
                            .and_then(|s| s.as_str())
                            .filter(|s| !s.trim().is_empty())
                            .map(|s| s.trim().to_string());
                        let json_qs = obj
                            .get("use_quickshare_scopes")
                            .or_else(|| v.get("use_quickshare_scopes"))
                            .and_then(|b| b.as_bool())
                            .unwrap_or(false);
                        return Some(OAuthClientConfig {
                            client_id: id.trim().to_string(),
                            client_secret: secret,
                            use_quickshare_scopes: explicit_qs.unwrap_or(json_qs),
                        });
                    }
                }
            }
        } else {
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
                        "NEARBY_OAUTH_CLIENT_SECRET" if !v.is_empty() => {
                            secret = Some(v.to_string())
                        }
                        "NEARBY_OAUTH_USE_QUICKSHARE_SCOPES" => {
                            file_qs = Some(matches!(
                                v.to_ascii_lowercase().as_str(),
                                "1" | "true" | "yes"
                            ));
                        }
                        _ => {}
                    }
                }
            }
            if let Some(client_id) = id {
                return Some(OAuthClientConfig {
                    client_id,
                    client_secret: secret,
                    use_quickshare_scopes: explicit_qs.or(file_qs).unwrap_or(false),
                });
            }
        }
    }
    None
}

/// Inspects a locally installed official Google Quick Share executable (if present on this
/// machine) as an optional fallback when no build-time or user config is available.
fn discover_from_installed_quick_share(explicit_qs: Option<bool>) -> Option<OAuthClientConfig> {
    let mut paths: Vec<PathBuf> = Vec::new();
    #[cfg(target_os = "windows")]
    {
        for var in ["ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA"] {
            if let Ok(base) = std::env::var(var) {
                paths.push(
                    PathBuf::from(&base)
                        .join("Google")
                        .join("NearbyShare")
                        .join("nearby_share.exe"),
                );
            }
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        paths.push(cwd.join("nearby_share.exe"));
    }

    for path in paths {
        let Ok(meta) = std::fs::metadata(&path) else {
            continue;
        };
        // Official Google Quick Share PE is >10 MB (skip small Flutter runner wrappers)
        if meta.len() < 10_000_000 {
            continue;
        }
        let Ok(bytes) = std::fs::read(&path) else {
            continue;
        };
        if let Some(mut cfg) = extract_desktop_oauth_from_binary(&bytes) {
            cfg.use_quickshare_scopes = explicit_qs.unwrap_or(true);
            return Some(cfg);
        }
    }
    None
}

fn extract_desktop_oauth_from_binary(data: &[u8]) -> Option<OAuthClientConfig> {
    let suffix = b".apps.googleusercontent.com\0";
    let mut search_from = 0;
    while let Some(rel) = find_subslice(&data[search_from..], suffix) {
        let end = search_from + rel + suffix.len() - 1; // exclude NUL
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
                // Search a small window around the client_id for the paired desktop client secret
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
                return Some(OAuthClientConfig {
                    client_id: client_id.to_string(),
                    client_secret: secret,
                    use_quickshare_scopes: true,
                });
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

#[derive(Debug, Deserialize)]
struct TokenResponse {
    access_token: String,
    refresh_token: Option<String>,
    expires_in: Option<i64>,
    scope: Option<String>,
}

#[derive(Debug, Deserialize)]
struct UserInfoResponse {
    sub: String,
    name: Option<String>,
    given_name: Option<String>,
    family_name: Option<String>,
    email: Option<String>,
    picture: Option<String>,
}

/// Starts a loopback OAuth 2.0 PKCE listener on `127.0.0.1:<ephemeral>` (matching
/// `third_party/nearby/internal/auth/oauth_http_server.cc`: `http://127.0.0.1:<port>`)
/// and returns the browser authorization URL along with a future that awaits the callback.
pub async fn start_pkce_login(
    cfg: OAuthClientConfig,
) -> Result<(String, tokio::task::JoinHandle<Result<StoredOAuthTokens, OAuthError>>), OAuthError> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let redirect_uri = format!("http://127.0.0.1:{port}");

    let mut verifier_raw = [0u8; 32];
    let mut state_raw = [0u8; 16];
    OsRng.fill_bytes(&mut verifier_raw);
    OsRng.fill_bytes(&mut state_raw);

    let code_verifier = URL_SAFE_NO_PAD.encode(verifier_raw);
    let code_challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(code_verifier.as_bytes()));
    let state = URL_SAFE_NO_PAD.encode(state_raw);

    let scope_str = cfg.scopes().join(" ");
    let mut auth_url = Url::parse(GOOGLE_AUTH_ENDPOINT)
        .map_err(|e| OAuthError::Flow(format!("invalid auth endpoint: {e}")))?;
    auth_url
        .query_pairs_mut()
        .append_pair("client_id", &cfg.client_id)
        .append_pair("redirect_uri", &redirect_uri)
        .append_pair("response_type", "code")
        .append_pair("scope", &scope_str)
        .append_pair("access_type", "offline")
        .append_pair("prompt", "consent")
        .append_pair("code_challenge", &code_challenge)
        .append_pair("code_challenge_method", "S256")
        .append_pair("state", &state);

    let url_string = auth_url.to_string();

    let handle = tokio::spawn(async move {
        let code = await_loopback_code(listener, &state).await?;
        exchange_code_for_tokens(&cfg, &code, &redirect_uri, &code_verifier).await
    });

    Ok((url_string, handle))
}

async fn await_loopback_code(
    listener: TcpListener,
    expected_state: &str,
) -> Result<String, OAuthError> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(300);
    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Err(OAuthError::Flow(
                "Sign-in timed out waiting for browser callback".into(),
            ));
        }
        let (mut stream, _) = timeout(remaining, listener.accept())
            .await
            .map_err(|_| OAuthError::Flow("Sign-in timed out waiting for browser callback".into()))??;

        let mut buf = vec![0u8; 8192];
        let n = stream.read(&mut buf).await?;
        if n == 0 {
            continue;
        }
        let req = String::from_utf8_lossy(&buf[..n]);
        let first_line = req.lines().next().unwrap_or("");
        let path_and_query = first_line.split_whitespace().nth(1).unwrap_or("/");

        // Ignore browser auxiliary requests like /favicon.ico while waiting for callback
        if path_and_query.starts_with("/favicon") {
            let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(resp.as_bytes()).await;
            let _ = stream.flush().await;
            continue;
        }

        let parsed = Url::parse(&format!("http://127.0.0.1{path_and_query}"))
            .map_err(|e| OAuthError::Flow(format!("malformed callback URL: {e}")))?;

        let mut code = None;
        let mut state = None;
        let mut error = None;
        for (k, v) in parsed.query_pairs() {
            match k.as_ref() {
                "code" => code = Some(v.into_owned()),
                "state" => state = Some(v.into_owned()),
                "error" => error = Some(v.into_owned()),
                _ => {}
            }
        }

        if code.is_none() && error.is_none() {
            let resp = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(resp.as_bytes()).await;
            continue;
        }

        let (status_line, body) = if let Some(ref err) = error {
            (
                "HTTP/1.1 400 Bad Request",
                format!(
                    "<html><body style='font-family:system-ui;padding:32px'><h2>Вход в Quick Share отменён</h2><p>{err}</p></body></html>"
                ),
            )
        } else if state.as_deref() != Some(expected_state) {
            (
                "HTTP/1.1 400 Bad Request",
                "<html><body style='font-family:system-ui;padding:32px'><h2>Ошибка входа</h2><p>Несовпадение параметра state.</p></body></html>"
                    .to_string(),
            )
        } else {
            (
                "HTTP/1.1 200 OK",
                "<html><body style='font-family:system-ui;padding:32px'><h2>Вход в Quick Share выполнен</h2><p>Можете закрыть эту вкладку и вернуться в приложение.</p></body></html>"
                    .to_string(),
            )
        };

        let response = format!(
            "{status_line}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        let _ = stream.write_all(response.as_bytes()).await;
        let _ = stream.flush().await;

        if let Some(err) = error {
            return Err(OAuthError::Flow(format!("Google OAuth error: {err}")));
        }
        if state.as_deref() != Some(expected_state) {
            return Err(OAuthError::Flow("OAuth state mismatch".into()));
        }
        return code.ok_or_else(|| OAuthError::Flow("OAuth authorization code missing".into()));
    }
}

async fn exchange_code_for_tokens(
    cfg: &OAuthClientConfig,
    code: &str,
    redirect_uri: &str,
    code_verifier: &str,
) -> Result<StoredOAuthTokens, OAuthError> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .build()?;

    let mut form = vec![
        ("grant_type", "authorization_code"),
        ("code", code),
        ("client_id", &cfg.client_id),
        ("redirect_uri", redirect_uri),
        ("code_verifier", code_verifier),
    ];
    let secret_owned;
    if let Some(ref secret) = cfg.client_secret {
        secret_owned = secret.clone();
        form.push(("client_secret", &secret_owned));
    }

    let resp = client.post(GOOGLE_TOKEN_ENDPOINT).form(&form).send().await?;
    if !resp.status().is_success() {
        let status = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(OAuthError::Flow(format!(
            "Token exchange failed ({status}): {text}"
        )));
    }
    let token: TokenResponse = resp.json().await?;
    let user = fetch_userinfo(&client, &token.access_token).await?;

    let expires_in_ms = token.expires_in.unwrap_or(3600) * 1000;
    Ok(StoredOAuthTokens {
        access_token: token.access_token,
        refresh_token: token.refresh_token,
        expires_at_ms: Utc::now().timestamp_millis() + expires_in_ms,
        scope: token.scope.unwrap_or_default(),
        account: user,
    })
}

pub async fn refresh_access_token(
    cfg: &OAuthClientConfig,
    existing: &StoredOAuthTokens,
) -> Result<StoredOAuthTokens, OAuthError> {
    let refresh_token = existing
        .refresh_token
        .as_deref()
        .ok_or_else(|| OAuthError::Flow("No refresh token available".into()))?;

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .build()?;

    let mut form = vec![
        ("grant_type", "refresh_token"),
        ("refresh_token", refresh_token),
        ("client_id", &cfg.client_id),
    ];
    let secret_owned;
    if let Some(ref secret) = cfg.client_secret {
        secret_owned = secret.clone();
        form.push(("client_secret", &secret_owned));
    }

    let resp = client.post(GOOGLE_TOKEN_ENDPOINT).form(&form).send().await?;
    if !resp.status().is_success() {
        return Err(OAuthError::Flow(format!(
            "Token refresh failed ({})",
            resp.status()
        )));
    }
    let token: TokenResponse = resp.json().await?;
    let mut updated = existing.clone();
    updated.access_token = token.access_token;
    if let Some(rt) = token.refresh_token {
        updated.refresh_token = Some(rt);
    }
    updated.expires_at_ms = Utc::now().timestamp_millis() + token.expires_in.unwrap_or(3600) * 1000;
    Ok(updated)
}

async fn fetch_userinfo(
    client: &reqwest::Client,
    access_token: &str,
) -> Result<AccountInfo, OAuthError> {
    let resp = client
        .get(GOOGLE_USERINFO_ENDPOINT)
        .bearer_auth(access_token)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OAuthError::Flow(format!(
            "Failed to load Google profile ({})",
            resp.status()
        )));
    }
    let info: UserInfoResponse = resp.json().await?;
    let email = info.email.unwrap_or_default();
    let display_name = info
        .name
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| email.clone());

    Ok(AccountInfo {
        id: info.sub,
        display_name,
        given_name: info.given_name,
        family_name: info.family_name,
        email,
        picture_url: info.picture,
        current_dusi: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn custom_oauth_client_uses_standard_openid_scopes() {
        let cfg = OAuthClientConfig {
            client_id: "123456-custom.apps.googleusercontent.com".into(),
            client_secret: Some("example-secret".into()),
            use_quickshare_scopes: false,
        };
        assert_eq!(cfg.scopes(), vec!["openid", "email", "profile"]);
    }

    #[test]
    fn quickshare_oauth_client_uses_nearby_scopes() {
        let cfg = OAuthClientConfig {
            client_id: "123456-qs.apps.googleusercontent.com".into(),
            client_secret: Some("example-secret".into()),
            use_quickshare_scopes: true,
        };
        let scopes = cfg.scopes();
        assert!(scopes.iter().any(|s| s.ends_with("/nearbysharing-pa")));
    }

    #[test]
    fn resolves_from_cross_platform_data_dir_json_without_exe() {
        let tmp = tempfile::tempdir().unwrap();
        let json_path = tmp.path().join("oauth_client.json");
        std::fs::write(
            &json_path,
            r#"{"installed":{"client_id":"99999-test.apps.googleusercontent.com","client_secret":"example-desktop-secret"}}"#,
        )
        .unwrap();

        let cfg = discover_from_local_config_files(Some(tmp.path()), None).unwrap();
        assert_eq!(cfg.client_id, "99999-test.apps.googleusercontent.com");
        assert_eq!(cfg.client_secret.as_deref(), Some("example-desktop-secret"));
        assert!(!cfg.use_quickshare_scopes);
    }
}
