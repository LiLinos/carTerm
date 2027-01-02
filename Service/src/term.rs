//! Terminals, each with the program in it, and the carTerm that shows it or none. Locks: the
//! gate, then the list of terminals, then a terminal's, then a line's; none is held while a
//! program or carTerm is waited for, but a line's.
use crate::colour::{self, Tint};
use crate::core::Core;
use crate::marks::{self, Marks};
use crate::os::{self, UnixStream};
use crate::peer::Peer;
use crate::pictures::Filter;
use crate::procs::{self, Process};
use crate::pty::Pty;
use crate::wire::{self, Listed, Look, Size, Tell, What};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::borrow::Cow;
use std::collections::{BTreeMap, VecDeque};
use std::net::Shutdown;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Output that is kept while carTerm looks: more than can be on its way to it.
const KEEP: usize = 256 << 10;
/// And while it is away. After that there is only the picture.
const AWAY: usize = 8 << 20;

/// An ssh session that has taken nothing for so long has lost its connection: the program does
/// not wait for it. If it was only slow, it comes back.
const STUCK: Duration = Duration::from_secs(15);

/// Shared while output is read and noted; alone when this process becomes another version.
pub static GATE: RwLock<()> = RwLock::new(());

/// The connection to the carTerm that shows a terminal.
pub struct Line {
    pub socket: UnixStream,
    /// What goes out goes out whole, and in order.
    out: Mutex<()>,
    /// Nobody is at the other end any more.
    over: AtomicBool,
}

impl Line {
    pub fn new(socket: UnixStream) -> Arc<Line> {
        Arc::new(Line { socket, out: Mutex::new(()), over: AtomicBool::new(false) })
    }
    pub fn is_over(&self) -> bool {
        self.over.load(SeqCst)
    }
    pub fn ends(&self) {
        self.over.store(true, SeqCst);
    }
    /// It is an ssh session on this server.
    pub fn is_far(&self) {
        let _ = self.socket.set_write_timeout(Some(STUCK));
    }
    pub fn json(&self, v: &impl Serialize) -> bool {
        let _one = self.out.lock().unwrap();
        wire::send(&self.socket, 0, &serde_json::to_vec(v).expect("plain values"), None).is_ok()
    }
    pub fn bytes(&self, b: &[u8]) -> bool {
        let _one = self.out.lock().unwrap();
        wire::send(&self.socket, 1, b, None).is_ok()
    }
}

/// Since carTerm left.
#[derive(Clone, Serialize, Deserialize)]
pub struct Away {
    /// It has shown the output up to here.
    seen: u64,
    /// Rows in all then; -1: a full-screen program showed.
    total: i64,
    /// [second since 1970, the row written to last in it]; the first, without a time, is where
    /// it stood when it was left.
    times: Vec<[i64; 2]>,
}

pub struct Term {
    pub id: String,
    /// The machine that its program is an ssh to; None: this one.
    pub host: Option<String>,
    pub pty: Pty,
    /// Milliseconds since 1970.
    pub started: u64,
    pub now: Mutex<Now>,
    tidies: AtomicBool,
}

/// A device that looks at a terminal while no carTerm is there.
pub struct Watch {
    pub peer: Arc<Peer>,
    pub stream: u8,
    pub id: u32,
    /// Of the picture it was sent, or is being sent.
    pub generation: u32,
    /// The main screen was not in that.
    pub left_out: bool,
}

pub struct Now {
    pub core: Core,
    /// Colours what it and the devices get, if carTerm has said how.
    pub tint: Option<Tint>,
    /// What of it devices do not get.
    pub pictures: Option<Filter>,
    pub watch: Vec<Watch>,
    pub size: Size,
    /// The last of what the program wrote, and how much it was in all.
    pub kept: VecDeque<u8>,
    pub end: u64,
    /// Where the carTerm on the line came in.
    from: u64,
    /// What the program has asked up to here has its answer, from us: whoever is given those
    /// bytes as they came would answer them again, and the program would take that as typed.
    pub answered: u64,
    pub away: Option<Away>,
    pub line: Option<Arc<Line>>,
    /// Its status and how long it ran. The terminal stays until a carTerm has seen the end.
    pub ended: Option<(i32, u64)>,
    /// Hung up on: nobody wants to see the end.
    pub closed: bool,
    /// It ends when its line does.
    pub bound: bool,
    /// Whether its output is searched for what it is called on a server that is a Mac (§7.7:
    /// `TerminalMark` in the app), and the name.
    pub hears: bool,
    pub tty: Option<String>,
    /// Its program is our own, which shows a terminal of a machine without ssh.
    pub marks: Option<Marks>,
    /// On a server: ssh has asked for a password in it.
    pub asked: bool,
    /// On another machine, with a full-screen program: what is in front there, tmux or a program
    /// of running text (§21.4); and when it was asked for.
    pub there: Option<(bool, bool)>,
    pub looked: Option<Instant>,
    /// It printed something then.
    pub printed: Option<Instant>,
    /// Name given by the user; overrides automatic title.
    pub given_name: Option<String>,
    /// Mac explicitly detached from this tab so devices may drive its size (§25.1).
    pub loose: bool,
}

