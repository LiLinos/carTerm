//! What carTerm and its ssh sessions run on a server (technical-design.md §23.7):
//! `shell <id> [again] [to <machine>] [run <command>]` in place of the login shell shows the
//! terminal with that id, or a new one. The session may break off at any time: the terminal is
//! the service's. `again`: carTerm knows of one with that id. `list`, `end <id>…`, `update`,
//! `quit`: about them. `to <machine>`: an ssh to another machine, by what `logins` has written
//! (§23.11). `page …`: the page for the user's devices; `again`: when the computer has started.
use crate::away;
use crate::tailscale::home;
use crate::wire::{self, BUILD, Frame, Incoming};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::io::{self, Write};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, symlink};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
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
        ["logins"] => logins().map(|()| 0),
        ["list"] => about("list", json!({})).map(|a| println!("{}", a.map_or(json!([]), |a| a["terms"].clone()))).map(|()| 0),
        ["end", ids @ ..] => about("end", json!({ "ids": ids })).map(|_| 0),
        // The one that runs goes on as this one; ssh sessions come back to it by themselves.
        ["update"] => update().map(|()| 0),
        ["quit"] => quit().map(|()| 0),
        ["remove"] => quit().map(|()| remove()).map(|()| 0),
        ["page", "on"] => page_on().map(|()| 0),
        ["page", "off"] => page_off().map(|()| 0),
        ["page"] => page("pagestate", json!({})),
        // None: no longer.
        ["page", "code", digits @ ..] => page("pagecode", json!({ "digits": digits.first() })),
        ["page", "drop", device] => page("pagedrop", json!({ "device": device })),
        ["again"] => again().map(|()| 0),
        _ => Err(io::Error::other("unknown words")),
    };
    mode(false);
    exit(r.unwrap_or_else(|e| {
        eprintln!("carterm-service: {e}");
        1
    }))
}

/// Of this computer: the home folder may be shared by several.
fn folder() -> PathBuf {
    let host = fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_default();
    let host: String = host.trim().chars().filter(|c| c.is_ascii_alphanumeric() || ".-_".contains(*c)).collect();
    PathBuf::from(home()).join(".carterm").join(if host.trim_matches('.').is_empty() { "server".into() } else { host })
}

