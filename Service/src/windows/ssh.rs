//! ssh to other machines (technical-design.md §23.13). That of Windows keeps no connection for
//! others to use; the one that comes along does: OpenSSH as MSYS2 has it, unchanged. One of it
//! runs for each machine, and all sessions go over that (`mux.rs`). It has no console: what it
//! wants to know it asks by our own program (`SSH_ASKPASS`), and that asks in the tab.
use crate::mux::{self, Piece, Session, What};
use crate::pty::Mode;
use crate::wire::Size;
use crate::{keys, log, os, own, sys, tailscale::home};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Condvar, Mutex, OnceLock, mpsc};
use std::thread;
use std::time::Duration;

/// In the environment of ssh: which login asks.
pub const ASKS: &str = "CARTERM_ASKS";

/// The folder of what comes along and is not ours: OpenSSH, and Microsoft's pseudo-console
/// (`Scripts/dist/windows-parts.sh`). A higher number whenever something in it changes: what runs
/// goes on with the old one, and programs of MSYS2 of two versions do not go together in one place.
pub const PARTS: u32 = 1;
pub fn part(name: &str) -> PathBuf {
    std::env::current_exe().ok().and_then(|p| Some(p.parent()?.join(format!("parts-{PARTS}")))).unwrap_or_default().join(name)
}
/// One of the programs that come with ssh.
pub fn program(name: &str) -> PathBuf {
    part("usr/bin").join(format!("{name}.exe"))
}
/// As those programs have it: with `/`.
pub fn slashed(p: &Path) -> String {
    p.to_string_lossy().replace('\\', "/")
}
pub fn command(name: &str, words: &[&str]) -> Command {
    let mut c = os::command(program(name));
    // They look for patterns and for more quotes in whatever is not in quotes.
    for w in words {
        c.raw_arg(format!("\"{}\"", w.replace('"', "\\\"")));
    }
    // What it starts for a machine on the way goes through a shell: the one beside it, which finds
    // that ssh before Windows' own.
    let mut path = program(name).parent().unwrap_or(Path::new("")).as_os_str().to_owned();
    path.push(";");
    path.push(std::env::var_os("PATH").unwrap_or_default());
    c.env("HOME", home()).env("SHELL", "/usr/bin/sh").env("PATH", path).envs(keys::told());
    c
}

/// The ssh of one machine: there as long as somebody has this, and a minute longer.
pub struct Lead {
    machine: String,
    /// Which of them it is. A server lets only so many sessions go over one, ten mostly: when
    /// one is refused, it goes over the next (`over_one`).
    n: usize,
    pub control: PathBuf,
}
/// One place for each of them.
#[derive(Default)]
struct Place {
    now: Mutex<Option<Arc<Lead>>>,
    /// Whoever sees to it that it is there. The others wait.
    one: Mutex<()>,
}
static ALL: Mutex<BTreeMap<(String, usize), Arc<Place>>> = Mutex::new(BTreeMap::new());
fn place(machine: &str, n: usize) -> Arc<Place> {
    ALL.lock().unwrap().entry((machine.into(), n)).or_default().clone()
}
impl Place {
    fn now(&self) -> Option<Arc<Lead>> {
        self.now.lock().unwrap().clone()
    }
    fn keep(self: &Arc<Place>, machine: &str, n: usize, control: PathBuf) -> Arc<Lead> {
        let l = Arc::new(Lead { machine: machine.into(), n, control });
        *self.now.lock().unwrap() = Some(l.clone());
        // As long as the next is there, this one stays: it is the first that is asked.
        let (place, next, its) = (self.clone(), place(machine, n + 1), Arc::downgrade(&l));
        thread::spawn(move || {
            let mut unused = 0;
            while unused < 6 {
                thread::sleep(Duration::from_secs(10));
                let is_first = next.now().is_some();
                let mut now = place.now.lock().unwrap();
                let Some(l) = its.upgrade() else { return };
                // The place's own and this one.
                unused = if is_first || Arc::strong_count(&l) > 2 { 0 } else { unused + 1 };
                if unused == 6 {
                    mux::end(&l.control);
                    *now = None;
                }
            }
        });
        l
    }
}
/// With the service all of them go.
pub fn over() {
    for l in ALL.lock().unwrap().values().filter_map(|p| p.now()) {
        mux::end(&l.control);
    }
}

