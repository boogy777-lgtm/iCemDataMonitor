//! Host startup preferences for the packaged station and explicit profiles. The strict legacy INI is never extended.
use icem_web::protocol_control::{Command, MAX_ERROR_BYTES, Protocol, Reply};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

#[derive(Deserialize, Serialize, Clone, Copy, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Flags {
    mqtt: bool,
    opcua: bool,
    opcda: bool,
}

impl Flags {
    fn flag(&mut self, protocol: Protocol) -> &mut bool {
        match protocol {
            Protocol::Mqtt => &mut self.mqtt,
            Protocol::OpcUa => &mut self.opcua,
            Protocol::OpcDa => &mut self.opcda,
        }
    }
}

pub struct Plan {
    path: PathBuf,
    saved: Flags,
    exists: bool,
}

fn read(file: &File) -> Result<Flags, String> {
    let mut bytes = Vec::new();
    file.take(4097)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() > 4096 {
        return Err("protocol plan exceeds 4096 bytes".into());
    }
    crate::config_object::parse(&bytes).map_err(|e| format!("invalid protocol plan: {e}"))
}

fn open(path: &Path) -> Result<File, String> {
    if !path
        .symlink_metadata()
        .map_err(|e| e.to_string())?
        .is_file()
    {
        return Err("protocol plan must be a regular file".into());
    }
    File::open(path).map_err(|e| e.to_string())
}

