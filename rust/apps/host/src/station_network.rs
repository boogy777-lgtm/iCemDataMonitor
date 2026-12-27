//! Station Modbus follows the original IPAddress.Any listener. Diagnostics stay local by default.
use std::net::{IpAddr, Ipv4Addr, SocketAddr};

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
    let default_ip = if station {
        Ipv4Addr::UNSPECIFIED
    } else {
        Ipv4Addr::LOCALHOST
    };
    let bind = explicit.unwrap_or_else(|| SocketAddr::from((default_ip, port)));
    // An explicit diagnostic bind selects a local socket, never a remote peer.
    let ip = bind.ip();
    if ip.is_loopback() || (station && bind.port() != 0 && (ip.is_unspecified() || unicast(ip))) {
        return Ok(bind);
    }
    Err("Modbus requires a station port or a loopback diagnostic address".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stations_listen_on_all_ipv4_interfaces_without_an_address() -> Result<(), String> {
        for port in [1, 502, 1502, u16::MAX] {
            assert_eq!(
                modbus(true, port, None)?,
                SocketAddr::from((Ipv4Addr::UNSPECIFIED, port))
            );
            assert_eq!(
                modbus(false, port, None)?,
                SocketAddr::from((Ipv4Addr::LOCALHOST, port))
            );
        }
        assert!(modbus(true, 0, None).is_err());
        Ok(())
    }

    #[test]
    fn diagnostic_overrides_keep_their_local_socket_contract() -> Result<(), String> {
        for station in [false, true] {
            let loopback = SocketAddr::from((Ipv4Addr::LOCALHOST, 0));
            assert_eq!(modbus(station, 502, Some(loopback))?, loopback);
            for address in [
                "255.255.255.255:502",
                "224.1.1.1:502",
                "240.0.0.1:502",
                "[ff02::1]:502",
                "[::ffff:0.0.0.0]:502",
                "192.0.2.15:0",
                "0.0.0.0:0",
            ] {
                let socket = address.parse::<SocketAddr>().map_err(|e| e.to_string())?;
                assert!(modbus(station, 502, Some(socket)).is_err(), "{address}");
            }
        }
        for address in [
            "0.0.0.0:502",
            "[::]:502",
            "192.0.2.15:502",
            "[2001:db8::1]:1502",
        ] {
            let socket = address.parse::<SocketAddr>().map_err(|e| e.to_string())?;
            assert_eq!(modbus(true, 502, Some(socket))?, socket);
            assert!(modbus(false, 502, Some(socket)).is_err());
            if socket.ip().is_unspecified() {
                // A wildcard listener is not an MQTT broker or a unicast OPC UA endpoint.
                assert!(!unicast(socket.ip()));
            }
        }
        Ok(())
    }
}
