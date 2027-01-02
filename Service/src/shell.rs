//! What carTerm and its ssh sessions run on a server (technical-design.md §23.7):
//! `shell <id> [again] [in <folder>] [to <machine>] [run <command>]` in place of the login shell
//! shows the terminal with that id, or a new one. The session may break off at any time: the
//! terminal is the service's. `again`: carTerm knows of one with that id; `in`: only without ssh.
//! `list`, `end <id>…`, `update`, `quit`: about them. `to <machine>`: an ssh to another machine;
//! `settings`: which there are (§23.12), `leave <id>`: a Mac goes. `page …`: the page for the
//! user's devices; `again`: when the computer has started.
//! `at <address> …`: all that at another machine's service, without ssh (`at.rs`); for that are
//! `probe` and `files`.
use crate::os::{self, OwnedFd, UnixStream};
#[cfg(unix)]
use crate::at;
use crate::{boot, macs, own, session, wsl};
use crate::tailscale::home;
use crate::wire::{self, BUILD, Frame, Incoming};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::io::{self, Read};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio, exit};
use std::time::{Duration, UNIX_EPOCH};
use std::{env, fs, thread};

pub fn run(args: &[&str]) -> ! {
    crate::setup::nobody_reads("carterm-service");
    let r = does(args);
    session::over();
    exit(r.unwrap_or_else(|e| {
        #[cfg(unix)]
        let status = at::address().map_or(1, |_| at::status(&e));
        #[cfg(windows)]
        let status = 1;
        // In a tab carTerm says that itself, and what helps.
        if status != 254 || !args.contains(&"shell") {
            eprintln!("carterm-service: {e}");
        }
        status
    }))
}
pub fn does(args: &[&str]) -> io::Result<i32> {
    match args {
        ["shell", id, rest @ ..] => {
            let (again, rest) = match rest { ["again", r @ ..] => (true, r), r => (false, r) };
            let (cwd, rest) = match rest { ["in", d, r @ ..] => (Some(*d), r), r => (None, r) };
            let (host, rest) = match rest { ["to", h, r @ ..] => (Some(*h), r), r => (None, r) };
            let command = match rest { ["run", c] => Some(*c), _ => None };
            session::show(id, again, cwd, host, command)
        }
        // `carterm`, where this is not called so; and what it runs to get at another service.
        ["cli", rest @ ..] => Ok(crate::cli::run(rest)),
        ["via", service, rest @ ..] => crate::client::via(service, rest),
        ["mcp"] => Ok(crate::mcp::run(crate::client::who())),
        // Started by the service (§24.6).
        ["scripts"] => Ok(crate::lua::run()),
        ["to", machine, rest @ ..] => session::to(machine, rest),
        // `as`: the Mac that uses it from now on, by its id and its name.
        ["settings", rest @ ..] => {
            let (put, rest) = match rest { ["put", r @ ..] => (true, r), r => (false, r) };
            match rest { ["as", id, name] => macs::came(id, name).map(|_| ()), _ => Ok(()) }.and_then(|()| settings(put)).map(|()| 0)
        }
        ["leave", id] => leave(id).map(|()| 0),
        ["list"] => about("list", json!({})).map(|a| println!("{}", a.map_or(json!([]), |a| a["terms"].clone()))).map(|()| 0),
        ["watch"] => watch().map(|()| 0),
        ["end", ids @ ..] => close(ids).map(|()| 0),
        ["rename", id, name @ ..] => about("rename", json!({ "id": id, "name": name.join(" ") })).map(|_| 0),
        ["seen", id] => about("seen", json!({ "id": id })).map(|_| 0),
        ["loosen", id] => about("loosen", json!({ "id": id })).map(|_| 0),
        // The one that runs goes on as this one; ssh sessions come back to it by themselves.
        ["update"] => update(&env::current_exe()?).map(|()| 0),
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
        // The network of services (§23.14): who is in it and which one this is; and, with the
        // records of a service that has let this one in on the input, from now on as it has it.
        ["link"] => linked("members", json!({})),
        ["link", "join"] => {
            let mut said = String::new();
            io::stdin().lock().read_to_string(&mut said)?;
            linked("join", json!({ "records": serde_json::from_str::<Value>(&said).map_err(io::Error::other)? }))
        }
        // … lets another service in, which says on the input who it is (`Ask::Admit`): the
        // answer has the records that it begins with. For one that is alone and uses this one.
        ["link", "admit"] => {
            let mut said = String::new();
            io::stdin().lock().read_to_string(&mut said)?;
            linked("admit", serde_json::from_str::<Value>(&said).map_err(io::Error::other)?)
        }
        // … takes a tab over from another service: what is known of it on the input, as that
        // service told it (`Ask::Adopt`).
        ["link", "take"] => {
            let mut said = String::new();
            io::stdin().lock().read_to_string(&mut said)?;
            linked("adopt", serde_json::from_str::<Value>(&said).map_err(io::Error::other)?)
        }
        // … hears what another service has of the network's machines, on the input, and says
        // what this one has: carTerm carries both, where the two have no line (`machines.rs`).
        ["link", "machines"] => {
            let mut said = String::new();
            io::stdin().lock().read_to_string(&mut said)?;
            linked("machines", json!({ "theirs": serde_json::from_str::<Value>(&said).ok() }))
        }
        ["again"] => again().map(|()| 0),
        // Windows runs these, where this is its Linux (§23.13).
        ["hold"] => wsl::hold().map(|()| 0),
        ["window"] => wsl::window().map(|()| 0),
        #[cfg(windows)]
        ["uninstall"] => wsl::uninstall().map(|()| 0),
        // The one of another machine, by the address of its page.
        #[cfg(unix)]
        ["at", address, rest @ ..] => at::run(address, rest),
        #[cfg(unix)]
        ["find", names @ ..] => Ok(at::find(names)),
        ["probe"] => probe().map(|()| 0),
        ["listeners"] => match os::listeners() {
            Some(l) => { print!("{l}"); Ok(0) }
            None => Ok(Command::new("/bin/sh").args(["-c", &own::built().ports]).stdin(Stdio::null()).status()?.code().unwrap_or(1)),
        },
        // Every other system is asked by a script (`ServerSample`).
        #[cfg(windows)]
        ["load", folder] => { print!("{}", os::load(&os::own(folder))); Ok(0) }
        ["files"] => crate::sftpd::serve(io::stdin().lock(), os::out()?).map(|()| 0),
        _ => Err(io::Error::other("unknown words")),
    }
}
/// One word about the network, to a service that is started for it if there is none.
fn linked(what: &str, v: Value) -> io::Result<i32> {
    let (line, mut from, _) = service(true)?;
    ask(&line, what, v)?;
    match next(&mut from) {
        Some((v, ..)) if v["t"] == "failed" => Err(io::Error::other(v["why"].as_str().unwrap_or("?").to_string())),
        Some((v, ..)) => {
            println!("{v}");
            Ok(0)
        }
        None => Err(gone()),
    }
}
/// How things stand here, for a Mac that does not come by ssh (`ServerService.probe`).
fn probe() -> io::Result<()> {
    let page = os::ours().join("page/version");
    println!("system {}\nmachine {}\nbuild {BUILD}\nversion {}\npage {}", env::consts::OS, env::consts::ARCH, crate::setup::version(), fs::read_to_string(page).unwrap_or_default().trim());
    println!("id {}", fs::read_to_string(folder().join("id")).unwrap_or_default().trim());
    // It has made its socket when it was started.
    let since = fs::symlink_metadata(folder().join("service")).and_then(|m| m.modified()).ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok());
    println!("since {}", since.map_or(String::new(), |s| s.as_secs().to_string()));
    println!("terminals {}", about("list", json!({}))?.map_or(json!([]), |a| a["terms"].clone()));
    Ok(())
}

