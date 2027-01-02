//! The service of another machine without ssh (technical-design.md §23.13), for a Mac: by the
//! address of its page, as a device that was paired. `carterm-service at <address> <words>` says
//! to it what it would say to one of its own machine (`wire.rs`), or has it run the words there.
//! For these it has no words of its own: `who` is there; `pair <digits> <name> [<id>]`; `forget`,
//! which it does on both sides; `watch`: whether it can be reached, and its terminals, until the
//! input ends (a line on that: look at once); `forward <port or socket>:<to>:<port>`, as `ssh -L`,
//! as long;
//! `passed <what a device asked about a terminal there>`, for its answer.
//! `find <name>…`: which of those machines have a page. `afar.rs` is the other side.
use crate::os::{self, End, OwnedFd, UnixListener, UnixStream};
use crate::shell::{ask, gone, next, service};
use crate::wire::{self, Frame};
use serde_json::{Value, json};
use std::io::{self, BufRead, ErrorKind, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::process::{Command, Stdio};
use std::sync::{Arc, OnceLock, mpsc};
use std::time::Duration;
use std::{env, thread};

static AT: OnceLock<String> = OnceLock::new();
/// How long it may take to answer.
const PATIENCE: u64 = 15;

pub fn run(address: &str, words: &[&str]) -> io::Result<i32> {
    let a = AT.get_or_init(|| address.trim_end_matches('/').into());
    match words {
        ["who"] => who(a).map(|v| println!("{v}")).map(|()| 0),
        ["pair", digits, name, id @ ..] => pair(a, digits, name, id.first()),
        ["forget"] => forget(a),
        ["watch"] => watch(),
        ["forward", way] => forward(way),
        ["passed", said] => passed(said),
        // This one shows the terminal itself.
        ["shell", ..] => crate::shell::does(words),
        _ => relayed(words),
    }
}
/// None: this process has to do with the service here.
pub fn address() -> Option<&'static str> {
    AT.get().map(String::as_str)
}
/// How it ends when it cannot do that, as ssh has it: 255 is for the connection. 254: this Mac is
/// not paired there.
pub fn status(e: &io::Error) -> i32 {
    match e.kind() {
        ErrorKind::PermissionDenied => 254,
        ErrorKind::Other | ErrorKind::InvalidInput | ErrorKind::Unsupported => 1,
        _ => 255,
    }
}

// To the page's port.