/// The entry of our config for that one: where its socket is.
fn control(config: &str, label: &str) -> Option<PathBuf> {
    let its = config.split("\nHost ").find(|e| e.lines().next() == Some(label))?;
    // No word for ssh itself: one started for a machine on the way would try to use it, and cannot.
    let l = its.lines().find_map(|l| l.trim().strip_prefix("# ControlPath "))?;
    Some(l.trim_matches('"').into())
}

/// What ssh's config says of the sessions of a machine: the ssh of the connection has none, so it
/// is for us to do.
#[derive(Default, PartialEq, Debug)]
struct Wishes {
    env: Vec<(String, String)>,
    command: Option<String>,
    agent: bool,
}
fn wishes(machine: &str, mut has: BTreeMap<String, String>) -> Option<Wishes> {
    let config = own::ssh_folder(&own::load()).ok()?.join("config");
    let m = own::one(machine).unwrap_or(own::Machine::named(machine));
    has.extend(m.lang.iter().map(|l| ("LANG".into(), l.clone())));
    let mut c = command("ssh", &["-F", &slashed(&config), "-G", "--", &m.label()]);
    let out = crate::procs::output(c.stdin(Stdio::null()).stderr(Stdio::null()), Duration::from_secs(5))?;
    Some(wished(&String::from_utf8_lossy(&out), &has))
}
/// `said`: by `ssh -G`. `has`: the environment of the tab.
fn wished(said: &str, has: &BTreeMap<String, String>) -> Wishes {
    let all = |k: &'static str| said.lines().filter_map(move |l| l.trim_end().split_once(' ').filter(|l| l.0 == k).map(|l| l.1));
    let sent = has.iter().filter(|(k, _)| all("sendenv").any(|p| fits(p.as_bytes(), k.as_bytes()))).map(|(k, v)| (k.clone(), v.clone()));
    Wishes {
        // The later one holds.
        env: sent.chain(all("setenv").filter_map(|l| l.split_once('=')).map(|(k, v)| (k.into(), v.into()))).collect(),
        command: all("remotecommand").next().filter(|c| *c != "none").map(String::from),
        agent: all("forwardagent").next().is_some_and(|w| w != "no"),
    }
}
/// `*` and `?` in the pattern.
fn fits(p: &[u8], s: &[u8]) -> bool {
    match (p, s) {
        ([b'*', rest @ ..], _) => fits(rest, s) || !s.is_empty() && fits(p, &s[1..]),
        ([a, p @ ..], [b, s @ ..]) => (a == b || *a == b'?') && fits(p, s),
        _ => p.is_empty() && s.is_empty(),
    }
}

