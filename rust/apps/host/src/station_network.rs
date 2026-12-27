//! Station-only LAN binding. Fixtures and plain live diagnostics stay local.
use std::net::{IpAddr, SocketAddr};

pub fn unicast(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => (1..=223).contains(&v4.octets()[0]),
        IpAddr::V6(v6) => {
            !v6.is_multicast() && !v6.is_unspecified() && v6.to_ipv4_mapped().is_none()
        }
    }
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
