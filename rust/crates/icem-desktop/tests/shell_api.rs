mod support;
use icem_desktop::Model;
use icem_web::{
    proto,
    shell::{Layer, LogCommand, Operation, Request, Response, Selection},
};
use serde_json::json;
fn status() -> proto::HostStatus {
    proto::HostStatus {
        layers: Some(proto::LayerState::default()),
        zones: (1..=3)
            .map(|kind| proto::ZoneHealth {
                kind,
                ..Default::default()
            })
            .collect(),
        ..Default::default()
    }
}
#[test]
fn reconnect_requires_new_protocol_get_and_ignores_old_fifo_replies() {
    use icem_web::protocol_control::{Command, Protocol, Reply, Status};
    let state = Status {
        configured: true,
        enabled: true,
        running: false,
        error: String::new(),
    };
    let reply = Reply {
        ok: true,
        mqtt: state.clone(),
        opcua: state.clone(),
        opcda: state,
    };
    let set = Command::Set {
        protocol: Protocol::Mqtt,
        enabled: false,
    };
    // This ACK is valid for the old session. Only invalidation may discard it.
    let mut ack = reply.clone();
    ack.mqtt.enabled = false;
    assert!(ack.validate(set).is_ok());
    for failed in [Operation::Status, Operation::Console, Operation::Autostart] {
        let mut model = Model::default();
        model.apply_host(Operation::Status, Response::status(status()));
        model.protocols.submitted(Command::Get);
        model.apply_host(Operation::Protocols, Ok(Response::Protocols(reply.clone())));
        assert!(model.protocols.can_submit(set));
        model.protocols.submitted(Command::Get);
        model.protocols.submitted(set);
        model.apply_host(failed, Err("disconnect".into()));
        model.apply_host(Operation::Status, Response::status(status()));
        assert!(model.connected && !model.protocols.can_submit(set));
        model.apply_host(Operation::Protocols, Ok(Response::Protocols(reply.clone())));
        assert!(!model.protocols.fresh);
        model.apply_host(Operation::Protocols, Ok(Response::Protocols(ack.clone())));
        assert_eq!(model.protocols.reply.as_ref(), Some(&reply));
        assert!(!model.protocols.can_submit(set));
        assert!(model.protocols.can_submit(Command::Get));
        model.protocols.submitted(Command::Get);
        model.apply_host(Operation::Protocols, Ok(Response::Protocols(reply.clone())));
        assert!(model.protocols.can_submit(set));
        let display = icem_desktop::protocol_view::display(
            icem_desktop::protocol_view::CONTROLS[1],
            model.protocols.state(Protocol::Mqtt),
            model.connected && model.protocols.fresh,
            false,
        );
        assert!(display.on);
        assert_eq!(display.detail, "Включён, не работает");
        assert_eq!(
            set,
            Command::Set {
                protocol: Protocol::Mqtt,
                enabled: !display.on
            }
        );
    }
}
#[test]
fn malformed_status_cannot_confirm_connection_or_freshness() {
    let mut model = Model::default();
    model.apply_host(
        Operation::Status,
        Response::status(proto::HostStatus::default()),
    );
    assert!(!model.connected);
    for bad in [
        proto::HostStatus::default(),
        proto::HostStatus {
            zones: vec![],
            ..status()
        },
        proto::HostStatus {
            zones: vec![
                proto::ZoneHealth {
                    kind: 1,
                    ..Default::default()
                };
                3
            ],
            ..status()
        },
    ] {
        model.apply_host(Operation::Status, Response::status(status()));
        assert!(model.connected);
        model.host_logs.fresh = true;
        model.boot_ready = true;
        model.apply_host(Operation::Status, Response::status(bad));
        assert!(!model.connected);
        assert!(!model.host_logs.fresh);
        assert!(!model.boot_ready);
        assert!(model.host.is_some(), "retain last-known truth");
    }
    model.apply_host(
        Operation::Status,
        Ok(Response::Prefs(proto::UiPrefs::default())),
    );
    assert!(!model.connected);
}
#[test]
fn invalid_parameters_are_rejected_before_transport() -> Result<(), String> {
    for bad in [i32::MIN, -1, 0, 5, i32::MAX] {
        assert!(Layer::try_from(bad).is_err());
    }
    for value in 1..=4 {
        assert_eq!(
            proto::LayerKind::from(Layer::try_from(value)?) as i32,
            value
        );
    }
    for bad in [
        vec![0],
        vec![3],
        vec![5],
        vec![600],
        vec![u16::MAX],
        vec![4; 299],
    ] {
        assert!(Selection::new(bad).is_err());
    }
    assert_eq!(
        Selection::new((4..600).step_by(2).collect())?
            .addresses()
            .len(),
        298
    );
    assert!(matches!(
        LogCommand::SetEnabled(false),
        icem_logging::Command::SetEnabled(false)
    ));
    Ok(())
}
#[test]
fn all_shell_operations_have_distinct_checked_response_pairs() -> Result<(), String> {
    let pairs = [
        (Request::Status, Response::status(status())?),
        (Request::Prefs, Response::Prefs(proto::UiPrefs::default())),
        (
            Request::Theme(true),
            Response::Theme(proto::UiPrefs { theme_light: true }),
        ),
        (
            Request::Layer(Layer::Modbus),
            Response::Layer(proto::LayerState::default()),
        ),
        (
            Request::Console(true),
            Response::Console(status().try_into()?),
        ),
        (
            Request::Autostart(false),
            Response::Autostart(status().try_into()?),
        ),
        (
            Request::Navigate,
            Response::Navigate(proto::NavigateUiResponse::default()),
        ),
        (
            Request::Boot,
            Response::Boot(icem_web::shell::BootBatch {
                stages: vec![],
                reset: true,
            }),
        ),
        (
            Request::Metrics,
            Response::Metrics(proto::MetricsSample {
                timestamp_utc: Some(Default::default()),
                ..Default::default()
            }),
        ),
        (
            Request::Dashboard(Selection::new(vec![])?),
            Response::Dashboard(Box::new(support::response(json!({})))),
        ),
        (
            Request::Logs(LogCommand::Get),
            Response::Logs(Err(icem_logging::ControlError::rejected("unavailable"))),
        ),
        (
            Request::LocalLogs(LogCommand::Clear),
            Response::LocalLogs(Err(icem_logging::ControlError::rejected("unavailable"))),
        ),
    ];
    let mut seen = std::collections::HashSet::new();
    for (request, reply) in pairs {
        assert_eq!(request.operation(), reply.operation());
        assert!(seen.insert(format!("{:?}", request.operation())));
        Model::default().apply_host(request.operation(), Ok(reply));
    }
    assert_eq!(seen.len(), 12);
    Ok(())
}
#[test]
fn boot_reset_stale_metrics_and_unknown_consume_preserve_semantics() {
    let mut m = Model::default();
    let batch = |id: &str, completed| {
        Response::Boot(icem_web::shell::BootBatch {
            stages: vec![proto::BootStage {
                ordinal: 1,
                id: id.into(),
                completed,
                ..Default::default()
            }],
            reset: true,
        })
    };
    m.apply_host(Operation::Boot, Ok(batch("ready", true)));
    assert!(m.boot_ready);
    m.apply_host(Operation::Boot, Ok(batch("ini", false)));
    assert!(!m.boot_ready);
    assert_eq!(m.boot_stages.len(), 1);
    m.apply_host(Operation::Boot, Err("stream EOF".into()));
    assert!(m.boot_stages.is_empty());
    m.apply_host(
        Operation::Metrics,
        Ok(Response::Metrics(proto::MetricsSample {
            timestamp_utc: Some(Default::default()),
            deltas: vec![proto::RegisterDelta {
                addr: 4,
                value: Some(proto::register_delta::Value::Int32Value(42)),
            }],
            ..Default::default()
        })),
    );
    m.apply_host(Operation::Metrics, Err("stream EOF".into()));
    assert_eq!(m.dashboard.metrics[&4].value, "42");
    assert_eq!(m.dashboard.metrics[&4].at, 0);
    assert!(m.dashboard.metrics_error.is_some());
    m.apply_host(Operation::Navigate, Err("lost reply".into()));
    assert!(m.navigation.is_none());
    assert!(m.note.contains("результат неизвестен"));
}
#[test]
fn shell_close_discards_queued_mutations_and_finishes_started_work()
-> Result<(), Box<dyn std::error::Error>> {
    use std::{
        sync::{
            Arc, Mutex,
            atomic::{AtomicUsize, Ordering},
            mpsc,
        },
        time::Duration,
    };
    struct Port {
        started: mpsc::Sender<()>,
        release: Mutex<mpsc::Receiver<()>>,
        calls: Arc<AtomicUsize>,
    }
    impl icem_desktop::host::Port for Port {
        fn request(&self, request: Request) -> Result<Response, String> {
            assert!(matches!(request, Request::Console(true)));
            self.calls.fetch_add(1, Ordering::AcqRel);
            self.started.send(()).map_err(|e| e.to_string())?;
            self.release
                .lock()
                .map_err(|e| e.to_string())?
                .recv_timeout(Duration::from_secs(2))
                .map_err(|e| e.to_string())?;
            Ok(Response::Console(status().try_into()?))
        }
    }
    let (started, began) = mpsc::channel();
    let (release, gate) = mpsc::channel();
    let calls = Arc::new(AtomicUsize::new(0));
    let (bridge, completion) = icem_desktop::host::start(Arc::new(Port {
        started,
        release: Mutex::new(gate),
        calls: calls.clone(),
    }))?;
    bridge.send(Request::Console(true))?;
    began.recv_timeout(Duration::from_secs(2))?;
    bridge.send(Request::Autostart(true))?;
    drop(bridge);
    release.send(())?;
    completion.finish()?;
    assert_eq!(calls.load(Ordering::Acquire), 1);
    Ok(())
}