/// A name is asked for by TLS, the system's own; without that only this machine's own is asked.
pub fn port(a: &str, within: u64) -> io::Result<(UnixStream, &str)> {
    if let Some(h) = a.strip_prefix("https://") {
        let (host, port) = h.split_once(':').unwrap_or((h, "443"));
        return Ok((os::secure(host, port, within as i32)?.into(), h));
    }
    let h = a.strip_prefix("http://").filter(|h| ["127.0.0.1:", "localhost:", "[::1]:"].iter().any(|n| h.starts_with(n))).ok_or(ErrorKind::InvalidInput)?;
    let t = TcpStream::connect(h)?;
    t.set_nodelay(true)?;
    Ok((OwnedFd::from(t).into(), h))
}
/// What it answers, up to the empty line.
pub fn head(s: &mut UnixStream, within: u64) -> io::Result<String> {
    let (mut b, mut one) = (vec![], [0]);
    s.set_read_timeout(Some(Duration::from_secs(within)))?;
    while !b.ends_with(b"\r\n\r\n") {
        if b.len() > 16 << 10 || s.read(&mut one)? == 0 {
            return Err(gone());
        }
        b.push(one[0]);
    }
    s.set_read_timeout(None)?;
    Ok(String::from_utf8_lossy(&b).into_owned())
}
pub fn is(head: &str, status: &str) -> bool {
    head.split(' ').nth(1) == Some(status)
}
/// One question; its answer's head, and what it is.
pub fn asks(a: &str, what: &str, key: Option<&str>, more: Option<Value>, within: u64) -> io::Result<(String, String)> {
    let (mut s, host) = port(a, within)?;
    let mut q = format!("{what} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n");
    if let Some(k) = key {
        q += &format!("Authorization: Bearer {k}\r\n");
    }
    let more = more.map_or(String::new(), |v| v.to_string());
    if !more.is_empty() {
        q += &format!("Origin: {a}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n", more.len());
    }
    s.write_all((q + "\r\n" + &more).as_bytes())?;
    let (h, mut b) = (head(&mut s, within)?, vec![]);
    s.set_read_timeout(Some(Duration::from_secs(within)))?;
    let _ = s.take(64 << 10).read_to_end(&mut b);
    Ok((h, String::from_utf8_lossy(&b).into_owned()))
}
/// Asks this machine's own carterm-service for a cached member pass for `a` (§25.3).
fn member_pass(a: &str, fresh: bool) -> Option<String> {
    use std::path::PathBuf;
    let mut places: Vec<PathBuf> = ["CARTERM_SERVICE_SOCKET", "CARTERM_AGENT_SOCKET"]
        .into_iter()
        .filter_map(|k| env::var(k).ok().filter(|v| !v.is_empty()).map(PathBuf::from))
        .collect();
    // Isolated test runs (`CARTERM_KEYCHAIN`) only use an explicit service socket, never the host user's.
    if env::var_os("CARTERM_KEYCHAIN").is_none() {
        if cfg!(target_os = "macos") {
            places.push(os::ours().join("service"));
            places.push(os::ours().join("service-debug"));
        } else {
            places.push(crate::shell::folder().join("service"));
        }
    }
    for path in places {
        let Ok(s) = UnixStream::connect(&path) else { continue };
        let _ = s.set_read_timeout(Some(Duration::from_secs(2)));
        let Ok(copy) = s.try_clone() else { continue };
        let mut from = wire::Incoming::new(copy);
        if next(&mut from).is_none_or(|(v, ..)| v["t"] != "hello") {
            continue;
        }
        let _ = s.set_read_timeout(Some(Duration::from_secs(10)));
        if ask(&s, "pass", json!({ "url": a, "fresh": fresh })).is_err() {
            continue;
        }
        if let Some((v, ..)) = next(&mut from) && let Some(p) = v["pass"].as_str().filter(|p| !p.is_empty()) {
            return Some(p.into());
        }
    }
    None
}
fn open_line(a: &str, key: &str) -> io::Result<Result<UnixStream, String>> {
    let (mut s, host) = port(a, PATIENCE)?;
    s.write_all(format!("GET /line HTTP/1.1\r\nHost: {host}\r\nAuthorization: Bearer {key}\r\nConnection: Upgrade\r\nUpgrade: carterm\r\n\r\n").as_bytes())?;
    let h = head(&mut s, PATIENCE)?;
    match h.split(' ').nth(1).unwrap_or_default() {
        "101" => Ok(Ok(s)),
        "401" => Ok(Err("401".into())),
        "404" | "405" => Err(io::Error::other("the carTerm there is too old for that: update it there")),
        // Whoever stands before it says that it is not there.
        _ => Err(io::Error::new(ErrorKind::NotConnected, format!("no service there: {}", h.lines().next().unwrap_or_default()))),
    }
}
/// The service there, as `UnixStream::connect` gives the one here.
/// Uses the paired keychain key if present; otherwise falls back to this Mac's cached mesh member
/// pass, refreshing once on 401 (§25.3).
pub fn connect(a: &str) -> io::Result<UnixStream> {
    if let Some(key) = key::find(a) {
        return match open_line(a, &key)? {
            Ok(s) => Ok(s),
            Err(_) => Err(not_paired()),
        };
    }
    let Some(pass) = member_pass(a, false) else { return Err(not_paired()) };
    match open_line(a, &pass)? {
        Ok(s) => Ok(s),
        Err(_) => {
            let Some(fresh) = member_pass(a, true) else { return Err(not_paired()) };
            match open_line(a, &fresh)? {
                Ok(s) => Ok(s),
                Err(_) => Err(not_paired()),
            }
        }
    }
}
fn not_paired() -> io::Error {
    io::Error::new(ErrorKind::PermissionDenied, "this Mac is not paired there")
}

// Who is there, and whether it knows this Mac.

/// `server`: what it calls itself, `id`: which one it is; without them it is a Mac. `paired`.
fn who(a: &str) -> io::Result<Value> {
    let token = key::find(a).or_else(|| member_pass(a, false));
    let (h, said) = asks(a, "GET /api/session", token.as_deref(), None, PATIENCE)?;
    let v: Value = serde_json::from_str(&said).unwrap_or_default();
    if is(&h, "200") && v["paired"].is_boolean() { Ok(v) } else { Err(io::Error::other("no carTerm there")) }
}
/// By the digits that the other machine shows. `wrong`, or `none`: it shows none any more.
fn pair(a: &str, digits: &str, name: &str, id: Option<&&str>) -> io::Result<i32> {
    let (h, said) = asks(a, "POST /api/pair", None, Some(json!({ "code": digits, "name": name, "id": id })), PATIENCE)?;
    let said: Value = serde_json::from_str(&said).unwrap_or_default();
    if let Some(why) = said["error"].as_str() {
        println!("{why}");
        return Ok(1);
    }
    let cookie = h.lines().find_map(|l| l.split_once(": carterm=")?.1.split(';').next());
    let key = said["key"].as_str().or(cookie).filter(|_| is(&h, "200")).ok_or_else(|| io::Error::other("no carTerm there"))?;
    key::keep(a, key).inspect_err(|_| _ = asks(a, "DELETE /api/session", Some(key), None, PATIENCE)).map(|()| 0)
}
/// There, if it can be reached, and here. Only revokes paired keychain keys — never revokes a
/// cached mesh member pass, which would disconnect the mesh line (§25.3).
fn forget(a: &str) -> io::Result<i32> {
    if let Some(k) = key::find(a) {
        let _ = asks(a, "DELETE /api/session", Some(&k), None, 5);
    }
    key::drop(a);
    Ok(0)
}
/// Each as soon as it answers.
pub fn find(names: &[&str]) -> i32 {
    let all = names.iter().flat_map(|n| ["", ":8443", ":10443"].map(|p| format!("https://{n}{p}")));
    let all: Vec<_> = all.map(|a| thread::spawn(move || {
        let Ok((h, said)) = asks(&a, "GET /api/session", None, None, 8) else { return };
        let v: Value = serde_json::from_str(&said).unwrap_or_default();
        if is(&h, "200") && v["paired"].is_boolean() {
            println!("{}", json!({ "address": a, "server": v["server"], "id": v["id"] }));
        }
    })).collect();
    all.into_iter().for_each(|t| _ = t.join());
    0
}