/// Of this computer: the home folder may be shared by several.
pub fn folder() -> PathBuf {
    let host: String = os::hostname().chars().filter(|c| c.is_ascii_alphanumeric() || ".-_".contains(*c)).collect();
    os::ours().join(if host.trim_matches('.').is_empty() { "server".into() } else { host })
}

/// The service of this user, and how it greets; `starts`: started if there is none.
pub fn service(starts: bool) -> io::Result<(UnixStream, Incoming, Value)> {
    let here = || {
        if let Some(sock) = env::var("CARTERM_SERVICE_SOCKET").ok().filter(|s| !s.is_empty()) {
            return UnixStream::connect(&sock);
        }
        let dir = folder();
        let socket = dir.join("service");
        match UnixStream::connect(&socket) {
            Err(_) if starts && boot::start() => UnixStream::connect(&socket),
            Err(_) if starts => session::start(&dir, &socket),
            r => r,
        }
    };
    #[cfg(unix)]
    let line = at::address().map_or_else(here, at::connect)?;
    #[cfg(windows)]
    let line = here()?;
    line.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mut from = Incoming::new(line.try_clone()?);
    let hello = next(&mut from).map(|n| n.0).filter(|v| v["t"] == "hello").ok_or_else(gone)?;
    line.set_read_timeout(None)?;
    Ok((line, from, hello))
}
pub fn gone() -> io::Error {
    io::Error::new(io::ErrorKind::NotConnected, "the service does not answer")
}

