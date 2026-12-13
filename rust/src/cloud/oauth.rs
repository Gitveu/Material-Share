use std::time::Duration;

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
use url::Url;

use crate::models::AccountInfo;

pub const GOOGLE_AUTH_ENDPOINT: &str = "https://accounts.google.com/o/oauth2/auth";
pub const GOOGLE_TOKEN_ENDPOINT: &str = "https://oauth2.googleapis.com/token";
pub const GOOGLE_USERINFO_ENDPOINT: &str = "https://openidconnect.googleapis.com/v1/userinfo";

/// Exact OAuth scopes verified in `nearby_share.exe`.
pub const NEARBY_OAUTH_SCOPES: &[&str] = &[
    "openid",
    "profile",
    "email",
    "https://www.googleapis.com/auth/nearbysharing-pa",
    "https://www.googleapis.com/auth/nearbysharingsdk",
];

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
}

impl OAuthClientConfig {
    pub fn resolve(saved_id: Option<&str>, saved_secret: Option<&str>) -> Result<Self, OAuthError> {
        let client_id = saved_id
            .filter(|s| !s.trim().is_empty())
            .map(str::to_string)
            .or_else(|| {
                std::env::var("NEARBY_OAUTH_CLIENT_ID")
                    .ok()
                    .filter(|s| !s.trim().is_empty())
            })
            .ok_or(OAuthError::MissingClientConfig)?;

        let client_secret = saved_secret
            .filter(|s| !s.trim().is_empty())
            .map(str::to_string)
            .or_else(|| {
                std::env::var("NEARBY_OAUTH_CLIENT_SECRET")
                    .ok()
                    .filter(|s| !s.trim().is_empty())
            });

        Ok(Self {
            client_id,
            client_secret,
        })
    }
}

#[derive(Debug, Clone)]
pub struct PendingLogin {
    pub auth_url: String,
    pub redirect_uri: String,
    pub state: String,
    pub code_verifier: String,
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

/// Starts a loopback OAuth 2.0 PKCE listener on `127.0.0.1:<ephemeral>` and returns
/// the browser authorization URL along with a future that awaits the callback and exchanges tokens.
pub async fn start_pkce_login(
    cfg: OAuthClientConfig,
) -> Result<(String, tokio::task::JoinHandle<Result<StoredOAuthTokens, OAuthError>>), OAuthError> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let redirect_uri = format!("http://127.0.0.1:{port}/oauth2callback");

    let mut verifier_raw = [0u8; 32];
    let mut state_raw = [0u8; 16];
    OsRng.fill_bytes(&mut verifier_raw);
    OsRng.fill_bytes(&mut state_raw);

    let code_verifier = URL_SAFE_NO_PAD.encode(verifier_raw);
    let code_challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(code_verifier.as_bytes()));
    let state = URL_SAFE_NO_PAD.encode(state_raw);

    let scope_str = NEARBY_OAUTH_SCOPES.join(" ");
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

async fn await_loopback_code(listener: TcpListener, expected_state: &str) -> Result<String, OAuthError> {
    let (mut stream, _) = timeout(Duration::from_secs(300), listener.accept())
        .await
        .map_err(|_| OAuthError::Flow("Sign-in timed out waiting for browser callback".into()))??;

    let mut buf = vec![0u8; 4096];
    let n = stream.read(&mut buf).await?;
    let req = String::from_utf8_lossy(&buf[..n]);
    let first_line = req.lines().next().unwrap_or("");
    let path_and_query = first_line.split_whitespace().nth(1).unwrap_or("/");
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

    let (status_line, body) = if let Some(err) = error {
        (
            "HTTP/1.1 400 Bad Request",
            format!("<html><body><h2>Quick Share Sign-In Cancelled</h2><p>{err}</p></body></html>"),
        )
    } else if state.as_deref() != Some(expected_state) {
        (
            "HTTP/1.1 400 Bad Request",
            "<html><body><h2>Quick Share Sign-In Failed</h2><p>State mismatch.</p></body></html>"
                .to_string(),
        )
    } else {
        (
            "HTTP/1.1 200 OK",
            "<html><body><h2>Quick Share Sign-In Complete</h2><p>You can close this tab and return to the app.</p></body></html>"
                .to_string(),
        )
    };

    let response = format!(
        "{status_line}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    let _ = stream.write_all(response.as_bytes()).await;
    let _ = stream.flush().await;

    if state.as_deref() != Some(expected_state) {
        return Err(OAuthError::Flow("OAuth state mismatch".into()));
    }
    code.ok_or_else(|| OAuthError::Flow("OAuth authorization code missing".into()))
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

async fn fetch_userinfo(client: &reqwest::Client, access_token: &str) -> Result<AccountInfo, OAuthError> {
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
