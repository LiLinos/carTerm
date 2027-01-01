//! The page and its connections (technical-design.md §21, §23.8): listens on this Mac only.
//! While carTerm runs, it answers what devices ask; this passes it on, and sends what comes
//! back as fast as each device keeps up.
use crate::away::{Away, Kit, Launch};
use crate::devices::{Device, Devices};
use crate::doors::{Doors, Plan};
use crate::os::OpenOptionsExt;
use crate::http::{self, Bad, Message, Messages, Request, Requests, Response, Said};
use crate::peer::{Open, Peer, Wanted};
use crate::tailscale::{self, Outside, Tailscale};
use crate::term::Line;
use crate::wire::{Frame, Incoming, Tell};
use crate::{afar, files, log, own, pictures, pty, sys};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::io::{self, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, Shutdown, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, Condvar, Mutex, OnceLock, mpsc};
use std::thread;
use std::time::Duration;

/// How carTerm wants it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize, Serialize)]
pub struct Config {
    /// The folder of the page's files.
    pub page: String,
    /// The page is on another machine, which has the service (§23.11): this one has none, and
    /// answers that one's.
    #[serde(default)]
    pub hub: Option<String>,
    pub lang: String,
    pub devices: Vec<Device>,
    /// The command; None: there is none.
    pub tailscale: Option<String>,
    /// Plugged in, this Mac does not go to sleep by itself.
    #[serde(default)]
    pub awake: bool,
}

/// What carTerm says on its line, after the first message.
#[derive(Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Word {
    Web(Config),
    /// What it takes to answer while carTerm is closed; None: the page ends with it.
    Away { kit: Option<Kit> },
    /// The digits that are shown on the Mac; None: no longer.
    Code { digits: Option<String> },
    Remove { device: String },
    /// A look at a tab: `id` is carTerm's number for it.
    Begin { peer: u32, stream: u8, id: u32 },
    End { peer: u32, stream: u8, id: u32 },
    Resized { peer: u32, stream: u8, id: u32 },
    Missing { peer: u32, stream: u8, id: u32 },
    Failed { peer: u32, stream: u8, id: u32, generation: u32 },
    /// No such picture.
    Nothing { n: u32 },
    /// A device wants to see a program's page (§22.12): how ssh is told to lead there, if it is
    /// on another machine.
    Door { peer: u32, n: i64, host: Option<String>, to: String, #[serde(default)] path: String, #[serde(default)] reach: Vec<String> },
}

