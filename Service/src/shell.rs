//! What carTerm and its ssh sessions run on a server (technical-design.md §23.7):
//! `shell <id> [again] [to <machine>] [run <command>]` in place of the login shell shows the
//! terminal with that id, or a new one. The session may break off at any time: the terminal is
//! the service's. `again`: carTerm knows of one with that id. `list`, `end <id>…`, `update`,
//! `quit`: about them. `to <machine>`: an ssh to another machine; `settings`: which there are
//! (§23.12), `leave <id>`: a Mac goes. `page …`: the page for the user's devices; `again`: when the computer has started.
use crate::{boot, macs, own, wsl};
use crate::tailscale::home;
use crate::wire::{self, BUILD, Frame, Incoming};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::io::{self, Write};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, symlink};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio, exit};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;
use std::{env, fs, thread};

/// Told apart by carTerm: another session shows the terminal now.
const TAKEN: i32 = 253;
/// Marks this session's processes (`SSHCommandLine.sessionMarkerVariable`).
const MARKER: &str = "LC_CARTERM_SESSION";
/// What the server says to whoever logs in: sshd leaves that out when it is given a command.
const WELCOME: &str = r#"[ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "$SHELL" -l"#;

pub fn run(args: &[&str]) -> ! {
    let r = match args {
        ["shell", id, rest @ ..] => {
            let (again, rest) = match rest { ["again", r @ ..] => (true, r), r => (false, r) };
            let (host, rest) = match rest { ["to", h, r @ ..] => (Some(*h), r), r => (None, r) };
            let command = match rest { ["run", c] => Some(*c), _ => None };
            show(id, again, host, command)
        }
        ["to", machine, rest @ ..] => Err(to(machine, rest)),
        // `as`: the Mac that uses it from now on, by its id and its name.
        ["settings", rest @ ..] => {
            let (put, rest) = match rest { ["put", r @ ..] => (true, r), r => (false, r) };
            match rest { ["as", id, name] => macs::came(id, name).map(|_| ()), _ => Ok(()) }.and_then(|()| settings(put)).map(|()| 0)
        }
        ["leave", id] => leave(id).map(|()| 0),
        ["list"] => about("list", json!({})).map(|a| println!("{}", a.map_or(json!([]), |a| a["terms"].clone()))).map(|()| 0),
        ["end", ids @ ..] => close(ids).map(|()| 0),
        // The one that runs goes on as this one; ssh sessions come back to it by themselves.
        ["update"] => update().map(|()| 0),
        ["by", id] => macs::put_by(id).map(|_| 0),
        ["quit"] => quit().map(|()| 0),
        ["remove"] => quit().map(|()| remove()).map(|()| 0),
        ["page", "on"] => page_on().map(|()| 0),
        ["page", "off"] => page_off().map(|()| 0),
        ["page"] => page("pagestate", json!({})),
        // None: no longer.
        ["page", "code", digits @ ..] => page("pagecode", json!({ "digits": digits.first() })),
        ["page", "without", mac] => page("pageleave", json!({ "mac": mac })),
        ["page", "drop", device] => page("pagedrop", json!({ "device": device })),
        ["again"] => again().map(|()| 0),
        // Windows runs these, where this is its Linux (§23.13).
        ["hold"] => wsl::hold().map(|()| 0),
        ["window"] => wsl::window().map(|()| 0),
        _ => Err(io::Error::other("unknown words")),
    };
    mode(false);
    exit(r.unwrap_or_else(|e| {
        eprintln!("carterm-service: {e}");
        1
    }))
}

/// Of this computer: the home folder may be shared by several.
pub fn folder() -> PathBuf {
    let host = fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_default();
    let host: String = host.trim().chars().filter(|c| c.is_ascii_alphanumeric() || ".-_".contains(*c)).collect();
    PathBuf::from(home()).join(".carterm").join(if host.trim_matches('.').is_empty() { "server".into() } else { host })
}