/// The name in a mark. One cut in two by a read is missed: it is asked for again.
fn marked(b: &[u8]) -> Option<String> {
    const MARK: &[u8] = b"\x1b]6973;carterm-tty=";
    let at = b.windows(MARK.len()).position(|w| w == MARK)? + MARK.len();
    let n = b[at..].iter().take(17).position(|c| *c == 7)?;
    let n = std::str::from_utf8(&b[at..at + n]).ok()?;
    (n.starts_with("tty") && n.bytes().all(|c| c.is_ascii_digit() || c.is_ascii_lowercase())).then(|| n.into())
}

pub fn milliseconds() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

fn nanoseconds() -> u64 {
    static BEGAN: OnceLock<Instant> = OnceLock::new();
    BEGAN.get_or_init(Instant::now).elapsed().as_nanos() as u64
}

impl Now {
    pub fn new(core: Core, size: Size) -> Now {
        Now { core, tint: None, pictures: None, watch: vec![], size, kept: VecDeque::new(), end: 0, from: 0, answered: 0, away: None, line: None, ended: None, closed: false, bound: false, hears: false, tty: None, marks: None, asked: false, there: None, looked: None, printed: None, given_name: None, loose: false }
    }

    fn printed(&mut self, b: &[u8], pty: &Pty) {
        if self.end == 0 && b.starts_with(marks::FIRST.as_bytes()) {
            self.marks = Some(Marks::default());
        }
        self.end += b.len() as u64;
        self.printed = Some(Instant::now());
        self.kept.extend(b);
        let plain = self.marks.as_mut().map(|m| m.out_of(b, self.end));
        let b = plain.as_deref().unwrap_or(b);
        if self.hears && let Some(n) = marked(b) {
            (self.hears, self.tty) = (false, Some(n));
        }
        let made = self.coloured(b, pty);
        let b = &made[..];
        self.core.write(b);
        let answers = self.core.answers();
        if self.line.is_none() {
            if !answers.is_empty() {
                self.answered = self.end;
            }
            pty.answer(&answers);
            self.note();
        }
        // For a device that may come later as well: a picture is sent once.
        self.pictures = self.tint.as_ref().map(|_| self.pictures.take().unwrap_or_default());
        let left = match &mut self.pictures {
            Some(f) => f.take(Cow::Borrowed(b)),
            None => Cow::Borrowed(b),
        };
        if !self.watch.is_empty() && !left.is_empty() {
            let full = self.core.other_screen();
            for w in &mut self.watch {
                w.peer.output(w.stream, w.id, w.generation, &left);
                if w.left_out && !full {
                    w.left_out = false;
                    w.peer.main_screen_missing(w.stream, w.id);
                }
            }
        }
        self.trim();
    }

