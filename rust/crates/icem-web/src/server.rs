use crate::WebState;
use std::{
    io,
    net::{SocketAddr, TcpListener},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use tokio::sync::watch;

pub struct WebServer {
    address: SocketAddr,
    stop: watch::Sender<bool>,
    thread: Option<JoinHandle<io::Result<()>>>,
    shutdown_waited: bool,
}
impl WebServer {
    /// Bind synchronously; a failed endpoint never looks like a started layer.
    pub fn bind(address: SocketAddr, state: WebState) -> io::Result<Self> {
        let listener = TcpListener::bind(address)?;
        let address = listener.local_addr()?;
        listener.set_nonblocking(true)?;
        let stop = state.shutdown.clone();
        let mut stopping = stop.subscribe();
        let (ready, wait) = std::sync::mpsc::sync_channel(1);
        let thread = thread::Builder::new()
            .name("icem-web".into())
            .spawn(move || {
                let runtime = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()?;
                runtime.block_on(async move {
                    let listener = tokio::net::TcpListener::from_std(listener)?;
                    #[cfg(any(windows, test))]
                    let publication_state = state.clone();
                    let router = crate::router(state);
                    let serving = axum::serve(listener, router).into_future();
                    tokio::pin!(serving);
                    #[cfg(any(windows, test))]
                    let _publication = crate::desktop_endpoint::PublishedEndpoint::new(
                        &publication_state,
                        address,
                    )?;
                    let _ = ready.send(());
                    tokio::select! {
                        result=&mut serving=>result,
                        _=stopping.changed()=>{
                            // Cancel all streams, then drop listener/connections on runtime teardown.
                            tokio::time::sleep(Duration::from_millis(20)).await;
                            Ok(())
                        }
                    }
                })
            })?;
        if let Err(error) = wait.recv_timeout(Duration::from_secs(2)) {
            let _ = stop.send(true);
            return Err(io::Error::other(format!(
                "web runtime readiness deadline: {error}"
            )));
        }
        Ok(Self {
            address,
            stop,
            thread: Some(thread),
            shutdown_waited: false,
        })
    }
    pub fn local_addr(&self) -> SocketAddr {
        self.address
    }
    pub fn stop(mut self) -> io::Result<()> {
        self.join()
    }
    pub fn request_stop(&self) {
        let _ = self.stop.send(true);
    }
    pub fn is_running(&self) -> bool {
        self.thread
            .as_ref()
            .is_some_and(|worker| !worker.is_finished())
    }
    /// Timeout retains the owner so callers can await completion again.
    pub fn stop_until(&mut self, deadline: Instant) -> io::Result<()> {
        self.request_stop();
        self.shutdown_waited = true;
        while self.is_running() {
            if Instant::now() >= deadline {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "Web shutdown deadline",
                ));
            }
            thread::sleep(Duration::from_millis(1));
        }
        if let Some(thread) = self.thread.take() {
            thread
                .join()
                .map_err(|_| io::Error::other("web worker panicked"))??;
        }
        Ok(())
    }
    fn join(&mut self) -> io::Result<()> {
        self.stop_until(Instant::now() + Duration::from_secs(2))
    }
}
impl Drop for WebServer {
    fn drop(&mut self) {
        self.request_stop();
        if !self.shutdown_waited
            && let Err(error) = self.join()
        {
            eprintln!("web shutdown: {error}");
        }
    }
}