/// The connection to a machine, which there is from now on; whether it is a new one. `login`: who
/// answers what it asks; nobody: only a key opens it.
pub fn lead(machine: &str, n: usize, login: Option<&Arc<Login>>) -> io::Result<(Arc<Lead>, bool)> {
    let dir = own::ssh_folder(&own::load())?;
    let m = own::one(machine).unwrap_or(own::Machine::named(machine));
    let (config, label) = (dir.join("config"), m.label());
    let to = control(&std::fs::read_to_string(&config)?, &label).ok_or_else(|| io::Error::other(format!("no machine {machine}")))?;
    let place = place(machine, n);
    let _one = match login {
        Some(_) => place.one.lock().unwrap(),
        // Not for as long as somebody takes to type a password.
        None => (0..4000).find_map(|_| place.one.try_lock().ok().map(Some).or_else(|| if is_asked(machine) { Some(None) } else { thread::sleep(Duration::from_millis(5)); None })).flatten()
            .ok_or_else(|| io::Error::other("it is being logged in to"))?,
    };
    let at: Vec<String> = m.at(&dir).unwrap_or_default();
    let mut to = at.iter().find_map(|o| o.strip_prefix("ControlPath=")).map_or(to, PathBuf::from);
    if n > 0 {
        to.as_mut_os_string().push(format!("-{n}"));
    }
    let now = place.now().filter(|l| l.control == to);
    if mux::is_there(&to) {
        return Ok((now.unwrap_or_else(|| place.keep(machine, n, to)), false));
    }
    *place.now.lock().unwrap() = None;
    let _ = std::fs::remove_file(&to);
    // The first word for each holds.
    let (config, own_to) = (slashed(&config), format!("ControlPath=\"{}\"", slashed(&to)));
    let mut options = vec!["ControlPersist=no", "RemoteCommand=none", &own_to];
    options.extend(if login.is_some() { &["ConnectTimeout=15"][..] } else { &["ConnectTimeout=8", "BatchMode=yes"] });
    options.extend(at.iter().map(String::as_str));
    let mut words = vec!["-F", &config, "-M", "-N"];
    words.extend(options.into_iter().flat_map(|o| ["-o", o]).chain(["--", &label]));
    let mut c = command("ssh", &words);
    if let Some(l) = login {
        c.env(ASKS, &l.token).env("SSH_ASKPASS", slashed(&std::env::current_exe()?)).env("SSH_ASKPASS_REQUIRE", "force");
    }
    c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::piped());
    let mut child = crate::pty::alone(|| c.spawn())?;
    let mut from = child.stderr.take().ok_or(io::ErrorKind::BrokenPipe)?;
    let (says, who) = (Arc::new(Mutex::new(String::new())), login.cloned());
    let heard = says.clone();
    // For as long as it runs: whoever it is for sees what it says.
    let hears = thread::spawn(move || {
        let mut b = [0; 4096];
        while let Ok(n) = from.read(&mut b) {
            if n == 0 {
                break;
            }
            let s = String::from_utf8_lossy(&b[..n]).replace("\r\n", "\n").replace('\n', "\r\n");
            heard.lock().unwrap().push_str(&s);
            if let Some(w) = &who {
                w.show(s.as_bytes());
            }
        }
    });
    loop {
        // The file has another name first.
        if to.exists() && mux::is_there(&to) {
            return Ok((place.keep(machine, n, to), true));
        }
        if login.is_some_and(|l| l.is_closed()) {
            let _ = child.kill();
        }
        if child.try_wait()?.is_some() {
            let _ = hears.join();
            let s = says.lock().unwrap().trim().to_string();
            return Err(io::Error::other(s));
        }
        thread::sleep(Duration::from_millis(15));
    }
}

/// Over the first of its connections that takes it. One that was made for this and refuses it
/// is not full: that server does not want it.
pub fn over_one<T>(mut lead: impl FnMut(usize) -> io::Result<(PathBuf, T, bool)>, mut open: impl FnMut(&Path) -> io::Result<Session>) -> io::Result<(T, Session)> {
    let mut n = 0;
    loop {
        let (control, its, is_new) = lead(n)?;
        match open(&control) {
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused && !is_new => n += 1,
            s => return Ok((its, s?)),
        }
    }
}

// The login of a tab.

/// Who a tab is for: until its session is there it shows what ssh says and asks.
pub struct Login {
    machine: String,
    token: String,
    now: Mutex<State>,
    more: Condvar,
}
#[derive(Default)]
struct State {
    text: Vec<u8>,
    shown: bool,
    size: Size,
    question: Option<Question>,
    session: Option<Arc<Session>>,
    lead: Option<Arc<Lead>>,
    status: Option<i32>,
    closed: bool,
}
struct Question {
    typed: String,
    is_secret: bool,
    to: mpsc::Sender<Option<String>>,
}
fn logins() -> &'static Mutex<BTreeMap<String, Arc<Login>>> {
    static ALL: OnceLock<Mutex<BTreeMap<String, Arc<Login>>>> = OnceLock::new();
    ALL.get_or_init(Default::default)
}

