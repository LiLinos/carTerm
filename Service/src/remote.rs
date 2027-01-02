//! Work on a machine for a program (technical-design.md §14, §24.2): commands, jobs that outlive
//! the connection, files. It is done by the process that wants it, over the connection that the
//! service tells of (`api::way`): what comes back is as it is, and when the process goes, so does
//! the command.
use crate::api::{Machine, No, no, quoted};
use crate::away::COMMAND;
use crate::client::Client;
use crate::files::Disk;
use crate::git::quoted as portable;
use crate::own::program;
use crate::sftp::Sftp;
use crate::tailscale::home;
use crate::term::Line;
use crate::{client, os, procs};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::io::{self, ErrorKind, Read, Write};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// A machine, and how this process gets there.
#[derive(Clone, Debug, Default)]
pub struct There {
    pub name: String,
    pub is_here: bool,
    /// The service that has it, if it is another one than this machine's; empty `reach`: it is the
    /// machine of that service itself.
    via: Option<String>,
    reach: Vec<String>,
    sftp: Vec<String>,
}

fn words(l: &[&str]) -> Vec<String> {
    l.iter().map(|s| s.to_string()).collect()
}

impl There {
    pub fn here() -> There {
        There { is_here: true, ..There::default() }
    }
    /// Found, and connected. On a Mac carTerm sees to that; elsewhere it is tried here, and where
    /// this machine cannot log in there, another service of the network may (§24.4).
    pub fn find(c: &mut Client, name: &str) -> Result<There, No> {
        There::find_for(c, name, false)
    }
    /// `files`: its files are wanted, and there has to be something that gives them.
    pub fn find_for(c: &mut Client, name: &str, files: bool) -> Result<There, No> {
        let w = c.ask("way", json!({ "host": name, "files": files }))?;
        let named = |t: There| There { name: w["name"].as_str().unwrap_or(name).into(), ..t };
        if w["here"] == true {
            return Ok(named(There { is_here: true, ..There::default() }));
        }
        if let Some(id) = w["through"].as_str() {
            return Ok(named(There { via: Some(id.into()), ..There::default() }));
        }
        let m: Machine = serde_json::from_value(w.clone()).unwrap_or_default();
        let t = named(There { reach: m.reach, sftp: m.sftp, ..There::default() });
        if m.connected == Some(true) {
            return Ok(t);
        }
        let why = match t.try_it() {
            Ok(()) => return Ok(t),
            Err(e) => e,
        };
        let s = c.ask("state", Value::Null)?;
        let others: Vec<(String, String)> = s["services"].as_array().into_iter().flatten().filter(|o| o["here"] == true).filter_map(|o| Some((o["id"].as_str()?.to_string(), o["name"].as_str()?.to_string()))).collect();
        if let Some((id, _)) = others.iter().find(|(id, n)| m.service.as_ref() == Some(id) || *n == m.name) {
            return Ok(There { name: t.name, via: Some(id.clone()), ..There::default() });
        }
        for (id, _) in others {
            let Ok(w) = Client::here(&c.by).and_then(|c| c.through(&id)).and_then(|mut c| c.ask("way", json!({ "host": m.name }))) else { continue };
            let its: Machine = serde_json::from_value(w).unwrap_or_default();
            let other = There { name: t.name.clone(), via: Some(id), reach: its.reach, sftp: its.sftp, is_here: false };
            if !other.reach.is_empty() && other.try_it().is_ok() {
                return Ok(other);
            }
        }
        Err(No("connect", format!("{}\n{why}", m.name)))
    }
    fn try_it(&self) -> Result<(), String> {
        let a = self.argv("true");
        let o = os::quietly(Command::new(&a[0]).args(&a[1..])).stdin(Stdio::null()).output().map_err(|e| e.to_string())?;
        if o.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&o.stderr).trim().to_string()) }
    }

    /// What runs that line there, for the shell of whoever logs in.
    pub fn argv(&self, line: &str) -> Vec<String> {
        let to: Vec<String> = self.reach.iter().map(|w| w.replace(COMMAND, line)).collect();
        match &self.via {
            Some(id) if to.is_empty() => words(&[&program(), "via", id, "exec", line]),
            Some(id) => words(&[&program(), "via", id, "exec", &format!("exec {}", to.iter().map(|w| portable(w)).collect::<Vec<_>>().join(" "))]),
            None => to,
        }
    }
    fn command(&self, line: &str) -> Command {
        let (argv, more) = if self.is_here { os::line(line, None) } else { (self.argv(line), None) };
        let mut c = Command::new(&argv[0]);
        c.args(&argv[1..]).envs(more);
        if self.is_here && let Some(d) = std::env::current_dir().ok().filter(|_| cfg!(windows)) {
            c.current_dir(d);
        }
        c
    }
    /// Its files, and the user's folder there.
    pub fn disk(&self) -> Result<(Disk, String), No> {
        if self.is_here {
            return Ok((Disk::Here, home()));
        }
        let by = |argv: &[String]| Sftp::start(argv).and_then(|mut s| Ok((s.real(".")?, s)));
        let to = match &self.via {
            Some(id) if self.reach.is_empty() => words(&[&program(), "via", id, "files"]),
            Some(id) => words(&[&program(), "via", id, "exec", &format!("exec {}", self.sftp.iter().map(|w| portable(w)).collect::<Vec<_>>().join(" "))]),
            None => self.sftp.clone(),
        };
        // Some logins get no files; over the connection that there is, what gives them is run.
        let s = by(&to).or_else(|e| if to.last().is_some_and(|l| l == "files") && self.via.is_none() { by(&[&to[..], &["direct".to_string()]].concat()) } else { Err(e) });
        s.map(|(home, s)| (Disk::There(s.into()), home)).map_err(|e| No("files", format!("{}: {e}", self.name)))
    }
}