impl Plan {
    /// Keep a distinct plan per INI and never replace an operator's plan on first use.
    /// No writes on boot, including when the station directory is read-only.
    pub fn station(ini: &Path, da: bool) -> Result<Self, String> {
        let path = std::path::absolute(ini)
            .map_err(|e| e.to_string())?
            .with_extension("protocols.json");
        match path.symlink_metadata() {
            Ok(_) => Self::load(path),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Self {
                path,
                saved: Flags {
                    mqtt: false,
                    opcua: true,
                    opcda: da,
                },
                exists: false,
            }),
            Err(e) => Err(e.to_string()),
        }
    }
    pub fn load(path: PathBuf) -> Result<Self, String> {
        let path = std::path::absolute(path).map_err(|e| e.to_string())?;
        let name = path
            .file_name()
            .ok_or("missing protocol plan filename")?
            .to_string_lossy();
        if name.contains(':') || name.ends_with(['.', ' ']) {
            return Err("invalid protocol plan filename".into());
        }
        let saved = read(&open(&path)?)?;
        Ok(Self {
            path,
            saved,
            exists: true,
        })
    }
    pub fn allows(&self, protocol: Protocol) -> bool {
        let mut flags = self.saved;
        *flags.flag(protocol)
    }
    fn save(&mut self, protocol: Protocol, enabled: bool) -> Result<(), String> {
        // Serialize cooperating writers across atomic replacement. Locking a
        // replaced inode alone would allow two writers to use different versions.
        let mut lock_name = self.path.as_os_str().to_os_string();
        lock_name.push(".lock");
        let lock = File::options()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(lock_name)
            .map_err(|e| e.to_string())?;
        lock.try_lock().map_err(|e| e.to_string())?;
        let current = if self.exists {
            read(&open(&self.path)?)?
        } else {
            self.saved
        };
        if current != self.saved {
            return Err("protocol plan changed externally, restart Host before saving".into());
        }
        let mut updated = current;
        *updated.flag(protocol) = enabled;
        if updated == current {
            return Ok(());
        }
        let dir = self
            .path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        let mut staged = tempfile::Builder::new()
            .make_in(dir, |path| {
                let mut options = File::options();
                options.write(true).create_new(true);
                #[cfg(windows)]
                {
                    use std::os::windows::fs::OpenOptionsExt;
                    // GENERIC_READ | GENERIC_WRITE | DELETE. Rename this exact file.
                    if self.exists {
                        options.access_mode(0xC001_0000).share_mode(1);
                    }
                }
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    options.mode(0o600);
                }
                options.open(path)
            })
            .map_err(|e| e.to_string())?;
        serde_json::to_writer_pretty(&mut staged, &updated).map_err(|e| e.to_string())?;
        staged.write_all(b"\n").map_err(|e| e.to_string())?;
        staged.as_file().sync_all().map_err(|e| e.to_string())?;
        if !self.exists {
            #[cfg(not(windows))]
            staged
                .persist_noclobber(&self.path)
                .map_err(|e| e.error.to_string())?;
            #[cfg(windows)]
            {
                icem_windows_native::publish_file_no_replace(
                    staged.path(),
                    self.path
                        .file_name()
                        .ok_or("missing protocol plan filename")?,
                )
                .map_err(|e| e.to_string())?;
                staged.disable_cleanup(true);
            }
            self.saved = updated;
            self.exists = true;
            return Ok(());
        }
        #[cfg(not(windows))]
        staged
            .persist(&self.path)
            .map_err(|e| e.error.to_string())?;
        #[cfg(windows)]
        {
            icem_windows_native::replace_staged_file(
                staged.as_file(),
                self.path
                    .file_name()
                    .ok_or("missing protocol plan filename")?,
            )
            .map_err(|e| e.to_string())?;
            staged.disable_cleanup(true);
        }
        self.saved = updated;
        Ok(())
    }
    pub fn record(&mut self, command: Command, reply: &mut Reply) -> Result<(), String> {
        if let Command::Set { protocol, enabled } = command
            && reply.ok
            && reply.validate(command).is_ok()
            && let Err(error) = self.save(protocol, enabled)
        {
            let mut message = format!("Runtime changed, startup plan not saved: {error}");
            message.truncate(message.floor_char_boundary(MAX_ERROR_BYTES));
            let status = match protocol {
                Protocol::Mqtt => &mut reply.mqtt,
                Protocol::OpcUa => &mut reply.opcua,
                Protocol::OpcDa => &mut reply.opcda,
            };
            reply.ok = false;
            status.error.clone_from(&message);
            return Err(message);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use icem_web::protocol_control::Status;
    const BASE: &str = r#"{"mqtt":false,"opcua":true,"opcda":true}"#;
    #[test]
    fn station_defaults_and_operator_choices_survive_restart()
    -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let ini = dir.path().join("config.ini");
        let mut first = Plan::station(&ini, false)?;
        let mut concurrent = Plan::station(&ini, false)?;
        assert!(!first.path.exists());
        assert!(first.allows(Protocol::OpcUa));
        assert!(!first.allows(Protocol::OpcDa) && !first.allows(Protocol::Mqtt));
        assert!(Plan::station(&ini, true)?.allows(Protocol::OpcDa));
        first.save(Protocol::OpcUa, false)?;
        assert!(concurrent.save(Protocol::Mqtt, true).is_err());
        first.save(Protocol::OpcDa, true)?;
        let restarted = Plan::station(&ini, false)?;
        assert!(!restarted.allows(Protocol::OpcUa));
        assert!(restarted.allows(Protocol::OpcDa) && !restarted.allows(Protocol::Mqtt));
        assert!(!ini.exists());
        std::fs::write(&first.path, "corrupt")?;
        assert!(Plan::station(&ini, false).is_err());
        Ok(())
    }
    #[test]
    fn plans_round_trip_and_reject_stale_writes() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("startup.json");
        std::fs::write(&path, BASE)?;
        let mut plan = Plan::load(path.clone())?;
        let mut stale = Plan::load(path.clone())?;
        plan.save(Protocol::Mqtt, true)?;
        assert!(stale.save(Protocol::OpcDa, false).is_err());
        plan.save(Protocol::OpcUa, false)?;
        let loaded = Plan::load(path.clone())?;
        assert!(loaded.allows(Protocol::Mqtt) && loaded.allows(Protocol::OpcDa));
        assert!(!loaded.allows(Protocol::OpcUa));
        let lock = File::options()
            .read(true)
            .write(true)
            .open(dir.path().join("startup.json.lock"))?;
        lock.try_lock()?;
        assert!(plan.save(Protocol::OpcDa, false).is_err());
        assert!(Plan::load(path)?.allows(Protocol::OpcDa));
        Ok(())
    }
    #[test]
    fn invalid_or_missing_never_silently_resets_or_saves() -> Result<(), Box<dyn std::error::Error>>
    {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("startup.json");
        assert!(Plan::load(path.clone()).is_err());
        for bad in [
            "{}".to_owned(),
            "[true,false,true]".to_owned(),
            BASE.replace("false", "null"),
            BASE.replace("{", "{\"mqtt\":true,"),
            BASE.replace("{", "{\"other\":true,"),
            format!("{BASE}{}", " ".repeat(4096)),
        ] {
            std::fs::write(&path, &bad)?;
            assert!(Plan::load(path.clone()).is_err());
            assert_eq!(std::fs::read_to_string(&path)?, bad);
        }
        Ok(())
    }
    #[test]
    fn only_confirmed_updates_are_saved_and_partial_outcomes_are_visible()
    -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("startup.json");
        std::fs::write(&path, BASE)?;
        let mut plan = Plan::load(path.clone())?;
        let off = Status {
            configured: true,
            enabled: false,
            running: false,
            error: String::new(),
        };
        let mut reply = Reply {
            ok: false,
            mqtt: off.clone(),
            opcua: off.clone(),
            opcda: off,
        };
        let command = Command::Set {
            protocol: Protocol::OpcDa,
            enabled: false,
        };
        plan.record(command, &mut reply)?;
        reply.ok = true;
        plan.record(Command::Get, &mut reply)?;
        assert_eq!(std::fs::read_to_string(&path)?, BASE);
        std::fs::write(&path, "corrupt")?;
        assert!(plan.record(command, &mut reply).is_err());
        assert!(!reply.ok && !reply.opcda.enabled && !reply.opcda.error.is_empty());
        assert_eq!(std::fs::read_to_string(path)?, "corrupt");
        Ok(())
    }
}