impl Login {
    fn show(&self, b: &[u8]) {
        let mut n = self.now.lock().unwrap();
        n.text.extend(b);
        n.shown = true;
        drop(n);
        self.more.notify_all();
    }
    fn is_closed(&self) -> bool {
        self.now.lock().unwrap().closed
    }
    fn over(&self, status: i32) {
        self.now.lock().unwrap().status.get_or_insert(status);
        self.more.notify_all();
    }
    /// Until somebody has typed it. None: they do not want to go on.
    fn asked(&self, text: &str) -> Option<String> {
        let (to, from) = mpsc::channel();
        {
            let mut n = self.now.lock().unwrap();
            if n.closed {
                return None;
            }
            n.text.extend(text.replace("\r\n", "\n").replace('\n', "\r\n").bytes());
            // It does not say which; what is asked so is no secret.
            n.question = Some(Question { typed: String::new(), is_secret: !text.contains("(yes/no"), to });
        }
        self.more.notify_all();
        from.recv().ok().flatten()
    }
    fn typed(&self, b: &[u8]) {
        let mut n = self.now.lock().unwrap();
        let Some(mut q) = n.question.take() else { return };
        // A key that is no letter.
        if b.first() == Some(&0x1b) && b.len() > 1 {
            n.question = Some(q);
            return;
        }
        let mut echo = String::new();
        for c in String::from_utf8_lossy(b).chars() {
            match c {
                '\r' | '\n' => {
                    n.text.extend((echo + "\r\n").bytes());
                    let _ = q.to.send(Some(q.typed));
                    drop(n);
                    return self.more.notify_all();
                }
                '\u{3}' | '\u{4}' => {
                    n.text.extend(b"^C\r\n");
                    n.closed = true;
                    let _ = q.to.send(None);
                    drop(n);
                    return self.more.notify_all();
                }
                '\u{7f}' | '\u{8}' => {
                    if q.typed.pop().is_some() {
                        echo += "\u{8} \u{8}";
                    }
                }
                '\u{15}' => echo.extend(std::iter::repeat_n("\u{8} \u{8}", std::mem::take(&mut q.typed).chars().count())),
                c if c >= ' ' => {
                    q.typed.push(c);
                    echo.push(c);
                }
                _ => {}
            }
        }
        if !q.is_secret {
            n.text.extend(echo.bytes());
        }
        n.question = Some(q);
        drop(n);
        self.more.notify_all();
    }
}
/// Somebody is to type something for it just now.
fn is_asked(machine: &str) -> bool {
    logins().lock().unwrap().values().any(|l| l.machine == machine && l.now.lock().unwrap().question.is_some())
}
/// ssh's question, for the login that it is of.
pub fn asked(token: &str, text: &str) -> Option<String> {
    let l = logins().lock().unwrap().get(token).cloned()?;
    l.asked(text)
}