// Commands (§14.5a).

/// Runs `$1` in a login bash (or sh), in a process group of its own, its input /dev/null; meanwhile reads this script's own input, the pipe that we hold, and stops the group
/// when that ends: closing it is how a command that was called off is stopped there. Killing the
/// local ssh does not do that: with a ControlMaster the master holds the session's descriptors, and
/// the command runs on. Without setsid (macOS, Git's bash on Windows) it is job control that makes
/// the group; where sh has none either, the shell is stopped, then the children it had (stopping
/// them first would let it run its next command). `wait` is quiet, or sh tells of the
/// stopped command with a line of this script in it. fd 3 because a background list's input is
/// /dev/null in a non-interactive shell.
const LOGIN: &str = r#"exec 3<&0; if command -v bash >/dev/null 2>&1; then b=bash; else b=sh; fi; if command -v setsid >/dev/null 2>&1; then setsid "$b" -l -c "$1" </dev/null 3<&- & else set -m 2>/dev/null; "$b" -l -c "$1" </dev/null 3<&- & set +m 2>/dev/null; fi; p=$!; { cat <&3 >/dev/null 2>&1; kill -TERM -"$p" 2>/dev/null || { c=$(pgrep -P "$p" 2>/dev/null); kill -TERM "$p" 2>/dev/null; [ -n "$c" ] && kill -TERM $c 2>/dev/null; }; } & w=$!; exec 3<&-; wait "$p" 2>/dev/null; s=$?; kill "$w" 2>/dev/null; exit $s"#;

/// `command` in `cwd`, and not at all where that cannot be entered. Not `cd … && command`: then only
/// its first part depends on the cd, and with `&` at the end of its first line the cd itself goes to
/// the background and the rest runs in the user's folder (§14.9).
fn in_folder(command: &str, cwd: Option<&str>) -> String {
    let Some(d) = cwd.filter(|d| !d.is_empty()) else { return command.into() };
    let d = match d.strip_prefix("~/") { Some(r) => format!("~/{}", quoted(r)), None if d == "~" => "~".into(), None => quoted(d) };
    format!("cd -- {d} || exit; {command}")
}
/// Through a login bash, so ~/.profile and /etc/profile set PATH as in the user's terminal; the outer
/// `/bin/sh -c` makes any login shell (fish, csh) run it with sh's syntax. `fed`: it gets what comes
/// in, and stops by itself when that ends.
pub fn line(command: &str, cwd: Option<&str>, fed: bool) -> String {
    let c = in_folder(command, cwd);
    if fed {
        let login = r#"if command -v bash >/dev/null 2>&1; then exec bash -l -c "$1"; else exec sh -l -c "$1"; fi"#;
        return format!("exec /bin/sh -c {} sh {}", portable(login), portable(&c));
    }
    format!("exec /bin/sh -c {} sh {}", portable(LOGIN), portable(&c))
}

#[derive(Clone, Copy, PartialEq)]
pub enum From {
    Out,
    Err,
}
/// Set from outside, to stop it.
#[derive(Clone, Default)]
pub struct Stop(Arc<AtomicBool>, Arc<AtomicBool>);
impl Stop {
    pub fn now(&self) {
        self.0.store(true, SeqCst);
    }
    /// The user does not want it, by their word in carTerm.
    pub fn by_user(&self) {
        self.1.store(true, SeqCst);
        self.now();
    }
    pub fn is(&self) -> bool {
        self.0.load(SeqCst)
    }
    pub fn was_user(&self) -> bool {
        self.1.load(SeqCst)
    }
}
#[derive(Debug, PartialEq)]
pub struct Ended {
    pub status: i32,
    pub timed_out: bool,
}

