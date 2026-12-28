#![forbid(unsafe_code)]
//! Windows station Host and explicit diagnostic sources.
use icem_bus::Snapshot;
use icem_config::IniOptions;
use icem_core::{Freshness, SnapshotOrigin, SnapshotRead, SnapshotSource, SourceError};
use icem_platform_windows::sniffer::{Capture, SystemCapture};
use icem_protocols::modbus::{MirrorInput, RegisterBank};
use icem_transport::modbus_tcp::ServerOptions;
use icem_web::{BusReply, HostLayers, WebState};
use std::io::Read;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

// CLI retains stdout/exit semantics. Service diagnostics feed a bounded screen
// transcript; redirected stderr is best effort after process-local detachment.
macro_rules! diagnostic {
    ($($argument:tt)*) => {{
        let message = format!($($argument)*);
        #[cfg(windows)]
        icem_windows_native::console_diagnostic(&message);
        let _ = std::io::Write::write_fmt(&mut std::io::stderr(), format_args!("{message}\n"));
    }};
}
mod acquisition;
#[cfg(windows)]
mod cli;
mod config_object;
mod consumers;
mod layers;
mod modbus_consumer;
mod mqtt_consumer;
mod opc_da_consumer;
mod opcua_consumer;
mod optional_consumers;
mod protocol_plan;
mod protocol_requests;
mod station_network;
mod web_consumer;
#[cfg(windows)]
mod windows;