/// Who the user is: a user that a directory service knows is in no file here.
#[cfg(unix)]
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
/// `program`: the new one.
pub fn update(program: &Path) -> io::Result<()> {
    // Where there is one, it is the user's systemd that has it from now on.
    boot::by_systemd();
    let Ok((line, mut from, hello)) = service(false) else { return Ok(()) };
    if hello["build"] == BUILD {
        return Ok(());
    }
    ask(&line, "update", json!({ "path": program.to_string_lossy(), "far": true }))?;
    // It says something only when it does not work.
    if let Some((v, ..)) = next(&mut from) {
        return Err(io::Error::other(v["why"].to_string()));
    }
    // Where the socket cannot be handed over, nobody listens for a moment.
    let now = (0..60).find_map(|_| service(false).map_err(|_| thread::sleep(Duration::from_millis(50))).ok()).map_or(Value::Null, |s| s.2["build"].clone());
    if now == BUILD { Ok(()) } else { Err(io::Error::other(format!("still {now}"))) }
}
/// Streams `terminals <list>` whenever terminals or their status change, until stdin closes
/// (a line on stdin asks for the current list now). Does not start an idle service.
fn watch() -> io::Result<()> {
    use std::io::{BufRead, Write};
    use std::net::Shutdown;
    use std::sync::mpsc;
    enum Event {
        Ask,
        Said(u32, Option<Value>),
    }
    let (tx, rx) = mpsc::channel();
    let ask_tx = tx.clone();
    thread::spawn(move || {
        io::stdin().lock().lines().map_while(Result::ok).for_each(|_| _ = ask_tx.send(Event::Ask));
        exit(0);
    });
    let (mut n, mut wait, mut had_none) = (0u32, 2u64, false);
    loop {
        n = n.wrapping_add(1);
        match service(false) {
            Ok((line, mut from, _)) if ask(&line, "watch", json!({})).is_ok() => {
                wait = 2;
                had_none = false;
                let tx = tx.clone();
                thread::spawn(move || {
                    while let Some(f) = from.frame() {
                        if let Frame::Json(j) = f {
                            let _ = tx.send(Event::Said(n, serde_json::from_slice(&j).ok()));
                        }
                    }
                    let _ = tx.send(Event::Said(n, None));
                });
                let mut within = Duration::from_secs(8);
                loop {
                    match rx.recv_timeout(within) {
                        Ok(Event::Ask) if ask(&line, "list", json!({})).is_ok() => within = Duration::from_secs(8),
                        Ok(Event::Said(m, _)) if m != n => {}
                        Ok(Event::Said(_, Some(v))) => {
                            if v["terms"].is_array() {
                                println!("terminals {}", v["terms"]);
                                let _ = io::stdout().flush();
                            }
                            within = Duration::from_secs(365 << 16);
                        }
                        _ => break,
                    }
                }
                let _ = line.shutdown(Shutdown::Both);
            }
            _ => {
                if !had_none {
                    println!("terminals []");
                    let _ = io::stdout().flush();
                    had_none = true;
                }
            }
        }
        while let Ok(Event::Said(..)) = rx.recv_timeout(Duration::from_secs(wait)) {}
        wait = (wait * 2).min(10);
    }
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

// The page for devices.

/// The page, from now on. `env`: what programs find in their environment.
pub fn page_with(env: Map<String, Value>, machines: Value) -> io::Result<Value> {
    let v = json!({
        "env": env, "machines": machines, "tailscale": session::tailscale(), "page": os::ours().join("page").to_string_lossy(),
        "shell": { "argv": session::argv(None, None), "cwd": os::said(Path::new(&home())) },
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
#[cfg(windows)]
use boot::guard as again;
#[cfg(unix)]
fn again() -> io::Result<()> {
    if env::var_os("USER").is_none() && let Some(n) = env::var_os("LOGNAME") {
        // SAFETY: there are no other threads yet.
        unsafe { env::set_var("USER", n) };
    }
    let dir = folder();
    if service(false).is_ok() {
        return Ok(());
    }
    session::start(&dir, &dir.join("service")).map(|_| ())
}

/// All that was put or written here, by name: nothing else in these folders is ours.
pub fn remove() {
    #[cfg(unix)]
    crate::setup::is_called_so(false);
    boot::off();
    wsl::off();
    let (dir, all) = (folder(), os::ours());
    // `service.new`: what was being written when it was cut short.
    for f in ["service", "service.lock", "starting.lock", "guard.lock", "service.log", "service.json", "service.new", "macs.json", "agent", "id", "service.link", "service.link.pub", "service.members", "service.members.new", "service.machines", "service.scripts"] {
        let _ = fs::remove_file(dir.join(f));
    }
    for f in ["carterm-service", "version", "new"] {
        let _ = fs::remove_file(all.join("bin").join(f));
    }
    // These are ours as a whole.
    let _ = fs::remove_dir_all(dir.join("ssh"));
    // The last two are there only if they were cut short.
    for d in ["page", "update", "install"] {
        let _ = fs::remove_dir_all(all.join(d));
    }
    #[cfg(windows)]
    os::remove(&all.join("bin"));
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

pub type Said = (Value, Option<OwnedFd>, Option<Vec<u8>>);
pub fn next(from: &mut Incoming) -> Option<Said> {
    Some(match from.frame()? {
        Frame::Json(j) => (serde_json::from_slice(&j).unwrap_or_default(), from.fds.pop_front(), None),
        Frame::Bytes(b) | Frame::Web(b) => (Value::Null, None, Some(b)),
    })
}
pub fn ask(to: &UnixStream, what: &str, mut v: Value) -> io::Result<()> {
    v["t"] = what.into();
    wire::send(to, 0, v.to_string().as_bytes(), None)
}
