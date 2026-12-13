use std::{
    fs,
    path::{Path, PathBuf},
};

use directories::{ProjectDirs, UserDirs};
use serde::{de::DeserializeOwned, Deserialize, Serialize};

use crate::{
    cloud::oauth::StoredOAuthTokens,
    crypto::certificates::{PrivateCertificate, PublicCertificate},
    models::{AppSettings, BackupSettings, TransferHistoryItem, Visibility},
};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct CertificateStoreData {
    pub device_id: String,
    pub private_certs: Vec<PrivateCertificate>,
    pub public_certs: Vec<PublicCertificate>,
}

pub struct AppStorage {
    data_dir: PathBuf,
}

impl AppStorage {
    pub fn open(custom_dir: Option<PathBuf>) -> Self {
        let data_dir = custom_dir.unwrap_or_else(|| {
            ProjectDirs::from("dev", "nearby", "QuickShare")
                .map(|p| p.data_local_dir().to_path_buf())
                .unwrap_or_else(|| PathBuf::from(".nearby_data"))
        });
        let _ = fs::create_dir_all(&data_dir);
        Self { data_dir }
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn default_downloads_dir() -> String {
        UserDirs::new()
            .and_then(|u| u.download_dir().map(|p| p.to_path_buf()))
            .unwrap_or_else(|| std::env::temp_dir().join("QuickShareDownloads"))
            .to_string_lossy()
            .to_string()
    }

    pub fn default_device_name() -> String {
        hostname::get()
            .ok()
            .and_then(|h| h.into_string().ok())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "Nearby Desktop".to_string())
    }

    pub fn load_settings(&self) -> AppSettings {
        self.read_json("settings.json").unwrap_or_else(|| AppSettings {
            device_name: Self::default_device_name(),
            visibility: Visibility::Everyone,
            fallback_visibility: Visibility::YourDevices,
            high_visibility_expiration_ms: None,
            custom_save_path: Self::default_downloads_dir(),
            analytics_enabled: false,
            auto_accept_self_share: true,
            fast_initiation_notification: true,
            launch_on_startup: false,
            minimize_to_tray: true,
            onboarding_completed: false,
            allowed_contact_ids: vec![],
            oauth_client_id: None,
            oauth_client_secret: None,
            theme_mode: "system".into(),
            use_dynamic_color: false,
            seed_color_argb: 0xFF1A73E8,
            locale_mode: "system".into(),
        })
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), String> {
        self.write_json("settings.json", settings)
    }

    pub fn load_backup_settings(&self) -> BackupSettings {
        self.read_json("backup_settings.json").unwrap_or_else(|| BackupSettings {
            enabled: false,
            auto_accept: true,
            save_path: PathBuf::from(Self::default_downloads_dir())
                .join("QuickShareBackup")
                .to_string_lossy()
                .to_string(),
            wifi_only: true,
            bindings: vec![],
        })
    }

    pub fn save_backup_settings(&self, settings: &BackupSettings) -> Result<(), String> {
        self.write_json("backup_settings.json", settings)
    }

    pub fn load_oauth_tokens(&self) -> Option<StoredOAuthTokens> {
        self.read_json("oauth_tokens.json")
    }

    pub fn save_oauth_tokens(&self, tokens: Option<&StoredOAuthTokens>) -> Result<(), String> {
        let path = self.data_dir.join("oauth_tokens.json");
        match tokens {
            Some(t) => self.write_json("oauth_tokens.json", t),
            None => {
                if path.exists() {
                    let _ = fs::remove_file(path);
                }
                Ok(())
            }
        }
    }

    pub fn load_certificates(&self) -> CertificateStoreData {
        self.read_json("certificates.json").unwrap_or_else(|| CertificateStoreData {
            device_id: uuid::Uuid::new_v4().to_string(),
            private_certs: vec![],
            public_certs: vec![],
        })
    }

    pub fn save_certificates(&self, certs: &CertificateStoreData) -> Result<(), String> {
        self.write_json("certificates.json", certs)
    }

    pub fn load_history(&self) -> Vec<TransferHistoryItem> {
        self.read_json("history.json").unwrap_or_default()
    }