/// The service of this user; `starts`: started if there is none.
pub fn service(starts: bool) -> io::Result<(UnixStream, Incoming, String)> {
    let dir = folder();
    let socket = dir.join("service");
    let line = match UnixStream::connect(&socket) {
        Err(_) if starts && boot::start() => UnixStream::connect(&socket)?,
        Err(_) if starts => start(&dir, &socket)?,
        r => r?,
    };
    line.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mut from = Incoming::new(line.try_clone()?);
    let build = match next(&mut from) {
        Some((v, ..)) if v["t"] == "hello" => v["build"].as_str().unwrap_or("").to_string(),
        _ => return Err(gone()),
    };
    line.set_read_timeout(None)?;
    Ok((line, from, build))
}
fn gone() -> io::Error {
    io::Error::other("the service does not answer")
}

fn start(dir: &PathBuf, socket: &PathBuf) -> io::Result<UnixStream> {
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

/// Who the user is: a user that a directory service knows is in no file here.
pub fn own_env() -> impl Iterator<Item = (String, String)> {
    ["HOME", "USER"].into_iter().filter_map(|k| env::var(k).ok().map(|v| (k.into(), v)))
}

/// One question, one answer; None: there is no service.
pub fn about(what: &str, v: Value) -> io::Result<Option<Value>> {
    let Ok((line, mut from, _)) = service(false) else { return Ok(None) };
    ask(&line, what, v)?;
    match next(&mut from) {
        Some((v, ..)) if v["t"] == "failed" => Err(io::Error::other(v["why"].to_string())),
        Some((v, ..)) => Ok(Some(v)),
        None => Err(gone()),
    }
}
pub fn update() -> io::Result<()> {
    // Where there is one, it is the user's systemd that has it from now on.
    boot::by_systemd();
    let Ok((line, mut from, build)) = service(false) else { return Ok(()) };
    if build == BUILD {
        return Ok(());
    }
    ask(&line, "update", json!({ "path": env::current_exe()?.to_string_lossy(), "far": true }))?;
    // It says something only when it does not work.
    if let Some((v, ..)) = next(&mut from) {
        return Err(io::Error::other(v["why"].to_string()));
    }
    let (_, _, now) = service(false)?;
    if now == BUILD { Ok(()) } else { Err(io::Error::other(format!("still {now}"))) }
}
/// They are told to end, and have ended: whoever asks next what goes on is not told of them.
fn close(ids: &[&str]) -> io::Result<()> {
    about("end", json!({ "ids": ids }))?;
    let goes_on = |t: &Value| t["ended"] != true && t["id"].as_str().is_some_and(|i| ids.iter().any(|x| x.eq_ignore_ascii_case(i)));
    for _ in 0..25 {
        if !about("list", json!({}))?.is_some_and(|a| a["terms"].as_array().is_some_and(|l| l.iter().any(goes_on))) {
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }
    Ok(())
}
/// Ends all there is.
pub fn quit() -> io::Result<()> {
    if service(false).is_err() {
        return Ok(());
    }
    about("quit", json!({}))?;
    for _ in 0..50 {
        if service(false).is_err() {
            return Ok(());
        }
        thread::sleep(Duration::from_millis(100));
    }
    Err(io::Error::other("the service does not end"))
}

// Other machines (§23.11, §23.12).

/// The files that say which there are, for a carTerm that has them too: as they are, or, with
/// `put`, as they are to be, on the input: `hosts` and `settings` are texts, `seen` the marks of
/// those that they were made from, `known` lines of `known_hosts`.
fn settings(put: bool) -> io::Result<()> {
    #[derive(Default, Deserialize)]
    #[serde(default)]
    struct New {
        hosts: Option<String>,
        settings: Option<String>,
        seen: BTreeMap<String, String>,
        known: Vec<String>,
    }
    let mut refused = vec![];
    if put {
        let n: New = serde_json::from_reader(io::stdin().lock())?;
        own::know(&n.known)?;
        for (what, text) in [("hosts", n.hosts), ("settings", n.settings)] {
            let Some(text) = text else { continue };
            match own::put(&format!("{what}.json"), n.seen.get(what).map(String::as_str), &text) {
                Ok(()) => {}
                Err(None) => refused.push(what),
                Err(Some(why)) => return Err(io::Error::other(why)),
            }
        }
    }
    let mut v = own::told()?;
    v["refused"] = refused.into();
    let all = macs::load();
    v["by"] = all.by.into();
    v["macs"] = all.macs.into_iter().map(|(id, m)| (id, m.name.into())).collect::<Map<String, Value>>().into();
    println!("{v}");
    Ok(())
}

/// That Mac does not use it any more. Where it was the only one, and has put it here, all goes
/// that is not needed any more; says how things stand then.
fn leave(id: &str) -> io::Result<()> {
    println!("{}", if !macs::left(id)? {
        about("pageleave", json!({ "mac": id }))?;
        "shared"
    } else if about("list", json!({}))?.is_some_and(|a| a["terms"].as_array().is_some_and(|l| l.iter().any(|t| t["ended"] != true))) {
        page_off()?;
        "kept"
    } else {
        quit()?;
        remove();
        "gone"
    });
    Ok(())
}

/// Nothing of the user's own ssh here is written. Returns only when there is no ssh.
fn to(machine: &str, rest: &[&str]) -> io::Error {
    let (dir, m) = (folder().join("ssh"), own::one(machine).unwrap_or(own::Machine::named(machine)));
    let label = m.label();
    let mut c = Command::new("ssh");
    c.arg("-F").arg(dir.join("config"));
    let quiet = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "RemoteCommand=none"];
    let at = m.at(&dir).into_iter().flatten().flat_map(|o| ["-o".into(), o]);
    // Whether a key opens it; asks nobody.
    if let ["try"] = rest {
        // What is said first counts.
        return c.args(quiet).args(["-o", "ControlPath=none", "-o", "PasswordAuthentication=no"]).args(at).args(["--", &label, "true"]).exec();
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
    c.exec()
}

// The page for devices.

/// The way there is Tailscale's, whose command only its own folders have.
pub fn tailscale() -> Option<String> {
    let path = env::var("PATH").unwrap_or_default();
    path.split(':').chain(["/usr/bin", "/usr/local/bin", "/usr/sbin", "/snap/bin"]).map(|d| format!("{d}/tailscale")).find(|p| p.starts_with('/') && fs::metadata(p).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0))
        .or_else(|| wsl::is().then(wsl::tailscale).flatten())
}

/// The page, from now on. `env`: what programs find in their environment.
pub fn page_with(env: Map<String, Value>, machines: Value) -> io::Result<Value> {
    let v = json!({
        "env": env, "machines": machines, "tailscale": tailscale(), "page": Path::new(&home()).join(".carterm/page").to_string_lossy(),
        "shell": { "argv": argv(None, None), "cwd": home() },
    });
    // First, that it may be started so.
    boot::on();
    let (line, mut from, _) = service(true)?;
    ask(&line, "page", v)?;
    let (a, ..) = next(&mut from).ok_or_else(gone)?;
    if a["t"] != "page" {
        return Err(io::Error::other(a["why"].to_string()));
    }
    wsl::on();
    Ok(a)
}
/// carTerm wants it, and says on the input how devices find it (`machines`). Our environment is
/// that of somebody who logs in.
fn page_on() -> io::Result<()> {
    let v: Value = serde_json::from_reader(io::stdin().lock())?;
    let mut a = page_with(own::environment(), v.get("machines").cloned().unwrap_or(json!([])))?;
    a["boot"] = (boot::how().is_some()).into();
    println!("{a}");
    Ok(())
}

fn page_off() -> io::Result<()> {
    about("pageoff", json!({}))?;
    let _ = fs::remove_file(folder().join("service.json"));
    boot::cron(false);
    Ok(())
}
/// How it stands, after that.
fn page(what: &str, v: Value) -> io::Result<i32> {
    println!("{}", about(what, v)?.unwrap_or(json!({ "state": "off" })));
    Ok(0)
}

/// The computer has started: devices find what they had, but for the programs.
fn again() -> io::Result<()> {
    if env::var_os("USER").is_none() && let Some(n) = env::var_os("LOGNAME") {
        // SAFETY: there are no other threads yet.
        unsafe { env::set_var("USER", n) };
    }
    let dir = folder();
    if service(false).is_ok() {
        return Ok(());
    }
    start(&dir, &dir.join("service")).map(|_| ())
}

/// All that was put or written here, by name: nothing else in these folders is ours.
pub fn remove() {
    boot::off();
    wsl::off();
    let (dir, all) = (folder(), PathBuf::from(home()).join(".carterm"));
    for f in ["service", "service.lock", "service.log", "service.json", "macs.json", "agent"] {
        let _ = fs::remove_file(dir.join(f));
    }
    for f in ["carterm-service", "version", "new"] {
        let _ = fs::remove_file(all.join("bin").join(f));
    }
    // These are ours as a whole.
    let _ = fs::remove_dir_all(dir.join("ssh"));
    let _ = fs::remove_dir_all(all.join("page"));
    let drafts = dir.join("drafts");
    let _ = fs::remove_dir_all(crate::files::shown(&drafts));
    for f in fs::read_dir(&drafts).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "json" || x == "new")) {
        let _ = fs::remove_file(f);
    }
    // Only when they are empty.
    for d in [drafts, dir, all.join("bin"), all] {
        let _ = fs::remove_dir(d);
    }
}

