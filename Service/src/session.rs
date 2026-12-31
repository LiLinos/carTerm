//! An ssh session on this server (technical-design.md §23.7): the terminal that it shows is the
//! service's. And how that is started, and other machines are reached. Windows has its own
//! (`windows/session.rs`).
use crate::os::{DirBuilderExt, MetadataExt, OpenOptionsExt, UnixListener, UnixStream};
use crate::shell::{ask, folder, gone, next, own_env, service};
use crate::tailscale::home;
use crate::{at, own, wire, wsl};
use serde_json::{Map, Value, json};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::symlink;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio, exit};
use std::sync::{Mutex, OnceLock};
use std::{env, fs, thread};

/// Told apart by carTerm: another session shows the terminal now.
const TAKEN: i32 = 253;
/// Marks this session's processes (`SSHCommandLine.sessionMarkerVariable`).
const MARKER: &str = "LC_CARTERM_SESSION";
/// What the server says to whoever logs in: sshd leaves that out when it is given a command.
const WELCOME: &str = r#"[ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "$SHELL" -l"#;

pub fn start(dir: &Path, socket: &Path) -> io::Result<UnixStream> {
    fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    // One of those who come at the same time.
    let lock = fs::OpenOptions::new().create(true).append(true).mode(0o600).open(dir.join("service.lock"))?;
    // SAFETY: plain call.
    unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) };
    if let Ok(s) = UnixStream::connect(socket) {
        return Ok(s);
    }
    let _ = fs::remove_file(socket);
    // SAFETY: plain calls: nobody else is to open it, not even for a moment.
    let listener = unsafe {
        let old = libc::umask(0o177);
        let l = UnixListener::bind(socket);
        libc::umask(old);
        l?
    };
    let log = fs::OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(dir.join("service.log"))?;
    let mut c = Command::new(env::current_exe()?);
    c.arg0("carterm-service").env_clear().envs(own_env()).stdin(Stdio::null()).stdout(Stdio::null()).stderr(log);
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
    UnixStream::connect(socket)
}

/// An ssh to another machine. Nothing of the user's own ssh here is written. Returns only when
/// there is no ssh.
pub fn to(machine: &str, rest: &[&str]) -> io::Result<i32> {
    let (dir, m) = (folder().join("ssh"), own::one(machine).unwrap_or(own::Machine::named(machine)));
    let label = m.label();
    let mut c = Command::new("ssh");
    c.arg("-F").arg(dir.join("config")).envs(m.lang.as_ref().map(|l| ("LANG", l)));
    let quiet = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "RemoteCommand=none"];
    let at = m.at(&dir).into_iter().flatten().flat_map(|o| ["-o".into(), o]);
    // Whether a key opens it; asks nobody.
    if let ["try"] = rest {
        // What is said first counts.
        return Err(c.args(quiet).args(["-o", "ControlPath=none", "-o", "PasswordAuthentication=no"]).args(at).args(["--", &label, "true"]).exec());
    }
    c.args(at);
    match rest {
        ["run", command] => c.args(["-t", "-o", "RemoteCommand=none", "--", &label, command]),
        // For ourselves.
        ["exec", command] => c.args(quiet).args(["--", &label, command]),
        // Its files; `direct`: over the connection that there is, and no other.
        ["files"] => c.args(quiet).args(["-s", "--", &label, "sftp"]),
        // From a socket here to a program there, or no longer.
        ["cancel", way] => c.args(["-O", "cancel", "-L", way, "--", &label]),
        ["forward", way] => {
            let run = |more: &[&str]| {
                let mut o = Command::new(c.get_program());
                o.args(c.get_args()).args(quiet).args(more).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success())
            };
            let lead = ["-O", "forward", "-L", way, "--", &label];
            // Without a connection it takes one first, which stays for a while.
            if run(&lead) {
                exit(0);
            }
            run(&["--", &label, "true"]);
            c.args(lead)
        }
        ["files", "direct"] => c.args(quiet).args(["-o", "ControlMaster=no", "-o", "ProxyCommand=false", "--", &label, &own::built().sftp]),
        _ => c.args(["-t", "--", &label]),
    };
    Err(c.exec())
}

/// The way there is Tailscale's, whose command only its own folders have.
pub fn tailscale() -> Option<String> {
    let path = env::var("PATH").unwrap_or_default();
    path.split(':').chain(["/usr/bin", "/usr/local/bin", "/usr/sbin", "/snap/bin"]).map(|d| format!("{d}/tailscale")).find(|p| p.starts_with('/') && fs::metadata(p).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0))
        .or_else(|| wsl::is().then(wsl::tailscale).flatten())
}

// The ssh session's terminal.