    pub fn save_history(&self, items: &[TransferHistoryItem]) -> Result<(), String> {
        self.write_json("history.json", &items)
    }

    fn read_json<T: DeserializeOwned>(&self, file_name: &str) -> Option<T> {
        let path = self.data_dir.join(file_name);
        let raw = fs::read_to_string(path).ok()?;
        serde_json::from_str(&raw).ok()
    }

    fn write_json<T: Serialize>(&self, file_name: &str, value: &T) -> Result<(), String> {
        let path = self.data_dir.join(file_name);
        let tmp = self.data_dir.join(format!("{file_name}.tmp"));
        let json = serde_json::to_string_pretty(value).map_err(|e| e.to_string())?;
        fs::write(&tmp, json).map_err(|e| e.to_string())?;
        fs::rename(&tmp, &path).map_err(|e| e.to_string())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::{Attachment, DeviceType, TransferStatus};

    #[test]
    fn settings_roundtrip_and_legacy_locale_default() {
        let tmp = tempfile::tempdir().unwrap();
        let storage = AppStorage::open(Some(tmp.path().to_path_buf()));

        let mut settings = storage.load_settings();
        assert_eq!(settings.locale_mode, "system");
        settings.device_name = "Studio PC".into();
        settings.locale_mode = "en".into();
        settings.theme_mode = "dark".into();
        storage.save_settings(&settings).unwrap();

        let reloaded = storage.load_settings();
        assert_eq!(reloaded.device_name, "Studio PC");
        assert_eq!(reloaded.locale_mode, "en");
        assert_eq!(reloaded.theme_mode, "dark");

        // Legacy settings.json without locale_mode must deserialize with "system"
        let legacy_json = serde_json::json!({
            "device_name": "Legacy Box",
            "visibility": "everyone",
            "fallback_visibility": "your_devices",
            "high_visibility_expiration_ms": null,
            "custom_save_path": "/tmp",
            "analytics_enabled": false,
            "auto_accept_self_share": true,
            "fast_initiation_notification": true,
            "launch_on_startup": false,
            "minimize_to_tray": true,
            "onboarding_completed": true,
            "allowed_contact_ids": [],
            "oauth_client_id": null,
            "oauth_client_secret": null,
            "theme_mode": "light",
            "use_dynamic_color": false,
            "seed_color_argb": 4279923688u32
        });
        fs::write(
            tmp.path().join("settings.json"),
            serde_json::to_string_pretty(&legacy_json).unwrap(),
        )
        .unwrap();
        let legacy = storage.load_settings();
        assert_eq!(legacy.device_name, "Legacy Box");
        assert_eq!(legacy.locale_mode, "system");
    }

    #[test]
    fn backup_certificates_and_history_persist() {
        let tmp = tempfile::tempdir().unwrap();
        let storage = AppStorage::open(Some(tmp.path().to_path_buf()));

        let mut backup = storage.load_backup_settings();
        backup.enabled = true;
        backup.wifi_only = false;
        storage.save_backup_settings(&backup).unwrap();
        let backup_reloaded = storage.load_backup_settings();
        assert!(backup_reloaded.enabled);
        assert!(!backup_reloaded.wifi_only);

        let certs = storage.load_certificates();
        assert!(!certs.device_id.is_empty());
        storage.save_certificates(&certs).unwrap();
        assert_eq!(storage.load_certificates().device_id, certs.device_id);

        let item = TransferHistoryItem {
            id: "tx-1".into(),
            timestamp_ms: 1_700_000_000_000,
            is_incoming: true,
            peer_name: "Pixel".into(),
            peer_device_type: DeviceType::Phone,
            status: TransferStatus::Complete,
            total_bytes: 1024,
            destination_directory: Some("/tmp".into()),
            attachments: vec![Attachment::File {
                id: 1,
                file_name: "a.bin".into(),
                size: 1024,
                mime_type: "application/octet-stream".into(),
                file_type: crate::models::FileType::Unknown,
                file_path: None,
                parent_folder: None,
            }],
        };
        storage.save_history(&[item]).unwrap();
        let history = storage.load_history();
        assert_eq!(history.len(), 1);
        assert_eq!(history[0].peer_name, "Pixel");
    }
}
