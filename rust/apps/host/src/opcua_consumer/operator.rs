//! Keep the SDK's signature and identity checks. Pin one checked certificate
//! and use the same policy for its user token and the secure channel.
use opcua::{
    crypto::{SecurityPolicy, Thumbprint, X509},
    server::{
        ServerEndpoint, ServerUserToken,
        authenticator::{AuthManager, DefaultAuthenticator, UserToken},
    },
    types::{DateTime, Error, UserTokenPolicy, UserTokenType},
};
use std::collections::BTreeMap;

const POLICY: SecurityPolicy = SecurityPolicy::Basic256Sha256;

pub(super) fn check_certificate(cert: &X509, role: &str) -> Result<(), String> {
    let bits = cert
        .key_length()
        .map_err(|_| format!("OPC UA {role} certificate requires an RSA public key"))?;
    if !POLICY.is_valid_keylength(bits) {
        return Err(format!(
            "OPC UA {role} key size is incompatible with {POLICY}"
        ));
    }
    cert.is_time_valid(&DateTime::now().as_chrono())
        .map_err(|_| format!("OPC UA {role} certificate outside validity period"))
}

pub(super) struct Operator {
    certificate: X509,
    sdk: DefaultAuthenticator,
}

impl Operator {
    pub(super) fn new(certificate: X509, users: BTreeMap<String, ServerUserToken>) -> Self {
        Self {
            certificate,
            sdk: DefaultAuthenticator::new(users),
        }
    }

    async fn authenticate_at(
        &self,
        endpoint: &ServerEndpoint,
        thumbprint: &Thumbprint,
        now: DateTime,
    ) -> Result<UserToken, Error> {
        self.certificate.is_time_valid(&now.as_chrono())?;
        self.sdk
            .authenticate_x509_identity_token(endpoint, thumbprint)
            .await
    }
}

#[async_trait::async_trait]
impl AuthManager for Operator {
    fn user_token_policies(&self, endpoint: &ServerEndpoint) -> Vec<UserTokenPolicy> {
        // async-opcua 0.19 defaults X.509 user tokens to Basic128Rsa15 even
        // on a Basic256Sha256 channel. Preserve the SDK's required policy ID.
        let mut policies = self.sdk.user_token_policies(endpoint);
        policies.retain(|policy| policy.token_type == UserTokenType::Certificate);
        for policy in &mut policies {
            policy.security_policy_uri = POLICY.to_uri().into();
        }
        policies
    }

    async fn authenticate_x509_identity_token(
        &self,
        endpoint: &ServerEndpoint,
        signing_thumbprint: &Thumbprint,
    ) -> Result<UserToken, Error> {
        self.authenticate_at(endpoint, signing_thumbprint, DateTime::now())
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::opcua_consumer::Config;
    use opcua::{
        crypto::{CertificateStore, X509Data},
        types::MessageSecurityMode,
    };
    use std::fs;

    #[tokio::test(flavor = "current_thread")]
    async fn encrypted_endpoint_pins_one_operator_and_rechecks_time()
    -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut data = X509Data {
            key_size: 2048,
            common_name: "Test server".into(),
            organization: "iCem".into(),
            organizational_unit: "Tests".into(),
            country: "IE".into(),
            state: "Dublin".into(),
            alt_host_names: Default::default(),
            certificate_duration_days: 1,
        };
        data.alt_host_names.add_uri("urn:icem:host:opcua");
        data.alt_host_names.add_address("192.0.2.5");
        let (server, key) = CertificateStore::create_certificate_and_key(
            &data,
            false,
            &root.join("own/cert.der"),
            &root.join("private/private.pem"),
        )?;
        data.common_name = "Test operator".into();
        let user = X509::from_pkey(&key, &data)?;
        let pin = user.thumbprint();
        fs::create_dir(root.join("users"))?;
        let path = root.join("users/operator.der");
        fs::write(&path, user.to_der()?)?;
        let config = Config::parse(&serde_json::to_vec(&serde_json::json!({
            "bind": "192.0.2.5:4840", "profile": "sign-encrypt-x509",
            "pki_dir": root, "update_interval_ms": 200
        }))?)?;
        let builder = config.builder()?;
        // Rotation after validation must take effect only at the next startup.
        fs::write(&path, server.to_der()?)?;
        let (_server, handle) = builder.build()?;
        let info = handle.info();
        config.verify_identity(info)?;
        let mut wrong_ip = config.clone();
        wrong_ip.bind = "192.0.2.6:4840".parse()?;
        assert!(wrong_ip.verify_identity(info).is_err());
        let settings = &info.config;
        assert!(
            !settings.create_sample_keypair && !settings.certificate_validation.trust_client_certs
        );
        assert!(settings.certificate_validation.check_time);
        assert_eq!(settings.endpoints.len(), 1);
        let endpoint = &settings.endpoints["secure"];
        assert_eq!(endpoint.security_policy(), SecurityPolicy::Basic256Sha256);
        assert_eq!(
            endpoint.message_security_mode(),
            MessageSecurityMode::SignAndEncrypt
        );
        assert_eq!(endpoint.user_token_ids.len(), 1);
        assert!(endpoint.user_token_ids.contains("operator"));
        assert_eq!(
            settings.user_tokens["operator"].thumbprint.as_ref(),
            Some(&pin)
        );
        let auth = &info.authenticator;
        let policies = auth.user_token_policies(endpoint);
        assert_eq!(policies.len(), 1);
        assert_eq!(policies[0].token_type, UserTokenType::Certificate);
        assert_eq!(policies[0].policy_id, "x509");
        assert_eq!(
            policies[0].security_policy_uri,
            endpoint.security_policy().to_uri()
        );
        assert!(auth.authenticate_anonymous_token(endpoint).await.is_err());
        assert_eq!(
            auth.authenticate_x509_identity_token(endpoint, &pin)
                .await?
                .0,
            "operator"
        );
        assert!(
            auth.authenticate_x509_identity_token(endpoint, &server.thumbprint())
                .await
                .is_err()
        );
        let operator = Operator::new(user, settings.user_tokens.clone());
        for invalid in [DateTime::epoch(), DateTime::endtimes()] {
            assert!(
                operator
                    .authenticate_at(endpoint, &pin, invalid)
                    .await
                    .is_err()
            );
        }
        Ok(())
    }
}
