use icem_bus::{Snapshot, Zone};
use icem_protocols::modbus::{MirrorInput, RegisterBank};
use icem_transport::modbus_tcp::{ModbusServer, ServerOptions};
use std::io::{self, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream, UdpSocket};
use std::sync::{Arc, Mutex};
use std::time::Duration;

fn local_interface() -> io::Result<IpAddr> {
    // Ask the OS for the local source address without sending any datagrams.
    let route = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))?;
    route.connect((Ipv4Addr::new(192, 0, 2, 1), 9))?;
    Ok(route.local_addr()?.ip())
}

fn connect(address: SocketAddr) -> io::Result<TcpStream> {
    let timeout = Duration::from_secs(3);
    let client = TcpStream::connect_timeout(&address, timeout)?;
    client.set_read_timeout(Some(timeout))?;
    client.set_write_timeout(Some(timeout))?;
    Ok(client)
}

fn exchange(client: &mut TcpStream, request: &[u8], expected: &[u8]) -> io::Result<()> {
    let mut frame = vec![0, 1, 0, 0];
    frame.extend_from_slice(&(request.len() as u16).to_be_bytes());
    frame.extend_from_slice(request);
    client.write_all(&frame)?;
    let mut header = [0; 6];
    client.read_exact(&mut header)?;
    assert_eq!(&header[..4], &frame[..4]);
    assert_eq!(
        usize::from(u16::from_be_bytes([header[4], header[5]])),
        expected.len()
    );
    let mut reply = vec![0; expected.len()];
    client.read_exact(&mut reply)?;
    assert_eq!(reply, expected);
    Ok(())
}

fn check_reads(clients: &mut [TcpStream; 2], words: [u16; 3]) -> io::Result<()> {
    for client in clients {
        for function in [3, 4] {
            let mut expected = vec![1, function, 6];
            expected.extend(words.into_iter().flat_map(u16::to_be_bytes));
            exchange(client, &[1, function, 0, 4, 0, 3], &expected)?;
        }
    }
    Ok(())
}

#[test]
fn clients_share_modbus_writes_until_next_fresh_active_zone_tick()
-> Result<(), Box<dyn std::error::Error>> {
    let snapshot = Snapshot::decode(include_bytes!("../../../tests/fixtures/bus-v5-minimal.bin"))?;
    assert!(snapshot.zone(Zone::Com).producer_active);
    let original: [u16; 3] = snapshot.words()[4..7].try_into()?;
    let mut bank = RegisterBank::new(snapshot.register_count()).map_err(|e| format!("{e:?}"))?;
    bank.tick(MirrorInput::Fresh(&snapshot));
    let bank = Arc::new(Mutex::new(bank));
    let server = ModbusServer::bind(
        "0.0.0.0:0".parse()?,
        Arc::clone(&bank),
        ServerOptions::default(),
    )?;
    let port = server.local_addr().port();
    let loopback = IpAddr::V4(Ipv4Addr::LOCALHOST);
    let mut clients = [
        connect(SocketAddr::new(loopback, port))?,
        connect(SocketAddr::new(local_interface().unwrap_or(loopback), port))?,
    ];

    check_reads(&mut clients, original)?;
    let single = [1, 6, 0, 4, 0xab, 0xcd];
    exchange(&mut clients[0], &single, &single)?;
    check_reads(&mut clients, [0xabcd, original[1], original[2]])?;
    let multiple = [1, 16, 0, 5, 0, 2, 4, 0x12, 0x34, 0x56, 0x78];
    exchange(&mut clients[1], &multiple, &multiple[..6])?;
    check_reads(&mut clients, [0xabcd, 0x1234, 0x5678])?;

    // A fresh tick overwrites even when the producer values did not change.
    assert_eq!(&snapshot.words()[4..7], &original);
    bank.lock()
        .map_err(|_| "bank poisoned")?
        .tick(MirrorInput::Fresh(&snapshot));
    check_reads(&mut clients, original)?;
    server.stop()?;
    Ok(())
}