/// `fed`: with our own input. What it prints goes to `says` as it comes, from two threads.
pub fn run(t: &There, line: &str, fed: bool, within: Option<Duration>, stop: &Stop, says: Arc<dyn Fn(From, &[u8]) + Send + Sync>) -> io::Result<Ended> {
    let mut c = t.command(line);
    os::quietly(&mut c);
    // ⌃C is for us: closing its input is what stops it.
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(&mut c, 0);
    let mut child = c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
    let mut input = child.stdin.take();
    if fed {
        let mut to = input.take().expect("piped");
        thread::spawn(move || {
            let mut b = vec![0; 64 << 10];
            let mut from = io::stdin().lock();
            while let Ok(n) = from.read(&mut b) {
                if n == 0 || to.write_all(&b[..n]).is_err() {
                    break;
                }
            }
        });
    }
    let read = |mut from: Box<dyn Read + Send>, which: From| {
        let says = says.clone();
        thread::spawn(move || {
            let mut b = vec![0; 64 << 10];
            loop {
                match from.read(&mut b) {
                    Ok(0) => break,
                    Ok(n) => says(which, &b[..n]),
                    Err(e) if e.kind() == ErrorKind::Interrupted => {}
                    Err(_) => break,
                }
            }
        })
    };
    let readers = [read(Box::new(child.stdout.take().expect("piped")), From::Out), read(Box::new(child.stderr.take().expect("piped")), From::Err)];
    let (since, mut ends, mut timed_out) = (Instant::now(), None::<Instant>, false);
    let status = loop {
        if let Some(s) = child.try_wait()? {
            break s.code().unwrap_or(-1);
        }
        let over = within.is_some_and(|w| since.elapsed() >= w);
        if ends.is_none() && (stop.is() || over) {
            (timed_out, ends) = (!stop.is(), Some(Instant::now()));
            input = None;
        }
        if ends.is_some_and(|e| e.elapsed() > Duration::from_secs(if fed { 0 } else { 5 })) {
            let _ = child.kill();
        }
        thread::sleep(Duration::from_millis(match since.elapsed().as_millis() { 0..100 => 2, 100..2000 => 10, _ => 40 }));
    };
    drop(input);
    // Something that it has left behind may hold them open.
    let until = Instant::now() + Duration::from_secs(2);
    while readers.iter().any(|r| !r.is_finished()) && Instant::now() < until {
        thread::sleep(Duration::from_millis(5));
    }
    Ok(Ended { status, timed_out })
}

/// What it has printed, at most so much of it, and the last of it for whoever looks on.
#[derive(Default)]
pub struct Kept {
    pub out: Vec<u8>,
    pub err: Vec<u8>,
    tail: Vec<u8>,
}
impl Kept {
    const MOST: usize = 64 << 20;
    pub fn take(&mut self, which: From, b: &[u8]) {
        let to = if which == From::Out { &mut self.out } else { &mut self.err };
        if to.len() < Self::MOST {
            to.extend(b);
        }
        self.tail(b);
    }
    pub fn tail(&mut self, b: &[u8]) {
        self.tail.extend(b);
        if self.tail.len() > 64 << 10 {
            let n = self.tail.len() - (16 << 10);
            self.tail.drain(..n);
        }
    }
    pub fn last(&self) -> String {
        let t = &self.tail[self.tail.len().saturating_sub(16 << 10)..];
        String::from_utf8_lossy(t).into_owned()
    }
}

/// Runs it with the service told of it: the user sees it in carTerm and may stop it there.
pub struct Told {
    line: Option<Arc<Line>>,
    id: String,
}
impl Told {
    /// `work`: as `works::Work`. Nobody else's: a person looks at what they run themselves.
    pub fn begins(c: Option<Client>, work: Value, stop: &Stop) -> Told {
        let Some(mut c) = c.filter(|c| c.by.who != "person") else { return Told { line: None, id: String::new() } };
        let id = c.ask("work", json!({ "work": work })).ok().and_then(|v| v["id"].as_str().map(String::from)).unwrap_or_default();
        let stop = stop.clone();
        let line = client::listen(c, move |v| if v["t"] == "stop" { stop.by_user() });
        Told { line: Some(line), id }
    }
    fn says(&self, mut v: Value) {
        if let Some(l) = &self.line {
            (v["t"], v["verb"], v["n"], v["id"]) = ("api".into(), "worked".into(), 0.into(), self.id.clone().into());
            l.json(&v);
        }
    }
    /// What it prints, now and then.
    pub fn shows(&self, kept: &Arc<Mutex<Kept>>, over: &Stop) {
        if self.line.is_none() {
            return;
        }
        let (kept, over, me) = (kept.clone(), over.clone(), Told { line: self.line.clone(), id: self.id.clone() });
        thread::spawn(move || {
            let mut had = String::new();
            while !over.is() {
                thread::sleep(Duration::from_secs(1));
                let now = kept.lock().unwrap().last();
                if now != had && !over.is() {
                    me.says(json!({ "output": now }));
                    had = now;
                }
            }
        });
    }
    pub fn ends(self, status: i32, output: &str) {
        self.says(json!({ "status": status, "output": output }));
        self.goes();
    }
    /// A job goes on without anybody waiting.
    pub fn leaves(self, output: &str) {
        self.says(json!({ "left": true, "output": output }));
        self.goes();
    }
    /// How a job stands that was asked for then.
    pub fn stands(self, r: &Report, asked: Instant) {
        let n = match &r.state {
            State::Running => return self.leaves(&r.output),
            State::Other(_) | State::None => None,
            State::Ended(n) => Some(*n),
            State::Stopped => Some(143),
            State::Gone => Some(-1),
        };
        // Nothing was started, or it had ended before: that is no work of this call's.
        let none = n.is_none() || !r.new && asked.elapsed() < Duration::from_millis(1500);
        self.says(json!({ "drop": none, "status": n, "output": r.output }));
        self.goes();
    }
    fn goes(self) {
        if let Some(l) = self.line {
            // What was said goes first.
            let _ = l.socket.shutdown(std::net::Shutdown::Write);
        }
    }
}

// Jobs (§14.9): commands that outlive the connection. The same script starts one, waits for it and
// takes its result; a job of a name is never started twice, so sending the same again is always
// safe.

