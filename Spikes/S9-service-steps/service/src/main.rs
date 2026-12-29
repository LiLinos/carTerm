//! A small carTerm service in Rust, S8's with one line changed, for the real app to go through (docs/spikes/S9-report.md).
mod pty;
mod service;
mod tmux;
mod wire;

use std::io::{self, BufRead, BufWriter, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::Arc;

fn main() -> io::Result<()> {
    match std::env::args_os().nth(1) {
        Some(a) if a == "--tmux" => tmux_events(),
        Some(path) => serve(path.into()),
        None => Err(io::Error::other("usage: service <socket> | --tmux")),
    }
}

fn serve(path: std::path::PathBuf) -> io::Result<()> {
    if UnixStream::connect(&path).is_ok() {
        return Err(wire::refused());
    }
    let _ = std::fs::remove_file(&path);
    // SAFETY: before there are other threads, which all get this mask.
    let signals = unsafe {
        libc::umask(0o177);
        let mut s = std::mem::zeroed();
        libc::sigemptyset(&mut s);
        libc::sigaddset(&mut s, libc::SIGTERM);
        libc::sigaddset(&mut s, libc::SIGINT);
        libc::pthread_sigmask(libc::SIG_BLOCK, &s, std::ptr::null_mut());
        s
    };
    let listener = UnixListener::bind(&path)?;
    // SAFETY: as above; programs get the usual one.
    unsafe { libc::umask(0o022) };
    let all = Arc::new(service::Service::default());
    std::thread::spawn({
        let all = all.clone();
        move || {
            let mut n = 0;
            // SAFETY: the set was filled in above.
            unsafe { libc::sigwait(&signals, &mut n) };
            all.end_all();
            let _ = std::fs::remove_file(&path);
            std::process::exit(0);
        }
    });
    for s in listener.incoming() {
        let all = all.clone();
        match s {
            Ok(s) => _ = std::thread::spawn(move || all.serve(s)),
            // No descriptor left, perhaps.
            Err(_) => std::thread::sleep(std::time::Duration::from_millis(100)),
        }
    }
    Ok(())
}

fn tmux_events() -> io::Result<()> {
    let mut p = tmux::Parser::default();
    let mut out = BufWriter::new(io::stdout().lock());
    for l in io::stdin().lock().lines() {
        let l = l?;
        if l.is_empty() {
            p = tmux::Parser::default();
            writeln!(out)?;
        }
        let bytes: Vec<u8> = l.as_bytes().chunks(2).map(|h| u8::from_str_radix(std::str::from_utf8(h).unwrap(), 16).unwrap()).collect();
        for e in p.feed(&bytes) {
            writeln!(out, "{e}")?;
        }
    }
    out.flush()
}