#[test]
fn dashboard_status_display_uses_latest_acknowledged_host_and_retains_last_known_on_fault() {
    let mut model = Model::default();
    let unknown = model.host_display();
    assert!(!unknown.bus_open && !unknown.addin_alive);
    assert_eq!(unknown.zones[0].age_ms, "—");
    assert_eq!(unknown.modbus, "—");
    let mut first = status();
    first.bus_open = true;
    first.addin_alive = true;
    first.zones[0].active = true;
    first.zones[0].age_ms = 12;
    first.zones[1].age_ms = 34;
    first.zones[2].age_ms = 56;
    first.layers = Some(proto::LayerState {
        modbus: true,
        web: false,
        sniffer: true,
        opc_da: false,
        last_error: "probe error".into(),
        ..Default::default()
    });
    model.apply_host(Operation::Status, Response::status(first));
    let display = model.host_display();
    assert!(display.bus_open && display.addin_alive);
    assert!(display.zones[0].active);
    assert!(!display.zones[1].active);
    assert_eq!(display.zones.map(|z| z.age_ms), ["12", "34", "56"]);
    assert_eq!(
        (display.modbus, display.web, display.sniffer, display.opc_da),
        ("вкл".into(), "выкл".into(), "вкл".into(), "—".into())
    );
    assert_eq!(display.last_error, "probe error");
    let mut second = status();
    second.zones[2].age_ms = 99;
    model.apply_host(Operation::Status, Response::status(second));
    assert!(!model.host_display().bus_open);
    assert_eq!(model.host_display().zones[2].age_ms, "99");
    model.apply_host(Operation::Status, Err("disconnected".into()));
    assert!(!model.connected);
    assert_eq!(model.host_display().zones[2].age_ms, "99");
}

