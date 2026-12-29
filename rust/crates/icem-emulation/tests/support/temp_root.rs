//! A Stage may only clean up a directory it created exclusively.
//! Parallel tests in one process can observe the same Windows clock tick.
use std::{
    fs, io,
    path::PathBuf,
    sync::atomic::{AtomicUsize, Ordering},
};

pub(super) fn create(prefix: &str) -> io::Result<PathBuf> {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let base = std::env::temp_dir();
    let pid = std::process::id();
    for _ in 0..128 {
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let path = base.join(format!("{prefix}-{pid}-{id}"));
        match fs::create_dir(&path) {
            Ok(()) => return Ok(path),
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {}
            Err(err) => return Err(err),
        }
    }
    Err(io::ErrorKind::AlreadyExists.into())
}