type Said = (Value, Option<OwnedFd>, Option<Vec<u8>>);
fn next(from: &mut Incoming) -> Option<Said> {
    Some(match from.frame()? {
        Frame::Json(j) => (serde_json::from_slice(&j).unwrap_or_default(), from.fds.pop_front(), None),
        Frame::Bytes(b) | Frame::Web(b) => (Value::Null, None, Some(b)),
    })
}
fn ask(to: &UnixStream, what: &str, mut v: Value) -> io::Result<()> {
    v["t"] = what.into();
    wire::send(to, 0, v.to_string().as_bytes(), None)
}

// The ssh session's terminal.

static BEFORE: OnceLock<libc::termios> = OnceLock::new();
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
            libc::tcsetattr(0, libc::TCSADRAIN, t);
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

fn show(id: &str, again: bool, host: Option<&str>, command: Option<&str>) -> io::Result<i32> {
    // SAFETY: before there are other threads.
    unsafe {
        env::set_var(MARKER, id);
        if env::var_os("SHELL").is_none_or(|s| s.is_empty()) {
            env::set_var("SHELL", "/bin/sh");
        }
    }
    let (mut line, mut from, _) = match service(true) {
        Ok(s) => s,
        Err(e) => {
            // Without it, as without us.
            eprintln!("carterm-service: {e}");
            let a = argv(host, command);
            return Err(Command::new(&a[0]).args(&a[1..]).exec());
        }
    };
    static NOW: Mutex<Option<UnixStream>> = Mutex::new(None);
    // Before there are other threads: they all leave it to the one that waits for it.
    // SAFETY: filled in here.
    let changes = unsafe {
        let mut s = std::mem::zeroed();
        libc::sigemptyset(&mut s);
        libc::sigaddset(&mut s, libc::SIGWINCH);
        libc::pthread_sigmask(libc::SIG_BLOCK, &s, std::ptr::null_mut());
        s
    };
    let mut out = io::stdout().lock();
    // Its output has been shown up to here.
    let mut at = None;
    loop {
        let mut v = json!({ "id": id, "want": "picture", "far": true, "since": at });
        if let Some(z) = size() {
            v["size"] = z;
        }
        ask(&line, "attach", v)?;
        let (mut said, mut master, _) = next(&mut from).ok_or_else(gone)?;
        if said["t"] == "failed" {
            if at.is_some() {
                // It was there a moment ago: its service has gone, and everything with it.
                return Err(io::Error::other("the program is gone"));
            }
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
            write!(out, "\x1b]6973;carterm-again={}\x07", if again { "none" } else { "new" })?;
        } else if at.is_none() {
            agent();
        }
        let Some(master) = master else { return Err(io::Error::other(said["why"].as_str().unwrap_or("no terminal").to_string())) };
        mode(true);
        *NOW.lock().unwrap() = Some(line.try_clone()?);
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
                pass(0, master);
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
            }
        }
        // It goes on as another version, or we took nothing for too long.
        at = Some(shown);
        (line, from, _) = service(false)?;
    }
}