/// For another version of us.
#[derive(Serialize, Deserialize)]
pub struct Saved {
    machine: String,
    n: usize,
    control: PathBuf,
    text: String,
    session: mux::Saved,
}
/// A terminal on another machine.
pub struct Far(Arc<Login>);
impl Far {
    /// None: it is some other program. `argv`: ours with `to <machine> [run <command>]`, as
    /// `own.rs` has it for every system.
    pub fn start(argv: &[String], env: &BTreeMap<String, String>, size: Size) -> Option<Far> {
        let [me, to, machine, rest @ ..] = argv else { return None };
        if to != "to" || *me != own::program() {
            return None;
        }
        let run = match rest { [r, c] if r == "run" => Some(c.clone()), _ => None };
        let l = Arc::new(Login { machine: machine.clone(), token: sys::hex(&sys::random::<16>()), now: Mutex::new(State { size, ..State::default() }), more: Condvar::new() });
        logins().lock().unwrap().insert(l.token.clone(), l.clone());
        let kind = env.get("TERM").cloned().unwrap_or("xterm-256color".into());
        let (me, machine, env) = (l.clone(), machine.clone(), env.clone());
        thread::spawn(move || {
            // While it is logged in to.
            let m = machine.clone();
            let mut wishes = Some(thread::spawn(move || wishes(&m, env)));
            let mut its = Wishes::default();
            let mut size = me.now.lock().unwrap().size;
            let session = over_one(|n| lead(&machine, n, Some(&me)).map(|(l, new)| (l.control.clone(), l, new)), |control| {
                if let Some(w) = wishes.take() {
                    its = w.join().ok().flatten().unwrap_or_default();
                }
                size = me.now.lock().unwrap().size;
                let what = run.as_ref().or(its.command.as_ref()).map_or(What::Shell, |c| What::Exec(c));
                Session::open(control, what, Some((size, &kind)), &its.env, its.agent)
            });
            logins().lock().unwrap().remove(&me.token);
            match session {
                Ok((l, s)) => {
                    let s = Arc::new(s);
                    let mut n = me.now.lock().unwrap();
                    n.lead = Some(l);
                    if n.size != size {
                        s.resize(n.size);
                    }
                    if n.closed {
                        s.close();
                    }
                    n.session = Some(s);
                    drop(n);
                    me.more.notify_all();
                }
                Err(e) => {
                    let why = e.to_string();
                    log(&format!("ssh {machine}: {}", why.lines().last().unwrap_or("")), true);
                    // What ssh itself has said is there already.
                    if !me.now.lock().unwrap().shown {
                        me.show(why.as_bytes());
                    }
                    me.over(255);
                }
            }
        });
        Some(Far(l))
    }
    fn session(&self) -> Option<Arc<Session>> {
        self.0.now.lock().unwrap().session.clone()
    }
    pub fn stops(&self) {
        if let Some(s) = self.session() {
            s.stops();
        }
    }
    /// For another version of us, that process. None: it was not logged in yet, or is over.
    pub fn given(&self, to: u32) -> io::Result<Option<Saved>> {
        let n = self.0.now.lock().unwrap();
        let (Some(s), Some(l)) = (&n.session, &n.lead) else { return Ok(None) };
        Ok(Some(Saved { machine: l.machine.clone(), n: l.n, control: l.control.clone(), text: String::from_utf8_lossy(&n.text).into_owned(), session: s.given(to)? }))
    }
    pub fn taken(s: Option<Saved>) -> Far {
        let mut n = State { status: Some(255), ..State::default() };
        if let Some(s) = s && let Ok(session) = Session::taken(s.session) {
            let place = place(&s.machine, s.n);
            let l = place.now().filter(|l| l.control == s.control).unwrap_or_else(|| place.keep(&s.machine, s.n, s.control));
            n = State { text: s.text.into_bytes(), session: Some(session.into()), lead: Some(l), ..State::default() };
        }
        Far(Arc::new(Login { machine: String::new(), token: String::new(), now: n.into(), more: Condvar::new() }))
    }
    pub fn prints(&self, ms: i32) -> bool {
        let n = self.0.now.lock().unwrap();
        let waits = |n: &mut State| n.text.is_empty() && n.session.is_none() && n.status.is_none();
        let n = if ms < 0 { self.0.more.wait_while(n, waits).unwrap() } else { self.0.more.wait_timeout_while(n, Duration::from_millis(ms as u64), waits).unwrap().0 };
        match &n.session {
            Some(s) if n.text.is_empty() => {
                let s = s.clone();
                drop(n);
                s.prints(ms)
            }
            _ => !n.text.is_empty() || n.status.is_some(),
        }
    }
    pub fn read(&self, b: &mut [u8]) -> usize {
        self.prints(-1);
        let mut n = self.0.now.lock().unwrap();
        if !n.text.is_empty() {
            let m = b.len().min(n.text.len());
            b[..m].copy_from_slice(&n.text[..m]);
            n.text.drain(..m);
            return m;
        }
        let s = n.session.clone();
        drop(n);
        s.map_or(0, |s| s.read(b))
    }
    pub fn answer(&self, b: &[u8]) {
        if let Some(s) = self.session() {
            s.write(b, 0);
        }
    }
    pub fn typed(&self, b: &[u8]) -> bool {
        match self.session() {
            Some(s) => s.write(b, 2000),
            None => {
                self.0.typed(b);
                true
            }
        }
    }
    pub fn resize(&self, size: Size) {
        let mut n = self.0.now.lock().unwrap();
        n.size = size;
        if let Some(s) = &n.session {
            s.resize(size);
        }
    }
    pub fn line(&self) -> Mode {
        let n = self.0.now.lock().unwrap();
        match &n.question {
            Some(q) if q.is_secret => Mode::Hidden,
            None if n.session.is_some() => Mode::Raw,
            _ => Mode::Shown,
        }
    }
    pub fn close(&self) {
        let mut n = self.0.now.lock().unwrap();
        n.closed = true;
        if let Some(q) = n.question.take() {
            let _ = q.to.send(None);
        }
        match n.session.clone() {
            Some(s) => {
                drop(n);
                s.close();
            }
            None => {
                drop(n);
                self.0.over(255);
            }
        }
    }
    /// 255: the connection was lost, as ssh has it.
    pub fn status(&self) -> i32 {
        let n = self.0.now.lock().unwrap();
        n.session.as_ref().map_or(n.status, |s| s.status()).unwrap_or(255)
    }
}