    fn coloured<'a>(&mut self, b: &'a [u8], pty: &Pty) -> Cow<'a, [u8]> {
        let by = colour::ready();
        let same = match (&self.tint, &by) {
            (Some(t), Some(b)) => Arc::ptr_eq(&t.by, b),
            (t, b) => t.is_none() && b.is_none(),
        };
        if !same && self.tint.as_ref().is_none_or(Tint::rests) && self.core.rests() {
            let pen = self.core.pen();
            self.tint = by.map(|b| Tint::new(b, &pen, self.core.other_screen(), |m| self.core.mode(m)));
        }
        match &mut self.tint {
            Some(t) => Cow::Owned(t.process(b, nanoseconds(), || pty.front().and_then(Process::find).is_some_and(|p| procs::is_shell(&p.name)))),
            None => Cow::Borrowed(b),
        }
    }
    /// The whole picture for another terminal.
    pub fn whole(&mut self) -> Vec<u8> {
        let mut p = self.core.picture();
        p.extend(self.tint.iter().flat_map(|t| &t.held));
        p
    }

    fn trim(&mut self) {
        if self.away.is_some() && self.kept.len() > AWAY {
            self.away = None;
        }
        if self.away.is_none() {
            let over = self.kept.len().saturating_sub(KEEP);
            self.kept.drain(..over);
            if over > KEEP {
                self.kept.shrink_to_fit();
            }
        }
    }

    /// `seen`: bytes since it came.
    pub fn leave(&mut self, seen: u64, look: Look) {
        self.core.look(look);
        let other = self.core.other_screen();
        let total = if other { -1 } else { self.core.rows() };
        let at = [0, if other { -1 } else { self.core.row() }];
        self.away = Some(Away { seen: self.from + seen, total, times: vec![at] });
        self.trim();
    }

    fn note(&mut self) {
        let Some(a) = &mut self.away else { return };
        if self.core.other_screen() {
            return;
        }
        let (now, row) = ((milliseconds() / 1000) as i64, self.core.row());
        match a.times.last_mut() {
            Some(l) if l[0] == now => l[1] = l[1].max(row),
            _ => a.times.push([now, row]),
        }
        if a.times.len() > 20_000 {
            let mut odd = false;
            a.times.retain(|_| { odd = !odd; odd });
        }
    }

    /// How many rows came while it was away and when; None: nobody can tell.
    fn written(&self) -> Option<(i64, Vec<[i64; 3]>)> {
        let a = self.away.as_ref()?;
        if a.times.len() == 1 && (a.total < 0) == self.core.other_screen() {
            return Some((0, vec![]));
        }
        if a.total < 0 || self.core.other_screen() || self.core.is_full() {
            return None;
        }
        let (total, mut from, mut runs) = (self.core.rows(), a.times[0][1], vec![]);
        for [t, row] in &a.times[1..] {
            if *row >= from {
                runs.push([from - total, row - from + 1, *t]);
                from = row + 1;
            }
        }
        Some((total - a.total, runs))
    }

    /// What a carTerm that comes now is given first.
    fn past(&mut self, want: What, since: Option<u64>) -> (What, Vec<u8>) {
        let from = self.end - self.kept.len() as u64;
        let anew = self.marks.as_ref().map_or(0, |m| m.anew).max(from);
        match (&self.away, want) {
            _ if since.is_some_and(|s| s >= anew.max(self.answered) && s <= self.end) => (What::Rest, self.kept.iter().skip((since.unwrap() - from) as usize).copied().collect()),
            (_, What::Nothing) => (What::Nothing, vec![]),
            (Some(a), What::Rest) if a.seen >= anew && a.seen <= self.end => (What::Rest, self.kept.iter().skip((a.seen - from) as usize).copied().collect()),
            _ => (What::Picture, self.whole()),
        }
    }
}

impl Term {
    pub fn new(id: String, host: Option<String>, pty: Pty, started: u64, now: Now) -> Arc<Term> {
        Arc::new(Term { id, host, pty, started, now: Mutex::new(now), tidies: AtomicBool::new(false) })
    }

    /// Reads the program's output on a thread of its own.
    pub fn begin(self: &Arc<Self>, all: &Arc<Service>) {
        let (t, all) = (self.clone(), all.clone());
        thread::spawn(move || t.read(&all));
    }
    /// The same for one that somebody is about to show: what it asks as it starts is for them.
    pub fn begin_shown(self: &Arc<Self>, all: &Arc<Service>) {
        let (t, all) = (self.clone(), all.clone());
        thread::spawn(move || {
            let since = Instant::now();
            while t.now.lock().unwrap().line.is_none() && since.elapsed() < Duration::from_secs(3) {
                thread::sleep(Duration::from_millis(5));
            }
            t.read(&all)
        });
    }

