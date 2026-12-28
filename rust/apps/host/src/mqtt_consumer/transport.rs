//! Build the SDK transport once. Reconnects reuse this exact trust configuration.
use rumqttc::Transport;
use rustls::{
    ClientConfig, RootCertStore,
    pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
};
use serde::Deserialize;
use std::{
    io::Read,
    path::{Path, PathBuf},
};

#[derive(Deserialize)]
#[serde(tag = "mode", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Settings {
    Tcp {},
    Tls {
        ca_file: PathBuf,
        client_cert: Option<PathBuf>,
        client_key: Option<PathBuf>,
    },
}

impl Default for Settings {
    fn default() -> Self {
        Self::Tcp {}
    }
}

fn pem(path: &Path) -> Result<Vec<u8>, String> {
    const LIMIT: u64 = 1024 * 1024;
    if !path.is_absolute() || !path.is_file() {
        return Err("MQTT TLS requires absolute paths to existing PEM files".into());
    }
    let mut bytes = Vec::new();
    std::fs::File::open(path)
        .and_then(|f| f.take(LIMIT + 1).read_to_end(&mut bytes))
        .map_err(|e| format!("MQTT TLS file: {e}"))?;
    if bytes.is_empty() || bytes.len() as u64 > LIMIT {
        return Err("MQTT TLS file must be 1..1048576 bytes".into());
    }
    Ok(bytes)
}
fn chain(path: &Path) -> Result<Vec<CertificateDer<'static>>, String> {
    let certificates = CertificateDer::pem_slice_iter(&pem(path)?)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|_| "invalid MQTT TLS certificate PEM")?;
    if certificates.is_empty() {
        return Err("empty MQTT TLS certificate chain".into());
    }
    Ok(certificates)
}
impl Settings {
    pub(super) fn build(self) -> Result<Transport, String> {
        let Self::Tls {
            ca_file,
            client_cert,
            client_key,
        } = self
        else {
            return Ok(Transport::Tcp);
        };
        let mut roots = RootCertStore::empty();
        for certificate in chain(&ca_file)? {
            roots.add(certificate).map_err(|_| "invalid MQTT TLS CA")?;
        }
        let builder =
            ClientConfig::builder_with_provider(rustls::crypto::ring::default_provider().into())
                .with_safe_default_protocol_versions()
                .map_err(|e| e.to_string())?
                .with_root_certificates(roots);
        let config = match (client_cert, client_key) {
            (None, None) => builder.with_no_client_auth(),
            (Some(cert), Some(key)) => {
                let key = PrivateKeyDer::from_pem_slice(&pem(&key)?)
                    .map_err(|_| "invalid MQTT client private key PEM")?;
                builder
                    .with_client_auth_cert(chain(&cert)?, key)
                    .map_err(|_| "invalid MQTT client certificate/key pair")?
            }
            _ => return Err("MQTT mutual TLS requires both client_cert and client_key".into()),
        };
        Ok(Transport::tls_with_config(config.into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tls_never_falls_back_to_plaintext() -> Result<(), Box<dyn std::error::Error>> {
        let file = tempfile::NamedTempFile::new()?;
        std::fs::write(file.path(), b"not a CA")?;
        let tls: Settings =
            serde_json::from_value(serde_json::json!({"mode":"tls","ca_file":file.path()}))?;
        assert!(tls.build().is_err());
        for invalid in [
            r#"{"mode":"tls"}"#,
            r#"{"mode":"tls","ca_file":"c","skip_verify":true}"#,
            r#"{"mode":"disabled"}"#,
            r#"{"mode":"tcp","ca_file":"root.pem"}"#,
            r#"{"mode":"tcp","client_key":"client.pem"}"#,
            r#"{"mode":"tcp","unexpected":true}"#,
            "null",
        ] {
            assert!(
                serde_json::from_str::<Settings>(invalid).is_err(),
                "{invalid}"
            );
        }
        assert!(matches!(Settings::default().build()?, Transport::Tcp));
        let plain: Settings = serde_json::from_str(r#"{"mode":"tcp"}"#)?;
        assert!(matches!(plain.build()?, Transport::Tcp));
        Ok(())
    }
}