/// To a program that listens on another machine, over the connection that there is now.
/// `ConnectionRefused`: nobody listens there.
pub fn way(machine: &str, host: &str, port: u16) -> io::Result<TcpStream> {
    let lead = place(machine, 0).now().ok_or(io::ErrorKind::NotConnected)?;
    let s = Arc::new(Session::open(&lead.control, What::To(host, port), None, &[], false)?);
    // Two ends of a line in this computer: whoever asks gets one like any other.
    let at = TcpListener::bind(("127.0.0.1", 0))?;
    let ours = TcpStream::connect(at.local_addr()?)?;
    let its = loop {
        let (s, a) = at.accept()?;
        if a == ours.local_addr()? {
            break s;
        }
    };
    let _ = (ours.set_nodelay(true), its.set_nodelay(true));
    let (up, mut from) = (s.clone(), ours.try_clone()?);
    thread::spawn(move || {
        let (mut b, mut hears) = (vec![0; 32 << 10], true);
        // To the end: what it says has to arrive, also when it does not want to hear all of this.
        while let Ok(n) = from.read(&mut b) && n > 0 {
            hears = hears && up.write(&b[..n], -1);
        }
        up.said();
    });
    thread::spawn(move || {
        loop {
            match s.next() {
                Piece::Out(b) if (&ours).write_all(&b).is_err() => break,
                Piece::Last => _ = ours.shutdown(Shutdown::Write),
                Piece::Over => break,
                _ => {}
            }
        }
        let _ = ours.shutdown(Shutdown::Write);
        s.close();
        drop(lead);
    });
    Ok(its)
}

/// `carterm-service to <machine> …` as a program of its own. `lead`: the service sees to it.
pub fn run(lead: impl FnMut(usize) -> io::Result<(PathBuf, (), bool)>, rest: &[&str]) -> io::Result<i32> {
    let what = match rest {
        ["exec", c] => What::Exec(c),
        ["files"] => What::Subsystem("sftp"),
        ["files", "direct"] => What::Exec(&own::built().sftp),
        _ => return Err(io::Error::other("unknown words")),
    };
    let s = Arc::new(over_one(lead, |control| Session::open(control, what, None, &[], false))?.1);
    let up = s.clone();
    thread::spawn(move || {
        let (mut from, mut b) = (io::stdin().lock(), vec![0; 32 << 10]);
        while let Ok(n) = from.read(&mut b) {
            if n == 0 || !up.write(&b[..n], -1) {
                break;
            }
        }
        up.said();
    });
    loop {
        match s.next() {
            Piece::Out(b) => {
                let mut o = io::stdout().lock();
                if o.write_all(&b).and_then(|()| o.flush()).is_err() {
                    s.close();
                    return Ok(255);
                }
            }
            Piece::Error(b) => _ = io::stderr().write_all(&b),
            Piece::Last => {}
            Piece::Over => return Ok(s.status().unwrap_or(255)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_the_config_wants_of_a_session() {
        let has = [("LC_ALL", "C"), ("COLORTERM", "truecolor"), ("LCX", "1"), ("PATH", "x")].map(|(k, v)| (k.to_string(), v.to_string())).into();
        let w = wished("host a\nforwardagent yes\r\nremotecommand tmux new -A -s main\nsendenv LC_*\nsendenv COLORTER?\nsetenv LANG=zh_CN.UTF-8\nsetenv A=b=c d\n", &has);
        let env = [("COLORTERM", "truecolor"), ("LC_ALL", "C"), ("LANG", "zh_CN.UTF-8"), ("A", "b=c d")].map(|(k, v)| (k.to_string(), v.to_string())).into();
        assert_eq!(w, Wishes { env, command: Some("tmux new -A -s main".into()), agent: true });
        assert_eq!(wished("forwardagent no\nremotecommand none\n", &has), Wishes::default());
    }
    #[test]
    fn where_its_socket_is() {
        let c = "# Written by carTerm\n\nHost a\n  HostName x\n  # ControlPath \"C:/Users/a b/ssh/m-1\"\n  IdentitiesOnly yes\n\nHost ab\n  # ControlPath \"C:/m-2\"\n\nHost *\n  ServerAliveInterval 15\n";
        assert_eq!([control(c, "a"), control(c, "ab"), control(c, "b"), control(c, "*")], [Some("C:/Users/a b/ssh/m-1".into()), Some("C:/m-2".into()), None, None]);
    }
}
