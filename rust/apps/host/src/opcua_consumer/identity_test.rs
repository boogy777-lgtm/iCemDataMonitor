//! Exercise the real Host startup path with ephemeral SDK-generated identities.
use super::{Config, start};
use crate::consumers::{Lifecycle, Status};
use icem_core::publication::latest_snapshot;
use opcua::crypto::{CertificateStore, X509Data};
use std::{
    fs,
    net::{Ipv4Addr, TcpListener},
    time::{Duration, Instant},
};

#[test]
fn secure_start_rejects_mismatched_key_then_reuses_listener()
-> Result<(), Box<dyn std::error::Error>> {
    let mut temporary = tempfile::Builder::new();
    temporary.prefix("icem-ua-identity-");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        temporary.permissions(fs::Permissions::from_mode(0o700));
    }
    let dir = temporary.tempdir()?;
    let root = dir.path();
    let mut identity = X509Data {
        key_size: 2048,
        common_name: "Test server".into(),
        organization: "iCem".into(),
        organizational_unit: "Tests".into(),
        country: "IE".into(),
        state: "Dublin".into(),
        alt_host_names: Default::default(),
        certificate_duration_days: 1,
    };
    identity.alt_host_names.add_uri("urn:icem:host:opcua");
    identity.alt_host_names.add_ipv4(&Ipv4Addr::LOCALHOST);
    let server_key = root.join("server.pem");
    let active_key = root.join("private/private.pem");
    CertificateStore::create_certificate_and_key(
        &identity,
        false,
        &root.join("own/cert.der"),
        &server_key,
    )
    .map_err(|_| "failed to generate temporary UA server identity")?;

    // Both keys are valid. Put the operator's key in the server slot so a
    // missing or unreadable file cannot accidentally satisfy the negative test.
    identity.common_name = "Test operator".into();
    CertificateStore::create_certificate_and_key(
        &identity,
        false,
        &root.join("users/operator.der"),
        &active_key,
    )
    .map_err(|_| "failed to generate temporary UA operator identity")?;

    let reserved = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
    let address = reserved.local_addr()?;
    let config = Config::parse(&serde_json::to_vec(&serde_json::json!({
        "bind": address, "profile": "sign-encrypt-x509",
        "pki_dir": root, "update_interval_ms": 200
    }))?)?;
    let (_publisher, reader) = latest_snapshot();
    drop(reserved);
    match start(config.clone(), reader.clone()) {
        Err(error) if error == "OPC UA certificate/key mismatch" => {}
        Err(_) => {
            return Err("UA startup failed for a reason other than the mismatched key".into());
        }
        Ok(mut server) => {
            server.stop(Instant::now() + Duration::from_secs(2))?;
            return Err("UA reported ready with a mismatched server key".into());
        }
    }

    // Only the key changes. Starting at the same address also checks that the
    // failed worker released the bound socket before returning its error.
    fs::copy(server_key, active_key)?;
    let mut server = start(config, reader).map_err(|_| "UA failed with matching server key")?;
    assert_eq!(server.status(), Status::Running);
    server.stop(Instant::now() + Duration::from_secs(2))?;
    assert_eq!(server.status(), Status::Stopped);
    drop(server);
    let _released = TcpListener::bind(address)?;
    dir.close()?;
    Ok(())
}