enum Input {
    Fixture(PathBuf),
    Live {
        path: PathBuf,
        map: String,
        mutex: String,
    },
}
struct Options {
    input: Input,
    bind: SocketAddr,
    duration: Option<Duration>,
    tick: Duration,
    total: u16,
    modbus_on: bool,
    web: Option<SocketAddr>,
    web_on: bool,
    opc_da: bool,
    protocol_plan: Option<protocol_plan::Plan>,
    set_as_default: bool,
    theme: PathBuf,
    registry: Option<PathBuf>,
    rpc_pipe: Option<String>,
    tray_icon: Option<PathBuf>,
    station: Option<(PathBuf, IniOptions)>,
    sniffer_adapter: Option<String>,
    mqtt: Option<mqtt_consumer::Config>,
    opcua: Option<opcua_consumer::Config>,
    opc_da_config: Option<opc_da_consumer::Config>,
}
fn options() -> Result<Options, String> {
    let mut args = std::env::args().skip(1);
    let mut fixture = None;
    let mut live = None;
    let mut config = None;
    let mut map = None;
    let mut mutex = None;
    let mut bind = None;
    let mut duration = 10_000;
    let mut duration_explicit = false;
    let mut autostart = std::env::args_os().len() == 1;
    let mut web_port = None;
    let mut web_bind = None;
    let mut theme = None;
    let mut registry = None;
    let mut rpc_pipe = None;
    let mut tray_icon = None;
    let mut sniffer_adapter = None;
    let mut mqtt = None;
    let mut opcua = None;
    let mut opc_da_config = None;
    let mut plan_path = None;
    while let Some(key) = args.next() {
        if key == "--autostart" {
            autostart = true;
            continue;
        }
        let value = args.next().ok_or("each option requires a value")?;
        match key.as_str() {
            "--modbus-fixture" => fixture = Some(PathBuf::from(value)),
            "--bus-live" => live = Some(PathBuf::from(value)),
            "--station-config" => config = Some(PathBuf::from(value)),
            "--ini" => {
                config = Some(PathBuf::from(value));
                autostart = true;
            }
            "--port" => {
                web_port = Some(value.parse::<u16>().map_err(|_| "invalid web port")?);
                autostart = true;
            }
            "--bus-map" => map = Some(value),
            "--bus-mutex" => mutex = Some(value),
            "--protocol-plan" => {
                if plan_path.replace(PathBuf::from(value)).is_some() {
                    return Err("duplicate --protocol-plan".into());
                }
            }
            "--bind" => {
                if bind.is_some() {
                    return Err("duplicate --bind".into());
                }
                bind = Some(
                    value
                        .parse::<SocketAddr>()
                        .map_err(|_| "invalid socket address")?,
                )
            }
            "--web-bind" => {
                web_bind = Some(
                    value
                        .parse::<SocketAddr>()
                        .map_err(|_| "invalid web address")?,
                )
            }
            "--theme-file" => theme = Some(PathBuf::from(value)),
            "--tray-icon" => tray_icon = Some(PathBuf::from(value)),
            "--rpc-pipe" => rpc_pipe = Some(value),
            "--registry" => registry = Some(PathBuf::from(value)),
            "--sniffer-adapter" => sniffer_adapter = Some(value),
            "--opc-da-config" => {
                if opc_da_config.is_some() {
                    return Err("duplicate --opc-da-config".into());
                }
                opc_da_config = Some(opc_da_consumer::Config::load(std::path::Path::new(&value))?);
            }
            "--opcua-config" => {
                if opcua.is_some() {
                    return Err("duplicate --opcua-config".into());
                }
                opcua = Some(opcua_consumer::Config::load(std::path::Path::new(&value))?);
            }
            "--mqtt-config" => {
                if mqtt.is_some() {
                    return Err("duplicate --mqtt-config".into());
                }
                mqtt = Some(mqtt_consumer::Config::load(std::path::Path::new(&value))?);
            }
            "--duration-ms" => {
                duration = value.parse().map_err(|_| "invalid duration")?;
                duration_explicit = true;
            }
            _ => return Err(format!("unknown option: {key}")),
        }
    }
    if autostart {
        if fixture.is_some() || live.is_some() {
            return Err("--autostart requires station config".into());
        }
        if !duration_explicit {
            duration = 0;
        }
        if tray_icon.is_none() {
            tray_icon = Some(
                icem_platform_windows::application_asset("iCemDataMonitor.ico")
                    .map_err(|error| error.to_string())?,
            );
        }
    }
    if usize::from(fixture.is_some())
        + usize::from(live.is_some())
        + usize::from(config.is_some() || autostart)
        != 1
    {
        return Err("choose exactly one of --modbus-fixture, --bus-live, --station-config".into());
    }
    if plan_path.is_some() && !(autostart || config.is_some()) {
        return Err("--protocol-plan requires a station configuration".into());
    }
    let mut protocol_plan = plan_path.map(protocol_plan::Plan::load).transpose()?;
    let settings = if autostart || config.is_some() {
        let paths = match config.take() {
            Some(path) => icem_config::StationPaths::explicit(path),
            None => icem_config::StationPaths::installed().map_err(|e| e.to_string())?,
        };
        let loaded = paths.load().map_err(|e| e.to_string())?;
        if let Some(note) = loaded.note {
            diagnostic!("{note}");
        }
        config = Some(loaded.path);
        loaded.options
    } else {
        IniOptions::default()
    };
    let has_config = config.is_some();
    // Explicit deployments are self-contained. In particular a missing secure
    // profile in an explicit plan must never open the anonymous station endpoint.
    let mut opc_da = settings.opcda_on == 1 || (!has_config && opc_da_config.is_some());
    if let Some(ini) = config.as_deref()
        && protocol_plan.is_none()
        && opcua.is_none()
        && mqtt.is_none()
        && opc_da_config.is_none()
    {
        let plan = protocol_plan::Plan::station(ini, opc_da)?;
        opc_da = plan.allows(optional_consumers::Protocol::OpcDa);
        protocol_plan = Some(plan);
        opcua = Some(opcua_consumer::Config::station(4840));
        mqtt = Some(mqtt_consumer::Config::station());
    }
    let web_on = !has_config || settings.web_on == 1 || web_port.is_some() || web_bind.is_some();
    let web = web_bind.or_else(|| {
        (has_config && web_on).then(|| {
            SocketAddr::from((
                if settings.web_remote_on == 1 {
                    [0, 0, 0, 0]
                } else {
                    [127, 0, 0, 1]
                },
                web_port.unwrap_or(settings.web_port as u16),
            ))
        })
    });
    if web.is_some_and(|x| !x.ip().is_loopback()) && settings.web_remote_on != 1 {
        return Err("non-loopback web binding requires web_remote_on=1 in station config".into());
    }
    let theme = theme.unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("PROGRAMDATA").unwrap_or_else(|| r"C:\ProgramData".into()))
            .join("Halliburton/iCem/DataMonitoring/ui-theme")
    });
    let input = if let Some(path) = fixture {
        if map.is_some() || mutex.is_some() {
            return Err("bus names require a live source".into());
        }
        Input::Fixture(path)
    } else {
        Input::Live {
            path: live.unwrap_or_else(|| PathBuf::from(&settings.mmf_path)),
            map: map.unwrap_or_else(|| settings.mmf_name.clone()),
            mutex: mutex.unwrap_or_else(|| icem_platform_windows::BUS_MUTEX.into()),
        }
    };
    let port = if has_config {
        u16::try_from(settings.modbus_port).map_err(|_| "invalid config port")?
    } else {
        1502
    };
    let bind = station_network::modbus(has_config, port, bind)?;
    if duration > 3_600_000 {
        return Err("duration must be 0..3600000 ms (0 = until lifecycle stop)".into());
    }
    Ok(Options {
        input,
        bind,
        duration: (duration != 0).then(|| Duration::from_millis(duration)),
        tick: Duration::from_millis(
            u64::try_from(settings.modbus_tick_ms).map_err(|_| "invalid tick")?,
        ),
        total: u16::try_from(settings.total).map_err(|_| "invalid config total")?,
        modbus_on: !has_config || settings.modbus_on == 1,
        web,
        web_on,
        opc_da,
        protocol_plan,
        set_as_default: settings.ui_set_as_default == 1,
        theme,
        registry,
        rpc_pipe: rpc_pipe.or_else(|| tray_icon.as_ref().map(|_| "iCemDataMonitor.Host".into())),
        tray_icon,
        station: config.map(|path| (path, settings)),
        sniffer_adapter,
        mqtt,
        opcua,
        opc_da_config: match opc_da_config {
            Some(config) => Some(config),
            None if has_config => Some(opc_da_consumer::Config::installed()),
            None => None,
        },
    })
}
struct Fixture(Arc<Snapshot>);
impl SnapshotSource for Fixture {
    fn snapshot(&mut self) -> Result<SnapshotRead, SourceError> {
        Ok(SnapshotRead {
            snapshot: self.0.clone(),
            freshness: Freshness::Fresh,
            origin: SnapshotOrigin::Captured,
        })
    }
}
fn source(input: Input) -> Result<Box<dyn SnapshotSource>, Box<dyn std::error::Error>> {
    match input {
        Input::Fixture(path) => {
            let file = std::fs::File::open(path)?;
            let maximum = 64 + 2 * u64::from(u16::MAX);
            if file.metadata()?.len() > maximum {
                return Err("fixture exceeds Bus v5 maximum".into());
            }
            let mut bytes = Vec::new();
            file.take(maximum + 1).read_to_end(&mut bytes)?;
            Ok(Box::new(Fixture(Arc::new(Snapshot::decode(&bytes)?))))
        }
        Input::Live { path, map, mutex } => live_source(path, map, mutex),
    }
}
#[cfg(windows)]
fn live_source(
    path: PathBuf,
    map: String,
    mutex: String,
) -> Result<Box<dyn SnapshotSource>, Box<dyn std::error::Error>> {
    Ok(Box::new(icem_platform_windows::WindowsBusReader::new(
        path, map, mutex,
    )))
}
#[cfg(not(windows))]
fn live_source(
    _: PathBuf,
    _: String,
    _: String,
) -> Result<Box<dyn SnapshotSource>, Box<dyn std::error::Error>> {
    Err("live station bus requires Windows named mappings/mutex".into())
}
fn refresh(
    reader: &acquisition::Reader,
    bank: &Mutex<RegisterBank>,
    previous: &mut Option<SourceError>,
    logs: &mut icem_logging::Logs,
) -> Result<BusReply, Box<dyn std::error::Error>> {
    let (reply, error) = reader.reply()?;
    let read = &reply.read;
    if *previous != error {
        diagnostic!(
            "Bus state: {}",
            match error {
                Some(error) => format!("{error:?}"),
                None => "recovered".into(),
            }
        );
        logs.record_file("data-bus.log", &format!("Bus state: {error:?}"));
        *previous = error;
    }
    let mut bank = bank.lock().map_err(|_| "register mirror lock poisoned")?;
    bank.tick(match &read {
        Some(read) if read.freshness == Freshness::Fresh => MirrorInput::Fresh(&read.snapshot),
        Some(read) => MirrorInput::LastGood(&read.snapshot),
        None => MirrorInput::Unavailable,
    });
    Ok(reply)
}
fn run<D: icem_platform_windows::console::Device>(
    mut options: Options,
    boot: icem_web::BootStages,
    logs: &mut icem_logging::Logs,
    console: &mut icem_platform_windows::console::Controller<D>,
    #[cfg(windows)] identity: &icem_platform_windows::HostIpcIdentity,
) -> Result<bool, Box<dyn std::error::Error>> {
    #[cfg(not(windows))]
    if options.tray_icon.is_some() {
        return Err("Host tray requires Windows".into());
    }
    #[cfg(windows)]
    let mut restart = false;
    #[cfg(not(windows))]
    let restart = false;
    #[cfg(windows)]
    let web_url = format!(
        "http://127.0.0.1:{}",
        options.web.map_or(8090, |a| a.port())
    );
    boot.begin("composition", "композиция")?;
    let input = options.input;
    let mut acquisition =
        acquisition::Acquisition::start(move || source(input).map_err(|e| e.to_string()))?;
    let reader = acquisition.reader();
    let _publication = acquisition.snapshot_reader();
    let bank = Arc::new(Mutex::new(
        RegisterBank::new(options.total).map_err(|error| format!("{error:?}"))?,
    ));
    let mut last_error = None;
    let first = refresh(&reader, &bank, &mut last_error, logs)?;
    boot.complete("composition", None)?;
    boot.begin("layers", "слои")?;
    let mut consumers = consumers::Registry::new();
    let mut optional = optional_consumers::OptionalConsumers::new(
        options.mqtt.take(),
        options.opcua.take(),
        options.opc_da_config.take(),
        acquisition.snapshot_reader(),
    );
    if let Some(warning) = optional.start_configured(&mut consumers, |protocol| {
        (protocol != optional_consumers::Protocol::OpcDa || options.opc_da)
            && options
                .protocol_plan
                .as_ref()
                .is_none_or(|plan| plan.allows(protocol))
    })? {
        logs.record(&warning);
        diagnostic!("{warning}");
    }
    let (server_slot, modbus_handle) = modbus_consumer::start(
        modbus_consumer::Config {
            address: options.bind,
            enabled: options.modbus_on,
            options: ServerOptions::default(),
        },
        Arc::clone(&bank),
    )?;
    consumers
        .register(consumers::ConsumerId("modbus"), Box::new(modbus_handle))
        .map_err(|_| "duplicate or full consumer registration")?;
    let server = server_slot.lock().map_err(|_| "Modbus slot poisoned")?;
    diagnostic!(
        "DEVELOPMENT HOST; full Host/UI acceptance pending. Modbus {}",
        server
            .as_ref()
            .map(|server| server.local_addr().to_string())
            .unwrap_or_else(|| "disabled by config".into())
    );
    let (names, registry_loaded) = match options.registry {
        Some(path) => (icem_web::registry::load_names(&path)?, true),
        None => {
            let path = std::env::current_exe()?
                .parent()
                .ok_or("missing exe directory")?
                .join("templates/variable_registry.json");
            match icem_web::registry::load_names(&path) {
                Ok(names) => (names, true),
                Err(error) => {
                    if options.web.is_some() {
                        diagnostic!("registry unavailable: {error}; sensor names remain null");
                    }
                    (Default::default(), false)
                }
            }
        }
    };
    // A configured but disabled owner can be started by Shell without opening Npcap at boot.
    // Fixture-only runs never silently open a physical capture device.
    let capture_started = Instant::now();
    let sniffer_plan = options
        .station
        .as_ref()
        .is_none_or(|(_, settings)| settings.lansniffer_on == 1);
    let mut sniffer = (registry_loaded
        && (options.station.is_some() || options.sniffer_adapter.is_some()))
    .then(|| {
        Capture::new(
            SystemCapture::default(),
            options.sniffer_adapter,
            sniffer_plan,
        )
    });
    if let Some(capture) = sniffer.take() {
        let path = std::env::current_exe()?
            .with_file_name("templates")
            .join("lantable_registry.json");
        sniffer = Some(
            match icem_platform_windows::sniffer_catalog::Catalog::load(&path) {
                Ok(catalog) => capture.with_catalog(catalog),
                Err(error) => {
                    logs.record(&format!("Host decode catalog unavailable: {error}"));
                    diagnostic!("Host decode catalog unavailable: {error}");
                    capture
                }
            },
        );
    }
    if let Some(capture) = &mut sniffer {
        capture.poll(capture_started.elapsed());
    }
    let (mut web, requests) = WebState::new(
        HostLayers {
            modbus_bound: server.is_some(),
            modbus_port: options.bind.port(),
            web: options.web_on,
            opc_da: options.opc_da,
            set_as_default: options.set_as_default,
            ..HostLayers::default()
        },
        options.theme,
        names,
    );
    if options.rpc_pipe.is_some() {
        web.enable_desktop_history();
    }
    web.attach_boot(boot.clone());
    #[cfg(windows)]
    web.attach_navigation(Arc::new(windows::ShellSignals));
    let console_requests = web.enable_console_control();
    let layer_requests = web.enable_layer_control();
    let protocol_requests = web.enable_protocol_control();
    let mut control = protocol_requests::Control::default();
    let log_requests = web.enable_log_control();
    layers::publish_sniffer(&sniffer, &web)?;
    web.observe(&first);
    boot.complete("layers", None)?;
    boot.begin("web", "веб-сервер")?;
    let (web_slot, web_handle) = web_consumer::start(
        web_consumer::Config {
            address: options.web,
        },
        web.clone(),
    )?;
    consumers
        .register(consumers::ConsumerId("web"), Box::new(web_handle))
        .map_err(|_| "duplicate or full consumer registration")?;
    let web_address = web_slot
        .lock()
        .map_err(|_| "Web slot poisoned")?
        .as_ref()
        .map(|server| server.local_addr());
    if let Some(address) = web_address {
        diagnostic!("Web http://{}", address);
    }
    boot.complete("web", None)?;
    boot.begin("ipc", "локальный канал и lifecycle")?;
    #[cfg(windows)]
    let pipe_server = options
        .rpc_pipe
        .as_deref()
        .map(|name| icem_web::LocalRpcServer::bind(name, web.clone()))
        .transpose()?;
    #[cfg(windows)]
    let mut lifecycle = options
        .rpc_pipe
        .as_ref()
        .map(|_| windows::Lifecycle::new(options.tray_icon.clone(), identity))
        .transpose()?;
    #[cfg(not(windows))]
    if options.rpc_pipe.is_some() {
        return Err("local Host gRPC pipe requires Windows".into());
    }
    console.rearm()?;
    boot.complete("ipc", None)?;
    boot.begin("ready", "готовность")?;
    boot.complete("ready", Some("READY"))?;
    logs.record(&format!(
        "READY modbus={} web=:{} bus={}",
        if options.modbus_on {
            if server.is_some() { "bound" } else { "failed" }
        } else {
            "off"
        },
        web_address.map_or(0, |address| address.port()),
        if first.is_open { "open" } else { "closed" }
    ));
    drop(server);
    diagnostic!(
        "Consumers: modbus={:?} web={:?} mqtt={:?} opcua={:?} opc-da={:?}",
        consumers.status(consumers::ConsumerId("modbus")),
        consumers.status(consumers::ConsumerId("web")),
        consumers.status(consumers::ConsumerId("mqtt")),
        consumers.status(consumers::ConsumerId("opcua")),
        consumers.status(consumers::ConsumerId("opc-da"))
    );
    let started = Instant::now();
    let mut mirror_due = started + options.tick;
    let mut health_due = started;
    while options
        .duration
        .is_none_or(|limit| started.elapsed() < limit)
    {
        if console.take_stop() {
            logs.record("Ctrl+C: graceful Host stop requested");
            break;
        }
        if let Some(capture) = &mut sniffer {
            let now = capture_started.elapsed();
            capture.poll(now);
            if let Some(witness) = capture.take_witness(now) {
                logs.record(&witness);
                diagnostic!("{witness}");
            }
        }
        layers::publish_sniffer(&sniffer, &web)?;
        #[cfg(windows)]
        if let Some(lifecycle) = &lifecycle
            && let Some(action) = lifecycle.poll()?
        {
            use windows::Action;
            let result: Result<(), Box<dyn std::error::Error>> = match action {
                Action::Panel => {
                    windows::open_panel(options.rpc_pipe.as_deref().unwrap_or(icem_web::HOST_PIPE))
                        .map_err(Into::into)
                }
                Action::Web if web_address.is_some() => {
                    windows::open_web(&web_url).map_err(Into::into)
                }
                Action::Web => {
                    windows::open_panel(options.rpc_pipe.as_deref().unwrap_or(icem_web::HOST_PIPE))
                        .map_err(Into::into)
                }
                Action::Console(visible) => {
                    console.set_visible(visible).map(|_| ()).map_err(Into::into)
                }
                Action::Restart => {
                    restart = true;
                    break;
                }
                Action::Close => break,
            };
            if let Err(error) = result {
                logs.record(&format!("host action: {error}"));
                diagnostic!("host action: {error}");
            }
        }
        for request in console_requests.try_iter().take(16) {
            if request.response.is_closed() {
                continue;
            }
            let result = console.set_visible(request.visible);
            match &result {
                Ok(actual) => logs.record(&format!("Console visible={actual}")),
                Err(error) => logs.record(&format!("Console failed: {error}")),
            }
            let _ = request.response.send(result);
        }
        // Bound work per poll; a queued cancelled mutation is never started.
        for request in log_requests.try_iter().take(16) {
            if request.response.is_closed() {
                continue;
            }
            let reply = logs.request(request.command);
            let _ = request.response.send(reply);
        }
        control.poll(
            &protocol_requests,
            &mut optional,
            &mut consumers,
            options
                .protocol_plan
                .as_mut()
                .filter(|_| options.set_as_default),
            |error| {
                logs.record(error);
                diagnostic!("{error}");
            },
        );
        while let Ok(request) = layer_requests.try_recv() {
            if request.response.is_closed() {
                continue;
            }
            let result = layers::toggle(
                request.layer,
                &mut *server_slot.lock().map_err(|_| "Modbus slot poisoned")?,
                options.bind,
                &bank,
                &web,
                &mut options.station,
                &mut sniffer,
            )
            .map_err(str::to_owned);
            let _ = request.response.send(result);
        }
        let now = Instant::now();
        if now >= mirror_due {
            let reply = refresh(&reader, &bank, &mut last_error, logs)?;
            web.observe(&reply);
            mirror_due = Instant::now() + options.tick;
        }
        if now >= health_due {
            let (reply, _) = reader.reply()?;
            web.probe(&reply, icem_web::utc_now_ms())?;
            health_due = Instant::now() + Duration::from_secs(1);
        }
        let mut wake = mirror_due
            .min(options.duration.map_or(mirror_due, |limit| started + limit))
            .min(Instant::now() + Duration::from_millis(50));
        wake = wake.min(health_due);
        match requests.recv_timeout(wake.saturating_duration_since(Instant::now())) {
            Ok(request) if !request.response.is_closed() => {
                let (reply, _) = reader.reply()?;
                web.observe(&reply);
                let _ = request.response.send(reply);
            }
            Ok(_) | Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    let drain = consumers.stop_all(Duration::from_secs(2));
    let acquisition_stop = acquisition.stop(acquisition::STOP_DEADLINE);
    drain?;
    acquisition_stop?;
    if let Some(capture) = &mut sniffer {
        capture.stop();
    }
    layers::publish_sniffer(&sniffer, &web)?;
    #[cfg(windows)]
    if let Some(lifecycle) = &mut lifecycle {
        lifecycle.remove_tray()?;
        lifecycle.close_shell()?;
    }
    #[cfg(windows)]
    if let Some(server) = pipe_server {
        server.stop()?;
    }
    Ok(restart)
}
#[cfg(windows)]
fn early_host_identity(
    arguments: &[String],
) -> Result<icem_platform_windows::HostIpcIdentity, String> {
    let mut args = arguments.iter();
    let mut pipe = icem_web::HOST_PIPE;
    while let Some(key) = args.next() {
        if key == "--autostart" {
            continue;
        }
        let value = args.next().ok_or("each option requires a value")?;
        if key == "--rpc-pipe" {
            pipe = value;
        }
    }
    icem_platform_windows::HostIpcIdentity::for_pipe(pipe)
}
#[cfg(all(test, windows))]
mod identity_tests {
    use super::*;

    #[test]
    fn early_identity_uses_option_pairs_and_last_pipe_without_config_io() -> Result<(), String> {
        let args = [
            "--station-config",
            "--rpc-pipe",
            "--rpc-pipe",
            "first",
            "--autostart",
            "--rpc-pipe",
            "Second",
        ]
        .map(str::to_owned);
        assert_eq!(
            early_host_identity(&args)?,
            icem_platform_windows::HostIpcIdentity::for_pipe("second")?
        );
        assert_eq!(
            early_host_identity(&[])?,
            icem_platform_windows::HostIpcIdentity::for_pipe(icem_web::HOST_PIPE)?
        );
        assert!(early_host_identity(&["--rpc-pipe".into()]).is_err());
        Ok(())
    }
}
fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    #[cfg(windows)]
    if let Some(code) = cli::dispatch(&arguments) {
        return ExitCode::from(code);
    }
    if arguments
        .iter()
        .any(|a| matches!(a.as_str(), "--help" | "-h"))
    {
        diagnostic!(
            "icem-host-dev [--autostart] [--ini PATH] [--port N] [--protocol-plan FILE]\nicem-host-dev [--start] snapshot|get main|lan|raw|header\nicem-host-dev stop|restart\nDevelopment: --modbus-fixture PATH | --bus-live PATH | --station-config PATH [--bind IP:PORT]\nOptional MQTT publisher: --mqtt-config FILE\nStation default: OPC UA :4840 Anonymous/None. Explicit profile: --opcua-config FILE\nOptional OPC DA sidecar: --opc-da-config FILE"
        );
        return ExitCode::SUCCESS;
    }
    // The existing Host mutex is acquired BEFORE any config create/copy or service I/O.
    // CLI dispatch never acquires this mutex. A losing launch cannot mutate station files.
    #[cfg(windows)]
    let identity = match early_host_identity(&arguments) {
        Ok(value) => value,
        Err(error) => {
            diagnostic!("{error}");
            return ExitCode::from(2);
        }
    };
    #[cfg(windows)]
    let singleton = match windows::singleton(&identity) {
        Ok(v) => v,
        Err(e) => {
            diagnostic!("{e}");
            return ExitCode::from(1);
        }
    };
    #[cfg(windows)]
    let _guard = match singleton.lock(Duration::ZERO) {
        Ok(Some(guard)) => guard,
        Ok(None) => {
            diagnostic!("Host is already running or starting");
            return ExitCode::from(icem_web::host_client::ALREADY_RUNNING);
        }
        Err(e) => {
            diagnostic!("{e}");
            return ExitCode::from(1);
        }
    };

    #[cfg(windows)]
    let console_device = match icem_windows_native::ConsoleControl::install_visible(
        icem_platform_windows::console::startup_visible(
            arguments.iter().any(|a| a == "--autostart"),
            std::env::var_os("ICEM_HOST_CONSOLE_VISIBLE").as_deref(),
            icem_windows_native::inherited_console_state,
        ),
    ) {
        Ok(device) => device,
        Err(error) => {
            diagnostic!("{error}");
            return ExitCode::from(1);
        }
    };
    #[cfg(not(windows))]
    let console_device = icem_platform_windows::console::Unsupported;
    let mut console = icem_platform_windows::console::Controller::new(console_device);
    let mut logs = icem_logging::Logs::installed(icem_logging::Owner::Host);
    logs.record("Host startup");
    let boot = icem_web::BootStages::default();
    if let Err(error) = boot.begin("ini", "конфигурация") {
        diagnostic!("{error}");
        return ExitCode::from(1);
    }
    let options = match options() {
        Ok(options) => options,
        Err(error) => {
            logs.record(&format!("Configuration failed: {error}"));
            diagnostic!(
                "{error}\nUsage: icem-host-dev (--modbus-fixture PATH | --bus-live PATH | --station-config PATH) [--bus-map NAME] [--bus-mutex NAME] [--bind 127.0.0.1:1502] [--duration-ms 10000] [--web-bind 127.0.0.1:8090] [--theme-file PATH] [--registry PATH] [--rpc-pipe iCemDataMonitor.Host] [--tray-icon PATH] [--mqtt-config FILE] [--opcua-config FILE] [--opc-da-config FILE]"
            );
            return ExitCode::from(2);
        }
    };
    if let Err(error) = boot.complete("ini", None) {
        diagnostic!("{error}");
        return ExitCode::from(1);
    }
    if console.take_stop() {
        logs.record("Ctrl+C: Host stopped during startup");
        return ExitCode::SUCCESS;
    }
    let result = run(
        options,
        boot,
        &mut logs,
        &mut console,
        #[cfg(windows)]
        &identity,
    );
    let restart_console_visible = console.visible();
    #[cfg(windows)]
    if let Err(error) = console.device_mut().finish() {
        logs.record(&format!("Console shutdown failed: {error}"));
        diagnostic!("{error}");
        return ExitCode::from(1);
    }
    match result {
        Ok(restart) => {
            logs.record("Host stopping");
            drop(logs);
            if restart {
                #[cfg(windows)]
                drop(_guard);
                let result = std::env::current_exe().and_then(|exe| {
                    std::process::Command::new(exe)
                        .args(std::env::args_os().skip(1))
                        .env(
                            "ICEM_HOST_CONSOLE_VISIBLE",
                            if restart_console_visible { "1" } else { "0" },
                        )
                        .spawn()
                });
                if let Err(error) = result {
                    diagnostic!("Host restart: {error}");
                    return ExitCode::from(1);
                }
            }
            ExitCode::SUCCESS
        }
        Err(error) => {
            logs.record(&format!("Host failed: {error}"));
            diagnostic!("{error}");
            ExitCode::from(1)
        }
    }
}