#[test]
fn failed_startup_plan_save_keeps_the_running_protocol_visible_and_controllable() {
    use icem_desktop::protocol_view::{CONTROLS, display};
    use icem_web::protocol_control::{Command, Protocol, Reply, Status};
    let mut model = Model::default();
    model.apply_host(Operation::Status, Response::status(status()));
    let off = Status {
        configured: true,
        enabled: false,
        running: false,
        error: String::new(),
    };
    let mut reply = Reply {
        ok: true,
        mqtt: off.clone(),
        opcua: off.clone(),
        opcda: off,
    };
    model.protocols.submitted(Command::Get);
    model.apply_host(Operation::Protocols, Ok(Response::Protocols(reply.clone())));
    let enable = Command::Set {
        protocol: Protocol::OpcDa,
        enabled: true,
    };
    assert!(model.protocols.can_submit(enable));
    model.protocols.submitted(enable);
    reply.ok = false;
    reply.opcda.enabled = true;
    reply.opcda.running = true;
    reply.opcda.error = "Runtime changed, startup plan not saved: conflict".into();
    model.apply_host(Operation::Protocols, Ok(Response::Protocols(reply)));
    assert_eq!(model.host_display().opc_da, "работает");
    let control = display(
        CONTROLS[2],
        model.protocols.state(Protocol::OpcDa),
        model.connected && model.protocols.fresh,
        model.protocols.mutation.is_some(),
    );
    assert!(control.on && control.actionable);
    assert!(control.detail.contains("startup plan not saved"));
    assert!(!model.protocols.note.is_empty());
}

#[test]
fn dashboard_uses_live_ua_da_and_mqtt_states_instead_of_the_legacy_flag() {
    use icem_web::protocol_control::{Command, Reply, Status};
    let mut model = Model::default();
    let mut startup = status();
    startup.layers = Some(proto::LayerState {
        opc_da: true,
        ..Default::default()
    });
    model.apply_host(Operation::Status, Response::status(startup));
    let state = |enabled, running| Status {
        configured: true,
        enabled,
        running,
        error: String::new(),
    };
    let mut reply = Reply {
        ok: true,
        opcua: state(true, true),
        opcda: state(false, false),
        mqtt: state(false, false),
    };
    model.protocols.submitted(Command::Get);
    model.protocols.apply(Ok(reply.clone()));
    let initial = model.host_display();
    assert_eq!(initial.opc_ua, "работает");
    assert_eq!(initial.opc_da, "выкл");
    assert_eq!(initial.mqtt, "выкл");
    reply.opcda = state(true, true);
    reply.opcua.error = "bind failed".into();
    reply.opcua.enabled = false;
    reply.opcua.running = false;
    reply.mqtt = state(true, false);
    model.protocols.submitted(Command::Get);
    model.protocols.apply(Ok(reply));
    let live = model.host_display();
    assert_eq!(live.opc_ua, "ошибка");
    assert_eq!(live.opc_da, "работает");
    assert_eq!(live.mqtt, "нет связи");
    model.apply_host(Operation::Status, Err("pipe closed".into()));
    assert_eq!(model.host_display().opc_da, "—");
}