/// The key that this Mac is let in with: in the login keychain, by macOS's own `security`, as the
/// app has the passwords there (`PasswordStore`). For tests: `CARTERM_KEYCHAIN`, another one;
/// `CARTERM_KEY`, the key itself.
mod key {
    use super::*;
    const SERVICE: &str = "carTerm service";

    fn security(words: &[&str], said: &str) -> io::Result<String> {
        let own = env::var("CARTERM_KEYCHAIN").ok();
        // Told of one that is not there, it takes the user's.
        if own.as_ref().is_some_and(|k| !std::path::Path::new(k).is_file()) {
            return Err(io::Error::other("no such keychain"));
        }
        let mut c = Command::new("/usr/bin/security").args(words).args(own.filter(|_| said.is_empty())).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
        // On its input: every program can read what another was started with.
        let _ = c.stdin.take().map(|mut i| i.write_all(said.as_bytes()));
        let o = c.wait_with_output()?;
        let text = |b: &[u8]| String::from_utf8_lossy(b).trim().to_string();
        if o.status.success() { Ok(text(&o.stdout)) } else { Err(io::Error::other(text(&o.stderr))) }
    }
    pub fn find(a: &str) -> Option<String> {
        let told = env::var("CARTERM_KEY").ok().filter(|k| !k.is_empty());
        told.or_else(|| security(&["find-generic-password", "-a", a, "-s", SERVICE, "-w"], "").ok())
    }
    pub fn keep(a: &str, key: &str) -> io::Result<()> {
        if !a.bytes().chain(key.bytes()).all(|b| b.is_ascii_graphic() && !b"\"\\".contains(&b)) {
            return Err(ErrorKind::InvalidInput.into());
        }
        let place = env::var("CARTERM_KEYCHAIN").map_or(String::new(), |k| format!(" \"{k}\""));
        security(&["-i"], &format!("add-generic-password -U -a \"{a}\" -s \"{SERVICE}\" -l \"carTerm: {a}\" -D \"carTerm key\" -w \"{key}\"{place}\n")).map(|_| ())
    }
    pub fn drop(a: &str) {
        let _ = security(&["delete-generic-password", "-a", a, "-s", SERVICE], "");
    }
}

// What goes on over it.

fn passed(said: &str) -> io::Result<i32> {
    let (line, mut from, _) = service(false)?;
    ask(&line, "passed", json!({ "said": said }))?;
    let (v, ..) = next(&mut from).ok_or_else(gone)?;
    print!("{}", v["said"].as_str().unwrap_or(""));
    Ok((v["t"] == "failed") as i32)
}
/// The words are run there, with this one's input and output.
fn relayed(words: &[&str]) -> io::Result<i32> {
    let (line, mut from, _) = service(false)?;
    ask(&line, "run", json!({ "words": words }))?;
    thread::spawn(move || {
        let (mut b, mut i) = (vec![0; 64 << 10], io::stdin().lock());
        while let Ok(n) = i.read(&mut b) {
            if wire::send(&line, 1, &b[..n], None).is_err() || n == 0 {
                break;
            }
        }
    });
    let mut out = os::out()?;
    loop {
        match from.frame().ok_or_else(gone)? {
            Frame::Json(j) => {
                let v: Value = serde_json::from_slice(&j).unwrap_or_default();
                match v["t"].as_str() {
                    Some("exit") => return Ok(v["status"].as_i64().unwrap_or(255) as i32),
                    _ => eprint!("{}", v["why"].as_str().unwrap_or("")),
                }
            }
            Frame::Bytes(b) | Frame::Web(b) => out.write_all(&b)?,
        }
    }
}

