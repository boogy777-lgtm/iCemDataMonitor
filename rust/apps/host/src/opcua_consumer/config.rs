use opcua::{
    server::{ServerBuilder, ServerEndpoint, ServerInfo, ServerUserToken},
    types::DateTime,
};
use serde::Deserialize;
use std::path::PathBuf;
const APP_URI: &str = "urn:icem:host:opcua";
const OPERATOR: &str = "operator";
use std::{io::Read, net::SocketAddr, path::Path, time::Duration};
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input {
    bind: SocketAddr,
    profile: String,
    pki_dir: Option<PathBuf>,
    update_interval_ms: u64,
}
#[derive(Clone)]
pub struct Config {
    pub(super) bind: SocketAddr,
    pub(super) interval: Duration,
    pub(super) pki_dir: Option<PathBuf>,
}
impl Config {
    pub fn load(path: &Path) -> Result<Self, String> {
        let mut bytes = Vec::new();
        std::fs::File::open(path)
            .map_err(|e| format!("OPC UA config: {e}"))?
            .take(16385)
            .read_to_end(&mut bytes)
            .map_err(|e| format!("OPC UA config: {e}"))?;
        if bytes.len() > 16384 {
            return Err("OPC UA config exceeds 16 KiB".into());
        }
        Self::parse(&bytes)
    }
    pub(super) fn parse(bytes: &[u8]) -> Result<Self, String> {
        let input: Input =
            serde_json::from_slice(bytes).map_err(|e| format!("OPC UA config: {e}"))?;
        if input.bind.port() == 0
            || !crate::station_network::unicast(input.bind.ip())
            || !(50..=60000).contains(&input.update_interval_ms)
        {
            return Err(
                "OPC UA requires unicast IP, nonzero port and interval 50..60000 ms".into(),
            );
        }
        let pki_dir = match (input.profile.as_str(), input.pki_dir) {
            ("loopback-anonymous-none", None) if input.bind.ip().is_loopback() => None,
            ("sign-encrypt-x509", Some(path)) if path.is_absolute() => Some(path),
            _ => return Err("OPC UA requires local loopback-anonymous-none or sign-encrypt-x509 with absolute pki_dir".into()),
        };
        Ok(Self {
            bind: input.bind,
            interval: Duration::from_millis(input.update_interval_ms),
            pki_dir,
        })
    }

    pub(super) fn builder(&self) -> Result<ServerBuilder, String> {
        let name = "iCem read-only Bus";
        let server = if let Some(dir) = &self.pki_dir {
            let operator = dir.join("users/operator.der");
            for path in [
                dir.join("own/cert.der"),
                dir.join("private/private.pem"),
                operator.clone(),
            ] {
                let info = path
                    .metadata()
                    .map_err(|e| format!("OPC UA PKI input {}: {e}", path.display()))?;
                if !info.is_file() || !(1..=1048576).contains(&info.len()) {
                    return Err(format!("OPC UA invalid PKI input: {}", path.display()));
                }
            }
            let user = opcua::crypto::CertificateStore::read_cert(&operator)?;
            user.is_time_valid(&DateTime::now().as_chrono())
                .map_err(|_| "OPC UA operator certificate outside validity period")?;
            Self::secure_builder(dir)
        } else {
            ServerBuilder::new_anonymous(name)
        };
        Ok(server
            .application_name(name)
            .application_uri(APP_URI)
            .create_sample_keypair(false)
            .trust_client_certs(false)
            .check_cert_time(true))
    }
    fn secure_builder(dir: &Path) -> ServerBuilder {
        // Start from zero endpoints. No unsecured fallback or anonymous user token.
        ServerBuilder::new()
            .pki_dir(dir)
            .certificate_path("own/cert.der")
            .private_key_path("private/private.pem")
            .add_user_token(
                OPERATOR,
                ServerUserToken::x509(OPERATOR, &dir.join("users/operator.der")),
            )
            .add_endpoint(
                "secure",
                ServerEndpoint::new_basic256sha256_sign_encrypt("/", &[OPERATOR.into()]),
            )
            .default_endpoint("secure")
            .discovery_urls(vec!["/".to_owned()])
    }
    pub(super) fn verify_identity(&self, info: &ServerInfo) -> Result<(), String> {
        if self.pki_dir.is_none() {
            return Ok(());
        }
        // SDK build may warn and continue if a PKI input cannot be decoded.
        // Confirm the material the SDK actually loaded before signalling ready.
        let certificate = info
            .server_certificate
            .as_ref()
            .ok_or("OPC UA missing server certificate")?;
        let key = info
            .server_pkey
            .as_ref()
            .ok_or("OPC UA missing server key")?;
        if info
            .config
            .user_tokens
            .get(OPERATOR)
            .and_then(|u| u.thumbprint.as_ref())
            .is_none()
        {
            return Err("OPC UA missing operator certificate".into());
        }
        certificate
            .is_time_valid(&DateTime::now().as_chrono())
            .map_err(|_| "OPC UA server certificate outside validity period")?;
        certificate
            .is_application_uri_valid(APP_URI)
            .map_err(|_| "OPC UA server certificate URI mismatch")?;
        certificate
            .is_hostname_valid(&self.bind.ip().to_string())
            .map_err(|_| "OPC UA server certificate IP mismatch")?;
        let der = certificate
            .to_der()
            .map_err(|_| "OPC UA invalid certificate")?;
        let key = key.to_der().map_err(|_| "OPC UA invalid private key")?;
        rustls::sign::CertifiedKey::from_der(
            vec![der.into()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(key.as_bytes().to_vec()).into(),
            &rustls::crypto::ring::default_provider(),
        )
        .and_then(|pair| pair.keys_match())
        .map_err(|_| "OPC UA certificate/key mismatch".to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn lan_requires_explicit_pki_and_only_exposes_the_encrypted_sdk_endpoint()
    -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let input = serde_json::json!({"bind":"192.0.2.5:4840","profile":"sign-encrypt-x509","pki_dir":dir.path(),"update_interval_ms":200});
        let config = Config::parse(&serde_json::to_vec(&input)?)?;
        assert!(config.builder().is_err());
        let builder = Config::secure_builder(dir.path());
        let settings = builder.config();
        assert_eq!(settings.endpoints.len(), 1);
        let endpoint = &settings.endpoints["secure"];
        assert_eq!(
            endpoint.security_policy(),
            opcua::crypto::SecurityPolicy::Basic256Sha256
        );
        assert_eq!(
            endpoint.message_security_mode(),
            opcua::types::MessageSecurityMode::SignAndEncrypt
        );
        assert_eq!(endpoint.user_token_ids.len(), 1);
        assert!(endpoint.user_token_ids.contains(OPERATOR));
        assert!(settings.user_tokens[OPERATOR].is_x509());
        assert!(
            !settings.create_sample_keypair && !settings.certificate_validation.trust_client_certs
        );
        assert!(settings.certificate_validation.check_time);
        for (field, value) in [
            ("profile", "loopback-anonymous-none"),
            ("pki_dir", "relative"),
            ("bind", "0.0.0.0:4840"),
        ] {
            let mut bad = input.clone();
            bad[field] = value.into();
            assert!(Config::parse(&serde_json::to_vec(&bad)?).is_err());
        }
        Ok(())
    }
}
