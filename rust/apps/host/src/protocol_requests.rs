//! An MQTT publisher is owned before the broker accepts it. Give one pending
//! enable a bounded chance to receive CONNACK without blocking the Host loop.
use crate::{consumers::Registry, optional_consumers::OptionalConsumers, protocol_plan::Plan};
use icem_web::protocol_control::{Command, Protocol, ProtocolRequest, Reply};
use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

const MQTT_ON: Command = Command::Set {
    protocol: Protocol::Mqtt,
    enabled: true,
};
const MQTT_OFF: Command = Command::Set {
    protocol: Protocol::Mqtt,
    enabled: false,
};

#[derive(Default)]
pub struct Control {
    pending: Option<(ProtocolRequest, Instant)>,
}
impl Control {
    pub fn poll(
        &mut self,
        requests: &Receiver<ProtocolRequest>,
        owners: &mut OptionalConsumers,
        registry: &mut Registry,
        mut plan: Option<&mut Plan>,
        mut report: impl FnMut(&str),
    ) {
        let finish = |request: ProtocolRequest,
                      mut reply: Reply,
                      owners: &mut OptionalConsumers,
                      plan: Option<&mut Plan>,
                      report: &mut dyn FnMut(&str)| {
            if let Some(plan) = plan
                && let Err(error) = plan.record(request.command, &mut reply)
            {
                if let Command::Set { protocol, .. } = request.command {
                    owners.record_error(protocol, error.clone());
                }
                report(&error);
            }
            let _ = request.response.send(reply);
        };
        if let Some((request, deadline)) = self.pending.take()
            && !request.response.is_closed()
        {
            let mut reply = owners.request(registry, Command::Get);
            if reply.mqtt.running {
                finish(request, reply, owners, plan.as_deref_mut(), &mut report);
            } else if Instant::now() >= deadline || !reply.mqtt.enabled {
                reply.ok = false;
                reply.mqtt.error = "MQTT connection not confirmed. Startup plan unchanged.".into();
                let _ = request.response.send(reply);
            } else {
                self.pending = Some((request, deadline));
            }
        }
        for request in requests.try_iter().take(16) {
            if request.response.is_closed() {
                continue;
            }
            if self.pending.is_some() && request.command == MQTT_ON {
                let mut reply = owners.request(registry, Command::Get);
                reply.ok = false;
                reply.mqtt.error = "MQTT connection pending".into();
                let _ = request.response.send(reply);
                continue;
            }
            if request.command == MQTT_OFF
                && let Some((previous, _)) = self.pending.take()
            {
                let mut reply = owners.request(registry, Command::Get);
                reply.ok = false;
                reply.mqtt.error = "MQTT enable cancelled".into();
                let _ = previous.response.send(reply);
            }
            let fresh_mqtt =
                request.command == MQTT_ON && !owners.state(registry, Protocol::Mqtt).enabled;
            let reply = owners.request(registry, request.command);
            if fresh_mqtt && reply.mqtt.enabled && !reply.mqtt.running {
                self.pending = Some((request, Instant::now() + Duration::from_secs(3)));
            } else {
                finish(request, reply, owners, plan.as_deref_mut(), &mut report);
            }
        }
    }
}