/// The service of this user; `starts`: started if there is none.
fn service(starts: bool) -> io::Result<(UnixStream, Incoming, String)> {
    let dir = folder();
    let socket = dir.join("service");
    let line = match UnixStream::connect(&socket) {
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
fn about(what: &str, v: Value) -> io::Result<Option<Value>> {
    let Ok((line, mut from, _)) = service(false) else { return Ok(None) };
    ask(&line, what, v)?;
    match next(&mut from) {
        Some((v, ..)) if v["t"] == "failed" => Err(io::Error::other(v["why"].to_string())),
        Some((v, ..)) => Ok(Some(v)),
        None => Err(gone()),
    }
}
fn update() -> io::Result<()> {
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
/// Ends all there is.
fn quit() -> io::Result<()> {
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

// Other machines (§23.11).

/// Whole or not at all, and for nobody else to read.
fn write(file: &Path, s: &str) -> io::Result<()> {
    let new = file.with_extension("new");
    fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?.write_all(s.as_bytes())?;
    fs::rename(new, file)
}

/// How ssh gets to the user's other machines, as carTerm has it on the input: `config`, in which
/// `{}` stands for our folder, and the keys of theirs that it knows. Says our public key.
fn logins() -> io::Result<()> {
    #[derive(Deserialize)]
    struct Told {
        config: String,
        known: Vec<String>,
    }
    let t: Told = serde_json::from_reader(io::stdin().lock())?;
    let dir = folder().join("ssh");
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    write(&dir.join("config"), &t.config.replace("{}", &dir.to_string_lossy()))?;
    // Beside those that were accepted here.
    let (file, key) = (dir.join("known_hosts"), dir.join("key"));
    let mut known = fs::read_to_string(&file).unwrap_or_default();
    for l in &t.known {
        if !known.lines().any(|k| k == l) {
            known.push_str(&format!("{l}\n"));
        }
    }
    write(&file, &known)?;
    if !key.exists() {
        let name = fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_default();
        let made = Command::new("ssh-keygen").args(["-q", "-t", "ed25519", "-N", "", "-C", &format!("carTerm on {}", name.trim()), "-f"]).arg(&key).stdin(Stdio::null()).status()?;
        if !made.success() {
            return Err(io::Error::other("ssh-keygen does not work"));
        }
    }
    print!("{}", fs::read_to_string(key.with_extension("pub"))?);
    Ok(())
}

/// Nothing of the user's own ssh here is read or written. Returns only when there is no ssh.
fn to(machine: &str, rest: &[&str]) -> io::Error {
    let mut c = Command::new("ssh");
    c.arg("-F").arg(folder().join("ssh/config"));
    match rest {
        ["run", command] => c.args(["-t", "-o", "RemoteCommand=none", "--", machine, command]),
        // Whether our key opens it, there or at another address; asks nobody.
        ["try", at @ ..] => {
            if let [host, port] = at {
                c.args(["-o", &format!("HostName={host}"), "-o", &format!("Port={port}")]);
            }
            c.args(["-T", "-o", "ControlPath=none", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "RemoteCommand=none", "--", machine, "true"])
        }
        _ => c.args(["-t", "--", machine]),
    };
    c.exec()
}

// The page for devices.

/// The way there is Tailscale's, whose command only its own folders have.
fn tailscale() -> Option<String> {
    let path = env::var("PATH").unwrap_or_default();
    path.split(':').chain(["/usr/bin", "/usr/local/bin", "/usr/sbin", "/snap/bin"]).map(|d| format!("{d}/tailscale")).find(|p| p.starts_with('/') && fs::metadata(p).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0))
}

/// What carTerm has said on the input, with what only this server knows: its shell, and what
/// programs find in their environment when somebody logs in.
fn page_on() -> io::Result<()> {
    let mut v: Value = serde_json::from_reader(io::stdin().lock())?;
    let its: Map<String, Value> = env::vars_os().filter_map(|(k, v)| Some((k.into_string().ok()?, v.into_string().ok()?))).filter(|(k, _)| !k.starts_with("SSH_") && k != MARKER && k != "_").map(|(k, v)| (k, v.into())).collect();
    v["kit"]["env"] = its.into();
    v["kit"]["shell"] = json!({ "argv": argv(None, None), "cwd": home(), "env": { "TERM": "xterm-256color", "COLORTERM": "truecolor" } });
    v["tailscale"] = tailscale().into();
    v["page"] = Path::new(&home()).join(".carterm/page").to_string_lossy().into();
    // carTerm says what is run there, and we how to get there.
    let program = env::current_exe()?.to_string_lossy().into_owned();
    for h in v["kit"]["hosts"].as_array_mut().into_iter().flatten() {
        let name = h["name"].clone();
        // For ourselves; asks nobody. Where a login gets no files, carTerm knows what gives them.
        let ssh = |how: &str, what: Value| -> Value {
            let mut a = vec!["ssh".into(), "-F".into(), folder().join("ssh/config").to_string_lossy().into(), how.into()];
            a.extend(["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "RemoteCommand=none", "--"].map(Value::from));
            a.extend([name.clone(), what]);
            a.into()
        };
        h["reach"] = ssh("-T", away::COMMAND.into());
        h["sftp"] = h["sftp"].get(0).cloned().map_or_else(|| ssh("-s", "sftp".into()), |c| ssh("-T", c));
        let l = &mut h["launch"];
        if !l.is_object() {
            continue;
        }
        let rest = l["argv"].as_array().cloned().unwrap_or_default();
        l["argv"] = [vec![program.as_str().into(), "to".into(), name], rest].concat().into();
        l["cwd"] = home().into();
    }
    let (line, mut from, _) = service(true)?;
    ask(&line, "page", v)?;
    let (mut a, ..) = next(&mut from).ok_or_else(gone)?;
    if a["t"] != "page" {
        return Err(io::Error::other(a["why"].to_string()));
    }
    a["boot"] = (a["state"] != "missing" && at_boot(true)).into();
    println!("{a}");
    Ok(())
}

fn page_off() -> io::Result<()> {
    about("pageoff", json!({}))?;
    let _ = fs::remove_file(folder().join("service.json"));
    at_boot(false);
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
    if folder().join("service.json").exists() { service(true).map(|_| ()) } else { Ok(()) }
}

/// The user's table of cron with our line in it, or without; None: as it is.
fn with_line(table: &str, on: bool) -> Option<String> {
    const LINE: &str = r#"@reboot "$HOME/.carterm/bin/carterm-service" again"#;
    let (is_ours, has) = (|l: &str| l.trim() == LINE, table.lines().any(|l| l.trim() == LINE));
    if has == on {
        return None;
    }
    Some(match on {
        true => format!("{table}{}{LINE}\n", if table.is_empty() || table.ends_with('\n') { "" } else { "\n" }),
        false => table.split_inclusive('\n').filter(|l| !is_ours(l)).collect(),
    })
}
/// Whether it is so now. A table that cannot be read is left alone.
fn at_boot(on: bool) -> bool {
    let cron = || { let mut c = Command::new("crontab"); c.env("LC_ALL", "C"); c };
    let Ok(old) = cron().arg("-l").output() else { return !on };
    let said = String::from_utf8_lossy(&old.stderr).to_lowercase();
    if !old.status.success() && !said.contains("no crontab") && !said.contains("no such file") {
        return !on;
    }
    let Ok(table) = String::from_utf8(old.stdout) else { return !on };
    let Some(new) = with_line(&table, on) else { return true };
    if new.is_empty() {
        return cron().arg("-r").status().is_ok_and(|s| s.success());
    }
    let write = || -> io::Result<bool> {
        let mut c = cron().arg("-").stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null()).spawn()?;
        c.stdin.take().ok_or_else(gone)?.write_all(new.as_bytes())?;
        Ok(c.wait()?.success())
    };
    write().unwrap_or(false)
}

/// All that was put or written here, by name: nothing else in these folders is ours.
fn remove() {
    at_boot(false);
    let (dir, all) = (folder(), PathBuf::from(home()).join(".carterm"));
    for f in ["service", "service.lock", "service.log", "service.json", "agent"] {
        let _ = fs::remove_file(dir.join(f));
    }
    for f in ["carterm-service", "version", "new"] {
        let _ = fs::remove_file(all.join("bin").join(f));
    }
    // These are ours as a whole.
    let _ = fs::remove_dir_all(dir.join("ssh"));
    let _ = fs::remove_dir_all(all.join("page"));
    let drafts = dir.join("drafts");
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

fn argv(host: Option<&str>, command: Option<&str>) -> Vec<String> {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_line_in_the_table_of_cron() {
        let ours = "@reboot \"$HOME/.carterm/bin/carterm-service\" again\n";
        assert_eq!(with_line("", true).unwrap(), ours);
        for t in ["# mine\n0 3 * * * /srv/backup.sh\n", "0 3 * * * x %a\n\n"] {
            let with = with_line(t, true).unwrap();
            assert_eq!(with, t.to_string() + ours);
            assert_eq!((with_line(&with, true), with_line(&with, false), with_line(t, false)), (None, Some(t.into()), None));
        }
        assert_eq!(with_line("@daily x", true).unwrap(), "@daily x\n".to_string() + ours);
        assert_eq!(with_line(&format!("{ours}@daily x"), false).unwrap(), "@daily x");
    }
}