static BEFORE: OnceLock<libc::termios> = OnceLock::new();
/// Lines are lines again.
pub fn over() {
    mode(false);
}
fn mode(raw: bool) {
    // SAFETY: filled in when it succeeds.
    unsafe {
        if raw {
            let mut t = std::mem::zeroed();
            if BEFORE.get().is_none() && libc::tcgetattr(0, &mut t) == 0 {
                let _ = BEFORE.set(t);
                libc::cfmakeraw(&mut t);
                libc::tcsetattr(0, libc::TCSANOW, &t);
            }
        } else if let Some(t) = BEFORE.get() {
            // It ends with us: what it still answers to a last question is not to be written there.
            let mut t = *t;
            t.c_lflag &= !libc::ECHO;
            libc::tcsetattr(0, libc::TCSADRAIN, &t);
        }
    }
}
fn size() -> Option<Value> {
    // SAFETY: filled in when it succeeds.
    let w = unsafe {
        let mut w: libc::winsize = std::mem::zeroed();
        libc::ioctl(0, libc::TIOCGWINSZ, &mut w);
        w
    };
    (w.ws_col > 0 && w.ws_row > 0).then(|| json!({ "cols": w.ws_col, "rows": w.ws_row, "width": w.ws_xpixel, "height": w.ws_ypixel }))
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

/// The session's own agent goes with it: programs are given a place that always leads to that
/// of the session that came last.
fn agent() -> Option<String> {
    let now = env::var("SSH_AUTH_SOCK").ok().filter(|s| !s.is_empty())?;
    let link = folder().join("agent");
    let new = link.with_extension(std::process::id().to_string());
    symlink(&now, &new).ok()?;
    fs::rename(&new, &link).ok()?;
    Some(link.to_string_lossy().into_owned())
}

pub fn argv(host: Option<&str>, command: Option<&str>) -> Vec<String> {
    if let Some(h) = host {
        let program = env::current_exe().map_or("carterm-service".into(), |p| p.to_string_lossy().into_owned());
        return [&program, "to", h].into_iter().chain(command.iter().flat_map(|c| ["run", c])).map(String::from).collect();
    }
    let shell = env::var("SHELL").ok().filter(|s| !s.is_empty()).unwrap_or("/bin/sh".into());
    match command {
        Some(c) => vec![shell, "-c".into(), c.into()],
        None => vec!["/bin/sh".into(), "-c".into(), WELCOME.into()],
    }
}

/// `cwd`: where a new one begins, if we do not come by ssh.
pub fn show(id: &str, again: bool, cwd: Option<&str>, host: Option<&str>, command: Option<&str>) -> io::Result<i32> {
    // SAFETY: before there are other threads.
    unsafe {
        env::set_var(MARKER, id);
        if env::var_os("SHELL").is_none_or(|s| s.is_empty()) {
            env::set_var("SHELL", "/bin/sh");
        }
    }
    static NOW: Mutex<Option<UnixStream>> = Mutex::new(None);
    // Before there are other threads: they all leave it to the one that waits for it.
    // SAFETY: filled in here.
    let changes = unsafe {
        extern "C" fn noted(_: libc::c_int) {}
        // macOS drops it otherwise, whoever waits for it.
        libc::signal(libc::SIGWINCH, noted as *const () as libc::sighandler_t);
        let mut s = std::mem::zeroed();
        libc::sigemptyset(&mut s);
        libc::sigaddset(&mut s, libc::SIGWINCH);
        libc::pthread_sigmask(libc::SIG_BLOCK, &s, std::ptr::null_mut());
        s
    };
    let far = at::address().is_some();
    let (mut line, mut from, _) = match service(true) {
        Ok(s) => s,
        Err(e) if far => return Err(e),
        Err(e) => {
            // Without it, as without us.
            eprintln!("carterm-service: {e}");
            let a = argv(host, command);
            return Err(Command::new(&a[0]).args(&a[1..]).exec());
        }
    };
    let mut out = io::stdout().lock();
    if far {
        write!(out, "{}", crate::marks::FIRST)?;
    }
    // Its output has been shown up to here.
    let mut at = None;
    loop {
        // Whoever comes by ssh looks for itself.
        let mut v = json!({ "id": id, "want": "picture", "far": true, "since": at, "tells": far });
        let told = size();
        if let Some(z) = &told {
            v["size"] = z.clone();
        }
        ask(&line, "attach", v)?;
        let (mut said, mut master, _) = next(&mut from).ok_or_else(gone)?;
        if said["t"] == "failed" {
            if at.is_some() {
                // It was there a moment ago: its service has gone, and everything with it.
                return Err(io::Error::new(io::ErrorKind::NotConnected, "the program is gone"));
            }
            if far {
                let mut v = size().unwrap_or(json!({ "cols": 80, "rows": 24 }));
                (v["id"], v["host"], v["command"], v["cwd"]) = (id.into(), host.into(), command.into(), cwd.into());
                ask(&line, "new", v)?;
                match next(&mut from) {
                    Some((v, ..)) if v["t"] == "done" => {}
                    v => return Err(io::Error::other(v.map_or(String::new(), |v| v.0["why"].to_string()))),
                }
                ask(&line, "attach", json!({ "id": id, "want": "rest", "far": true, "tells": true }))?;
                (said, master, _) = next(&mut from).ok_or_else(gone)?;
                if said["t"] == "failed" {
                    return Err(io::Error::other(said["why"].to_string()));
                }
            } else {
                let agent = agent();
                let mut v = size().unwrap_or(json!({ "cols": 80, "rows": 24 }));
                let own = env::vars_os().filter_map(|(k, v)| Some((k.into_string().ok()?, v.into_string().ok()?)));
                let mut its: Map<String, Value> = own.filter(|(k, _)| k != "SSH_TTY").map(|(k, v)| (k, v.into())).collect();
                if let Some(a) = agent {
                    its.insert("SSH_AUTH_SOCK".into(), a.into());
                }
                if host.is_some() {
                    // For the ssh that sends it on: few servers take it.
                    its.insert("COLORTERM".into(), "truecolor".into());
                }
                (v["id"], v["argv"], v["env"], v["cwd"], v["far"], v["host"]) = (id.into(), argv(host, command).into(), its.into(), home().into(), true.into(), host.into());
                ask(&line, "open", v)?;
                (said, master, _) = next(&mut from).ok_or_else(gone)?;
            }
            write!(out, "\x1b]6973;carterm-again={}\x07", if again { "none" } else { "new" })?;
        } else if at.is_none() && !far {
            agent();
        }
        if master.is_none() && !far {
            return Err(io::Error::other(said["why"].as_str().unwrap_or("no terminal").to_string()));
        }
        mode(true);
        *NOW.lock().unwrap() = Some(line.try_clone()?);
        // Changed while nobody could be told.
        if at.is_some() && let Some(z) = size() && told.as_ref() != Some(&z) {
            ask(&line, "size", z)?;
        }
        if at.is_none() {
            thread::spawn(move || {
                let mut n = 0;
                // SAFETY: plain call.
                while unsafe { libc::sigwait(&changes, &mut n) } == 0 {
                    if let (Some(l), Some(z)) = (&*NOW.lock().unwrap(), size()) {
                        let _ = ask(l, "size", z);
                    }
                }
            });
            thread::spawn(move || {
                match master {
                    Some(m) => pass(0, m),
                    None => {
                        let (mut b, mut i) = (vec![0; 16 << 10], io::stdin().lock());
                        while let Ok(n) = i.read(&mut b) && n > 0 {
                            // Broken off, it waits for the next line.
                            while !NOW.lock().unwrap().as_ref().is_some_and(|l| wire::send(l, 1, &b[..n], None).is_ok()) {
                                thread::sleep(std::time::Duration::from_millis(100));
                            }
                        }
                    }
                }
                exit(0);
            });
        }
        // What it showed: carTerm neither answers nor counts it as new.
        // Packed: a long history takes a while on its way.
        let mut past = vec![];
        if said["length"].as_u64().unwrap_or(0) > 0 {
            let Some((_, _, Some(b))) = next(&mut from) else { return Err(gone()) };
            past = b;
        }
        if said["what"] == "picture" {
            // In place of what this session has shown before.
            past.splice(..0, if at.is_some() { &b"\x1bc"[..] } else { b"" }.iter().copied());
            past = crate::sys::packed(&past);
            write!(out, "\x1b]6973;carterm-again={}\x07", past.len())?;
        }
        out.write_all(&past)?;
        out.flush()?;
        let mut shown = said["end"].as_u64().unwrap_or(0);
        while let Some((v, _, b)) = next(&mut from) {
            if let Some(b) = b {
                out.write_all(&b)?;
                out.flush()?;
                shown += b.len() as u64;
            } else if v["t"] == "exit" {
                return Ok(v["status"].as_i64().unwrap_or(0) as i32);
            } else if v["t"] == "taken" {
                return Ok(TAKEN);
            } else if let (true, Some(s)) = (v["t"] == "front", v["said"].as_str()) {
                let s: String = s.chars().map(|c| if c.is_control() && !"\t\x1f".contains(c) { ' ' } else { c }).collect();
                write!(out, "\x1b]6973;carterm-front={s}\x07")?;
                out.flush()?;
            }
        }
        // It goes on as another version, or we took nothing for too long. What is typed now is for
        // the next line: this one still takes it, and nobody reads it.
        *NOW.lock().unwrap() = None;
        at = Some(shown);
        let mut new = service(false);
        // From afar nobody is there for a moment then, and a network may have changed.
        for _ in 0..10 {
            if !far || !matches!(&new, Err(e) if e.kind() != io::ErrorKind::PermissionDenied) {
                break;
            }
            thread::sleep(std::time::Duration::from_millis(300));
            new = service(false);
        }
        (line, from, _) = new?;
    }
}
