//! Station listeners. Diagnostics and explicit profiles keep their original binding.
use socket2::{Domain, Protocol, Socket, Type};
use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener};

/// Discovery advertises the machine name. A client may try its AAAA record
/// first, and exhaust its connect budget before trying the IPv4 address.
/// Use one listener so both families share the SDK session limits and lifetime.
pub fn opcua(port: u16) -> io::Result<TcpListener> {
    let v4 = || {
        let socket = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP))?;
        listen(socket, SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)))
    };
    let dual = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP)).and_then(|socket| {
        socket.set_only_v6(false)?;
        Ok(socket)
    });
    let Ok(socket) = dual else {
        // IPv6 or IPv4-mapped sockets are not supported on this system.
        return v4();
    };
    let address = SocketAddr::from((Ipv6Addr::UNSPECIFIED, port));
    match listen(socket, address) {
        // A disabled IPv6 stack can still allow socket creation. Never
        // hide a port collision or an access error behind another listener.
        Err(error) if error.kind() == io::ErrorKind::AddrNotAvailable => v4(),
        result => result,
    }
}

fn listen(socket: Socket, address: SocketAddr) -> io::Result<TcpListener> {
    #[cfg(windows)]
    {
        use std::os::windows::io::AsSocket;
        icem_windows_native::exclusive_socket_address(socket.as_socket())?;
    }
    socket.bind(&address.into())?;
    socket.listen(128)?;
    Ok(socket.into())
}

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
    fn station_ua_accepts_both_families_on_one_port_when_available() -> io::Result<()> {
        use std::{net::TcpStream, time::Duration};
        let listener = opcua(0)?;
        let local = listener.local_addr()?;
        assert!(local.ip().is_unspecified());
        let connect = |ip| {
            let client = TcpStream::connect_timeout(
                &SocketAddr::new(ip, local.port()),
                Duration::from_secs(2),
            )?;
            let (peer, _) = listener.accept()?;
            assert_eq!(peer.peer_addr()?.port(), client.local_addr()?.port());
            Ok::<_, io::Error>(())
        };
        connect(Ipv4Addr::LOCALHOST.into())?;
        if TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).is_ok() {
            assert!(local.is_ipv6());
            connect(Ipv6Addr::LOCALHOST.into())?;
        }
        Ok(())
    }

    #[test]
    fn station_cannot_claim_an_occupied_ipv4_port() -> io::Result<()> {
        for ip in [Ipv4Addr::UNSPECIFIED, Ipv4Addr::LOCALHOST] {
            let other = TcpListener::bind((ip, 0))?;
            let port = other.local_addr()?.port();
            assert!(opcua(port).is_err(), "occupied {ip}:{port}");
            drop(other);
            let owner = opcua(port)?;
            assert_eq!(owner.local_addr()?.port(), port);
        }
        Ok(())
    }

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
