//! Child-process ownership isolates COM and blocking pipes from acquisition.
mod config;
use crate::consumers::{ConsumerId, Lifecycle, Registry, Status};
pub use config::Config;
use icem_core::publication::SnapshotReader;
use icem_opc_da_codec::{Frame, READY, write_frame};
use std::{
    io::Read,
    process::{Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
type Worker = JoinHandle<Result<(), String>>;

struct Sidecar {
    child: Arc<Mutex<Process>>,
    cancel: Arc<AtomicBool>,
    worker: Option<Worker>,
    monitor: Option<Worker>,
    waited: bool,
}
pub fn start(
    registry: &mut Registry,
    id: ConsumerId,
    config: &Config,
    reader: SnapshotReader,
) -> Result<(), String> {
    if !cfg!(windows) {
        return Err("OPC DA requires Windows".into());
    }
    registry.start_owned(
        id,
        || {
            let mut command = Command::new(config.path()?);
            command.arg("--ipc-v1");
            Sidecar::launch(command)
        },
        |sidecar| sidecar.initialize(reader, config.interval, config.watchdog, thread_builder),
    )
}

fn thread_builder(name: &str) -> Result<thread::Builder, String> {
    Ok(thread::Builder::new().name(name.to_owned()))
}

impl Sidecar {
    // All operations after process creation run with an owner, including pipe
    // extraction and both thread spawns. The IPC closure never owns the watchdog.
    fn launch(mut command: Command) -> Result<Self, String> {
        let process = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|e| format!("OPC DA spawn: {e}"))?;
        Ok(Self {
            child: Arc::new(Mutex::new(Process {
                handle: process,
                terminating: false,
            })),
            cancel: Arc::new(AtomicBool::new(false)),
            worker: None,
            monitor: None,
            waited: false,
        })
    }

    fn initialize(
        &mut self,
        reader: SnapshotReader,
        interval: Duration,
        watchdog: Duration,
        builder: impl Fn(&str) -> Result<thread::Builder, String>,
    ) -> Result<(), String> {
        let (mut input, mut output) = {
            let mut child = self.child.lock().map_err(|_| "OPC DA child poisoned")?;
            (
                child
                    .handle
                    .stdin
                    .take()
                    .ok_or("OPC DA stdin unavailable")?,
                child
                    .handle
                    .stdout
                    .take()
                    .ok_or("OPC DA stdout unavailable")?,
            )
        };
        let heartbeat = Arc::new(Mutex::new(Instant::now()));
        let (ready_send, ready) = mpsc::sync_channel(1);
        let watch_beat = heartbeat.clone();
        let watch_child = self.child.clone();
        let io_cancel = self.cancel.clone();
        let (finished, completion) = mpsc::sync_channel::<()>(0);
        self.monitor = Some(
            builder("opc-da-watchdog")?
                .spawn(move || {
                    loop {
                        let expired = watch_beat
                            .lock()
                            .map_or(true, |beat| beat.elapsed() >= watchdog);
                        // The worker exclusively owns the sender. Disconnect also
                        // covers panic, or a failed spawn that drops its closure.
                        let ended =
                            matches!(completion.try_recv(), Err(mpsc::TryRecvError::Disconnected));
                        let mut child = watch_child
                            .lock()
                            .map_err(|_| "OPC DA child poisoned".to_owned())?;
                        if child.exited()? {
                            return Ok(());
                        }
                        if ended || expired {
                            child.terminate()?;
                        }
                        drop(child);
                        thread::sleep(Duration::from_millis(10));
                    }
                })
                .map_err(|e| format!("OPC DA watchdog spawn: {e}"))?,
        );
        self.worker = Some(
            builder("opc-da-ipc")?
                .spawn(move || {
                    let _finished = finished;
                    let mut ack = [0; 8];
                    let handshake = output
                        .read_exact(&mut ack)
                        .map_err(|e| format!("OPC DA ready: {e}"))
                        .and_then(|()| {
                            if &ack == READY {
                                Ok(())
                            } else {
                                Err("OPC DA invalid ready version".into())
                            }
                        });
                    let accepted = handshake.is_ok();
                    if ready_send.send(handshake).is_err() || !accepted {
                        return Ok(());
                    }
                    let result = (|| -> Result<(), String> {
                        let mut sequence = 0u64;
                        while !io_cancel.load(Ordering::Acquire) {
                            sequence =
                                sequence.checked_add(1).ok_or("OPC DA sequence exhausted")?;
                            let state = reader
                                .latest()
                                .map_err(|e| format!("OPC DA publication: {e:?}"))?;
                            // Only one encoded frame exists; a stalled child cannot queue snapshots.
                            *heartbeat.lock().map_err(|_| "OPC DA heartbeat poisoned")? =
                                Instant::now();
                            // READY/previous ACK grants receiver credit before this age sample.
                            let frame = Frame::from_publication(state, sequence, Instant::now());
                            write_frame(&mut input, &frame)
                                .map_err(|e| format!("OPC DA write: {e}"))?;
                            output
                                .read_exact(&mut ack)
                                .map_err(|e| format!("OPC DA ack: {e}"))?;
                            if u64::from_le_bytes(ack) != sequence {
                                return Err("OPC DA sequence mismatch".into());
                            }
                            // Idle interval is cancellable and does not consume watchdog budget.
                            let until = Instant::now() + interval;
                            while !io_cancel.load(Ordering::Acquire) && Instant::now() < until {
                                *heartbeat.lock().map_err(|_| "OPC DA heartbeat poisoned")? =
                                    Instant::now();
                                thread::sleep(Duration::from_millis(10));
                            }
                        }
                        Ok(())
                    })();
                    if io_cancel.load(Ordering::Acquire) {
                        Ok(())
                    } else {
                        result
                    }
                })
                .map_err(|e| format!("OPC DA worker spawn: {e}"))?,
        );
        ready
            .recv_timeout(watchdog + Duration::from_millis(200))
            .map_err(|e| format!("OPC DA startup handshake failed: {e}"))?
    }

    fn active(&self) -> bool {
        [&self.worker, &self.monitor]
            .into_iter()
            .flatten()
            .any(|thread| !thread.is_finished())
    }
}

// Keep cancellation and watchdog termination idempotent on a shared handle.
// Never hold the mutex across a blocking wait.
struct Process {
    handle: std::process::Child,
    terminating: bool,
}
impl Process {
    fn exited(&mut self) -> Result<bool, String> {
        self.handle
            .try_wait()
            .map(|status| status.is_some())
            .map_err(|e| format!("OPC DA reap: {e}"))
    }

    fn terminate(&mut self) -> Result<(), String> {
        if self.terminating || self.exited()? {
            return Ok(());
        }
        // A natural exit racing with kill also satisfies the request.
        if let Err(error) = self.handle.kill()
            && !self.exited()?
        {
            return Err(format!("OPC DA kill: {error}"));
        }
        self.terminating = true;
        Ok(())
    }
}

fn join(worker: Option<Worker>, role: &str) -> Result<(), String> {
    match worker {
        Some(worker) => worker
            .join()
            .map_err(|_| format!("OPC DA {role} panicked"))?,
        None => Ok(()),
    }
}

impl Lifecycle for Sidecar {
    fn status(&self) -> Status {
        if self.cancel.load(Ordering::Acquire) {
            if self.worker.is_some() || self.monitor.is_some() {
                Status::Stopping
            } else {
                Status::Stopped
            }
        } else if self
            .worker
            .as_ref()
            .is_some_and(|thread| !thread.is_finished())
            && self
                .monitor
                .as_ref()
                .is_some_and(|thread| !thread.is_finished())
        {
            Status::Running
        } else {
            Status::Faulted
        }
    }
    fn cancel(&mut self) -> Result<(), String> {
        self.cancel.store(true, Ordering::Release);
        self.child
            .lock()
            .map_err(|_| "OPC DA child poisoned")?
            .terminate()
    }

    fn stop(&mut self, deadline: Instant) -> Result<(), String> {
        self.waited = true;
        self.cancel()?;
        loop {
            let exited = self
                .child
                .lock()
                .map_err(|_| "OPC DA child poisoned")?
                .exited()?;
            if exited && !self.active() {
                break;
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err("OPC DA shutdown deadline".into());
            }
            thread::sleep(remaining.min(Duration::from_millis(5)));
        }
        let worker = join(self.worker.take(), "worker");
        let monitor = join(self.monitor.take(), "watchdog");
        worker.and(monitor)
    }
}
impl Drop for Sidecar {
    fn drop(&mut self) {
        if self.waited {
            let _ = self.cancel();
        } else {
            let _ = self.stop(Instant::now() + Duration::from_secs(2));
        }
    }
}

#[test]
fn incomplete_stop_retains_child_and_worker_until_a_second_stop() -> Result<(), String> {
    let id = ConsumerId("opc-da");
    let mut registry = Registry::new();
    let mut command = Command::new(std::env::current_exe().map_err(|e| e.to_string())?);
    command.arg("--list");
    let mut sidecar = Sidecar::launch(command)?;
    let child = Arc::clone(&sidecar.child);
    let (release, held) = mpsc::sync_channel(1);
    sidecar.worker = Some(thread::spawn(move || {
        held.recv_timeout(Duration::from_secs(5))
            .map_err(|e| format!("test worker: {e}"))
    }));
    registry
        .register(id, Box::new(sidecar))
        .map_err(|_| "duplicate owner")?;
    assert!(registry.stop_one(id, Instant::now()).is_err());
    assert_eq!(registry.status(id), Some(Status::Stopping));
    assert_eq!(Arc::strong_count(&child), 2);
    release.send(()).map_err(|e| e.to_string())?;
    registry.stop_one(id, Instant::now() + Duration::from_secs(2))?;
    assert!(registry.status(id).is_none());
    assert_eq!(Arc::strong_count(&child), 1);
    assert!(child.lock().map_err(|_| "poison")?.exited()?);
    Ok(())
}

#[test]
fn partially_started_sidecar_is_reaped_on_thread_or_handshake_failure() -> Result<(), String> {
    let id = ConsumerId("opc-da");
    let mut registry = Registry::new();
    for rejected_thread in [Some("opc-da-watchdog"), Some("opc-da-ipc"), None] {
        let (_, reader) = icem_core::publication::latest_snapshot();
        let mut observer = None;
        let result = registry.start_owned(
            id,
            || {
                // The current unit-test binary lists its tests instead of sending READY.
                // No COM server or station is started.
                let mut command = Command::new(std::env::current_exe().map_err(|e| e.to_string())?);
                command.arg("--list");
                let owner = Sidecar::launch(command)?;
                observer = Some(Arc::clone(&owner.child));
                Ok(owner)
            },
            |sidecar| {
                sidecar.initialize(
                    reader,
                    Duration::from_millis(50),
                    Duration::from_secs(2),
                    |name| {
                        if rejected_thread == Some(name) {
                            return Err(format!("injected {name}"));
                        }
                        thread_builder(name)
                    },
                )
            },
        );
        let error = result.err().ok_or("unexpected startup success")?;
        assert!(
            error.contains(rejected_thread.unwrap_or("ready")),
            "{error}"
        );
        assert!(registry.status(id).is_none(), "{error}");
        let child = observer.ok_or("child was never created")?;
        assert_eq!(Arc::strong_count(&child), 1);
        assert!(child.lock().map_err(|_| "poison")?.exited()?);
    }
    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    fn spawn(
        command: Command,
        reader: SnapshotReader,
        interval: Duration,
        watchdog: Duration,
    ) -> Result<Sidecar, String> {
        let mut handle = Sidecar::launch(command)?;
        handle.initialize(reader, interval, watchdog, thread_builder)?;
        Ok(handle)
    }

    fn helper(code: &str) -> Command {
        let mut command = Command::new("python3");
        command.args(["-u", "-c", code]);
        command
    }
    #[test]
    fn hung_child_is_killed_and_shutdown_unblocks_pipe() -> Result<(), String> {
        let (_, reader) = icem_core::publication::latest_snapshot();
        let mut sidecar = spawn(
            helper(
                "import sys,time;sys.stdout.buffer.write(b'ICDAv001');sys.stdout.buffer.flush();time.sleep(60)",
            ),
            reader,
            Duration::from_millis(50),
            Duration::from_millis(200),
        )?;
        let deadline = Instant::now() + Duration::from_secs(2);
        while sidecar.active() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(sidecar.status(), Status::Faulted);
        assert!(sidecar.stop(deadline).is_err());
        sidecar.stop(deadline)?;
        Ok(())
    }
    #[test]
    fn latest_only_real_pipe_ack_and_deadline() -> Result<(), String> {
        let (_, reader) = icem_core::publication::latest_snapshot();
        let code = "import sys,struct\nr=sys.stdin.buffer;w=sys.stdout.buffer\nw.write(b'ICDAv001');w.flush()\nwhile True:\n h=r.read(4)\n if not h:break\n n=struct.unpack('<I',h)[0];b=r.read(n);w.write(b[8:16]);w.flush()";
        let mut sidecar = spawn(
            helper(code),
            reader,
            Duration::from_millis(50),
            Duration::from_millis(500),
        )?;
        assert_eq!(sidecar.status(), Status::Running);
        thread::sleep(Duration::from_millis(140));
        sidecar.stop(Instant::now() + Duration::from_secs(1))?;
        assert_eq!(sidecar.status(), Status::Stopped);
        sidecar.stop(Instant::now())?;
        let (_, reader) = icem_core::publication::latest_snapshot();
        assert!(
            spawn(
                helper("import sys;sys.stdout.buffer.write(b'badready');sys.stdout.buffer.flush()"),
                reader,
                Duration::from_millis(50),
                Duration::from_millis(200)
            )
            .is_err()
        );
        Ok(())
    }
    #[test]
    fn blocked_large_write_is_killed_and_acquisition_reader_stays_independent() -> Result<(), String>
    {
        use icem_core::{Freshness, SnapshotOrigin, SnapshotRead};
        let (mut publisher, reader) = icem_core::publication::latest_snapshot();
        let mut bytes = include_bytes!("../../../../tests/fixtures/bus-v5-minimal.bin").to_vec();
        bytes[8..10].copy_from_slice(&u16::MAX.to_le_bytes());
        bytes.resize(64 + usize::from(u16::MAX) * 2, 0);
        let snapshot = Arc::new(icem_bus::Snapshot::decode(&bytes).map_err(|e| e.to_string())?);
        let now = Instant::now();
        publisher
            .publish(
                Ok(SnapshotRead {
                    snapshot: snapshot.clone(),
                    freshness: Freshness::Fresh,
                    origin: SnapshotOrigin::Captured,
                }),
                now,
                now,
                None,
            )
            .map_err(|e| format!("{e:?}"))?;
        let independent = reader.clone();
        let mut child = spawn(
            helper(
                "import sys,time;sys.stdout.buffer.write(b'ICDAv001');sys.stdout.buffer.flush();time.sleep(60)",
            ),
            reader,
            Duration::from_millis(50),
            Duration::from_millis(200),
        )?;
        for _ in 0..2000 {
            assert!(
                independent
                    .latest()
                    .map_err(|e| format!("{e:?}"))?
                    .snapshot
                    .is_some_and(|s| Arc::ptr_eq(&s, &snapshot))
            );
        }
        let deadline = Instant::now() + Duration::from_secs(2);
        while child.active() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(child.status(), Status::Faulted);
        assert!(child.stop(deadline).is_err());
        Ok(())
    }
}
