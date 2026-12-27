use super::operator::{Operator, check_certificate};
use opcua::server::{ServerBuilder, ServerEndpoint, ServerInfo, ServerUserToken};
use serde::Deserialize;
use std::{
    io::Read,
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
const APP_URI: &str = "urn:icem:host:opcua";
const OPERATOR: &str = "operator";
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input {
    bind: SocketAddr,
    profile: String,
    pki_dir: Option<PathBuf>,
    update_interval_ms: u64,
}
#[derive(Clone)]
enum Profile {
    Station,
    Loopback,
    Secure(PathBuf),
}
#[derive(Clone)]
pub struct Config {
    pub(super) bind: SocketAddr,
    pub(super) interval: Duration,
    profile: Profile,
}
impl Config {
    /// Built-in station mode only. A JSON or PKI error must never select it.
    pub fn station(port: u16) -> Self {
        Self {
            bind: SocketAddr::from(([0, 0, 0, 0], port)),
            interval: Duration::from_millis(100),
            profile: Profile::Station,
        }
    }
    pub fn is_station(&self) -> bool {
        matches!(self.profile, Profile::Station)
    }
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
            crate::config_object::parse(bytes).map_err(|e| format!("OPC UA config: {e}"))?;
        if input.bind.port() == 0
            || !crate::station_network::unicast(input.bind.ip())
            || !(50..=60000).contains(&input.update_interval_ms)
        {
            return Err(
                "OPC UA requires unicast IP, nonzero port and interval 50..60000 ms".into(),
            );
        }
        let profile = match (input.profile.as_str(), input.pki_dir) {
            ("loopback-anonymous-none", None) if input.bind.ip().is_loopback() => Profile::Loopback,
            ("sign-encrypt-x509", Some(path)) if path.is_absolute() => Profile::Secure(path),
            _ => return Err("OPC UA requires local loopback-anonymous-none or sign-encrypt-x509 with absolute pki_dir".into()),
        };
        Ok(Self {
            bind: input.bind,
            interval: Duration::from_millis(input.update_interval_ms),
            profile,
        })
    }

    pub(super) fn builder(&self) -> Result<ServerBuilder, String> {
        // run_with() takes the actual listener. The SDK's host is advertised to
        // clients by GetEndpoints, where a wildcard would be unusable.
        let host = if self.is_station() {
            opcua::crypto::hostname().map_err(|e| format!("OPC UA station name: {e}"))?
        } else if self.bind.is_ipv6() {
            format!("[{}]", self.bind.ip())
        } else {
            self.bind.ip().to_string()
        };
        let port = self.bind.port();
        let name = if self.is_station() {
            "iCem Bus"
        } else {
            "iCem read-only Bus"
        };
        let server = if let Profile::Secure(dir) = &self.profile {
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
            let certificate = opcua::crypto::CertificateStore::read_cert(&operator)?;
            check_certificate(&certificate, OPERATOR)?;
            // Preload the thumbprint: the SDK otherwise reads the file again
            // during build and can pick up a different certificate on rotation.
            let mut token = ServerUserToken::x509(OPERATOR, &operator);
            token.thumbprint = Some(certificate.thumbprint());
            let builder = Self::secure_builder(dir, token);
            let auth = Operator::new(certificate, builder.config().user_tokens.clone());
            builder.with_authenticator(Arc::new(auth))
        } else if self.is_station() {
            ServerBuilder::new_anonymous(name)
                .default_endpoint("none")
                .discovery_urls(vec![format!("opc.tcp://{host}:{port}/")])
        } else {
            ServerBuilder::new_anonymous(name)
        };
        Ok(server
            .host(host)
            .port(port)
            .application_name(name)
            .application_uri(APP_URI)
            .create_sample_keypair(false)
            .trust_client_certs(false)
            .check_cert_time(true))
    }
    fn secure_builder(dir: &Path, token: ServerUserToken) -> ServerBuilder {
        // Start from zero endpoints. No unsecured fallback or anonymous user token.
        ServerBuilder::new()
            .pki_dir(dir)
            .certificate_path("own/cert.der")
            .private_key_path("private/private.pem")
            .add_user_token(OPERATOR, token)
            .add_endpoint(
                "secure",
                ServerEndpoint::new_basic256sha256_sign_encrypt("/", &[OPERATOR.into()]),
            )
            .default_endpoint("secure")
            .discovery_urls(vec!["/".to_owned()])
    }
    pub(super) fn verify_identity(&self, info: &ServerInfo) -> Result<(), String> {
        if !matches!(self.profile, Profile::Secure(_)) {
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
        check_certificate(certificate, "server")?;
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
    fn explicit_lan_profile_requires_pki() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let input = serde_json::json!({"bind":"192.0.2.5:4840","profile":"sign-encrypt-x509","pki_dir":dir.path(),"update_interval_ms":200});
        let config = Config::parse(&serde_json::to_vec(&input)?)?;
        assert!(!config.is_station());
        assert!(config.builder().is_err());
        let positional =
            serde_json::json!(["192.0.2.5:4840", "sign-encrypt-x509", dir.path(), 200]);
        assert!(Config::parse(&serde_json::to_vec(&positional)?).is_err());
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