    fn read(self: Arc<Self>, all: &Arc<Service>) {
        let mut b = vec![0; 64 << 10];
        let mut untidy = true;
        loop {
            if untidy && !self.pty.prints(2000) {
                let _gate = GATE.read().unwrap();
                self.now.lock().unwrap().core.compress();
                untidy = false;
                continue;
            }
            self.pty.prints(-1);
            let gate = GATE.read().unwrap();
            let mut n = self.pty.read(&mut b);
            if n == 0 {
                break;
            }
            // The kernel hands output on in pieces of a few bytes: what is there goes together.
            while n < b.len() && self.pty.prints(0) {
                match self.pty.read(&mut b[n..]) {
                    0 => break,
                    m => n += m,
                }
            }
            let line = {
                let mut now = self.now.lock().unwrap();
                now.printed(&b[..n], &self.pty);
                now.line.clone()
            };
            untidy = true;
            drop(gate);
            // Waits for a carTerm that is slow, and the program with it: it misses nothing.
            if let Some(l) = line && !l.bytes(&b[..n]) {
                self.left_by(&l);
                // Part of a message may be on its way: nothing can follow it.
                let _ = l.socket.shutdown(Shutdown::Both);
            }
        }
        self.pty.ended();
        let gate = GATE.read().unwrap();
        let (line, end) = {
            let mut now = self.now.lock().unwrap();
            let end = (self.pty.reap(), milliseconds().saturating_sub(self.started));
            now.ended = Some(end);
            let line = now.line.take();
            if line.is_none() && !now.closed {
                now.core.compress();
                return;
            }
            (line, end)
        };
        drop(gate);
        all.forget(&self);
        if let Some(l) = line {
            let _one = l.out.lock().unwrap();
            let _ = wire::tell(&l.socket, &Tell::Exit { status: end.0, ms: end.1 }, None);
        }
    }

    /// A new carTerm shows it; false: another does, or there is no terminal any more. An ssh
    /// session takes the place of the one before, whose connection may be lost without anybody
    /// having noticed.
    pub fn attach(self: &Arc<Self>, line: &Arc<Line>, want: What, since: Option<u64>, far: bool, all: &Service) -> bool {
        let mut now = self.now.lock().unwrap();
        if now.closed || now.line.is_some() && !far {
            return false;
        }
        if let Some(old) = now.line.take() {
            // Not in the middle of a message, and not waiting for one that is stuck.
            if let Ok(_one) = old.out.try_lock() {
                let _ = wire::tell(&old.socket, &Tell::Taken, None);
            }
            let _ = old.socket.shutdown(Shutdown::Both);
        }
        let written = now.written();
        let (what, past) = now.past(want, since);
        let (added, times) = if what == What::Rest { written.unwrap_or((-1, vec![])) } else { (-1, vec![]) };
        let front = now.marks.as_ref().map(|m| m.front.clone());
        let t = Tell::Attached { pid: self.pty.pid, size: now.size, what, length: past.len(), end: now.end, added, times, front };
        let ended = now.ended;
        now.away = None;
        now.from = now.end;
        now.core.news().bell = false;
        now.core.news().board.seen();
        now.trim();
        if ended.is_none() {
            now.line = Some(line.clone());
        }
        // Before anybody can say more on it.
        let _one = line.out.lock().unwrap();
        drop(now);
        let s = &line.socket;
        let _ = wire::tell(s, &t, self.pty.fd());
        if !past.is_empty() {
            let _ = wire::send(s, 1, &past, None);
        }
        if let Some((status, ms)) = ended {
            all.forget(self);
            let _ = wire::tell(s, &Tell::Exit { status, ms }, None);
        }
        self.tidy();
        true
    }

    /// The history has been read as a whole: packed again when nothing more happens.
    pub fn tidy(self: &Arc<Self>) {
        if !self.tidies.swap(true, SeqCst) {
            let t = self.clone();
            thread::spawn(move || {
                thread::sleep(Duration::from_secs(3));
                t.tidies.store(false, SeqCst);
                t.now.lock().unwrap().core.compress();
            });
        }
    }

    /// Its program has just been started for the carTerm on `line`.
    pub fn open(self: &Arc<Self>, line: &Arc<Line>, all: &Arc<Service>) {
        let _one = line.out.lock().unwrap();
        self.now.lock().unwrap().line = Some(line.clone());
        self.begin(all);
        let _ = wire::tell(&line.socket, &Tell::Opened { pid: self.pty.pid }, self.pty.fd());
    }

    pub fn resize(&self, size: Size) {
        let mut now = self.now.lock().unwrap();
        if now.size != size && now.ended.is_none() {
            now.size = size;
            now.core.resize(size);
            // Before anything the program draws for it.
            now.core.answers();
            self.pty.resize(size);
            now.watch.iter().for_each(|w| w.peer.resized(w.stream, w.id));
        }
    }