/// What it is told.
#[derive(Serialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Event<'a> {
    Ready { port: u16 },
    Broken { why: String },
    Tailscale {
        #[serde(flatten)]
        state: tailscale::State,
    },
    /// The list as it is to be kept.
    Devices { devices: &'a [Device] },
    /// The digits were used, or guessed at too often.
    Used,
    Peer { peer: u32, device: &'a str, here: bool },
    Gone { peer: u32 },
    Said { peer: u32, text: &'a str },
    Picture { peer: u32, stream: u8, id: u32, generation: u32, brief: bool },
    /// For the page: `/api/picture/<name>`.
    Fetch { n: u32, name: &'a str },
}

type File = Option<(String, Vec<u8>)>;

#[derive(Default)]
struct State {
    /// None: switched off.
    on: Option<Config>,
    port: u16,
    way: tailscale::State,
    tailscale: Option<Arc<Tailscale>>,
    devices: Devices,
    /// The carTerm that answers.
    app: Option<Arc<Line>>,
    peers: BTreeMap<u32, Arc<Peer>>,
    peers_ever: u32,
    /// The user's Macs that use this service from afar (`afar.rs`): whose line that is.
    lines: BTreeMap<u32, (String, TcpStream)>,
    /// Whoever had the digits that were shown here may bring this service into a network
    /// (§23.14), once and soon.
    ticket: Option<(String, std::time::Instant)>,
    fetches: BTreeMap<u32, mpsc::Sender<File>>,
    fetches_ever: u32,
}

#[derive(Default)]
pub struct Web {
    state: Mutex<State>,
    /// Whether the Mac may sleep has to be looked at again.
    changed: Condvar,
    connections: AtomicUsize,
    pub away: Away,
    /// Programs' own pages (§22.12).
    pub doors: Doors,
    /// It is to go on without carTerm.
    stays: AtomicBool,
    /// Where that is written down.
    file: OnceLock<PathBuf>,
    /// The list of tabs is being looked after.
    ticks: AtomicBool,
}

/// `~/.carterm/service.json`: what a service that is started without a carTerm goes by.
#[derive(Deserialize, Serialize)]
struct Saved {
    config: Config,
    port: u16,
    kit: Kit,
    #[serde(default)]
    doors: Vec<Plan>,
}

/// A device that says nothing for so long is gone.
const SILENCE: Duration = Duration::from_secs(20);
/// And after that it has so long to come back to where it was.
const AWAY: Duration = Duration::from_secs(180);
const MOST: usize = 64;
/// On a server its address is one to keep: there it is installed as an app (§23.12).
const PORT: u16 = 7788;
/// Where another service's page asks this one into that one's network (§23.14).
pub const JOIN: &str = "/api/join";

pub fn web() -> &'static Web {
    static WEB: OnceLock<Web> = OnceLock::new();
    WEB.get_or_init(Web::default)
}

/// Where this machine itself finds the page. Browsers try `localhost` by IPv6 first, and Windows
/// has them wait where nobody listens; the others say so at once.
pub const NEAR: &[IpAddr] = if cfg!(windows) { &[IpAddr::V4(Ipv4Addr::LOCALHOST), IpAddr::V6(Ipv6Addr::LOCALHOST)] } else { &[IpAddr::V4(Ipv4Addr::LOCALHOST)] };
/// The same port on each. 0: any.
pub fn bind(port: u16) -> io::Result<(u16, Vec<TcpListener>)> {
    let first = TcpListener::bind((NEAR[0], port))?;
    let port = first.local_addr()?.port();
    let mut all = vec![first];
    for a in &NEAR[1..] {
        match TcpListener::bind((*a, port)) {
            Ok(l) => all.push(l),
            // It would be asked instead of us.
            Err(e) if e.kind() == io::ErrorKind::AddrInUse => return Err(e),
            // There is no IPv6 here.
            Err(_) => {}
        }
    }
    Ok((port, all))
}
/// The next that connects.
pub fn next(l: &TcpListener) -> io::Result<TcpStream> {
    // Not while a program starts: it would have it too.
    crate::os::comes(l);
    pty::alone(|| l.accept()).map(|s| s.0)
}

/// The page's files: these and no others.
fn file(path: &str) -> Option<(String, &'static str)> {
    const SCRIPTS: &str = "early app keys link screen links fold typing pictures shapes rows keyboard talk hand lines find pane desk files file git commits ports listeners text prose sheet settings agents sw lib/xterm-headless lib/addon-unicode11";
    const FONTS: &str = "Regular Bold Italic BoldItalic";
    let p = path.strip_prefix('/')?;
    let kind = match p {
        "" => return Some(("web/index.html".into(), "text/html; charset=utf-8")),
        "app.css" => "text/css; charset=utf-8",
        "manifest.webmanifest" => "application/manifest+json",
        "icon-180.png" | "icon-512.png" => "image/png",
        "lib/symbols.woff2" | "lib/symbols-md.woff2" => "font/woff2",
        _ if p.strip_suffix(".js").is_some_and(|s| SCRIPTS.split(' ').any(|k| k == s)) => "text/javascript; charset=utf-8",
        _ if p.strip_prefix("fonts/JetBrainsMono-").and_then(|s| s.strip_suffix(".ttf")).is_some_and(|s| FONTS.split(' ').any(|k| k == s)) => return Some((p.into(), "font/ttf")),
        _ => return None,
    };
    Some((format!("web/{p}"), kind))
}

/// What a page says, as far as it matters here.
#[derive(Deserialize)]
struct Heard {
    t: String,
    stream: Option<u8>,
    tab: Option<String>,
    lines: Option<i64>,
    bytes: Option<usize>,
    n: Option<i64>,
    /// Messages that it has.
    got: Option<u64>,
    #[serde(default)]
    beside: bool,
    #[serde(default)]
    marks: bool,
    cols: Option<i64>,
    rows: Option<i64>,
}

/// What a page says about what programs do here (§24.5, §24.7). true: it was that.
fn program(p: &Arc<Peer>, t: &str, text: &str) -> bool {
    let v: Value = match t { "answer" | "work" | "stopwork" | "script" | "agents" => serde_json::from_str(text).unwrap_or_default(), _ => return false };
    let id = v["id"].as_str().unwrap_or("");
    // With the number that it was asked by.
    let (to, n) = (p.clone(), v["n"].clone());
    let says = move |mut a: Value| { a["n"] = n; to.send(Message::text(a.to_string())) };
    match t {
        "answer" => crate::consent::answer(id, v["n"].as_i64().unwrap_or(-1)),
        "work" => says(json!({ "t": "work", "work": crate::works::one(id) })),
        "script" => crate::scripts::ui(&v, says),
        // Machines are asked for it.
        "agents" => _ = thread::spawn(move || says(crate::api::agents(v["tab"].as_str().unwrap_or("")))),
        _ => _ = crate::works::stop(id),
    }
    true
}

impl Web {
    /// To every page that is connected.
    pub fn says(&self, v: Value) {
        let s = v.to_string();
        self.all_peers().iter().for_each(|p| p.send(Message::text(&s[..])));
    }
    fn tell(&self, e: &Event) {
        let app = self.state.lock().unwrap().app.clone();
        if let Some(a) = app {
            a.json(e);
        }
    }
    fn peer(&self, id: u32) -> Option<Arc<Peer>> {
        self.state.lock().unwrap().peers.get(&id).cloned()
    }

    // carTerm.

    /// Its line, until it ends.
    pub fn app(&'static self, line: &Arc<Line>, config: Config, from: &mut Incoming) {
        {
            let mut s = self.state.lock().unwrap();
            if s.app.is_some() {
                drop(s);
                line.json(&json!({ "t": "failed", "why": "in use" }));
                return;
            }
            s.app = Some(line.clone());
        }
        // From here on it answers.
        self.all_peers().iter().for_each(|p| self.away.close(p, None));
        self.start(config, 0);
        self.introduce(line);
        while let Some(f) = from.frame() {
            match f {
                Frame::Json(j) => match serde_json::from_slice(&j) {
                    Ok(w) => self.word(w),
                    Err(e) => log(&format!("web: {e}"), true),
                },
                Frame::Web(b) => self.bytes(&b),
                Frame::Bytes(_) => break,
            }
        }
        self.state.lock().unwrap().app = None;
        if !self.stays() {
            return self.stop();
        }
        self.all_peers().iter().for_each(|p| self.meanwhile(p));
        self.tick();
    }

    // On a server (§23.11).

    /// Answers from here on; which machines there are and how it looks is in its own files.
    pub fn serve(&'static self, page: String, tailscale: Option<String>, env: BTreeMap<String, String>, shell: Launch, mut machines: Vec<Map<String, Value>>) {
        // A test says which port (`CARTERM_NEAR`): the usual ones are the user's own.
        let (mut tabs, mut before) = (vec![], std::env::var("CARTERM_NEAR").ok().and_then(|p| p.parse().ok()).filter(|p| *p >= 1024).unwrap_or(PORT));
        if let Some(k) = self.away.kit() {
            tabs = k.tabs;
            // Those that others have told it of.
            let is_new = |m: &Map<String, Value>| !machines.iter().any(|n| n.get("id") == m.get("id"));
            let mut others: Vec<_> = k.machines.into_iter().filter(is_new).collect();
            machines.append(&mut others);
            before = 0;
        }
        let mut kit = Kit { mac: String::new(), mark: None, tabs, hosts: vec![], shell, env, colors: Value::Null, words: BTreeMap::new(), rules: None, shut: vec![], server: Some(Map::new()), machines };
        // With its name and how it looks before anybody sees it: what this service says of itself
        // to its network is read off it at any moment, and one without a name was told to all
        // the others until the next time it said so (§23.14).
        own::load().fill(&mut kit);
        self.away.take(Some(kit));
        self.away.read(true);
        self.stays.store(true, SeqCst);
        let devices = self.state.lock().unwrap().devices.list.clone();
        self.start(Config { page, hub: None, lang: String::new(), devices, tailscale, awake: false }, before);
        self.write_down();
        self.all_peers().iter().for_each(|p| self.away.tell_machines(p));
        self.tick();
    }
    pub fn without(&self, mac: &str) {
        self.away.without(mac);
        self.write_down();
        self.all_peers().iter().for_each(|p| self.away.tell_machines(p));
    }
    pub fn show(&self, digits: Option<String>) {
        self.state.lock().unwrap().devices.show(digits);
    }
    pub fn stands(&self) -> Tell<'static> {
        let state = self.way();
        let s = self.state.lock().unwrap();
        Tell::Page { state, devices: s.devices.for_mac(), here: s.peers.values().filter(|p| p.is_here()).map(|p| p.device.clone()).chain(s.lines.values().map(|l| l.0.clone())).collect(), code: s.devices.is_shown(), port: s.port }
    }
    /// The way to it, once that is known.
    pub fn way(&self) -> tailscale::State {
        for _ in 0..100 {
            let s = self.state.lock().unwrap();
            if s.on.is_none() || s.way != tailscale::State::Looking {
                return s.way.clone();
            }
            drop(s);
            thread::sleep(Duration::from_millis(100));
        }
        tailscale::State::Looking
    }

    // Without carTerm.

    pub fn stays(&self) -> bool {
        self.stays.load(SeqCst)
    }
    pub fn is_a_server(&self) -> bool {
        self.away.kit().is_some_and(|k| k.server.is_some())
    }
    /// The files say something else now.
    pub fn look_again(&'static self) {
        self.away.read(true);
        self.away.tell(&self.all_peers(), None);
        self.write_down();
    }
    /// Those that were paired, for one of them.
    pub fn devices(&self, p: &Peer) -> Value {
        let s = self.state.lock().unwrap();
        let is_here = |id: &str| s.peers.values().any(|p| p.is_here() && p.device == id) || s.lines.values().any(|l| l.0 == id);
        s.devices.list.iter().map(|d| json!({ "id": d.id, "name": d.name, "seen": d.seen + 978_307_200.0, "me": d.id == p.device, "here": is_here(&d.id) })).collect()
    }
    fn all_peers(&self) -> Vec<Arc<Peer>> {
        self.state.lock().unwrap().peers.values().cloned().collect()
    }
    /// No carTerm answers the pages: this service does.
    pub fn is_alone(&self) -> bool {
        self.state.lock().unwrap().app.is_none() && self.stays()
    }
    /// There are other tabs than before, by what this service did itself.
    pub fn tabs_changed(&'static self) {
        self.away.tell(&self.all_peers(), None);
        self.write_down();
    }

    /// Before anybody connects. `file`: where a service before this one, or this one, wrote how
    /// it is to go on.
    pub fn begin(&'static self, file: PathBuf) {
        let saved = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice::<Saved>(&b).ok());
        let drafts = file.with_file_name("drafts");
        let _ = std::fs::remove_dir_all(files::shown(&drafts));
        let _ = self.away.drafts.set(drafts);
        self.doors.begin(file.parent().map(PathBuf::from).unwrap_or_default());
        let _ = self.file.set(file);
        if let Some(s) = saved {
            self.away.take(Some(s.kit));
            self.away.read(true);
            self.stays.store(true, SeqCst);
            self.start(s.config, s.port);
            self.doors.again(s.doors);
        }
    }
    fn write_down(&self) {
        let Some(file) = self.file.get() else { return };
        // Several devices may change at once.
        static ONE: Mutex<()> = Mutex::new(());
        let _one = ONE.lock().unwrap();
        let Some(kit) = self.away.kit() else {
            let _ = std::fs::remove_file(file);
            return;
        };
        let (config, port) = {
            let s = self.state.lock().unwrap();
            let Some(c) = s.on.clone() else { return };
            (Config { devices: s.devices.list.clone(), ..c }, s.port)
        };
        let new = file.with_extension("new");
        let write = || {
            let mut f = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?;
            f.write_all(&serde_json::to_vec(&Saved { config, port, kit, doors: self.doors.plans() }).expect("plain values"))?;
            std::fs::rename(&new, file)
        };
        if let Err(e) = write() {
            log(&format!("web: {}: {e}", file.display()), true);
        }
    }

    /// carTerm has gone: what this device looks at comes from here.
    fn meanwhile(&self, p: &Arc<Peer>) {
        p.opens().iter().for_each(|(s, o)| self.away.open(p, *s, o));
    }
    /// The list of tabs, twice a second while a device is here, and never else.
    fn tick(&'static self) {
        if self.ticks.swap(true, SeqCst) {
            return;
        }
        thread::spawn(move || {
            loop {
                let peers = self.all_peers();
                if !self.is_alone() || !peers.iter().any(|p| p.is_here()) {
                    break;
                }
                self.away.tell(&peers, None);
                thread::sleep(Duration::from_millis(500));
            }
            self.ticks.store(false, SeqCst);
        });
    }

    /// How things stand, for a carTerm that comes.
    fn introduce(&self, line: &Line) {
        let (peers, way) = {
            let s = self.state.lock().unwrap();
            line.json(&Event::Devices { devices: &s.devices.list });
            (s.peers.values().cloned().collect::<Vec<_>>(), s.way.clone())
        };
        line.json(&Event::Tailscale { state: way });
        for p in peers {
            line.json(&Event::Peer { peer: p.id, device: &p.device, here: p.is_here() });
            for (stream, o) in p.opens() {
                let mut m = json!({ "t": "open", "stream": stream, "tab": o.tab, "lines": o.lines, "marks": o.marks, "beside": true });
                if let Some((c, r)) = o.grid {
                    (m["cols"], m["rows"]) = (c.into(), r.into());
                }
                line.json(&Event::Said { peer: p.id, text: &m.to_string() });
            }
        }
    }

    fn word(&'static self, w: Word) {
        let peer = |id: u32| self.peer(id);
        match w {
            Word::Web(c) => {
                self.start(c, 0);
                self.write_down();
            }
            Word::Away { kit } => {
                self.stays.store(kit.is_some(), SeqCst);
                self.away.take(kit);
                self.write_down();
            }
            Word::Code { digits } => self.show(digits),
            Word::Remove { device } => self.part_with(&device),
            Word::Begin { peer: p, stream, id } => _ = peer(p).map(|p| p.begin(stream, id)),
            Word::End { peer: p, stream, id } => _ = peer(p).map(|p| p.end(stream, id)),
            Word::Resized { peer: p, stream, id } => _ = peer(p).map(|p| p.resized(stream, id)),
            Word::Missing { peer: p, stream, id } => _ = peer(p).map(|p| p.main_screen_missing(stream, id)),
            Word::Failed { peer: p, stream, id, generation } => _ = peer(p).map(|p| p.failed(stream, id, generation)),
            Word::Nothing { n } => self.fetched(n, None),
            Word::Door { peer: p, n, host, to, path, reach } => {
                let Some(p) = peer(p) else { return };
                thread::spawn(move || self.doors.open(&p, n, host, &to, &path, reach));
            }
        }
    }

    /// Others are members now (`link.rs`): whoever was taken away does not come in any more,
    /// and the pages hear who there is.
    pub fn members_changed(&self) {
        let gone = crate::link::link().removed();
        let its: Vec<String> = self.state.lock().unwrap().devices.ids().into_iter().filter(|d| gone.contains(d)).collect();
        its.iter().for_each(|d| self.part_with(d));
        self.others_changed();
    }
    /// Another service is there again, or away (`mesh.rs`): the pages hear of it.
    pub fn others_changed(&self) {
        self.all_peers().iter().for_each(|p| p.send(self.members(p)));
    }
    /// This service is in no network any more: nobody comes in by having been a member of it.
    pub fn left_network(&self) {
        let its = self.state.lock().unwrap().devices.forget_passes();
        its.iter().for_each(|d| self.part_with(d));
        self.all_peers().iter().for_each(|p| p.send(self.members(p)));
    }
    /// Who is in the network, for a page: it connects to the other services by itself.
    fn members(&self, p: &Peer) -> Message {
        let mut m = crate::link::link().told(false);
        (m["mine"], m["known"]) = (json!(crate::link::link().adds_of(&p.device)), crate::mesh::known());
        Message::text(m.to_string())
    }

    pub fn part_with(&self, device: &str) {
        self.state.lock().unwrap().devices.remove(device);
        self.keep_devices();
        let its: Vec<_> = self.state.lock().unwrap().peers.values().filter(|p| p.device == device).cloned().collect();
        its.iter().for_each(|p| self.leave(p));
        self.state.lock().unwrap().lines.values().filter(|l| l.0 == device).for_each(|l| _ = l.1.shutdown(Shutdown::Both));
        self.doors.part_with(device);
    }

    // For the doors (§22.12).

    /// The device with this secret.
    pub fn device(&self, secret: &str) -> Option<String> {
        self.state.lock().unwrap().devices.with(Some(secret)).map(|d| d.id.clone())
    }
    pub fn knows(&self, device: &str) -> bool {
        self.state.lock().unwrap().devices.knows(device)
    }
    #[cfg(test)]
    pub fn pair_for_tests(&self) -> (String, String) {
        let mut s = self.state.lock().unwrap();
        s.devices.show(Some("123456".into()));
        s.devices.pair("123456", "iPhone", None, None).map(|(k, d)| (k, d.id)).unwrap()
    }
    pub fn tailscale(&self) -> Option<String> {
        self.state.lock().unwrap().on.as_ref().and_then(|c| c.tailscale.clone())
    }
    /// None: the page is off.
    pub fn port(&self) -> Option<u16> {
        let s = self.state.lock().unwrap();
        s.on.as_ref().map(|_| s.port).filter(|p| *p != 0)
    }
    /// Where devices have this page.
    pub fn url(&self) -> Option<String> {
        match &self.state.lock().unwrap().way {
            tailscale::State::Ready { url } => Some(url.clone()),
            _ => None,
        }
    }
    /// Others are open now, or have another address.
    pub fn doors_changed(&self) {
        self.all_peers().iter().for_each(|p| p.send(self.doors.list(p.is_near())));
        self.write_down();
    }
    /// Somebody looks at one of them.
    pub fn look_awake(&self) {
        self.changed.notify_all();
    }

    /// kind, peer (4), stream, id (4), generation (4), flag, and the rest: text for a device
    /// (0; flag: how things stand), output (1), a picture after its head and how long that is
    /// (2; flag: brief), a picture's file after its type and how long that is (3; peer: its number).
    fn bytes(&self, b: &[u8]) {
        let Some((h, rest)) = b.split_at_checked(15) else { return };
        let four = |i: usize| u32::from_be_bytes([h[i], h[i + 1], h[i + 2], h[i + 3]]);
        let (peer, stream, id, generation, flag) = (four(1), h[5], four(6), four(10), h[14] != 0);
        let parts = || rest.split_at_checked(4).and_then(|(n, r)| r.split_at_checked(u32::from_be_bytes([n[0], n[1], n[2], n[3]]) as usize));
        if h[0] == 3 {
            return self.fetched(peer, parts().map(|(t, b)| (String::from_utf8_lossy(t).into_owned(), b.to_vec())));
        }
        let Some(p) = self.peer(peer) else { return };
        match h[0] {
            0 if flag => p.stands(Message::text(rest)),
            0 => p.send(Message::text(rest)),
            1 => p.output(stream, id, generation, rest),
            2 => _ = parts().map(|(head, b)| p.picture(Wanted { stream, id, generation, brief: flag }, head.to_vec(), b)),
            _ => {}
        }
    }

    fn fetched(&self, n: u32, f: File) {
        if let Some(t) = self.state.lock().unwrap().fetches.remove(&n) {
            let _ = t.send(f);
        }
    }

    fn keep_devices(&self) {
        let list = self.state.lock().unwrap().devices.list.clone();
        self.tell(&Event::Devices { devices: &list });
        if self.is_alone() {
            self.write_down();
        }
    }

    // On and off.

    /// `before`: the port that it had, to be had again if it is free.
    fn start(&'static self, c: Config, before: u16) {
        let mut s = self.state.lock().unwrap();
        s.devices.take(c.devices.clone());
        let old = s.on.replace(c.clone());
        // Another machine has the service now, or none other any more: whoever looks on comes in anew.
        let left = if old.as_ref().is_some_and(|o| o.hub != c.hub) { s.peers.values().cloned().collect() } else { vec![] };
        if s.port == 0 {
            // Another user's may be here as well.
            let mut ports = if before == PORT { PORT..PORT + 20 } else { before..before + 1 }.chain([0]);
            let (port, all) = match pty::alone(|| ports.find_map(|p| bind(p).ok()).map_or_else(|| bind(0), Ok)) {
                Ok(l) => l,
                Err(e) => {
                    s.on = None;
                    drop(s);
                    log(&format!("web: {e}"), true);
                    return self.tell(&Event::Broken { why: e.to_string() });
                }
            };
            s.port = port;
            all.into_iter().for_each(|l| _ = thread::spawn(move || self.listen(l)));
            thread::spawn(move || self.watch());
        }
        let port = s.port;
        if s.tailscale.is_none() || old.is_some_and(|o| o.tailscale != c.tailscale) {
            if let Some(t) = s.tailscale.take() {
                t.stop();
            }
            s.way = tailscale::State::Looking;
            s.tailscale = Some(Tailscale::start(c.tailscale, port, Outside::page(), move |way| {
                self.state.lock().unwrap().way = way.clone();
                self.tell(&Event::Tailscale { state: way });
                crate::link::link().says();
            }));
        }
        drop(s);
        left.iter().for_each(|p| self.leave(p));
        self.changed.notify_all();
        self.tell(&Event::Ready { port });
        crate::link::link().says();
    }

    /// For good.
    pub fn quit(&self) {
        self.stays.store(false, SeqCst);
        self.away.take(None);
        self.write_down();
        self.stop();
    }
    fn stop(&self) {
        let (peers, port) = {
            let mut s = self.state.lock().unwrap();
            s.on = None;
            if let Some(t) = s.tailscale.take() {
                t.stop();
            }
            s.devices.show(None);
            s.fetches.clear();
            s.lines.values().for_each(|l| _ = l.1.shutdown(Shutdown::Both));
            (std::mem::take(&mut s.peers), std::mem::take(&mut s.port))
        };
        self.doors.end();
        peers.values().for_each(|p| p.leave());
        self.changed.notify_all();
        // Whoever waits for connections sees that it is over.
        NEAR.iter().for_each(|a| _ = TcpStream::connect((*a, port)));
    }

    /// Keeps this Mac from going to sleep by itself while a device is connected, and as long as
    /// it is plugged in when that is wanted.
    fn watch(&self) {
        let mut s = self.state.lock().unwrap();
        while let Some(c) = &s.on {
            let (wants, looks) = (c.awake, self.doors.are_used());
            sys::stay_awake(looks || s.peers.values().any(|p| p.is_here()) || wants && sys::is_plugged_in());
            s = if wants || looks { self.changed.wait_timeout(s, Duration::from_secs(20)).unwrap().0 } else { self.changed.wait(s).unwrap() };
        }
        sys::stay_awake(false);
    }

    // Connections.

    fn listen(&'static self, l: TcpListener) {
        let port = l.local_addr().map_or(0, |a| a.port());
        loop {
            let new = next(&l);
            if self.state.lock().unwrap().port != port {
                return;
            }
            match new {
                Ok(s) if self.connections.load(SeqCst) < MOST => {
                    self.connections.fetch_add(1, SeqCst);
                    thread::spawn(move || {
                        self.connection(s);
                        self.connections.fetch_sub(1, SeqCst);
                    });
                }
                Ok(_) => {}
                Err(_) => thread::sleep(Duration::from_millis(100)),
            }
        }
    }

    fn connection(&'static self, mut s: TcpStream) {
        let _ = s.set_nodelay(true);
        let (mut requests, mut b) = (Requests::default(), vec![0; 64 << 10]);
        loop {
            let r = match requests.next() {
                Ok(Some(r)) => r,
                Ok(None) => {
                    // A half-sent request does not take long.
                    let _ = s.set_read_timeout(Some(Duration::from_secs(if requests.0.is_empty() { 120 } else { 10 })));
                    match s.read(&mut b) {
                        Ok(n) if n > 0 => requests.0.extend(&b[..n]),
                        _ => return,
                    }
                    continue;
                }
                Err(e) => {
                    let _ = s.write_all(&Response::status(if e == Bad::TooLarge { 413 } else { 400 }).data(false));
                    return;
                }
            };
            match self.answer(&r) {
                Ok(a) => {
                    let last = r.closes() || a.status >= 400 && a.status != 404;
                    if s.write_all(&a.data(r.method == "HEAD")).is_err() || last {
                        return;
                    }
                }
                Err((a, d)) => {
                    if s.write_all(&a.data(false)).is_ok() {
                        if r.path == "/line" { self.line(&d.id, s, requests.0) } else { self.talk(&r, d, s, requests.0) }
                    }
                    return;
                }
            }
        }
    }

    /// A Mac of the user's, for as long as it may come. It has one for each of its tabs and more:
    /// they do not count.
    fn line(&self, device: &str, s: TcpStream, rest: Vec<u8>) {
        let Ok(copy) = s.try_clone() else { return };
        let n = {
            let mut all = self.state.lock().unwrap();
            if all.on.is_none() || !all.devices.knows(device) {
                return;
            }
            all.devices.seen(device);
            all.peers_ever += 1;
            let n = all.peers_ever;
            all.lines.insert(n, (device.into(), copy));
            n
        };
        self.connections.fetch_sub(1, SeqCst);
        afar::comes(s, rest, device);
        self.connections.fetch_add(1, SeqCst);
        self.state.lock().unwrap().lines.remove(&n);
    }

    /// Whether this Mac's page was asked for, under one of its names: another site's name that
    /// points here gets nothing (DNS rebinding). And whether the browser is on this Mac, or
    /// thinks so: `ssh -L` leads here from other ports.
    fn origin(&self, r: &Request) -> Option<(String, bool)> {
        let (host, s) = (r.header("host").to_lowercase(), self.state.lock().unwrap());
        if ["127.0.0.1:", "localhost:"].iter().any(|h| host.strip_prefix(h).is_some_and(|p| p.parse::<u16>().is_ok())) {
            return Some((host, true));
        }
        matches!(&s.way, tailscale::State::Ready { url } if url.strip_prefix("https://").is_some_and(|u| u.eq_ignore_ascii_case(&host))).then_some((host, false))
    }

    /// Err: from here on it is a WebSocket, of that device.
    fn answer(&self, r: &Request) -> Result<Response, (Response, Device)> {
        let hub = self.state.lock().unwrap().on.as_ref().and_then(|c| c.hub.clone());
        let server = hub.is_some();
        let other = self.other(r);
        let a = self.reply(r, hub, other.is_some());
        // Any page may say the digits that are shown here: no cookie counts for that.
        if r.path == JOIN {
            return a.map(|a| a.with("Access-Control-Allow-Origin", "*").with("Access-Control-Allow-Headers", "Content-Type").with("Access-Control-Max-Age", "86400"));
        }
        // It is another machine's page that asks. Whatever other page does has no secret: a
        // browser never sends that by itself, as it does with a cookie.
        let open = |a: Response| a.with("Access-Control-Allow-Origin", "*").with("Access-Control-Allow-Headers", "Authorization").with("Access-Control-Max-Age", "86400");
        match other {
            Some(o) if !server => a.map(|a| a.with("Access-Control-Allow-Origin", o).with("Vary", "Origin").with("Access-Control-Allow-Headers", "Authorization, Content-Type").with("Access-Control-Max-Age", "86400")),
            _ if server => a.map(open),
            _ => a,
        }
    }
    /// The page that asks is that of another service of our network (§23.14), or one that the
    /// device has from a program on itself: its address. It gets what its pass is good for.
    fn other(&self, r: &Request) -> Option<String> {
        let o = r.header("origin").to_lowercase();
        let (host, local) = self.origin(r)?;
        if o.is_empty() || o == format!("{}://{host}", if local { "http" } else { "https" }) || crate::link::link().standing() != crate::link::Standing::Member {
            return None;
        }
        let near = ["http://127.0.0.1:", "http://localhost:"].iter().any(|h| o.strip_prefix(h).is_some_and(|p| p.parse::<u16>().is_ok()));
        (near || crate::link::link().members().iter().any(|m| m.service && !m.url.is_empty() && m.url.eq_ignore_ascii_case(&o))).then_some(o)
    }
    fn reply(&self, r: &Request, hub: Option<String>, other: bool) -> Result<Response, (Response, Device)> {
        let server = hub.is_some();
        let Some((host, local)) = self.origin(r) else { return Ok(Response::status(403)) };
        // What changes or tells something is only for the page itself.
        let own = server || r.header("origin").to_lowercase() == format!("{}://{host}", if local { "http" } else { "https" });
        const ITS: &str = "carterm";
        // A page can give a WebSocket nothing else along.
        let said = r.header("authorization").strip_prefix("Bearer ").or_else(|| r.header("sec-websocket-protocol").split(',').map(str::trim).find(|w| !["", ITS].contains(w)));
        // Browsers give a cookie of this address to every other port of it, whoever has that:
        // here the page keeps its secret itself. (Those of before have one.)
        let secret = if server || (local || other) && said.is_some() { said } else { r.cookie(ITS) };
        let device = || self.state.lock().unwrap().devices.with(secret).cloned();
        const PICTURES: &str = "/api/picture/";
        Ok(match (r.method.as_str(), r.path.as_str()) {
            ("GET", "/ws") => {
                let (true, Some(d)) = (own || other, device()) else { return Ok(Response::status(if own || other { 401 } else { 403 })) };
                let key = r.header("sec-websocket-key");
                let sound = key.len() == 24 && key.ends_with("==") && key[..22].bytes().all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'/');
                if r.header("upgrade").to_lowercase() != "websocket" || r.header("sec-websocket-version") != "13" || !sound {
                    return Ok(Response::status(400));
                }
                let mut a = Response::status(101).with("Upgrade", "websocket").with("Connection", "Upgrade").with("Sec-WebSocket-Accept", http::accept(key));
                if http::packs(r.header("sec-websocket-extensions")) {
                    a = a.with("Sec-WebSocket-Extensions", http::PACKED);
                }
                if !r.header("sec-websocket-protocol").is_empty() {
                    a = a.with("Sec-WebSocket-Protocol", ITS);
                }
                return Err((a, d));
            }
            // A Mac of the user's (`at.rs`): no page can say that it is a device that way.
            ("GET", "/line") | ("DELETE", "/api/session") => {
                let Some(d) = r.header("authorization").strip_prefix("Bearer ").and_then(|s| self.state.lock().unwrap().devices.with(Some(s)).cloned()) else { return Ok(Response::status(401)) };
                // It does not come any more.
                if r.method == "DELETE" {
                    self.part_with(&d.id);
                    return Ok(Response::status(204));
                }
                if r.header("upgrade") != ITS {
                    return Ok(Response::status(400));
                }
                return Err((Response::status(101).with("Upgrade", ITS).with("Connection", "Upgrade"), d));
            }
            ("GET", "/api/session") => {
                let lang = self.state.lock().unwrap().on.as_ref().map_or(String::new(), |c| c.lang.clone());
                let mut a = json!({ "paired": device().is_some(), "lang": lang });
                // Of a server: its name, to say where digits are to be had.
                if let Some(k) = self.away.kit().filter(|k| k.server.is_some() && self.is_alone()) {
                    (a["server"], a["id"]) = (k.mac.into(), own::id().into());
                }
                if let Some(h) = hub {
                    a["moved"] = h.into();
                }
                // In a network: which one this is, for whoever is to show that it belongs.
                let link = crate::link::link();
                if link.standing() == crate::link::Standing::Member {
                    (a["key"], a["id"]) = (link.key().ok().into(), link.who().map(|w| w.0).into());
                }
                Response::json(200, a)
            }
            ("OPTIONS", JOIN) if !server => Response::status(204),
            // The page of another service brings this one into that one's network (§23.14). First
            // the digits that are shown here: whoever sits here wants it. They say which service
            // this is, and give a ticket for what lets it in, which comes next.
            ("POST", JOIN) if !server => {
                let asked: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
                let link = crate::link::link();
                let Some(code) = asked["code"].as_str() else {
                    // Whoever only asks whether this is carTerm's leaves the ticket of another alone.
                    let had = asked["ticket"].as_str().and_then(|said| self.state.lock().unwrap().ticket.take().filter(|(t, until)| *until > std::time::Instant::now() && t == said));
                    if had.is_none() {
                        return Ok(Response::json(403, json!({ "error": "none" })));
                    }
                    return Ok(match link.join(serde_json::from_value(asked["records"].clone()).unwrap_or_default()) {
                        // With all that is known here: the page takes it back to where it is from.
                        Ok(()) => {
                            log("web: joined the network of another service, by the digits shown here", false);
                            Response::json(200, json!({ "records": link.all() }))
                        }
                        Err(why) => Response::json(403, json!({ "error": why })),
                    });
                };
                let (used, shown) = {
                    let mut s = self.state.lock().unwrap();
                    (s.devices.redeem(code), s.devices.is_shown())
                };
                if !shown {
                    self.tell(&Event::Used);
                }
                match (used, link.key(), link.who()) {
                    (Err(why), ..) => Response::json(403, json!({ "error": why })),
                    (Ok(()), Ok(key), Some((id, name))) => {
                        let ticket = sys::hex(&sys::random::<16>());
                        self.state.lock().unwrap().ticket = Some((ticket.clone(), std::time::Instant::now() + Duration::from_secs(120)));
                        Response::json(200, json!({ "ticket": ticket, "key": key, "id": id, "name": name, "system": std::env::consts::OS, "alone": link.members().iter().filter(|m| m.service).count() < 2 }))
                    }
                    _ => Response::json(403, json!({ "error": "no key" })),
                }
            }
            ("OPTIONS", _) if server || other => Response::status(204),
            // A member shows who it is (`link.rs`): first each asks the other, …
            ("POST", "/api/greet") if !server => {
                let asked: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
                match asked["key"].as_str().zip(asked["nonce"].as_str()).map(|(k, n)| crate::link::link().greet(k, n)) {
                    Some(Ok(v)) => Response::json(200, v),
                    _ => Response::status(403),
                }
            }
            // … then it answers, and has a pass that is good here.
            ("POST", "/api/pass") if !server => {
                let asked: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
                let link = crate::link::link();
                // What lets it in may not have come here yet: it brings that along.
                link.take(serde_json::from_value(asked["records"].clone()).unwrap_or_default());
                let said = |w: &str| asked[w].as_str().unwrap_or_default();
                match link.passes(said("key"), said("nonce"), said("sig")) {
                    Err(why) => Response::json(403, json!({ "error": why, "records": link.removals_of(said("key")) })),
                    Ok(m) => {
                        let pass = self.state.lock().unwrap().devices.let_in(&m.id, &m.name);
                        log(&format!("web: {} has shown its key", m.name), false);
                        let a = Response::json(200, json!({ "pass": pass, "id": m.id }));
                        // Its own page keeps nothing itself (pictures and doors go by the cookie).
                        if own && !local { a.with("Set-Cookie", format!("carterm={pass}; Path=/; Max-Age=34560000; HttpOnly; SameSite=Strict; Secure")) } else { a }
                    }
                }
            }
            // One that was paired before there were keys brings its own now.
            ("POST", "/api/pair") if !server && own && r.body.len() > 2 && serde_json::from_slice::<serde_json::Value>(&r.body).is_ok_and(|v| v["code"].is_null()) => {
                let asked: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
                let Some(d) = device() else { return Ok(Response::status(401)) };
                let member = asked["key"].as_str().is_some_and(|k| crate::link::link().admit(k, false, &d.id, &d.name).is_ok());
                Response::json(200, json!({ "paired": true, "member": member, "id": d.id }))
            }
            ("POST", "/api/pair") if !server => {
                let asked: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
                let (true, Some(code)) = (own, asked["code"].as_str()) else { return Ok(Response::status(403)) };
                let (paired, shown) = {
                    let mut s = self.state.lock().unwrap();
                    (s.devices.pair(code, asked["name"].as_str().unwrap_or(""), asked["own"].as_str(), asked["id"].as_str()), s.devices.is_shown())
                };
                if !shown {
                    self.tell(&Event::Used);
                }
                match paired {
                    Err(why) => Response::json(403, json!({ "error": why })),
                    Ok((secret, d)) => {
                        log(&format!("web: paired {}", d.name), false);
                        self.keep_devices();
                        // With a key of its own it is a member of the network (§23.14): the
                        // other services know it by that.
                        let member = asked["key"].as_str().is_some_and(|k| crate::link::link().admit(k, false, &d.id, &d.name).inspect_err(|e| log(&format!("web: no member: {e}"), true)).is_ok());
                        if local {
                            return Ok(Response::json(200, json!({ "paired": true, "key": secret, "member": member, "id": d.id })));
                        }
                        // Longer than browsers keep any cookie: 400 days is their limit.
                        Response::json(200, json!({ "paired": true, "member": member, "id": d.id })).with("Set-Cookie", format!("carterm={secret}; Path=/; Max-Age=34560000; HttpOnly; SameSite=Strict; Secure"))
                    }
                }
            }
            // What a terminal shows: for paired devices only. The name tells the content.
            ("GET", p) if p.starts_with(PICTURES) => match device().map(|_| self.fetch(&p[PICTURES.len()..])) {
                None => Response::status(401),
                Some(None) => Response::status(404).with("Cache-Control", "no-store"),
                Some(Some((kind, body))) => Response { status: 200, headers: vec![("Content-Type", kind), ("Cache-Control", "private, max-age=86400, immutable".into())], body },
            },
            // Whoever still has this address.
            ("GET" | "HEAD", "/") if server => Response::status(302).with("Location", hub.unwrap_or_default()).with("Cache-Control", "no-store"),
            ("GET" | "HEAD", _) if server => Response::status(404),
            ("GET" | "HEAD", p) => {
                let page = self.state.lock().unwrap().on.as_ref().map(|c| c.page.clone());
                // The colours are the service's to say, and each device's to choose from (§23.14):
                // one more script of the page, which it has like the others.
                let found = if p == "/themes.js" { Some((format!("export default {};\n", own::built().palettes()).into_bytes(), "text/javascript; charset=utf-8")) } else { file(p).zip(page).and_then(|((name, kind), page)| Some((std::fs::read(format!("{page}/{name}")).ok()?, kind))) };
                let Some((body, kind)) = found else { return Ok(Response::status(404)) };
                // The page asks each time whether it is still the one; fonts stay.
                let tag = format!("\"{}\"", sys::hex(&sys::sha256(&body)[..8]));
                let keep = if kind.starts_with("font/") { "public, max-age=604800" } else { "no-cache" };
                let a = Response::status(200).with("Content-Type", kind).with("ETag", tag.clone()).with("Cache-Control", keep);
                if r.header("if-none-match") == tag { Response { status: 304, ..a } } else { Response { body, ..a } }
            }
            _ => Response::status(405),
        })
    }

    fn fetch(&self, name: &str) -> File {
        if let Some((kind, d)) = pictures::find(name) {
            return Some((kind.into(), d.to_vec()));
        }
        if self.is_alone() {
            return None;
        }
        let (tell, told) = mpsc::channel();
        let n = {
            let mut s = self.state.lock().unwrap();
            s.fetches_ever += 1;
            let n = s.fetches_ever;
            s.fetches.insert(n, tell);
            n
        };
        self.tell(&Event::Fetch { n, name });
        let f = told.recv_timeout(Duration::from_secs(10)).ok().flatten();
        self.state.lock().unwrap().fetches.remove(&n);
        f
    }

    // Devices.

    /// A page has connected: a new one, or one that comes back.
    fn talk(&'static self, r: &Request, d: Device, mut s: TcpStream, rest: Vec<u8>) {
        let got = r.asked("got").and_then(|g| g.parse().ok()).unwrap_or(0);
        let (peer, known) = {
            let mut all = self.state.lock().unwrap();
            if all.on.is_none() {
                return;
            }
            let known = r.asked("peer").and_then(|t| all.peers.values().find(|p| p.token == t && p.device == d.id && p.can_resume(got)).cloned());
            let is_known = known.is_some();
            let p = known.unwrap_or_else(|| {
                all.peers_ever += 1;
                let p = Peer::new(all.peers_ever, d.id.clone(), d.name.clone());
                all.peers.insert(p.id, p.clone());
                p
            });
            all.devices.seen(&d.id);
            (p, is_known)
        };
        let packs = http::packs(r.header("sec-websocket-extensions"));
        peer.comes(self.origin(r).is_some_and(|o| o.1));
        let turn = peer.connect(&s, known.then_some(got));
        peer.send(self.doors.list(peer.is_near()));
        peer.send(self.members(&peer));
        // What it had of these went with its line.
        [crate::consent::page(), crate::works::page(), crate::scripts::page()].iter().filter(|m| m["list"] != serde_json::json!([])).for_each(|m| peer.send(Message::text(m.to_string())));
        log(&format!("web: {} {}, {}", peer.name, if known { "is back" } else { "connected" }, if packs { "compressed" } else { "not compressed" }), false);
        self.keep_devices();
        self.tell(&Event::Peer { peer: peer.id, device: &peer.device, here: true });
        self.changed.notify_all();
        if self.is_alone() {
            // A new one, or one that has been away while carTerm went.
            self.away.tell(&self.all_peers(), (!known).then_some(&peer));
            self.tick();
        }
        if let Ok(out) = s.try_clone() {
            let p = peer.clone();
            thread::spawn(move || p.write(turn, out, packs, |p, w| self.want(p, w)));
        }
        let mut m = Messages::new(rest, packs);
        let _ = s.set_read_timeout(Some(SILENCE));
        let mut b = vec![0; 16 << 10];
        let over = 'all: loop {
            loop {
                match m.next() {
                    Ok(Some(Said::Text(t))) => {
                        if !self.said(&peer, &t) {
                            break 'all true;
                        }
                    }
                    Ok(Some(Said::Ping(p))) => peer.control(10, p),
                    Ok(Some(Said::Close)) => break 'all false,
                    Ok(Some(Said::Other)) => {}
                    Ok(None) => break,
                    Err(_) => break 'all true,
                }
            }
            match s.read(&mut b) {
                Ok(n) if n > 0 => m.buf.extend(&b[..n]),
                _ => break false,
            }
        };
        self.parted(&peer, turn, over);
        let _ = s.shutdown(Shutdown::Read);
    }

    /// Its connection is over; `over`: and it does not come back.
    fn parted(&'static self, p: &Arc<Peer>, turn: u32, over: bool) {
        if over {
            return self.leave(p);
        }
        if !p.part(turn) {
            return;
        }
        self.state.lock().unwrap().devices.seen(&p.device);
        self.keep_devices();
        self.tell(&Event::Peer { peer: p.id, device: &p.device, here: false });
        self.changed.notify_all();
        let (p, since) = (p.clone(), p.parted());
        thread::spawn(move || {
            thread::sleep(AWAY);
            if p.parted() == since {
                self.leave(&p);
            }
        });
    }
    fn leave(&self, p: &Peer) {
        let its = self.state.lock().unwrap().peers.remove(&p.id);
        if let Some(p) = its {
            p.leave();
            self.away.close(&p, None);
            self.changed.notify_all();
            self.tell(&Event::Gone { peer: p.id });
        }
    }

    /// false: the page has been left for good.
    fn said(&'static self, p: &Arc<Peer>, text: &str) -> bool {
        let Ok(h) = serde_json::from_str::<Heard>(text) else { return true };
        if let Some(n) = h.got {
            p.got(n);
        }
        match h.t.as_str() {
            "ping" => p.send(Message::text(json!({ "t": "pong", "n": h.n.unwrap_or(0) }).to_string())),
            "ack" => _ = h.stream.zip(h.bytes).map(|(s, b)| p.confirmed(s, b)),
            "bye" => return false,
            _ => {
                let grid = h.cols.zip(h.rows);
                p.looks(|o| match (h.t.as_str(), h.stream, h.tab) {
                    ("open", Some(s), Some(tab)) => {
                        if !h.beside {
                            o.clear();
                        }
                        o.insert(s, Open { tab, lines: h.lines.unwrap_or(2000), grid, marks: h.marks });
                    }
                    ("size", Some(s), _) => _ = o.get_mut(&s).map(|o| o.grid = grid),
                    ("close", Some(s), _) => _ = o.remove(&s),
                    ("close", None, _) => o.clear(),
                    _ => {}
                });
                if crate::settings::network(self, p, text) || program(p, &h.t, text) {
                } else if h.t == "port" && self.doors.said(p, text, self.is_alone()) {
                } else if !self.is_alone() {
                    self.tell(&Event::Said { peer: p.id, text });
                } else if crate::settings::said(self, p, text) {
                } else if self.away.said(p, text) {
                    self.away.tell(&self.all_peers(), None);
                    self.write_down();
                }
            }
        }
        true
    }

    fn want(&self, p: &Peer, w: Wanted) {
        if self.is_alone() {
            return self.away.picture(p, w);
        }
        self.tell(&Event::Picture { peer: p.id, stream: w.stream, id: w.id, generation: w.generation, brief: w.brief });
    }
}

#[cfg(all(test, unix))]
mod tests {
    /// A new script that is not named here would leave the page blank.
    #[test]
    fn every_script_of_the_page_is_served() {
        let all = std::fs::read_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/../App/Resources/web")).unwrap();
        let names: Vec<String> = all.map(|f| f.unwrap().file_name().into_string().unwrap()).filter(|n| n.ends_with(".js")).collect();
        assert!(names.len() > 10);
        for n in names {
            assert!(super::file(&format!("/{n}")).is_some(), "{n}");
        }
    }
}
