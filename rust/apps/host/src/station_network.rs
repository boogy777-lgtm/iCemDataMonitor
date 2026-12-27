//! Station-only LAN binding. Fixtures and plain live diagnostics stay local.
use std::{
    io::{ErrorKind, Read},
    net::{IpAddr, Ipv4Addr, SocketAddr},
    path::Path,
};

pub fn unicast(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => (1..=223).contains(&v4.octets()[0]),
        IpAddr::V6(v6) => {
            !v6.is_multicast() && !v6.is_unspecified() && v6.to_ipv4_mapped().is_none()
        }
    }
}

// Owned by Inno beside the executable. Never consult the current directory or
// extend the legacy station INI (which has its own round-trip contract).
pub fn installed_modbus(port: u16) -> Result<Option<SocketAddr>, String> {
    let path = std::env::current_exe()
        .map_err(|e| e.to_string())?
        .with_file_name("station-network.ini");
    read_interface(&path, port).map_err(|e| format!("{}: {e}", path.display()))
}

fn read_interface(path: &Path, port: u16) -> Result<Option<SocketAddr>, String> {
    let file = match std::fs::File::open(path) {
        Ok(file) => file,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    let mut text = String::new();
    file.take(129)
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    parse_interface(&text, port).map(Some)
}

fn parse_interface(text: &str, port: u16) -> Result<SocketAddr, String> {
    let mut lines = text.lines();
    let invalid = "expected [Modbus] and Address=<station IPv4>";
    if text.len() > 128 || lines.next() != Some("[Modbus]") {
        return Err(invalid.into());
    }
    let ip = lines
        .next()
        .and_then(|line| line.strip_prefix("Address="))
        .and_then(|v| v.parse::<Ipv4Addr>().ok())
        .ok_or(invalid)?;
    if lines.any(|line| !line.is_empty()) || !unicast(ip.into()) {
        return Err(invalid.into());
    }
    Ok(SocketAddr::from((ip, port)))
}

pub fn modbus(
    station: bool,
    port: u16,
    explicit: Option<SocketAddr>,
) -> Result<SocketAddr, String> {
    let bind = explicit.unwrap_or_else(|| SocketAddr::from(([127, 0, 0, 1], port)));
    if bind.ip().is_loopback() || (station && bind.port() != 0 && unicast(bind.ip())) {
        return Ok(bind);
    }
    Err(
        "Modbus --bind requires loopback or an explicit station interface IP and nonzero port"
            .into(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn installed_interface_is_bounded_and_keeps_the_station_port() -> Result<(), String> {
        let missing =
            std::env::temp_dir().join(format!("icem-network-missing-{}", std::process::id()));
        assert_eq!(read_interface(&missing, 502)?, None);
        assert_eq!(
            parse_interface("[Modbus]\r\nAddress=192.0.2.15\r\n", 1502)?,
            SocketAddr::from(([192, 0, 2, 15], 1502))
        );
        assert!(
            parse_interface("[Modbus]\nAddress=127.0.0.1", 502)?
                .ip()
                .is_loopback()
        );
        for address in [
            "0.0.0.0",
            "224.1.1.1",
            "1.1.1.256",
            "::",
            "host",
            "1.2.3.4:502",
            "1.2.3.4\nAddress=192.0.2.5",
            "1.2.3.4\n[Other]",
            "",
        ] {
            assert!(parse_interface(&format!("[Modbus]\nAddress={address}"), 502).is_err());
        }
        let oversized = format!("[Modbus]\nAddress=1.2.3.4{}", "\n".repeat(150));
        assert!(parse_interface(&oversized, 502).is_err());
        Ok(())
    }

    #[test]
    fn only_a_station_can_opt_into_an_individual_lan_interface() -> Result<(), String> {
        for station in [false, true] {
            assert_eq!(
                modbus(station, 502, None)?,
                SocketAddr::from(([127, 0, 0, 1], 502))
            );
            assert_eq!(
                modbus(station, 502, Some(SocketAddr::from(([127, 0, 0, 1], 0))))?.port(),
                0
            );
            for address in [
                "0.0.0.0:502",
                "255.255.255.255:502",
                "224.1.1.1:502",
                "240.0.0.1:502",
                "[::]:502",
                "[ff02::1]:502",
                "[::ffff:0.0.0.0]:502",
                "192.0.2.15:0",
            ] {
                assert!(
                    modbus(station, 502, address.parse().ok()).is_err(),
                    "{address}"
                );
            }
        }
        for address in ["192.0.2.15:502", "[2001:db8::1]:1502"] {
            let socket = address.parse::<SocketAddr>().map_err(|e| e.to_string())?;
            assert_eq!(modbus(true, 502, Some(socket))?, socket);
            assert!(modbus(false, 502, Some(socket)).is_err());
        }
        Ok(())
    }
}