/// `on <system>`, `terminals <list>`, `off <why>` or `unpaired`, each on a line, whenever it is so.
fn watch() -> io::Result<i32> {
    /// Somebody wants to know now; what the line says, by its number.
    enum Heard {
        Asked,
        Said(u32, Option<Value>),
    }
    let (tell, told) = mpsc::channel();
    let asks = tell.clone();
    thread::spawn(move || {
        io::stdin().lock().lines().map_while(Result::ok).for_each(|_| _ = asks.send(Heard::Asked));
        std::process::exit(0);
    });
    let (mut n, mut wait) = (0, 2);
    loop {
        n += 1;
        let line = service(false).and_then(|(line, mut from, hello)| {
            ask(&line, "watch", json!({}))?;
            println!("on {}", hello["system"].as_str().unwrap_or("linux"));
            let tell = tell.clone();
            thread::spawn(move || {
                while let Some(f) = from.frame() {
                    if let Frame::Json(j) = f {
                        let _ = tell.send(Heard::Said(n, serde_json::from_slice(&j).ok()));
                    }
                }
                let _ = tell.send(Heard::Said(n, None));
            });
            Ok(line)
        });
        match line {
            Ok(line) => {
                wait = 2;
                // It answers within some seconds, or is not there any more.
                let mut within = Duration::from_secs(8);
                loop {
                    match told.recv_timeout(within) {
                        Ok(Heard::Asked) if ask(&line, "list", json!({})).is_ok() => within = Duration::from_secs(8),
                        Ok(Heard::Said(m, _)) if m != n => {}
                        Ok(Heard::Said(_, Some(v))) => {
                            if v["terms"].is_array() {
                                println!("terminals {}", v["terms"]);
                            }
                            within = Duration::from_secs(365 << 16);
                        }
                        _ => break,
                    }
                }
                let _ = line.shutdown(Shutdown::Both);
                println!("off {}", gone());
            }
            Err(e) if e.kind() == ErrorKind::PermissionDenied => println!("unpaired"),
            Err(e) => println!("off {e}"),
        }
        // Asked meanwhile, or by and by.
        while let Ok(Heard::Said(..)) = told.recv_timeout(Duration::from_secs(wait)) {}
        wait = (wait * 2).min(30);
    }
}

/// `<port>:<to>:<port>`: whoever connects here is there. A path in place of the port: a socket that
/// no other user gets to, for the service here (`doors.rs`), as long as that machine is in reach.
fn forward(way: &str) -> io::Result<i32> {
    let (own, to) = way.split_once(':').ok_or(ErrorKind::InvalidInput)?;
    let goes = |s: End, stays: bool| {
        let to = to.to_string();
        thread::spawn(move || {
            let s = Arc::new(s);
            if let Err(e) = through(&s, &to) {
                s.over();
                if !stays && status(&e) >= 254 {
                    std::process::exit(status(&e));
                }
            }
        });
    };
    let begins = |at: String| {
        println!("on {at}");
        thread::spawn(|| {
            let _ = io::stdin().lock().read_to_end(&mut vec![]);
            std::process::exit(0);
        });
    };
    if own.starts_with('/') {
        drop(service(false)?);
        let l = UnixListener::bind(own)?;
        begins(own.into());
        l.incoming().flatten().for_each(|s| goes(s.into(), false));
        return Ok(0);
    }
    let port: u16 = own.parse().map_err(|_| ErrorKind::InvalidInput)?;
    // Taken, say: no matter of the connection.
    let l = TcpListener::bind(("127.0.0.1", port)).map_err(|e| io::Error::other(e.to_string()))?;
    begins(l.local_addr()?.port().to_string());
    for s in l.incoming().flatten() {
        let _ = s.set_nodelay(true);
        goes(s.into(), true);
    }
    Ok(0)
}
/// Nobody answers there: no matter of the connection either.
fn through(s: &Arc<End>, to: &str) -> io::Result<()> {
    let (line, mut from, _) = service(false)?;
    ask(&line, "reach", json!({ "at": to }))?;
    match next(&mut from).ok_or_else(gone)? {
        (v, ..) if v["t"] == "done" => {}
        (v, ..) => return Err(io::Error::other(v["why"].to_string())),
    }
    let own = s.clone();
    let back = thread::spawn(move || {
        while let Some(Frame::Bytes(b)) = from.frame() {
            if b.is_empty() || (&*own).write_all(&b).is_err() {
                break;
            }
        }
        own.said();
    });
    let mut b = vec![0; 64 << 10];
    loop {
        let n = (&**s).read(&mut b).unwrap_or(0);
        if wire::send(&line, 1, &b[..n], None).is_err() || n == 0 {
            break;
        }
    }
    let _ = back.join();
    let _ = line.shutdown(Shutdown::Both);
    Ok(())
}
