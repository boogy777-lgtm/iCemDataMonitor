use serde::Deserialize;
use std::{
    io::Read,
    path::{Path, PathBuf},
    time::Duration,
};
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input {
    sidecar: PathBuf,
    update_interval_ms: u64,
    watchdog_ms: u64,
}
#[derive(Clone)]
pub struct Config {
    // Only installed profiles resolve the packaged sibling on each explicit start.
    explicit_path: Option<PathBuf>,
    pub(super) interval: Duration,
    pub(super) watchdog: Duration,
}
impl Config {
    pub fn installed() -> Self {
        Self {
            explicit_path: None,
            interval: Duration::from_millis(200),
            watchdog: Duration::from_millis(1000),
        }
    }

    pub fn is_installed(&self) -> bool {
        self.explicit_path.is_none()
    }

    pub(super) fn path(&self) -> Result<PathBuf, String> {
        if let Some(path) = &self.explicit_path {
            return Ok(path.clone());
        }
        let executable = std::env::current_exe().map_err(|e| format!("OPC DA executable: {e}"))?;
        Self::beside_executable(&executable)
    }

    fn beside_executable(executable: &Path) -> Result<PathBuf, String> {
        let directory = executable
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .ok_or("OPC DA executable has no parent")?;
        Ok(directory.join("icem-opc-da-sidecar.exe"))
    }

    pub fn load(path: &Path) -> Result<Self, String> {
        let mut bytes = Vec::new();
        std::fs::File::open(path)
            .map_err(|e| e.to_string())?
            .take(16385)
            .read_to_end(&mut bytes)
            .map_err(|e| e.to_string())?;
        if bytes.len() > 16384 {
            return Err("OPC DA config exceeds16KiB".into());
        }
        Self::parse(&bytes, path.parent().unwrap_or(Path::new(".")))
    }
    fn parse(bytes: &[u8], base: &Path) -> Result<Self, String> {
        let input: Input =
            crate::config_object::parse(bytes).map_err(|e| format!("OPC DA config: {e}"))?;
        if !(50..=60000).contains(&input.update_interval_ms)
            || !(200..=5000).contains(&input.watchdog_ms)
            || input.sidecar.as_os_str().is_empty()
        {
            return Err(
                "OPC DA requires sidecar path, interval50..60000ms, watchdog200..5000ms".into(),
            );
        }
        Ok(Self {
            explicit_path: Some(base.join(input.sidecar)),
            interval: Duration::from_millis(input.update_interval_ms),
            watchdog: Duration::from_millis(input.watchdog_ms),
        })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn strict_configuration() {
        let valid = br#"{"sidecar":"sidecar.exe","update_interval_ms":200,"watchdog_ms":1000}"#;
        assert!(Config::parse(valid, Path::new(".")).is_ok());
        for invalid in [
            br#"{}"#.as_slice(),
            br#"["sidecar.exe",200,1000]"#,
            br#"{"sidecar":"","update_interval_ms":200,"watchdog_ms":1000}"#,
            br#"{"sidecar":"x","update_interval_ms":200,"watchdog_ms":0}"#,
            br#"{"sidecar":"x","update_interval_ms":200,"watchdog_ms":1000,"extra":1}"#,
        ] {
            assert!(Config::parse(invalid, Path::new(".")).is_err());
        }
    }

    #[test]
    fn installed_profile_is_relative_to_host_executable() -> Result<(), String> {
        let config = Config::installed();
        assert!(config.is_installed());
        assert_eq!(
            Config::beside_executable(Path::new("install/bin/host.exe"))?,
            Path::new("install/bin/icem-opc-da-sidecar.exe")
        );
        assert_eq!(config.interval, Duration::from_millis(200));
        assert_eq!(config.watchdog, Duration::from_millis(1000));
        assert!(Config::beside_executable(Path::new("host.exe")).is_err());
        Ok(())
    }
}
