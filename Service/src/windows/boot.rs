//! Runs from the login on (technical-design.md §23.13), and comes back when it breaks: on Linux
//! that is systemd's work, and on a Mac the app's. `desktop.rs` puts it among the startup apps.
use crate::os::{self, UnixStream, log};
use crate::shell::gone;
use crate::{own, shell};
use std::path::Path;
use std::time::{Duration, Instant};
use std::{fs, io, thread};

/// What the service is started by, and Windows starts: it stays beside it, and starts it again if
/// it breaks. One is enough.
pub fn guard() -> io::Result<()> {
    let dir = shell::folder();
    fs::create_dir_all(&dir)?;
    let one = fs::OpenOptions::new().create(true).read(true).append(true).open(dir.join("guard.lock"))?;
    if one.try_lock().is_err() {
        return Ok(());
    }
    os::log_to(&dir.join("service.log"));
    let bin = os::ours().join("bin");
    os::tidy(&bin);
    // The version before, which has started us, still ends.
    thread::spawn(move || {
        thread::sleep(Duration::from_secs(15));
        os::tidy(&bin);
    });
    let (program, socket) = (own::program(), dir.join("service"));
    let program = Path::new(&program);
    let mut pause = 1;
    loop {
        let runs = UnixStream::connect(&socket).ok().and_then(|s| os::peer(&s));
        let p = runs.map_or_else(|| os::set_free(program, &[]).map(|p| p.0), Ok)?;
        let began = Instant::now();
        let status = os::ends(&p);
        if status == 0 {
            // Another version goes on, and is to have one that goes with it; or this was the end.
            let goes_on = (0..60).any(|_| UnixStream::connect(&socket).is_ok() || { thread::sleep(Duration::from_millis(50)); false });
            drop(one);
            return if goes_on { os::set_free(program, &["again".into()]).map(|_| ()) } else { Ok(()) };
        }
        pause = if began.elapsed() > Duration::from_secs(60) { 2 } else { (pause * 2).min(60) };
        log(&format!("ended with {status:#x}; again in {pause} s"), true);
        thread::sleep(Duration::from_secs(pause));
    }
}

/// The service, and what sees to it that there is one; connected to it.
pub fn starts(socket: &Path) -> io::Result<UnixStream> {
    let program = own::program();
    let mut guard = Some(os::set_free(Path::new(&program), &["again".into()])?.0);
    for _ in 0..500 {
        if let Ok(s) = UnixStream::connect(socket) {
            return Ok(s);
        }
        // There is one already: it waits before it starts it again, but nobody else has to.
        if guard.take_if(|g| os::has_ended(g)).is_some() {
            os::set_free(Path::new(&program), &[])?;
        }
        thread::sleep(Duration::from_millis(20));
    }
    Err(gone())
}

/// Whether Windows starts it.
pub fn how() -> Option<()> {
    crate::wsl::is_on().then_some(())
}
// `desktop.rs` sees to these, once for all.
pub fn on() {}
pub fn off() {}
pub fn by_systemd() -> bool {
    false
}
pub fn start() -> bool {
    false
}
pub fn cron(_: bool) -> bool {
    false
}