    /// What `f` makes of it, in the bytes that the terminal wants just now.
    pub fn type_in(&self, f: impl FnOnce(&mut Core) -> Vec<u8>) -> bool {
        let b = f(&mut self.now.lock().unwrap().core);
        self.pty.typed(&b)
    }
    /// As if its program had printed it, where that is between two things: whoever shows the
    /// terminal sees it too.
    pub fn says(&self, b: &[u8]) -> bool {
        for _ in 0..200 {
            {
                let mut now = self.now.lock().unwrap();
                if now.ended.is_some() {
                    return false;
                }
                if now.core.rests() {
                    now.printed(b, &self.pty);
                    // Before what it prints next.
                    return now.line.as_ref().is_none_or(|l| l.bytes(b));
                }
            }
            thread::sleep(Duration::from_millis(10));
        }
        false
    }
    pub fn rename(&self, name: &str) {
        let clean: String = crate::away::typable(name).replace(['\n', '\t'], " ").trim().chars().take(80).collect();
        self.now.lock().unwrap().given_name = (!clean.is_empty()).then_some(clean);
    }
    pub fn seen(&self) {
        let mut now = self.now.lock().unwrap();
        let n = now.core.news();
        n.bell = false;
        n.board.seen();
    }
    pub fn loosen(&self) {
        self.now.lock().unwrap().loose = true;
    }
    pub fn listed(&self) -> Listed<'_> {
        let front = self.front();
        let meta = crate::web::web().away.meta(&self.id, self.host.as_deref(), front.as_ref());
        let is_local = self.host.is_none();
        let waits = is_local && front.as_ref().is_some_and(|p| procs::is_shell(&p.name));
        let mut now = self.now.lock().unwrap();
        if waits {
            now.core.news().board.ended();
            now.core.news().progress = None;
        }
        let raw_title = String::from_utf8_lossy(now.core.title()).into_owned();
        let (title, named) = match now.given_name.clone().or(meta.given_name) {
            Some(g) => (g, Some(true)),
            None => (raw_title, None),
        };
        let ended = now.ended.is_some();
        let (state, words, detail, progress, waiting_since) = if ended {
            (None, None, None, None, None)
        } else {
            let n = now.core.news();
            let top = n.board.top_with_since();
            let (state, words) = match top.map(|(r, _)| (r.state, r.kind)) {
                Some((crate::status::BLOCKED, k)) => (Some("blocked"), ["blocked", "permission", "question", "auth"].get(k as usize).copied()),
                Some((crate::status::ERROR, _)) => (Some("error"), Some("error")),
                Some((crate::status::DONE, _)) => (Some("done"), Some("done")),
                _ if n.bell => (Some("attention"), None),
                Some((crate::status::WORKING, _)) => (Some("working"), Some("working")),
                _ => (None, None),
            };
            let detail = match state {
                Some("blocked" | "error") => top.and_then(|(r, _)| r.says.as_ref()).map(|s| s.chars().take(200).collect()),
                _ => None,
            };
            let waiting_since = match state {
                Some("blocked") => top.and_then(|(_, s)| s),
                _ => None,
            };
            let progress = n.progress.or_else(|| top.and_then(|(r, _)| r.progress));
            (state, words, detail, progress, waiting_since)
        };
        Listed {
            id: &self.id,
            title,
            program: front.as_ref().map(Process::effective).unwrap_or_default(),
            directory: front.as_ref().and_then(Process::directory).unwrap_or_default(),
            started: self.started / 1000,
            shown: now.line.is_some(),
            ended,
            host: self.host.as_deref(),
            state,
            words,
            detail,
            progress,
            waiting_since,
            named,
            read_only: meta.read_only.then_some(true),
            hangs: Some(meta.hangs),
            times: (meta.times > 0).then_some(meta.times),
        }
    }
    pub fn front(&self) -> Option<Process> {
        let place = {
            let n = self.now.lock().unwrap();
            if n.ended.is_some() {
                return None;
            }
            os::place(n.core.place())
        };
        let p = Process::find(self.pty.front()?)?;
        Some(Process { place: place.filter(|_| procs::is_shell(&p.name)), ..p })
    }

    /// Says what is in front and where, whenever that is something else, for as long as that line
    /// shows it. There is a look only after it has printed something, and one more a while later:
    /// a program that has just been started may not be there yet.
    pub fn tells(self: &Arc<Self>, line: &Arc<Line>) {
        let (t, line) = (Arc::downgrade(self), Arc::downgrade(line));
        thread::spawn(move || {
            let (mut told, mut end, mut once_more) = (String::new(), None, true);
            // One that is just being started is still called as we are.
            thread::sleep(Duration::from_millis(300));
            while let (Some(t), Some(l)) = (t.upgrade(), line.upgrade()) {
                let now = {
                    let n = t.now.lock().unwrap();
                    if !n.line.as_ref().is_some_and(|x| Arc::ptr_eq(x, &l)) {
                        return;
                    }
                    Some(n.end)
                };
                let mut often = 1;
                if now != end || once_more {
                    (once_more, end) = (now != end, now);
                    if let Some((s, in_tmux)) = t.front().and_then(|f| f.said()) {
                        if s != told && !l.json(&Tell::Front { said: s.clone() }) {
                            return;
                        }
                        told = s;
                        // It takes another program to ask tmux.
                        often = if in_tmux { 3 } else { 1 };
                    }
                }
                drop((t, l));
                thread::sleep(Duration::from_secs(often));
            }
        });
    }

    /// The carTerm on that line is gone, or has said that it goes.
    pub fn left_by(self: &Arc<Self>, line: &Arc<Line>) {
        let mut now = self.now.lock().unwrap();
        if now.line.as_ref().is_some_and(|l| Arc::ptr_eq(l, line)) {
            now.line = None;
            let bound = now.bound;
            drop(now);
            if bound {
                self.close();
            }
        }
    }

    /// Hangs up, and ends what is still there a second later.
    pub fn close(self: &Arc<Self>) -> bool {
        let mut now = self.now.lock().unwrap();
        now.closed = true;
        if now.ended.is_some() {
            return false;
        }
        self.pty.hang_up();
        let t = self.clone();
        thread::spawn(move || {
            thread::sleep(Duration::from_secs(1));
            t.kill();
        });
        true
    }

    pub fn kill(&self) {
        let now = self.now.lock().unwrap();
        if now.ended.is_none() {
            self.pty.kill();
        }
    }
}