const FOLDER: &str = "carterm/jobs";

pub fn is_job(s: &str) -> bool {
    !s.is_empty() && s.len() <= 64 && !s.starts_with(['.', '-']) && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}
/// `b`: where the jobs are, `j`: this one; `alive`: whether its process is there (and is still the one
/// it was: numbers are used again after a restart).
fn head(name: &str) -> String {
    format!(r#"b=${{XDG_CACHE_HOME:-$HOME/.cache}}/{FOLDER}; j=$b/{name}; alive() {{ p=$(cat "$j/pid" 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && {{ [ ! -r "/proc/$p/cmdline" ] || grep -qF {FOLDER}/{name} "/proc/$p/cmdline"; }}; }}; "#)
}
/// Starts the job when `command` is given and there is none of that name, waits up to `wait` seconds
/// for its end and reports (`Report`).
pub fn job(name: &str, command: Option<&str>, cwd: Option<&str>, wait: u64) -> String {
    let mut s = head(name);
    if let Some(c) = command {
        // The job's own shell: `$1` its folder, `$2` the command.
        let runner = r#"echo $$ > "$1/pid"; b=sh; command -v bash >/dev/null 2>&1 && b=bash; "$b" -l -c "$2" > "$1/log" 2>&1 < /dev/null; s=$?; echo "$s $(date +%s)" > "$1/status.new"; mv "$1/status.new" "$1/status""#;
        s += &format!("c={}; r={}; ", quoted(&in_folder(c.trim(), cwd)), quoted(runner));
        // Those that ended more than 30 days ago make room.
        s += r#"mkdir -p "$b" || exit; find "$b" -mindepth 2 -maxdepth 2 -name status -mtime +30 2>/dev/null | while read -r f; do rm -rf "${f%/status}"; done; "#;
        // Only one can make the folder: only one starts it. Not `mkdir -m`: with Git for Windows
        // that makes the folder and says that it failed.
        s += r#"new=0; if (umask 077; mkdir "$j") 2>/dev/null; then new=1; date +%s > "$j/started"; printf '%s\n' "$c" > "$j/command"; "#;
        // A session of its own, or (macOS) a process group and a parent that is gone: what stops the
        // wait does not reach it, and what stops the job reaches all of it. Not nohup: macOS's own
        // gives up in a session that came over ssh.
        s += r#"if command -v setsid >/dev/null 2>&1; then setsid sh -c "$r" sh "$j" "$c" </dev/null >/dev/null 2>&1 & else ( set -m; trap '' HUP; sh -c "$r" sh "$j" "$c" </dev/null >/dev/null 2>&1 & ); fi; "#;
        s += r#"elif [ ! -d "$j" ]; then echo "cannot create $j" >&2; exit 1; "#;
        // Another call may be making it this moment.
        s += r#"else [ -f "$j/command" ] || sleep 1; if [ "$(cat "$j/command" 2>/dev/null)" != "$c" ]; then echo "@carterm-job other"; cat "$j/started"; echo "$j"; head -c 600 "$j/command"; exit 0; fi; fi; "#;
    } else {
        s += r#"new=0; [ -d "$j" ] || { echo "@carterm-job none"; exit 0; }; "#;
    }
    // Gone only when it is so three times over: a job just started has no number yet.
    s + &format!("e=$(($(date +%s) + {wait})); d=0; k=0; ")
        + r#"while [ ! -f "$j/status" ]; do if alive; then d=0; else d=$((d + 1)); [ $d -ge 3 ] && break; fi; [ $d = 0 ] && [ "$(date +%s)" -ge $e ] && break; k=$((k + 1)); if [ $k -le 60 ]; then sleep 1; else sleep 5; fi; done; "#
        + r#"st=running; n=$(date +%s); if [ -f "$j/status" ]; then read -r st n < "$j/status"; elif [ $d -ge 3 ]; then st=gone; fi; [ -f "$j/stopped" ] && st="stopped"; "#
        + r#"z=$(wc -c < "$j/log" 2>/dev/null || echo 0); echo "@carterm-job $st $new $(cat "$j/pid" 2>/dev/null || echo 0) $((n - $(cat "$j/started"))) $((z))"; echo "$j"; "#
        + r#"if [ $((z)) -le 65536 ]; then cat "$j/log" 2>/dev/null; else head -c 49152 "$j/log"; printf '\n… [%s bytes omitted; all of it is in %s/log] …\n' $((z - 65536)) "$j"; tail -c 16384 "$j/log"; fi"#
}
/// Stops the job, with everything it started; what waits for it is told.
pub fn stop_job(name: &str) -> String {
    head(name) + r#"[ -d "$j" ] && [ ! -f "$j/status" ] && alive || exit 0; touch "$j/stopped"; kill -TERM -- "-$p"; "#
        // The whole group: the job's own shell may be gone before what it started.
        + r#"i=0; while kill -0 -- "-$p" 2>/dev/null && [ $i -lt 3 ]; do sleep 1; i=$((i + 1)); done; kill -KILL -- "-$p" 2>/dev/null; "#
        + r#"[ -f "$j/status" ] || echo "143 $(date +%s)" > "$j/status""#
}
/// Every job there: name, how it stands, when it began, its command.
pub fn jobs() -> String {
    format!(r#"b=${{XDG_CACHE_HOME:-$HOME/.cache}}/{FOLDER}; cd "$b" 2>/dev/null || exit 0; for n in *; do j=$b/$n; [ -f "$j/started" ] || continue; if [ -f "$j/stopped" ]; then s=stopped; elif [ -f "$j/status" ]; then read -r s e < "$j/status"; else p=$(cat "$j/pid" 2>/dev/null); if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then s=running; else s=gone; fi; fi; printf '%s\t%s\t%s\t%s\n' "$n" "$s" "$(cat "$j/started")" "$(head -n 1 "$j/command" | cut -c 1-200)"; done"#)
}

#[derive(Clone, Debug, PartialEq)]
pub enum State {
    Ended(i32),
    Running,
    Gone,
    Stopped,
    Other(String),
    None,
}
#[derive(Clone, Debug, PartialEq)]
pub struct Report {
    pub state: State,
    /// Started by this very call.
    pub new: bool,
    pub pid: i64,
    pub seconds: u64,
    pub folder: String,
    pub output: String,
}
/// What `job` printed; None: it did not get that far.
pub fn parse(out: &str, now: u64) -> Option<Report> {
    let none = |state| Report { state, new: false, pid: 0, seconds: 0, folder: String::new(), output: String::new() };
    // A login shell may greet first.
    let mut lines = out.split_once("@carterm-job ")?.1.splitn(3, '\n');
    let f: Vec<&str> = lines.next()?.split(' ').collect();
    match f[0] {
        "none" => Some(none(State::None)),
        "other" => {
            let began = lines.next()?.trim().parse::<u64>().ok();
            let (folder, command) = lines.next()?.split_once('\n').unwrap_or_default();
            Some(Report { seconds: began.map_or(0, |b| now.saturating_sub(b)), folder: folder.into(), ..none(State::Other(command.trim().into())) })
        }
        s if f.len() == 5 => {
            let state = match s { "running" => State::Running, "gone" => State::Gone, "stopped" => State::Stopped, n => State::Ended(n.parse().ok()?) };
            Some(Report { state, new: f[1] == "1", pid: f[2].parse().unwrap_or(0), seconds: f[3].parse().unwrap_or(0), folder: lines.next()?.into(), output: lines.next().unwrap_or("").into() })
        }
        _ => None,
    }
}
fn seconds() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

/// Seconds before each try to connect again.
const RETRIES: [u64; 5] = [5, 15, 60, 120, 300];

/// Who waits no longer leaves it running; the user's word stops it where it runs.
fn called_off(t: &There, name: &str, stop: &Stop) -> Result<Report, No> {
    if stop.was_user() && says(t, &stop_job(name), Duration::from_secs(30)).is_some_and(|r| r.0 == 0) && let Some(r) = says(t, &job(name, None, None, 0), Duration::from_secs(30)).and_then(|(_, o)| parse(&o, seconds())) {
        return Ok(r);
    }
    Err(no("cancelled"))
}
/// A job started or waited for, also when the connection goes meanwhile: the script that waits for it
/// starts it only when there is none of that name. Err: what ssh or the shell there says.
pub fn wait_for(c: &mut Client, t: &There, name: &str, command: Option<&str>, cwd: Option<&str>, within: Duration, stop: &Stop) -> Result<Report, No> {
    let end = Instant::now() + within;
    let (mut left, mut lost, mut there) = (RETRIES.to_vec(), false, t.clone());
    loop {
        let (began, wait) = (Instant::now(), end.saturating_duration_since(Instant::now()).as_secs_f64().round() as u64);
        let kept = Arc::new(Mutex::new(Kept::default()));
        let k = kept.clone();
        let r = run(&there, &line(&job(name, command, cwd, wait), None, false), false, Some(Duration::from_secs(wait + 60)), stop, Arc::new(move |w, b| k.lock().unwrap().take(w, b)));
        let r = r.map_err(|e| No("connect", format!("{}\n{e}", t.name)))?;
        let k = kept.lock().unwrap();
        let (out, err) = (String::from_utf8_lossy(&k.out).into_owned(), String::from_utf8_lossy(&k.err).into_owned());
        if let Some(mut r) = parse(&out, seconds()) {
            r.new |= lost && command.is_some();
            return Ok(r);
        }
        if stop.is() {
            return called_off(&there, name, stop);
        }
        if !r.timed_out && r.status != 255 {
            return Err(No("none", format!("{err}{out}")));
        }
        drop(k);
        // The connection went, the job did not: wait on over a new one.
        lost = true;
        if began.elapsed() > Duration::from_secs(60) {
            left = RETRIES.to_vec();
        }
        there = loop {
            if left.is_empty() {
                return Err(No("lost", t.name.clone()));
            }
            let until = Instant::now() + Duration::from_secs(left.remove(0));
            while Instant::now() < until {
                if stop.is() {
                    return called_off(&there, name, stop);
                }
                thread::sleep(Duration::from_millis(100));
            }
            let again = Client::here(&c.by).and_then(|mut n| { let t = There::find(&mut n, &t.name)?; *c = n; Ok(t) });
            if let Ok(t) = again {
                break t;
            }
        };
    }
}

// Files.

/// `C:\x` and `C:/x` of a Windows as all of ours has them: `/C:/x`.
pub fn of_drive(path: &str) -> Option<String> {
    matches!(path.as_bytes(), [d, b':', b'/' | b'\\', ..] if d.is_ascii_alphabetic()).then(|| format!("/{}", path.replace('\\', "/")))
}
/// Absolute and without links; one that is not there yet keeps its name in its folder.
pub fn whole(d: &Disk, path: &str, home: &str) -> Result<String, No> {
    let (is_here, is_windows) = (matches!(d, Disk::Here), cfg!(windows));
    let its = if is_here && !is_windows { None } else { of_drive(path).or((is_here && is_windows).then(|| path.replace('\\', "/"))) };
    let path = its.as_deref().unwrap_or(path);
    let p = match path.strip_prefix('~') {
        Some(r) if r.is_empty() || r.starts_with('/') => format!("{home}{r}"),
        _ if path.starts_with('/') || is_windows && path.get(1..2) == Some(":") => path.to_string(),
        // Here from where the program is; there from the user's folder.
        _ => match d {
            Disk::Here => os::said(&std::env::current_dir().unwrap_or_default().join(path)),
            Disk::There(_) => format!("{}/{path}", home.trim_end_matches('/')),
        },
    };
    if let Ok(r) = d.real(&p) && d.look(&r).is_ok() {
        return Ok(r);
    }
    let (folder, name) = p.trim_end_matches('/').rsplit_once('/').unwrap_or(("", &p));
    let folder = d.real(if folder.is_empty() { "/" } else { folder }).map_err(|_| No("folder", folder.into()))?;
    if d.look(&folder).is_err() {
        return Err(No("folder", folder));
    }
    Ok(format!("{}/{name}", folder.trim_end_matches('/')))
}
const MOST: u64 = 4 << 20;
/// A text file, as it is.
pub fn text(d: &Disk, path: &str) -> Result<String, No> {
    let l = d.look(path).map_err(|_| No("file", path.into()))?;
    if l.is_dir() {
        return Err(No("isfolder", path.into()));
    }
    if l.size > MOST {
        return Err(No("large", path.into()));
    }
    let b = d.read(path, 0, MOST as usize + 1).map_err(|e| No("none", format!("{path}: {e}")))?;
    if b.iter().take(8192).any(|b| *b == 0) {
        return Err(No("nottext", path.into()));
    }
    String::from_utf8(b).map_err(|_| No("nottext", path.into()))
}
/// The new text, and how many places are others.
pub fn edited(s: &str, old: &str, new: &str, all: bool) -> Result<(String, usize), String> {
    let n = if old.is_empty() { 0 } else { s.matches(old).count() };
    match n {
        _ if old.is_empty() => Err("the text to replace is empty".into()),
        _ if old == new => Err("the old and the new text are the same".into()),
        0 => Err("the text to replace was not found in the file (it must match exactly, including whitespace)".into()),
        n if n > 1 && !all => Err(format!("the text to replace occurs {n} times; give more of what is around it, or replace all")),
        n => Ok((s.replace(old, new), n)),
    }
}
/// A few lines of a change, for the question and the list.
pub fn snippet(old: &str, new: &str) -> String {
    let cut = |s: &str, sign: &str| {
        let l: Vec<_> = s.split('\n').collect();
        l.iter().take(12).copied().chain((l.len() > 12).then_some("…")).map(|l| format!("{sign}{l}")).collect::<Vec<_>>().join("\n")
    };
    format!("{}\n{}", cut(old, "- "), cut(new, "+ "))
}
/// At most `limit` bytes: the beginning and the end.
pub fn capped(b: &[u8], limit: usize) -> String {
    if b.len() <= limit {
        return String::from_utf8_lossy(b).into_owned();
    }
    format!("{}\n… [{} bytes omitted] …\n{}", String::from_utf8_lossy(&b[..limit * 3 / 4]), b.len() - limit, String::from_utf8_lossy(&b[b.len() - limit / 4..]))
}

// What kind of machine it is (§14.9).

const TOOLS: &str = "python3 uv conda git gcc cmake java node docker tmux rsync rg";
/// Prints `key=value` lines. For sh and bash, on Linux and macOS; asks nothing that leaves a trace
/// in the server's logs (no sudo).
pub fn facts() -> String {
    FACTS.replace("@tools@", TOOLS)
}
const FACTS: &str = r#"if [ "$(uname -s)" = Darwin ]; then
  echo "os=macOS $(sw_vers -productVersion)"; echo "cpus=$(sysctl -n hw.ncpu)"; echo "mem=$(($(sysctl -n hw.memsize) / 1024))"
else
  o=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
  case "$(uname -s)" in MINGW*|MSYS*) o=$(uname -s); o="Windows (build ${o##*-}), commands run in Git's bash" ;; esac
  echo "os=${o:-$(uname -sr)}"
  grep -qi microsoft /proc/version 2>/dev/null && echo wsl=1
  echo "cpus=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
  awk '/^MemTotal:/ {print "mem=" $2} /^MemAvailable:/ {print "memfree=" $2}' /proc/meminfo
  l=$(cat /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null | head -n 1)
  case "$l" in ""|*[!0-9]*) ;; *) echo "memlimit=$l" ;; esac
