#![cfg(windows)]
use icem_web::{client, proto::*};
use std::{
    net::{TcpListener, TcpStream},
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};
struct Process(Child);
impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
#[test]
fn grpc_host_toggle_ignores_desired_state_and_stops_listener()
-> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let port = TcpListener::bind("127.0.0.1:0")?.local_addr()?;
    let pipe = format!("icem-grpc-host-{}", std::process::id());
    let fixture = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/fixtures/bus-v5-minimal.bin");
    let mut host = Process(
        Command::new(env!("CARGO_BIN_EXE_icem-host-dev"))
            .arg("--modbus-fixture")
            .arg(fixture)
            .args([
                "--bind",
                &port.to_string(),
                "--rpc-pipe",
                &pipe,
                "--duration-ms",
                "15000",
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::inherit())
            .spawn()?,
    );
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    runtime.block_on(async {
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut client = loop {
            match client::connect(&pipe).await {
                Ok(client) => break client,
                Err(e) if Instant::now() < deadline => {
                    let _ = e;
                    tokio::time::sleep(Duration::from_millis(25)).await;
                }
                Err(e) => return Err(e),
            }
        };
        let mut boot = client
            .subscribe_boot_stages(BootStreamRequest {})
            .await?
            .into_inner();
        let mut stages = Vec::new();
        while stages.len() < 64 {
            let stage = tokio::time::timeout(Duration::from_secs(3), boot.message())
                .await??
                .ok_or("boot ended before READY")?;
            let ready = stage.id == "ready" && stage.completed;
            stages.push(stage);
            if ready {
                break;
            }
        }
        assert!(stages.iter().any(|s| s.id == "ini" && s.completed));
        assert!(stages.iter().any(|s| s.id == "ready" && s.completed));
        let status = client.get_status(HostStatusRequest {}).await?.into_inner();
        assert!(status.bus_open);
        let startup_layers = status.layers.ok_or("layers missing")?;
        assert!(startup_layers.modbus_bound);
        // This fixture has no DA sidecar: this is the default plan, not proof
        // of a running OPC server or an actuator for the legacy DA RPC.
        assert!(!startup_layers.opc_da);
        // Every command is acknowledged by the Host service owner, including
        // headless demand-attach and repeated commands. GetStatus probes the HWND.
        for visible in [false, true, true, false, true, false] {
            let status = client
                .set_console_visible(SetConsoleVisibleRequest { visible })
                .await?
                .into_inner();
            assert_eq!(status.console_visible, visible);
            assert_eq!(
                client
                    .get_status(HostStatusRequest {})
                    .await?
                    .into_inner()
                    .console_visible,
                visible
            );
        }
        for expected in [false, true] {
            let layers = client
                .set_layer(LayerControlRequest {
                    layer: 1,
                    desired_state: false,
                })
                .await?
                .into_inner();
            assert_eq!(layers.modbus_bound, expected);
            assert_eq!(
                TcpStream::connect_timeout(&port, Duration::from_secs(1)).is_ok(),
                expected
            );
        }
        // Identical desired_state is ignored for Web too. OPC DA is a successful
        // external no-op in the baseline; it must not gain an actuator/toggle.
        for expected in [false, true] {
            let layers = client
                .set_layer(LayerControlRequest {
                    layer: 2,
                    desired_state: false,
                })
                .await?
                .into_inner();
            assert_eq!(layers.web, expected);
            assert!(layers.modbus_bound);
            assert!(layers.last_error.is_empty());
            let opc = client
                .set_layer(LayerControlRequest {
                    layer: 4,
                    desired_state: true,
                })
                .await?
                .into_inner();
            assert_eq!(opc.opc_da, startup_layers.opc_da);
            assert_eq!(opc.web, expected);
        }
        // Fixture-only Host has no physical capture owner. A toggle is handled
        // by the same layer queue and reports an actual unavailable state.
        let layers = client
            .set_layer(LayerControlRequest {
                layer: 3,
                desired_state: true,
            })
            .await?
            .into_inner();
        assert!(!layers.sniffer_available);
        assert!(!layers.sniffer);
        assert!(!layers.last_error.is_empty());
        Ok::<(), Box<dyn std::error::Error + Send + Sync>>(())
    })?;
    assert!(icem_windows_native::signal_existing_event(
        &icem_platform_windows::HostIpcIdentity::for_pipe(&pipe)?.shutdown
    )?);
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(code) = host.0.try_wait()? {
            assert!(code.success());
            break;
        }
        if Instant::now() >= deadline {
            return Err("Host did not exit after shutdown event".into());
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(TcpStream::connect_timeout(&port, Duration::from_secs(1)).is_err());
    Ok(())
}