#[derive(Default)]
pub struct Service {
    pub terms: Mutex<BTreeMap<String, Arc<Term>>>,
}

impl Service {
    pub fn term(&self, id: &str) -> Option<Arc<Term>> {
        self.terms.lock().unwrap().get(&id.to_lowercase()).cloned()
    }
    pub fn add(&self, t: &Arc<Term>) {
        self.terms.lock().unwrap().insert(t.id.to_lowercase(), t.clone());
    }
    /// The tab's next terminal has the same id: that one stays.
    pub fn forget(&self, t: &Arc<Term>) {
        let mut all = self.terms.lock().unwrap();
        let key = t.id.to_lowercase();
        if all.get(&key).is_some_and(|x| Arc::ptr_eq(x, t)) {
            all.remove(&key);
        }
        drop(all);
        crate::done();
    }
    pub fn all(&self) -> Vec<Arc<Term>> {
        self.terms.lock().unwrap().values().cloned().collect()
    }
    /// As a message.
    pub fn listed(&self) -> Value {
        json!({ "t": "listed", "terms": self.all().iter().map(|t| json!(t.listed())).collect::<Vec<_>>() })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_mark_tells_the_terminal() {
        assert_eq!(marked(b"ls\r\n\x1b]6973;carterm-tty=ttys012\x07$ ").as_deref(), Some("ttys012"));
        for b in [&b"\x1b]6973;carterm-tty=ttys0"[..], b"\x1b]6973;carterm-tty=ttys0;rm\x07", b"\x1b]6973;carterm-tty=pts\x07", b"no mark"] {
            assert_eq!(marked(b), None);
        }
    }

    #[test]
    fn service_term_lookup_is_case_insensitive() {
        let s = Service::default();
        let pty = Pty::start(vec!["/bin/sh".into(), "-c".into(), "exit 0".into()], "/".into(), std::collections::BTreeMap::new(), Size { cols: 80, rows: 24, width: 800, height: 480 }).unwrap();
        let t = Term::new("3F2504E0-4F89-41D3-9A0C-0305E82C3301".into(), None, pty, 0, Now::new(Core::new(Size { cols: 80, rows: 24, width: 800, height: 480 }), Size { cols: 80, rows: 24, width: 800, height: 480 }));
        s.add(&t);
        assert!(s.term("3f2504e0-4f89-41d3-9a0c-0305e82c3301").is_some());
        assert!(s.term("3F2504E0-4F89-41D3-9A0C-0305E82C3301").is_some());
        s.forget(&t);
        assert!(s.term("3f2504e0-4f89-41d3-9a0c-0305e82c3301").is_none());
    }
}