fi
echo "arch=$(uname -m)"; echo "user=$(id -un)"; echo "home=$HOME"
df -Pk "$HOME" 2>/dev/null | awk 'NR == 2 {print "disk=" $2 " " $4}'
n=$(command -v nvidia-smi) || for p in /usr/lib/wsl/lib/nvidia-smi /usr/bin/nvidia-smi; do [ -x $p ] && n=$p && echo "nvidia=$p" && break; done
if [ -n "$n" ]; then
  t=; command -v timeout >/dev/null 2>&1 && t="timeout 3"
  $t "$n" --query-gpu=name,memory.total,memory.used --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu=/'
fi
for t in @tools@; do if command -v $t >/dev/null 2>&1; then echo "has=$t"; else echo "no=$t"; fi; done
command -v conda >/dev/null 2>&1 || for d in "$HOME/miniconda3" "$HOME/anaconda3" "$HOME/miniforge3" "$HOME/mambaforge" /opt/conda /opt/miniconda3 /opt/anaconda3; do [ -x "$d/bin/conda" ] && echo "conda=$d/bin/conda" && break; done
:"#;
/// What that says, as one line for a program; None: nothing of use.
pub fn about(name: &str, out: &str) -> Option<String> {
    let (mut one, mut many) = (BTreeMap::new(), BTreeMap::<&str, Vec<&str>>::new());
    for (k, v) in out.lines().filter_map(|l| l.split_once('=')).map(|(k, v)| (k, v.trim())).filter(|(_, v)| !v.is_empty()) {
        one.entry(k).or_insert(v);
        many.entry(k).or_default().push(v);
    }
    let number = |k: &str| one.get(k).and_then(|v| v.parse::<f64>().ok());
    let mut parts = vec![format!("{}{}{}", one.get("os")?, if one.contains_key("wsl") { " in WSL" } else { "" }, one.get("arch").map_or(String::new(), |a| format!(", {a}")))];
    parts.extend(one.get("cpus").map(|c| format!("{c} CPUs")));
    if let Some(total) = number("mem") {
        parts.push(match number("memlimit").map(|l| l / 1024.0).filter(|l| *l < total) {
            Some(l) => format!("{} memory (a container's limit)", size(l)),
            None => format!("{} memory{}", size(total), number("memfree").map_or(String::new(), |f| format!(", {} free", size(f)))),
        });
    }
    let mut gpus: Vec<(String, usize)> = vec![];
    for g in many.get("gpu").into_iter().flatten() {
        let f: Vec<_> = g.split(", ").collect();
        let (Some(total), Some(used)) = (f.get(1).and_then(|n| n.parse::<f64>().ok()), f.get(2).and_then(|n| n.parse::<f64>().ok())) else { continue };
        let s = format!("{} {}, {} used", f[0], size(total * 1024.0), size(used * 1024.0));
        match gpus.iter_mut().find(|g| g.0 == s) { Some(g) => g.1 += 1, None => gpus.push((s, 1)) }
    }
    if !gpus.is_empty() {
        parts.push(format!("GPU {}", gpus.iter().map(|(s, n)| if *n > 1 { format!("{n}× {s}") } else { s.clone() }).collect::<Vec<_>>().join(" and ")));
    }
    let disk: Vec<f64> = one.get("disk").into_iter().flat_map(|d| d.split(' ')).filter_map(|n| n.parse().ok()).collect();
    if let [all, free] = disk[..] {
        parts.push(format!("{} of {} free in {}", size(free), size(all), one.get("home").unwrap_or(&"~")));
    }
    parts.extend(one.get("user").map(|u| format!("user {u}")));
    let mut s = format!("(Your first command on {name}. The machine: {}.", parts.join("; "));
    for (k, what) in [("has", "On the PATH"), ("no", "Not there")] {
        if let Some(l) = many.get(k) {
            s += &format!(" {what}: {}.", l.join(" "));
        }
    }
    for p in ["conda", "nvidia"].iter().filter_map(|k| one.get(k)) {
        s += &format!(" {} is {p}.", p.rsplit('/').next().unwrap_or(p));
    }
    Some(s + ")")
}
/// KiB, as people say it.
fn size(kib: f64) -> String {
    match kib / 1_048_576.0 {
        g if g >= 1000.0 => format!("{:.1} TB", g / 1024.0),
        g if g >= 10.0 => format!("{g:.0} GB"),
        g if g >= 1.0 => format!("{g:.1} GB"),
        _ => format!("{:.0} MB", kib / 1024.0),
    }
}
/// One of our own scripts there, for what it says.
pub fn says(t: &There, script: &str, within: Duration) -> Option<(i32, String)> {
    let mut c = t.command(&format!("exec /bin/sh -c {}", portable(script)));
    procs::ended(&mut c, within).map(|(s, b)| (s, String::from_utf8_lossy(&b).into_owned()))
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn here() -> There {
        There { name: "here".into(), is_here: true, ..There::default() }
    }
    fn ran(command: &str, cwd: Option<&str>, within: u64, stop: &Stop) -> (Ended, String, String) {
        let kept = Arc::new(Mutex::new(Kept::default()));
        let k = kept.clone();
        let e = run(&here(), &line(command, cwd, false), false, Some(Duration::from_millis(within)), stop, Arc::new(move |w, b| k.lock().unwrap().take(w, b))).unwrap();
        let k = kept.lock().unwrap();
        (e, String::from_utf8_lossy(&k.out).into(), String::from_utf8_lossy(&k.err).into())
    }

    #[test]
    fn paths() {
        assert_eq!([r"C:\a b\c", "d:/x", "C:", "/C:/x", "c:x", "pc:/x", "~/x"].map(|p| of_drive(p).unwrap_or_default()), ["/C:/a b/c", "/d:/x", "", "", "", "", ""]);
        let d = std::env::temp_dir().canonicalize().unwrap();
        let d = os::said(&d);
        assert_eq!(["~/new", &format!("{d}/new"), "/"].map(|p| whole(&Disk::Here, p, &d).unwrap_or_default()), [format!("{d}/new"), format!("{d}/new"), "/".into()]);
        assert!(whole(&Disk::Here, "~/no such/new", &d).is_err());
    }
    #[test]
    fn commands() {
        let (e, o, r) = ran("echo \"it's $((1+1))\"; echo no >&2; pwd; exit 7", Some("/"), 10_000, &Stop::default());
        assert_eq!((e, &o[..], &r[..]), (Ended { status: 7, timed_out: false }, "it's 2\n/\n", "no\n"));
        // A folder that is not there: nothing is run.
        let (e, o, _) = ran("echo ran", Some("/not/there"), 10_000, &Stop::default());
        assert!(e.status != 0 && o.is_empty());
        // Time is over, or somebody stops it: it is gone, with what it has started.
        let mark = format!("3{}", std::process::id());
        let (e, ..) = ran(&format!("sleep {mark} & sh -c 'sleep {mark}; true'; true"), None, 400, &Stop::default());
        assert!(e.timed_out);
        let stop = Stop::default();
        let s = stop.clone();
        thread::spawn(move || { thread::sleep(Duration::from_millis(300)); s.now() });
        let (e, ..) = ran(&format!("sleep {mark}"), None, 60_000, &stop);
        assert!(!e.timed_out && e.status != 0);
        thread::sleep(Duration::from_millis(200));
        let left = Command::new("pgrep").args(["-f", &format!("sleep {mark}")]).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&left.stdout), "");
    }

    #[test]
    fn jobs_are_started_once() {
        let d = std::env::temp_dir().join(format!("carterm-jobs-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        let sh = |s: &str| {
            let o = Command::new("/bin/sh").args(["-c", s]).env("XDG_CACHE_HOME", &d).stdin(Stdio::null()).output().unwrap();
            String::from_utf8_lossy(&o.stdout).into_owned()
        };
        let now = seconds();
        let r = parse(&sh(&job("a.1", Some("echo one; exit 4"), None, 10)), now).unwrap();
        assert_eq!((r.state, r.new, &r.output[..]), (State::Ended(4), true, "one\n"));
        let r = parse(&sh(&job("a.1", Some("echo one; exit 4"), None, 10)), now).unwrap();
        assert!(r.state == State::Ended(4) && !r.new);
        assert!(matches!(parse(&sh(&job("a.1", Some("echo two"), None, 0)), now).unwrap().state, State::Other(c) if c == "echo one; exit 4"));
        assert_eq!(parse(&sh(&job("b", None, None, 0)), now).unwrap().state, State::None);
        let r = parse(&sh(&job("c", Some("sleep 30"), None, 0)), now).unwrap();
        assert_eq!(r.state, State::Running);
        assert!(sh(&jobs()).contains("c\trunning\t"));
        sh(&stop_job("c"));
        assert_eq!(parse(&sh(&job("c", None, None, 5)), now).unwrap().state, State::Stopped);
        assert!(is_job("train-2.1") && !["", "a b", "-x", ".x", "a/b"].iter().any(|n| is_job(n)));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn what_a_machine_is() {
        let o = "os=Ubuntu 24.04\ncpus=16\nmem=65536000\nmemfree=1048576\narch=x86_64\nuser=ml\nhome=/home/ml\ndisk=1048576000 104857600\ngpu=RTX 4090, 24564, 100\ngpu=RTX 4090, 24564, 100\nhas=git\nno=uv\nconda=/opt/conda/bin/conda\n";
        assert_eq!(about("pc", o).unwrap(), "(Your first command on pc. The machine: Ubuntu 24.04, x86_64; 16 CPUs; 62 GB memory, 1.0 GB free; GPU 2× RTX 4090 24 GB, 100 MB used; 100 GB of 1.0 TB free in /home/ml; user ml. On the PATH: git. Not there: uv. conda is /opt/conda/bin/conda.)");
        assert_eq!(about("pc", "x"), None);
        assert!(says(&here(), &facts(), Duration::from_secs(20)).unwrap().1.contains("cpus="));
    }

    #[test]
    fn edits() {
        assert_eq!(edited("a b a", "b", "c", false), Ok(("a c a".into(), 1)));
        assert!(edited("a b a", "a", "c", false).is_err() && edited("a", "x", "y", true).is_err() && edited("a", "", "y", true).is_err());
        assert_eq!(edited("a b a", "a", "c", true).unwrap().1, 2);
    }
}
