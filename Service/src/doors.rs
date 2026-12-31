//! Programs' own pages for the user's devices (technical-design.md §22.12): a door for each, on
//! this machine only. It lets paired devices in, and asks the program as a browser on the
//! program's own machine would; what comes back passes as it comes.
use crate::away::COMMAND;
use crate::devices::same;
use crate::http::Message;
use crate::peer::Peer;
use crate::tailscale::{Outside, State, Tailscale};
use crate::os::End;
use crate::web::{self, next, web};
use crate::{log, os, procs, pty, sys};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::fs;
use std::io::{self, ErrorKind, Read, Write};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::path::PathBuf;
use std::process::{ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

/// So many doors, and so many requests at a time through all of them.
const MOST: usize = 16;
const BUSY: usize = 256;
/// For how long a ticket is good; and how long after a device last said something here it still
/// counts as looking.
const TICKET: Duration = Duration::from_secs(60);
const LOOKS: Duration = Duration::from_secs(300);
/// Where tickets are taken.
const TICKETS: &str = "/.carterm";
/// The page's own cookie, and the one of all doors: the program never sees them, nor makes any.
const ITS: &str = "carterm";
const COOKIE: &str = "carterm-door";
/// In `reach`: from where to where; `COMMAND` stands there for what is to be done with it. Without
/// that it is a program which leads there itself until its input ends (`at.rs`).
pub const WAY: &str = "CARTERM-WAY";

/// What it takes to have a door again (`service.json`).
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Plan {
    /// None: this machine.
    host: Option<String>,
    /// Where the program is, seen from its machine: `localhost:5173`.
    at: String,
    /// Tells ssh to lead there, over the connection that there is.
    reach: Vec<String>,
    /// What devices are known by is made of it. All doors have the same: one cookie on a device
    /// is enough.
    key: String,
    port: u16,
    /// Its port in the tailnet, when devices elsewhere want it.
    outside: Option<u16>,
}

// What is said.

#[derive(Debug, PartialEq)]
enum Bad {
    /// Closed, and nothing said.
    Gone,
    Strange,
}

/// The first lines of a request or of an answer, as they are: a char stands for a byte.
#[derive(Clone, Debug, Default, PartialEq)]
struct Head {
    first: String,
    lines: Vec<(String, String)>,
}

/// 0: over.
fn read(mut from: impl Read, b: &mut [u8]) -> usize {
    loop {
        match from.read(b) {
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            r => return r.unwrap_or(0),
        }
    }
}

impl Head {
    const MOST: usize = 256 << 10;

    /// And what has come after it. `b`: what there is already; it begins with `start`.
    fn read(mut from: impl Read, mut b: Vec<u8>, start: &str) -> Result<(Head, Vec<u8>), Bad> {
        loop {
            if !b.iter().zip(start.bytes()).all(|(a, b)| *a == b) || b.len() > Self::MOST {
                return Err(Bad::Strange);
            }
            let end = (1..b.len()).find_map(|i| match b[i - 1..] {
                [b'\n', b'\n', ..] => Some(i + 1),
                [b'\n', b'\r', b'\n', ..] => Some(i + 2),
                _ => None,
            });
            if let Some(end) = end {
                let rest = b.split_off(end);
                return Ok((Self::of(&b), rest));
            }
            let had = b.len();
            b.resize(had + (16 << 10), 0);
            let n = read(&mut from, &mut b[had..]);
            b.truncate(had + n);
            if n == 0 {
                return Err(if had == 0 { Bad::Gone } else { Bad::Strange });
            }
        }
    }
    fn of(b: &[u8]) -> Head {
        let s: String = b.iter().map(|b| *b as char).collect();
        let mut lines = s.split('\n').map(|l| l.trim_end_matches('\r'));
        let first = lines.next().unwrap_or("").to_string();
        Head { first, lines: lines.filter_map(|l| l.split_once(':')).map(|(k, v)| (k.trim().into(), v.trim_matches([' ', '\t']).into())).collect() }
    }
    /// As a browser asks: `GET /x HTTP/1.1`.
    fn asks(&self) -> bool {
        let is_word = |w: &str| !w.is_empty() && w.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
        matches!(self.first.split(' ').collect::<Vec<_>>()[..], [how, what, way] if is_word(how) && what.starts_with('/') && way.starts_with("HTTP/1."))
    }
    fn data(&self) -> Vec<u8> {
        let lines: String = self.lines.iter().map(|(k, v)| format!("{k}: {v}\r\n")).collect();
        format!("{}\r\n{lines}\r\n", self.first).chars().map(|c| c as u8).collect()
    }
    fn get(&self, name: &str) -> &str {
        self.lines.iter().find(|l| l.0.eq_ignore_ascii_case(name)).map_or("", |l| &l.1)
    }
    fn cookies(&self) -> impl Iterator<Item = (&str, &str)> {
        self.lines.iter().filter(|l| l.0.eq_ignore_ascii_case("cookie")).flat_map(|l| l.1.split(';')).filter_map(|c| c.trim().split_once('='))
    }

    /// Of a request: as a browser on the program's machine asks, which has it at `to`; here it
    /// is at `own`.
    fn onward(mut self, own: &str, to: &str) -> Head {
        let turns = !self.get("upgrade").is_empty();
        self.lines.retain_mut(|(k, v)| {
            match k.to_ascii_lowercase().as_str() {
                "host" => *v = to.into(),
                "origin" => *v = format!("http://{to}"),
                "referer" => match v.strip_prefix(own).filter(|r| r.starts_with('/')) {
                    Some(r) => *v = format!("http://{to}{r}"),
                    None => return false,
                },
                "cookie" => {
                    *v = v.split(';').map(str::trim).filter(|c| !c.starts_with(ITS)).collect::<Vec<_>>().join("; ");
                    return !v.is_empty();
                }
                "connection" | "keep-alive" | "proxy-connection" | "forwarded" | "x-real-ip" => return false,
                k => return !k.starts_with("x-forwarded-") && !k.starts_with("tailscale-"),
            }
            true
        });
        // One request, and its answer ends with the connection: nothing in between has to be read.
        self.lines.push(("Connection".into(), if turns { "Upgrade" } else { "close" }.into()));
        self
    }

    /// Of an answer: for whoever has the program elsewhere than at `to`.
    fn homeward(mut self, to: &str) -> Head {
        let turns = self.status() == "101";
        self.lines.retain_mut(|(k, v)| {
            match k.to_ascii_lowercase().as_str() {
                "location" => {
                    if let Some(p) = path_of(v, to) {
                        *v = p;
                    }
                }
                "set-cookie" => {
                    *v = v.split(';').filter(|p| !p.trim().eq_ignore_ascii_case("domain=localhost")).collect::<Vec<_>>().join(";");
                    return !v.starts_with(ITS);
                }
                "connection" => return turns,
                // The first three are about the name, and so about all that is on this machine:
                // one that clears its cookies would unpair the device.
                "strict-transport-security" | "alt-svc" | "clear-site-data" | "keep-alive" | "proxy-connection" => return false,
                _ => {}
            }
            true
        });
        if !turns {
            self.lines.push(("Connection".into(), "close".into()));
        }
        self
    }
    fn status(&self) -> &str {
        self.first.split(' ').nth(1).unwrap_or("")
    }
}

/// Of an address of the program itself, which only its own machine knows by that name.
fn path_of(url: &str, to: &str) -> Option<String> {
    let rest = url.strip_prefix("http://")?;
    let (host, path) = rest.split_at(rest.find(['/', '?', '#']).unwrap_or(rest.len()));
    let whole = |a: &str| address(a).or_else(|| address(&format!("{a}:80")));
    let ((name, port), (own, its)) = (whole(host)?, whole(to)?);
    let is_same = name == own || own == "localhost" && ["127.0.0.1", "[::1]", "0.0.0.0"].contains(&name.as_str());
    (is_same && port == its).then(|| if path.starts_with('/') { path.into() } else { format!("/{path}") })
}

/// Programs listen on either, or on both.
fn on_this(port: u16) -> [SocketAddr; 2] {
    [(Ipv4Addr::LOCALHOST, port).into(), (Ipv6Addr::LOCALHOST, port).into()]
}
/// To a program on this machine, or on another that this one gets to.
pub fn way_to(at: &str) -> Option<TcpStream> {
    let (name, port) = address(at)?;
    let s = match name.as_str() {
        "localhost" => on_this(port).iter().find_map(|a| pty::alone(|| os::near(a)).ok()),
        _ => at.to_socket_addrs().ok()?.find_map(|a| TcpStream::connect_timeout(&a, Duration::from_secs(5)).ok()),
    }?;
    let _ = s.set_nodelay(true);
    Some(s)
}
/// `name:port`, `127.0.0.1:port` or `[address]:port`.
fn address(s: &str) -> Option<(String, u16)> {
    let (host, port) = s.rsplit_once(':')?;
    let bare = host.strip_prefix('[').and_then(|h| h.strip_suffix(']'));
    let sound = match bare {
        Some(b) => b.parse::<Ipv6Addr>().is_ok(),
        None => (1..254).contains(&host.len()) && !host.starts_with(['-', '.']) && host.bytes().all(|b| b.is_ascii_alphanumeric() || b".-_".contains(&b)),
    };
    let port = Some(port).filter(|p| p.bytes().all(|b| b.is_ascii_digit()))?.parse().ok()?;
    (sound && port > 0).then(|| (host.to_ascii_lowercase(), port))
}

/// As a value in an address.
fn escaped(s: &str) -> String {
    s.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~/".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// A line for whoever looks, in the browser's language. `again`: the browser asks again by
/// itself, until the program is there.
fn says(r: &Head, status: &str, words: [String; 2], again: bool) -> Vec<u8> {
    let zh = r.get("accept-language").to_lowercase().starts_with("zh");
    let (lang, text) = if zh { ("zh", &words[0]) } else { ("en", &words[1]) };
    let again = if again && r.first.starts_with("GET ") { "<meta http-equiv=\"refresh\" content=\"3\">" } else { "" };
    let body = format!("<!doctype html><html lang=\"{lang}\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\">{again}<title>carTerm</title>\
        <style>:root{{color-scheme:light dark}}body{{display:grid;place-content:center;min-height:90vh;margin:0 24px;font:16px/1.6 system-ui;text-align:center}}a{{color:inherit}}</style><p>{text}</p>");
    format!("HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n{body}", body.len()).into()
}
fn plain(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;")
}

/// One request, and both ends of it: the device's and the program's. Whoever ends it, ends both.
struct Talk {
    here: End,
    there: End,
}
impl Talk {
    fn end(&self) {
        self.here.over();
        self.there.over();
    }
    /// No more comes from here; what was sent arrives before the end. The device may still be
    /// sending, and `goes_on` with that: ended now, Windows would take back what it was told.
    fn said(&self, goes_on: &Receiver<()>) {
        self.here.said();
        let t = Instant::now();
        while t.elapsed() < Duration::from_secs(30) && goes_on.recv_timeout(Duration::from_secs(1)).is_ok() {}
        self.end();
    }
}

// The doors.

pub struct Door {
    host: Option<String>,
    at: String,
    key: String,
    port: u16,
    /// From here ssh leads to the program, when that is on another machine: no port, which
    /// others on this one could use as well.
    socket: PathBuf,
    now: Mutex<Now>,
    more: Condvar,
    /// How often ssh was told, and when it could not.
    told: Mutex<(u32, Option<Instant>)>,
    /// The input of a program that leads there itself.
    held: Mutex<Option<ChildStdin>>,
}
#[derive(Default)]
struct Now {
    over: bool,
    reach: Vec<String>,
    /// For devices elsewhere: how that stands, and the address once there was one.
    line: Option<Arc<Tailscale>>,
    way: State,
    url: Option<String>,
    outside: Option<u16>,
    /// Good for one device each, once.
    tickets: Vec<(String, String, Instant)>,
    talks: BTreeMap<u64, (String, Arc<Talk>)>,
    ever: u64,
    /// When a device last said something.
    last: Option<Instant>,
}

impl Door {
    /// `near`: for a browser on this machine, which is to find it where the program's own has it.
    fn new(p: Plan, near: bool, dir: &std::path::Path) -> io::Result<Arc<Door>> {
        let number = address(&p.at).map_or(0, |a| a.1);
        let want = if p.port > 0 { p.port } else if near { number } else { 0 };
        // Asked, because one that listens for all addresses does not keep it from being taken.
        let free = |p: u16| !on_this(p).iter().any(|a| os::near(a).is_ok());
        let (port, all) = pty::alone(|| if want > 0 && free(want) { web::bind(want).or_else(|_| web::bind(0)) } else { web::bind(0) })?;
        let key = if p.key.len() == 64 && p.key.is_ascii() { p.key } else { sys::hex(&sys::random::<32>()) };
        let d = Arc::new(Door {
            host: p.host, at: p.at, port, socket: dir.join(format!("door-{}", sys::hex(&sys::random::<4>()))), key,
            now: Mutex::new(Now { reach: p.reach, outside: p.outside, ..Now::default() }), more: Condvar::new(), told: Mutex::default(), held: Mutex::default(),
        });
        for l in all {
            let me = d.clone();
            thread::spawn(move || me.listen(l));
        }
        Ok(d)
    }
    fn plan(&self) -> Plan {
        let n = self.now.lock().unwrap();
        Plan { host: self.host.clone(), at: self.at.clone(), reach: n.reach.clone(), key: self.key.clone(), port: self.port, outside: n.outside }
    }
    /// How it is told to pages. None: it is not for that one yet.
    fn shown(&self, near: bool) -> Option<Value> {
        let url = if near { Some(format!("http://localhost:{}", self.port)) } else { self.now.lock().unwrap().url.clone() };
        url.map(|u| json!({ "host": self.host, "to": self.at, "url": u }))
    }
    fn is(&self, host: Option<&str>, at: &str) -> bool {
        self.host.as_deref() == host && self.at == at
    }

    // The way for devices elsewhere.

    fn serve(self: &Arc<Self>) {
        // Before this one's own lock: the page's comes first (`Web::watch`).
        let program = web().tailscale();
        let mut n = self.now.lock().unwrap();
        if n.over || n.line.is_some() {
            return;
        }
        let number = address(&self.at).map_or(8000, |a| if a.1 < 1024 { a.1 + 8000 } else { a.1 }) as u32;
        let others = (0..6).map(|k| ((number - 1024 + 10000 * k) % 64512 + 1024) as u16);
        let (was, ports) = (n.outside.is_some(), n.outside.into_iter().chain(others).collect());
        let me = self.clone();
        n.way = State::Looking;
        n.line = Some(Tailscale::start(program, self.port, Outside { ports, was, gives_way: true }, move |way| me.stands(way)));
    }
    fn stands(&self, way: State) {
        let is_new = {
            let mut n = self.now.lock().unwrap();
            let had = n.url.clone();
            if let State::Ready { url } = &way {
                (n.url, n.outside) = (Some(url.clone()), url.rsplit_once(':').and_then(|u| u.1.parse().ok()));
            }
            n.way = way;
            !n.over && n.url != had
        };
        self.more.notify_all();
        if is_new {
            web().doors_changed();
        }
    }
    /// The address there, or why there is none.
    fn from_elsewhere(self: &Arc<Self>) -> Result<String, State> {
        self.serve();
        let (n, _) = self.more.wait_timeout_while(self.now.lock().unwrap(), Duration::from_secs(20), |n| !n.over && n.way == State::Looking).unwrap();
        match &n.way {
            State::Ready { url } => Ok(url.clone()),
            other => Err(other.clone()),
        }
    }

    // The way to the program.

    /// ssh is told; whether it did it.
    fn tell(&self, what: &str) -> bool {
        let way = format!("{}:{}", self.socket.display(), self.at);
        let reach = self.now.lock().unwrap().reach.clone();
        let argv: Vec<String> = reach.iter().map(|w| w.replace(COMMAND, what).replace(WAY, &way)).collect();
        let Some((program, args)) = argv.split_first() else { return false };
        // A file that was left in its place would be in its way.
        let _ = fs::remove_file(&self.socket);
        let mut c = Command::new(program);
        c.args(args);
        if reach.iter().any(|w| w.contains(COMMAND)) {
            return matches!(procs::ended(&mut c, Duration::from_secs(25)), Some((0, _)));
        }
        // The one before ends.
        let mut held = self.held.lock().unwrap();
        *held = None;
        if what != "forward" {
            return true;
        }
        c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        let Ok(mut c) = pty::alone(|| c.spawn()) else { return false };
        let (input, out) = (c.stdin.take(), c.stdout.take());
        thread::spawn(move || c.wait());
        // It says so once it does.
        *held = input.filter(|_| out.is_some_and(|mut o| o.read(&mut [0]).is_ok_and(|n| n > 0)));
        held.is_some()
    }
    /// Its connection may have gone since: once more then, for all who wait.
    fn program(&self) -> Option<End> {
        if self.host.is_none() {
            return way_to(&self.at).map(End::from);
        }
        let (name, port) = address(&self.at)?;
        let line = || self.line(&name, port);
        let had = self.told.lock().unwrap().0;
        line().unwrap_or_else(|| {
            let mut t = self.told.lock().unwrap();
            if t.0 == had {
                if t.1.is_some_and(|t| t.elapsed() < Duration::from_secs(2)) {
                    return None;
                }
                let done = self.tell("forward");
                *t = (t.0 + 1, (!done).then(Instant::now));
            }
            if t.1.is_some() { None } else { line().flatten() }
        })
    }
    /// None: ssh has no way there now. It has one, but nobody is there: only our own can tell.
    #[cfg(unix)]
    fn line(&self, _: &str, _: u16) -> Option<Option<End>> {
        pty::alone(|| crate::os::UnixStream::connect(&self.socket)).ok().map(|s| Some(s.into()))
    }
    #[cfg(windows)]
    fn line(&self, name: &str, port: u16) -> Option<Option<End>> {
        match crate::ssh::way(self.host.as_deref()?, name, port) {
            Err(e) if e.kind() != io::ErrorKind::ConnectionRefused => None,
            s => Some(s.ok().map(End::from)),
        }
    }
    fn is_cut_off(&self) -> bool {
        self.told.lock().unwrap().1.is_some()
    }

    // Who comes in.

    /// One address for one device.
    fn ticket(&self, url: &str, device: &str, path: &str) -> String {
        let t = sys::hex(&sys::random::<16>());
        let mut n = self.now.lock().unwrap();
        n.tickets.retain(|t| t.2.elapsed() < TICKET);
        n.tickets.push((t.clone(), device.into(), Instant::now()));
        format!("{url}{TICKETS}?t={t}&to={}", escaped(path))
    }
    /// What a device is known by here, for as long as there are doors and the device is paired.
    fn mark(&self, device: &str) -> String {
        format!("{device}.{}", sys::hex(&sys::sha256(format!("{}{device}", self.key).as_bytes())))
    }
    fn who(&self, r: &Head) -> Option<String> {
        r.cookies().find_map(|(k, v)| {
            if k == ITS {
                return web().device(v);
            }
            let d = v.split_once('.').filter(|_| k == COOKIE)?.0;
            (same(&self.mark(d), v) && web().knows(d)).then(|| d.into())
        })
    }
    /// Where the browser has it, and the device; or what it is told instead.
    fn lets_in(&self, r: &Head) -> Result<(String, String), Vec<u8>> {
        let stranger = || {
            let (a, z) = web().url().map_or((String::new(), ""), |u| (format!("<a href=\"{u}\">"), "</a>"));
            says(r, "403 Forbidden", [format!("只有配对过的设备能看这个网页。请从 {a}carTerm 的网页{z}里打开它。"), format!("Only paired devices can see this page. Open it from {a}carTerm’s page{z}.")], false)
        };
        let host = r.get("host").to_lowercase();
        let near = ["127.0.0.1:", "localhost:"].iter().any(|h| host.strip_prefix(h).is_some_and(|p| p.parse::<u16>().is_ok()));
        let own = if near { format!("http://{host}") } else { format!("https://{host}") };
        // Another name that leads here (DNS rebinding); another page, with this device's cookies.
        let is_its = near || self.now.lock().unwrap().url.as_ref().is_some_and(|u| u.eq_ignore_ascii_case(&own));
        if !is_its || !r.get("origin").is_empty() && !r.get("origin").eq_ignore_ascii_case(&own) {
            return Err(stranger());
        }
        let who = self.who(r);
        let target = r.first.split(' ').nth(1).unwrap_or("");
        let Some(q) = target.strip_prefix(TICKETS).and_then(|q| q.strip_prefix('?')) else {
            return who.map(|d| (own, d)).ok_or_else(stranger);
        };
        let of = |name: &str| q.split('&').filter_map(|p| p.split_once('=')).find(|p| p.0 == name).map_or("", |p| p.1);
        let known = {
            let mut n = self.now.lock().unwrap();
            let i = n.tickets.iter().position(|t| t.2.elapsed() < TICKET && t.0 == of("t"));
            i.map(|i| n.tickets.swap_remove(i).1)
        };
        // Only a path, whatever stands there.
        let to = crate::http::plain(of("to")).filter(|p| p.starts_with('/') && !p[1..].starts_with(['/', '\\']) && p.bytes().all(|b| b.is_ascii_graphic())).unwrap_or("/".into());
        let goes = format!("HTTP/1.1 302 Found\r\nLocation: {to}\r\nContent-Length: 0\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n");
        Err(match known {
            // Used again, by a browser that had it before.
            None if who.is_some() => format!("{goes}\r\n").into(),
            None => stranger(),
            Some(d) => format!("{goes}Set-Cookie: {COOKIE}={}; Path=/; Max-Age=34560000; HttpOnly; SameSite=Lax{}\r\n\r\n", self.mark(&d), if near { "" } else { "; Secure" }).into(),
        })
    }

    // Requests.

    fn listen(self: Arc<Self>, l: TcpListener) {
        loop {
            let new = next(&l);
            if self.now.lock().unwrap().over {
                return;
            }
            let busy = &web().doors.busy;
            match new {
                Ok(s) => {
                    while busy.load(SeqCst) >= BUSY {
                        thread::sleep(Duration::from_millis(20));
                    }
                    busy.fetch_add(1, SeqCst);
                    let me = self.clone();
                    thread::spawn(move || {
                        me.asked(s);
                        busy.fetch_sub(1, SeqCst);
                    });
                }
                Err(_) => thread::sleep(Duration::from_millis(100)),
            }
        }
    }

    fn asked(self: Arc<Self>, s: TcpStream) {
        let _ = (s.set_nodelay(true), s.set_read_timeout(Some(Duration::from_secs(20))));
        let Some((r, rest)) = Head::read(&s, vec![], "").ok().filter(|r| r.0.asks()) else { return };
        let _ = s.set_read_timeout(None);
        let here = End::from(s);
        let (own, device) = match self.lets_in(&r) {
            Ok(l) => l,
            Err(a) => {
                let _ = (&here).write_all(&a);
                return;
            }
        };
        self.looked_at();
        let Some(there) = self.program() else {
            let _ = (&here).write_all(&self.nobody(&r, false));
            return;
        };
        let talk = Arc::new(Talk { here, there });
        let id = {
            let mut n = self.now.lock().unwrap();
            if n.over {
                return;
            }
            n.ever += 1;
            let id = n.ever;
            n.talks.insert(id, (device, talk.clone()));
            id
        };
        // As the program's own machine calls it: browsers leave this one port out.
        let to = self.at.strip_suffix(":80").unwrap_or(&self.at);
        let mut first = r.clone().onward(&own, to).data();
        first.extend(rest);
        let (me, up) = (self.clone(), talk.clone());
        let (more, goes_on) = mpsc::sync_channel(1);
        thread::spawn(move || {
            let mut hears = (&up.there).write_all(&first).is_ok();
            let mut b = vec![0; 32 << 10];
            loop {
                let n = read(&up.here, &mut b);
                if n == 0 {
                    // The device is gone, or has all.
                    return up.end();
                }
                me.looked_at();
                let _ = more.try_send(());
                // One that has answered already may not want the rest.
                hears = hears && (&up.there).write_all(&b[..n]).is_ok();
            }
        });
        let mut b = vec![];
        loop {
            match Head::read(&talk.there, b, "HTTP/") {
                Ok((a, rest)) => {
                    // More is to come after one of these.
                    let first = a.status().starts_with('1') && a.status() != "101";
                    let mut out = a.homeward(to).data();
                    if !first {
                        out.extend(&rest);
                    }
                    if (&talk.here).write_all(&out).is_err() {
                        break;
                    }
                    if first {
                        b = rest;
                        continue;
                    }
                    let _ = io::copy(&mut &talk.there, &mut &talk.here);
                }
                Err(why) => _ = (&talk.here).write_all(&self.nobody(&r, why == Bad::Strange)),
            }
            break;
        }
        talk.said(&goes_on);
        self.now.lock().unwrap().talks.remove(&id);
    }
    /// Instead of the program's answer.
    fn nobody(&self, r: &Head, strange: bool) -> Vec<u8> {
        let (at, on) = (plain(self.at.strip_prefix("localhost:").unwrap_or(&self.at)), self.host.as_deref().map(plain));
        let words = match on {
            _ if strange => [format!("{at} 端口上的不是网页。只用 HTTPS 的也打不开。"), format!("What is on port {at} is not a web page. One that only uses HTTPS cannot be shown either.")],
            None => [format!("{at} 端口上没有程序在运行。它起来以后，这里会自己显示。"), format!("Nothing is running on port {at}. It will show here once something is.")],
            Some(h) if self.is_cut_off() => [format!("没有连上 {h}。连上以后，这里会自己显示。"), format!("{h} is not connected. The page will show here once it is.")],
            Some(h) => [format!("{h} 的 {at} 端口没有回答，程序可能没在运行。它起来以后，这里会自己显示。"), format!("Port {at} on {h} does not answer: the program may not be running. It will show here once it is.")],
        };
        says(r, "502 Bad Gateway", words, !strange)
    }
    fn looked_at(&self) {
        let last = self.now.lock().unwrap().last.replace(Instant::now());
        if last.is_none_or(|l| l.elapsed() > LOOKS / 2) {
            web().look_awake();
        }
    }

    fn part_with(&self, device: &str) {
        let n = self.now.lock().unwrap();
        n.talks.values().filter(|t| t.0 == device).for_each(|t| t.1.end());
    }
    fn end(self: &Arc<Self>) {
        let (line, talks) = {
            let mut n = self.now.lock().unwrap();
            n.over = true;
            (n.line.take(), std::mem::take(&mut n.talks))
        };
        self.more.notify_all();
        if let Some(l) = line {
            l.stop();
        }
        talks.values().for_each(|t| t.1.end());
        // Whoever waits for connections sees that it is over.
        web::NEAR.iter().for_each(|a| _ = TcpStream::connect((*a, self.port)));
        if self.host.is_some() {
            let me = self.clone();
            thread::spawn(move || {
                let _one = me.told.lock().unwrap();
                me.tell("cancel");
            });
        }
    }
}

#[derive(Default)]
pub struct Doors {
    all: Mutex<Vec<Arc<Door>>>,
    busy: AtomicUsize,
    dir: OnceLock<PathBuf>,
}

/// What a page wants with a port.
#[derive(Deserialize)]
pub struct Asked {
    n: i64,
    host: Option<String>,
    #[serde(rename = "to")]
    at: String,
    #[serde(rename = "do")]
    what: String,
    #[serde(default)]
    path: String,
}

impl Doors {
    /// Its folder, before anything else.
    pub fn begin(&self, dir: PathBuf) {
        for f in fs::read_dir(&dir).into_iter().flatten().flatten().filter(|f| f.file_name().to_string_lossy().starts_with("door-")) {
            let _ = fs::remove_file(f.path());
        }
        let _ = self.dir.set(dir);
    }
    /// Those of the service before this one.
    pub fn again(&self, plans: Vec<Plan>) {
        for p in plans.into_iter().take(MOST) {
            let (elsewhere, Some(dir)) = (p.outside.is_some(), self.dir.get()) else { return };
            if let Ok(d) = Door::new(p, false, dir) {
                self.all.lock().unwrap().push(d.clone());
                if elsewhere {
                    d.serve();
                }
            }
        }
    }
    fn all(&self) -> Vec<Arc<Door>> {
        self.all.lock().unwrap().clone()
    }
    pub fn plans(&self) -> Vec<Plan> {
        self.all().iter().map(|d| d.plan()).collect()
    }
    /// For a page; `near`: whose browser is on this machine.
    pub fn list(&self, near: bool) -> Message {
        let all = self.all();
        let list: Vec<Value> = all.iter().filter_map(|d| d.shown(near)).collect();
        // Where Tailscale listens for us, on this machine as well: nothing to look at.
        let page = web().url().map(|u| u.rsplit_once(':').and_then(|u| u.1.parse().ok()).unwrap_or(443));
        let served: Vec<u16> = all.iter().filter_map(|d| d.now.lock().unwrap().outside).chain(page).collect();
        Message::text(json!({ "t": "doors", "list": list, "served": served }).to_string())
    }
    /// A device has looked at one of them not long ago.
    pub fn are_used(&self) -> bool {
        self.all().iter().any(|d| d.now.lock().unwrap().last.is_some_and(|l| l.elapsed() < LOOKS))
    }
    pub fn part_with(&self, device: &str) {
        self.all().iter().for_each(|d| d.part_with(device));
    }
    pub fn end(&self) {
        std::mem::take(&mut *self.all.lock().unwrap()).iter().for_each(|d| d.end());
    }

    /// false: carTerm has to say how that machine is reached, and does it with `open`.
    pub fn said(&'static self, p: &Arc<Peer>, text: &str, alone: bool) -> bool {
        let Ok(a) = serde_json::from_str::<Asked>(text) else { return true };
        match a.what.as_str() {
            "stop" => {
                if let Some((h, port)) = address(&a.at) {
                    self.stop(a.host.as_deref(), &format!("{h}:{port}"));
                }
                p.send(Message::text(json!({ "t": "port", "n": a.n }).to_string()));
            }
            "open" if !alone => return false,
            "open" => {
                let p = p.clone();
                thread::spawn(move || {
                    let why = match web().away.leads(a.host.as_deref()) {
                        Ok(reach) => return self.open(&p, a.n, a.host, &a.at, &a.path, reach),
                        Err(why) => why,
                    };
                    p.send(Message::text(json!({ "t": "port", "n": a.n, "why": why }).to_string()));
                });
            }
            _ => {}
        }
        true
    }
    /// Takes its time; the page is answered.
    pub fn open(&self, p: &Peer, n: i64, host: Option<String>, at: &str, path: &str, reach: Vec<String>) {
        let mut a = match self.opened(p, host, at, path, reach) {
            Ok(url) => json!({ "url": url }),
            Err(why) => why,
        };
        (a["t"], a["n"]) = ("port".into(), n.into());
        p.send(Message::text(a.to_string()));
    }
    fn opened(&self, p: &Peer, host: Option<String>, at: &str, path: &str, reach: Vec<String>) -> Result<String, Value> {
        let why = |w: &str| json!({ "why": w });
        let ((h, port), dir) = address(at).zip(self.dir.get()).ok_or_else(|| why("none"))?;
        let (at, near, far) = (format!("{h}:{port}"), p.is_near(), host.is_some());
        let mut is_new = false;
        let door = {
            let mut all = self.all.lock().unwrap();
            match all.iter().find(|d| d.is(host.as_deref(), &at)) {
                Some(d) => {
                    d.now.lock().unwrap().reach = reach;
                    d.clone()
                }
                None if all.len() >= MOST => return Err(why("many")),
                None => {
                    let key = all.first().map_or(String::new(), |d| d.key.clone());
                    let d = Door::new(Plan { host, at, reach, key, port: 0, outside: None }, near, dir).map_err(|_| why("none"))?;
                    is_new = true;
                    all.push(d.clone());
                    d
                }
            }
        };
        let url = (|| {
            if far && door.program().is_none() {
                return Err(why("connect"));
            }
            if near {
                return Ok(format!("http://localhost:{}", door.port));
            }
            // One after the other: two that want the same number do not get in each other's way.
            static ONE: Mutex<()> = Mutex::new(());
            let _one = ONE.lock().unwrap();
            door.from_elsewhere().map_err(|way| json!({ "why": "way", "way": way }))
        })();
        match &url {
            Ok(_) if is_new => {
                log(&format!("web: port {port} is open"), false);
                // For devices elsewhere that was told with its address.
                if near {
                    web().doors_changed();
                }
            }
            Err(_) if is_new => self.close(&door),
            _ => {}
        }
        url.map(|u| door.ticket(&u, &p.device, if path.starts_with('/') { path } else { "/" }))
    }
    fn close(&self, door: &Arc<Door>) {
        self.all.lock().unwrap().retain(|d| !Arc::ptr_eq(d, door));
        door.end();
    }
    fn stop(&self, host: Option<&str>, at: &str) {
        let door = self.all().into_iter().find(|d| d.is(host, at));
        if let Some(d) = door {
            self.close(&d);
            log("web: a port is closed", false);
            web().doors_changed();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn head(s: &str) -> Head {
        Head::read(s.as_bytes(), vec![], "").unwrap().0
    }
    fn text(h: Head) -> String {
        String::from_utf8(h.data()).unwrap()
    }

    #[test]
    fn first_lines() {
        let (h, rest) = Head::read(&b"GET / HTTP/1.1\r\nHost: a\r\nX: \xc3\xa0\r\n\r\nmore\r\n\r\n"[..], vec![], "").unwrap();
        assert_eq!((h.first.as_str(), h.get("host"), rest.as_slice()), ("GET / HTTP/1.1", "a", &b"more\r\n\r\n"[..]));
        // Byte for byte, also what ends in one that is a space elsewhere.
        assert_eq!(h.data(), b"GET / HTTP/1.1\r\nHost: a\r\nX: \xc3\xa0\r\n\r\n");
        // Without the carriage returns; in pieces; with a line that is none.
        assert_eq!(Head::read(&b"\n\nx"[..], b"HTTP/1.0 200 OK\nA: 1\nnothing".to_vec(), "HTTP/").unwrap(), (Head { first: "HTTP/1.0 200 OK".into(), lines: vec![("A".into(), "1".into())] }, b"x".to_vec()));
        assert_eq!(Head::read(&b""[..], vec![], "HTTP/"), Err(Bad::Gone));
        assert_eq!([&b"SSH-2.0-x\r\n"[..], b"\x15\x03\x01", b"HTTP/1.1 200 OK\r\nA: 1"].map(|b| Head::read(b, vec![], "HTTP/").unwrap_err()), [Bad::Strange, Bad::Strange, Bad::Strange]);
        assert_eq!(Head::read(io::repeat(b'x'), vec![], ""), Err(Bad::Strange));
        let asks = |s: &str| Head { first: s.into(), lines: vec![] }.asks();
        assert!(asks("GET /a?b=c HTTP/1.1") && asks("M-SEARCH / HTTP/1.0"));
        assert!(!["", "GET", "GET /", "GET / a HTTP/1.1", "\u{17}\u{3}GET / HTTP/1.1", " / HTTP/1.1", "GET http://x/ HTTP/1.1", "CONNECT x:1 HTTP/1.1", "PRI * HTTP/2.0"].iter().any(|s| asks(s)));
    }

    #[test]
    fn as_on_its_own_machine() {
        let own = "https://mac.tail1.ts.net:5173";
        let r = head("POST /a?b HTTP/1.1\r\nHost: mac.tail1.ts.net:5173\r\nOrigin: https://mac.tail1.ts.net:5173\r\nReferer: https://mac.tail1.ts.net:5173/x\r\nCookie: a=1; carterm=secret; carterm-door=x.y; b=2\r\n\
            Connection: keep-alive\r\nX-Forwarded-For: 100.64.0.1\r\nX-Forwarded-Host: mac.tail1.ts.net:5173\r\nTailscale-User-Login: ana\r\nContent-Length: 3\r\n\r\n");
        assert_eq!(text(r.onward(own, "localhost:5173")), "POST /a?b HTTP/1.1\r\nHost: localhost:5173\r\nOrigin: http://localhost:5173\r\nReferer: http://localhost:5173/x\r\nCookie: a=1; b=2\r\nContent-Length: 3\r\nConnection: close\r\n\r\n");
        let r = head("GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nReferer: https://mac.tail1.ts.net/\r\nCookie: carterm=secret\r\n\r\n");
        assert_eq!(text(r.onward(own, "localhost")), "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n");

        let a = head("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:5173/in?x\r\nSet-Cookie: carterm=mine\r\nSet-Cookie: s=1; Domain=localhost; Path=/\r\nKeep-Alive: timeout=5\r\nConnection: keep-alive\r\nStrict-Transport-Security: max-age=9\r\nAlt-Svc: h3=\":443\"\r\nClear-Site-Data: \"*\"\r\nSet-Cookie : carterm-door=mine\r\n\r\n");
        assert_eq!(text(a.homeward("localhost:5173")), "HTTP/1.1 302 Found\r\nLocation: /in?x\r\nSet-Cookie: s=1; Path=/\r\nConnection: close\r\n\r\n");
        let a = head("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n");
        assert_eq!(text(a.clone().homeward("localhost:5173")), text(a));

        let of = |u: &str, to: &str| path_of(u, to);
        assert_eq!(of("http://localhost:5173", "localhost:5173").as_deref(), Some("/"));
        assert_eq!(of("http://localhost:5173?x", "localhost:5173").as_deref(), Some("/?x"));
        assert_eq!(of("http://[::1]:80/x", "localhost").as_deref(), Some("/x"));
        assert_eq!(of("http://db/x", "db").as_deref(), Some("/x"));
        assert!([("http://localhost:3000/", "localhost:5173"), ("https://localhost:5173/", "localhost:5173"), ("/x", "localhost:5173"), ("http://example.com/", "localhost"), ("http://127.0.0.1/", "db")].iter().all(|(u, t)| of(u, t).is_none()));
    }

    #[test]
    fn addresses() {
        assert_eq!(address("LocalHost:5173"), Some(("localhost".into(), 5173)));
        assert_eq!(address("[fd00::1]:80"), Some(("[fd00::1]".into(), 80)));
        assert_eq!(address("10.0.0.2:8080"), Some(("10.0.0.2".into(), 8080)));
        assert!(["5173", ":80", "a:0", "a:65536", "a:+80", "a:x", "-oProxyCommand=x:80", "a b:80", "a/b:80", "[x]:80", "a:80:90", "x\n:80", ""].iter().all(|a| address(a).is_none()));
        assert_eq!(escaped("/a b?c=1&d#é"), "/a%20b%3Fc%3D1%26d%23%C3%A9");
    }

    // One with a program behind it.

    /// Answers each connection with what `f` makes of its request.
    fn program(f: impl Fn(Head, Vec<u8>, TcpStream) + Send + Sync + 'static) -> u16 {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let f = Arc::new(f);
        thread::spawn(move || l.incoming().flatten().for_each(|s| {
            let f = f.clone();
            thread::spawn(move || if let Ok((h, rest)) = Head::read(&s, vec![], "") { f(h, rest, s) });
        }));
        port
    }
    fn folder() -> PathBuf {
        // No longer than a socket's name may be.
        let d = if cfg!(unix) { "/tmp".into() } else { std::env::temp_dir() }.join(format!("ct-{}", &sys::uuid()[..8]));
        fs::create_dir_all(&d).unwrap();
        d
    }
    fn plan(at: String) -> Plan {
        Plan { host: None, at, reach: vec![], key: String::new(), port: 0, outside: None }
    }
    /// A device's secret and its number.
    fn device() -> (String, String) {
        web().pair_for_tests()
    }
    fn ask(port: u16, target: &str, lines: &str) -> (Head, String) {
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        let host = if lines.starts_with("Host:") { String::new() } else { format!("Host: localhost:{port}\r\n") };
        s.write_all(format!("GET {target} HTTP/1.1\r\n{host}{lines}\r\n").as_bytes()).unwrap();
        let (h, mut rest) = Head::read(&s, vec![], "HTTP/").unwrap();
        s.read_to_end(&mut rest).unwrap();
        (h, String::from_utf8_lossy(&rest).into())
    }

    #[test]
    fn who_comes_in() {
        let port = program(|h, _, mut s| _ = write!(s, "HTTP/1.1 200 OK\r\n\r\n{}|{}", h.get("host"), h.get("cookie")));
        let dir = folder();
        let d = Door::new(plan(format!("localhost:{port}")), false, &dir).unwrap();
        let ((secret, id), (_, other)) = (device(), device());
        // Nobody in particular; somebody who made it up.
        for c in ["", "Cookie: carterm=x\r\n", &format!("Cookie: {COOKIE}={id}.00\r\n")] {
            let (h, b) = ask(d.port, "/", c);
            assert!(h.status() == "403" && b.contains("Only paired devices"), "{c}");
        }
        assert!(ask(d.port, "/", "Accept-Language: zh-CN,zh\r\n").1.contains("配对过的设备"));
        // With the page's own secret, which the program does not see.
        let its = format!("Cookie: a=1; carterm={secret}\r\n");
        assert_eq!(ask(d.port, "/", &its).1, format!("localhost:{port}|a=1"));
        // Under another name; from another page.
        assert_eq!(ask(d.port, "/", &format!("Host: evil.example:{}\r\n{its}", d.port)).0.status(), "403");
        assert_eq!(ask(d.port, "/", &format!("Origin: https://evil.example\r\n{its}")).0.status(), "403");
        assert_eq!(ask(d.port, "/", &format!("Origin: http://localhost:{}\r\n{its}", d.port)).0.status(), "200");

        // With a ticket: once, and to a path of this one only.
        let url = d.ticket("", &id, "/a b?c=1&d");
        assert_eq!(ask(d.port, &url, "").0.get("location"), "/");
        let url = d.ticket("", &id, "/x?c=1&d=%20");
        let (h, _) = ask(d.port, &url, "");
        assert_eq!((h.status(), h.get("location")), ("302", "/x?c=1&d=%20"));
        let c = h.get("set-cookie");
        assert!(c.starts_with(&format!("{COOKIE}={id}.")) && c.contains("; HttpOnly; SameSite=Lax") && !c.contains("Secure"));
        let mine = format!("Cookie: {}\r\n", c.split(';').next().unwrap());
        assert_eq!(ask(d.port, "/x", &mine).1, format!("localhost:{port}|"));
        assert_eq!(ask(d.port, &url, "").0.status(), "403");
        assert_eq!(ask(d.port, &url, &mine).0.get("location"), "/x?c=1&d=%20");
        for p in ["//evil.example", "/\\evil.example", "https://evil.example", ""] {
            assert_eq!(ask(d.port, &d.ticket("", &id, p), "").0.get("location"), "/", "{p}");
        }

        // It is good at every door with the same key, for as long as the device is paired.
        let (one, another) = (Door::new(Plan { key: d.key.clone(), ..plan(d.at.clone()) }, false, &dir).unwrap(), Door::new(plan(d.at.clone()), false, &dir).unwrap());
        assert_eq!([ask(one.port, "/x", &mine).0.status(), ask(another.port, "/x", &mine).0.status()], ["200", "403"]);
        web().part_with(&id);
        assert_eq!([ask(d.port, "/x", &mine).0.status(), ask(d.port, "/", &its).0.status()], ["403", "403"]);
        assert!(web().knows(&other));
        [d, one, another].iter().for_each(|d| d.end());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn what_passes() {
        let port = program(|h, rest, mut s| match h.first.as_str() {
            // It goes on for as long as both want.
            "GET /turns HTTP/1.1" => {
                s.write_all(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\nhello").unwrap();
                let _ = io::copy(&mut &s, &mut &s);
            }
            // It has answered before it was told all.
            "POST /much HTTP/1.1" => _ = s.write_all(b"HTTP/1.1 413 No\r\nContent-Length: 4\r\n\r\nmuch"),
            "POST /echo HTTP/1.1" => {
                s.write_all(b"HTTP/1.1 100 Continue\r\n\r\n").unwrap();
                let mut b = rest;
                while b.len() < 5 {
                    let mut c = [0; 5];
                    let n = s.read(&mut c).unwrap();
                    b.extend(&c[..n]);
                }
                s.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n").unwrap();
                s.write_all(&b).unwrap();
            }
            "GET /tls HTTP/1.1" => _ = s.write_all(b"\x15\x03\x01\x00\x02\x02\x46"),
            "GET /large HTTP/1.1" => {
                s.write_all(b"HTTP/1.0 200 OK\r\n\r\n").unwrap();
                s.write_all(&vec![b'x'; 5_000_000]).unwrap();
            }
            _ => {}
        });
        let dir = folder();
        let d = Door::new(plan(format!("localhost:{port}")), false, &dir).unwrap();
        let its = format!("Cookie: carterm={}\r\n", device().0);
        let start = |first: &str, more: &str| {
            let mut s = TcpStream::connect(("127.0.0.1", d.port)).unwrap();
            s.write_all(format!("{first} HTTP/1.1\r\nHost: localhost:{}\r\n{its}{more}\r\n", d.port).as_bytes()).unwrap();
            s
        };
        let mut s = start("GET /turns", "Upgrade: websocket\r\nConnection: Upgrade\r\n");
        let (h, mut b) = Head::read(&s, vec![], "HTTP/").unwrap();
        assert_eq!((h.status(), h.get("connection")), ("101", "Upgrade"));
        for word in ["", "one", "two"] {
            s.write_all(word.as_bytes()).unwrap();
            let want = if word.is_empty() { "hello" } else { word };
            while b.len() < want.len() {
                let mut c = [0; 9];
                let n = s.read(&mut c).unwrap();
                b.extend(&c[..n]);
            }
            assert_eq!(b, want.as_bytes());
            b.clear();
        }

        let mut much = start("POST /much", "Content-Length: 9000000\r\n");
        // Like a browser it goes on for a while, and only then looks for an answer.
        for _ in 0..6 {
            let _ = much.write_all(&vec![b'y'; 50_000]);
            thread::sleep(Duration::from_millis(30));
        }
        let (h, mut b) = Head::read(&much, vec![], "HTTP/").unwrap();
        much.read_to_end(&mut b).unwrap();
        assert_eq!((h.status(), b.as_slice()), ("413", &b"much"[..]));

        let mut echo = start("POST /echo", "Expect: 100-continue\r\nContent-Length: 5\r\n");
        let (h, b) = Head::read(&echo, vec![], "HTTP/").unwrap();
        assert_eq!(h.status(), "100");
        echo.write_all(b"12345").unwrap();
        let (h, mut b) = Head::read(&echo, b, "HTTP/").unwrap();
        echo.read_to_end(&mut b).unwrap();
        assert_eq!((h.status(), b.as_slice()), ("200", &b"12345"[..]));

        assert_eq!(ask(d.port, "/large", &its).1.len(), 5_000_000);
        assert!(ask(d.port, "/tls", &its).1.contains("not a web page"));
        assert!(ask(d.port, "/nothing", &its).1.contains(&format!("Nothing is running on port {port}")));
        // Closed: whoever is in goes, and nobody else comes.
        d.end();
        assert_eq!(s.read(&mut [0; 9]).unwrap_or(0), 0);
        let gone = || TcpStream::connect(("127.0.0.1", d.port)).is_err();
        assert!((0..100).any(|_| gone() || { thread::sleep(Duration::from_millis(20)); false }));
        fs::remove_dir_all(dir).unwrap();
    }

    /// Over ssh, which is told again when its connection was made anew.
    #[cfg(unix)]
    #[test]
    fn on_another_machine() {
        let dir = folder();
        let (l, log) = (os::UnixListener::bind(dir.join("there")).unwrap(), dir.join("log"));
        thread::spawn(move || l.incoming().flatten().for_each(|mut s| {
            if Head::read(&s, vec![], "").is_ok() {
                let _ = s.write_all(b"HTTP/1.1 200 OK\r\n\r\nthere");
            }
        }));
        // ssh stands for one that makes its socket.
        let ssh = format!("cd {}; echo \"$1 ${{2#*:}}\" >> log; [ ! -e off ] || exit 255; [ $1 = cancel ] || ln -s \"$PWD/there\" \"${{2%%:*}}\"", dir.display());
        let reach: Vec<String> = ["/bin/sh", "-c", &ssh, "ssh", COMMAND, WAY].map(String::from).into();
        let d = Door::new(Plan { host: Some("web-02".into()), reach, ..plan("localhost:5173".into()) }, false, &dir).unwrap();
        let its = format!("Cookie: carterm={}\r\n", device().0);
        let told = || fs::read_to_string(&log).unwrap_or_default();
        let get = || ask(d.port, "/", &its).1;
        assert_eq!([get(), get()], ["there", "there"]);
        assert_eq!(told(), "forward localhost:5173\n");
        fs::remove_file(&d.socket).unwrap();
        let all = thread::scope(|s| [(); 6].map(|_| s.spawn(get)).map(|t| t.join().unwrap()));
        assert_eq!(all, ["there"; 6]);
        assert_eq!(told(), "forward localhost:5173\n".repeat(2));
        // Not connected: that is said, and not tried again at once.
        fs::remove_file(&d.socket).unwrap();
        fs::write(dir.join("off"), "").unwrap();
        assert!([get(), get()].iter().all(|a| a.contains("web-02 is not connected") && a.contains("http-equiv=\"refresh\"")));
        assert_eq!(told(), "forward localhost:5173\n".repeat(3));
        fs::remove_file(dir.join("off")).unwrap();
        thread::sleep(Duration::from_millis(2100));
        assert_eq!(get(), "there");
        d.end();
        assert!((0..100).any(|_| told().ends_with("cancel localhost:5173\n") || { thread::sleep(Duration::from_millis(20)); false }));
        fs::remove_dir_all(dir).unwrap();
    }

    /// … or over a program that goes on as long as it is wanted.
    #[cfg(unix)]
    #[test]
    fn on_a_machine_without_ssh() {
        let dir = folder();
        let (l, log) = (os::UnixListener::bind(dir.join("there")).unwrap(), dir.join("log"));
        thread::spawn(move || l.incoming().flatten().for_each(|mut s| {
            if Head::read(&s, vec![], "").is_ok() {
                let _ = s.write_all(b"HTTP/1.1 200 OK\r\n\r\nthere");
            }
        }));
        let its = format!("cd {}; [ ! -e off ] || exit 255; echo on >> log; ln -s \"$PWD/there\" \"${{1%%:*}}\"; echo on; cat; echo over >> log", dir.display());
        let reach: Vec<String> = ["/bin/sh", "-c", &its, "at", WAY].map(String::from).into();
        let d = Door::new(Plan { host: Some("desk".into()), reach, ..plan("localhost:5173".into()) }, false, &dir).unwrap();
        let its = format!("Cookie: carterm={}\r\n", device().0);
        let get = || ask(d.port, "/", &its).1;
        let told = |want: &str| (0..100).any(|_| fs::read_to_string(&log).unwrap_or_default() == want || { thread::sleep(Duration::from_millis(20)); false });
        assert!([get(), get()] == ["there", "there"] && told("on\n"));
        // It has gone: another one.
        fs::remove_file(&d.socket).unwrap();
        assert!(get() == "there" && told("on\nover\non\n") || told("on\non\nover\n"));
        fs::remove_file(&d.socket).unwrap();
        fs::write(dir.join("off"), "").unwrap();
        assert!(get().contains("desk is not connected"));
        fs::remove_file(dir.join("off")).unwrap();
        thread::sleep(Duration::from_millis(2100));
        assert_eq!(get(), "there");
        d.end();
        assert!((0..100).any(|_| fs::read_to_string(&log).unwrap().matches("over").count() == 3 || { thread::sleep(Duration::from_millis(20)); false }));
        fs::remove_dir_all(dir).unwrap();
    }

    /// As its own machine has it, if nobody is there; and where it was before.
    #[test]
    fn where_it_is() {
        let dir = folder();
        let l = TcpListener::bind("0.0.0.0:0").unwrap();
        let taken = l.local_addr().unwrap().port();
        let d = Door::new(plan(format!("localhost:{taken}")), true, &dir).unwrap();
        assert_ne!(d.port, taken);
        drop(l);
        let near = Door::new(plan(format!("localhost:{taken}")), true, &dir).unwrap();
        assert_eq!(near.port, taken);
        assert_eq!((near.shown(true), near.shown(false)), (Some(json!({ "host": null, "to": format!("localhost:{taken}"), "url": format!("http://localhost:{taken}") })), None));
        let saved: Plan = serde_json::from_str(&serde_json::to_string(&near.plan()).unwrap()).unwrap();
        near.end();
        assert!((0..100).any(|_| TcpStream::connect(("127.0.0.1", taken)).is_err() || { thread::sleep(Duration::from_millis(20)); false }));
        let again = Door::new(saved, false, &dir).unwrap();
        assert_eq!((again.port, &again.key), (taken, &near.key));
        // What is no key makes a new one.
        let odd = Door::new(Plan { key: "é".into(), ..plan("localhost:1".into()) }, false, &dir).unwrap();
        assert_eq!(odd.key.len(), 64);
        [d, again, odd].iter().for_each(|d| d.end());
        fs::remove_dir_all(dir).unwrap();
    }
}
