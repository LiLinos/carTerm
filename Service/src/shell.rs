//! `carterm-service shell <id>` (technical-design.md §23.7): what an ssh session on a server runs
//! in place of the login shell. Shows the terminal with that id, or a new one with the user's
//! shell in it. The session may break off at any time: the terminal is the service's.
use crate::tailscale::home;
use crate::wire::{self, Frame, Incoming};
use serde_json::{Value, json};
use std::io::{self, Write};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, Stdio, exit};
use std::sync::OnceLock;
use std::{env, fs, thread};

fn folder() -> PathBuf {
    env::var_os("CARTERM_DIR").map_or_else(|| PathBuf::from(home()).join(".carterm"), PathBuf::from)
}

/// The service of this user, started if there is none.
fn service() -> io::Result<UnixStream> {
    let dir = folder();
    let socket = dir.join("service");
    if let Ok(s) = UnixStream::connect(&socket) {
        return Ok(s);
    }
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    // One of those who come at the same time.
    let lock = fs::OpenOptions::new().create(true).append(true).mode(0o600).open(dir.join("service.lock"))?;
    // SAFETY: plain call.
    unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) };
    if let Ok(s) = UnixStream::connect(&socket) {
        return Ok(s);
    }
    let _ = fs::remove_file(&socket);
    // SAFETY: plain calls: nobody else is to open it, not even for a moment.
    let listener = unsafe {
        let old = libc::umask(0o177);
        let l = UnixListener::bind(&socket);
        libc::umask(old);
        l?
    };
    let log = fs::OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(dir.join("service.log"))?;
    let mut c = Command::new(env::current_exe()?);
    c.arg0("carterm-service").env_clear().stdin(Stdio::null()).stdout(Stdio::null()).stderr(log);
    let fd = listener.as_raw_fd();
    // SAFETY: only calls that are allowed there.
    unsafe {
        c.pre_exec(move || {
            libc::setsid();
            if fd == 3 {
                libc::fcntl(3, libc::F_SETFD, 0);
            } else {
                libc::dup2(fd, 3);
            }
            Ok(())
        });
    }
    c.spawn()?;
    UnixStream::connect(&socket)
}

static BEFORE: OnceLock<libc::termios> = OnceLock::new();
fn mode(raw: bool) {
    // SAFETY: filled in when it succeeds.
    unsafe {
        if raw {
            let mut t = std::mem::zeroed();
            if libc::tcgetattr(0, &mut t) == 0 {
                let _ = BEFORE.set(t);
                libc::cfmakeraw(&mut t);
                libc::tcsetattr(0, libc::TCSANOW, &t);
            }
        } else if let Some(t) = BEFORE.get() {
            libc::tcsetattr(0, libc::TCSADRAIN, t);
        }
    }
}

fn size() -> Value {
    // SAFETY: filled in when it succeeds.
    let w = unsafe {
        let mut w: libc::winsize = std::mem::zeroed();
        libc::ioctl(0, libc::TIOCGWINSZ, &mut w);
        w
    };
    json!({ "cols": w.ws_col.max(1), "rows": w.ws_row.max(1), "width": w.ws_xpixel, "height": w.ws_ypixel })
}
fn ask(to: &UnixStream, what: &str, mut v: Value) -> io::Result<()> {
    v["t"] = what.into();
    wire::send(to, 0, v.to_string().as_bytes(), None)
}

/// Bytes from one to the other until there are none.
fn pass(from: i32, to: OwnedFd) {
    let mut b = [0u8; 16 << 10];
    loop {
        // SAFETY: room for as much as is said; as much is there.
        unsafe {
            let n = libc::read(from, b.as_mut_ptr().cast(), b.len());
            if n < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            if n <= 0 {
                return;
            }
            let mut at = 0;
            while at < n {
                match libc::write(to.as_raw_fd(), b.as_ptr().add(at as usize).cast(), (n - at) as usize) {
                    m if m > 0 => at += m,
                    _ if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted => {}
                    _ => return,
                }
            }
        }
    }
}

pub fn run(id: &str) -> ! {
    let status = show(id).unwrap_or_else(|e| {
        mode(false);
        eprintln!("carterm-service: {e}");
        254
    });
    mode(false);
    exit(status)
}

fn show(id: &str) -> io::Result<i32> {
    let gone = || io::Error::other("the service does not answer");
    let line = service()?;
    let mut from = Incoming::new(line.try_clone()?);
    let mut next = || match from.frame() {
        Some(Frame::Json(j)) => Some((serde_json::from_slice::<Value>(&j).unwrap_or_default(), from.fds.pop_front(), None)),
        Some(Frame::Bytes(b) | Frame::Web(b)) => Some((Value::Null, None, Some(b))),
        None => None,
    };
    next().filter(|(v, ..)| v["t"] == "hello").ok_or_else(gone)?;
    // Before there are other threads: they are all to leave it to the one that waits for it.
    let changes = unsafe {
        let mut s = std::mem::zeroed();
        libc::sigemptyset(&mut s);
        libc::sigaddset(&mut s, libc::SIGWINCH);
        libc::pthread_sigmask(libc::SIG_BLOCK, &s, std::ptr::null_mut());
        s
    };
    ask(&line, "attach", json!({ "id": id, "want": "rest" }))?;
    let mut first = next().ok_or_else(gone)?;
    if first.0["t"] == "failed" {
        let shell = env::var("SHELL").unwrap_or_else(|_| "/bin/sh".into());
        let mut v = size();
        v["id"] = id.into();
        v["argv"] = json!([shell, "-l"]);
        v["env"] = Value::Object(env::vars().filter(|(k, _)| k != "CARTERM_DIR").map(|(k, v)| (k, v.into())).collect());
        v["cwd"] = home().into();
        ask(&line, "open", v)?;
        first = next().ok_or_else(gone)?;
    }
    let Some(master) = first.1 else { return Err(io::Error::other(first.0["why"].as_str().unwrap_or("no terminal").to_string())) };
    mode(true);
    ask(&line, "size", size())?;
    let to = line.try_clone()?;
    thread::spawn(move || {
        let mut n = 0;
        // SAFETY: plain call.
        while unsafe { libc::sigwait(&changes, &mut n) } == 0 && ask(&to, "size", size()).is_ok() {}
    });
    thread::spawn(move || {
        pass(0, master);
        exit(0);
    });
    let mut out = io::stdout().lock();
    while let Some((v, _, b)) = next() {
        if let Some(b) = b {
            out.write_all(&b)?;
            out.flush()?;
        } else if v["t"] == "exit" {
            return Ok(v["status"].as_i64().unwrap_or(0) as i32);
        }
    }
    Err(gone())
}
