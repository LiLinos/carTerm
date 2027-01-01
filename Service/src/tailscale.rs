//! The way from the user's devices to the page (technical-design.md §21.5): `tailscale serve` in
//! the foreground, which leaves nothing behind in Tailscale's settings.
use crate::os::{self, Output};
use crate::{log, procs, pty, session, sys};
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::BTreeSet;
use std::net::{IpAddr, TcpStream};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(tag = "state", rename_all = "lowercase")]
pub enum State {
    #[default]
    Looking,
    Ready { url: String },
    /// Not installed; not connected; HTTPS off for the tailnet.
    Missing,
    NotConnected,
    NoCertificates,
    /// The user has to allow it once, on this page of Tailscale's.
    ToAllow { url: String },
    /// All of our ports are taken.
    Taken,
    Failed { why: String },
}

/// On which port it is there: the first of these that is free.
pub struct Outside {
    pub ports: Vec<u16>,
    /// The first of them was ours before: it may only not be let go of yet.
    pub was: bool,
    /// One that a program of this machine answers on is not: the tailnet has that already.
    pub gives_way: bool,
}
impl Outside {
    pub fn page() -> Outside {
        Outside { ports: vec![443, 8443, 10443], was: true, gives_way: false }
    }
}

pub struct Tailscale {
    outside: Outside,
    /// Stopped; and `serve`, while it runs.
    now: Mutex<(bool, Option<Child>)>,
    more: Condvar,
    tell: Box<dyn Fn(State) + Send + Sync>,
}

/// `serve` for as long as standard input stays open: when we are gone, however it went, so is
/// the way to us. Its output ends with `serve` itself: nobody else holds it, or we would wait on
/// for one that is long gone. $0: tailscale, $1: its port, $2: ours.
#[cfg(unix)]
const SERVE: &str = r#"
exec 3<&0
"$0" serve --https="$1" "$2" 2>&1 & p=$!
( read -r _ <&3; kill $p ) >/dev/null 2>&1 & r=$!
wait $p; s=$?
kill $r 2>/dev/null
exit $s
"#;

/// How long after the way was there, or the network changed, it is asked for first; then after
/// twice as long each time, up to `MOST`.
const FIRST: Duration = Duration::from_millis(if cfg!(test) { 50 } else { 3000 });
const MOST: Duration = Duration::from_secs(300);

pub fn home() -> String {
    os::home()
}

/// The app's own binary is the command as well, when told so.
fn command(program: &str) -> Command {
    let mut c = Command::new(program);
    // Windows' own programs do not work without theirs.
    if cfg!(windows) {
        os::quietly(&mut c).stderr(Stdio::null());
        return c;
    }
    c.env_clear().env("TAILSCALE_BE_CLI", "1").env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin").env("HOME", home()).stderr(Stdio::null());
    c
}

fn ask(program: &str, args: &[&str]) -> String {
    let b = procs::output(command(program).args(args), Duration::from_secs(10));
    String::from_utf8_lossy(&b.unwrap_or_default()).into_owned()
}

/// Of `status --json`: this Mac's name in the tailnet.
fn name(json: &str) -> Result<String, State> {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let name = v["Self"]["DNSName"].as_str().unwrap_or("").trim_end_matches('.');
    if v["BackendState"] != "Running" || name.is_empty() {
        return Err(State::NotConnected);
    }
    if v["CertDomains"].as_array().is_none_or(Vec::is_empty) {
        return Err(State::NoCertificates);
    }
    Ok(name.into())
}

/// The other computers of the tailnet that are there now, for somebody to choose one that is to
/// be a service of the network (§23.14): what each is called, its system, and where its page
/// would be. Whether carTerm is there is known only to whoever asks it.
pub fn near(program: &str) -> Vec<Value> {
    peers(&ask(program, &["status", "--json"]))
}
fn peers(json: &str) -> Vec<Value> {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let all = v["Peer"].as_object().into_iter().flat_map(|o| o.values());
    let mut found: Vec<(String, Value)> = all.filter(|p| p["Online"] == true && ["linux", "macOS", "windows"].contains(&p["OS"].as_str().unwrap_or(""))).filter_map(|p| {
        let dns = p["DNSName"].as_str()?.trim_end_matches('.');
        // Not the machines of others that only lead out of the tailnet.
        let name = dns.split('.').next().filter(|n| !n.is_empty() && !dns.ends_with(".mullvad.ts.net"))?;
        Some((name.to_lowercase(), json!({ "name": name, "system": p["OS"], "url": format!("https://{dns}") })))
    }).collect();
    found.sort_by(|a, b| a.0.cmp(&b.0));
    found.into_iter().map(|f| f.1).collect()
}

/// The ports that something is served on, of `serve status --json`.
fn used(json: &str) -> BTreeSet<u16> {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let nested = v["Foreground"].as_object().into_iter().flat_map(|o| o.values());
    std::iter::once(&v).chain(nested).filter_map(|o| o["TCP"].as_object()).flat_map(|o| o.keys()).filter_map(|p| p.parse().ok()).collect()
}
/// Whether something of this machine's answers there, as the tailnet has it (`status --json`).
fn answers(json: &str, port: u16) -> bool {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let own = v["Self"]["TailscaleIPs"].as_array().into_iter().flatten().filter_map(|a| a.as_str()?.parse::<IpAddr>().ok()).next();
    own.is_some_and(|a| TcpStream::connect_timeout(&(a, port).into(), Duration::from_millis(300)).is_ok())
}

/// From what `serve` has printed so far.
fn outcome(out: &str) -> Option<Result<(), String>> {
    if out.contains("Available within your tailnet") || out.contains("|--") {
        return Some(Ok(()));
    }
    if !out.contains("not enabled") {
        return None;
    }
    out.split_whitespace().find(|w| w.starts_with("https://login.tailscale.com/")).map(|w| Err(w.into()))
}

impl Tailscale {
    /// `program`: None: there is no Tailscale here. On Linux it may be installed later, as our own
    /// hint says; a Mac's carTerm finds it itself.
    pub fn start(program: Option<String>, port: u16, outside: Outside, tell: impl Fn(State) + Send + Sync + 'static) -> Arc<Tailscale> {
        let t = Arc::new(Tailscale { outside, now: Mutex::default(), more: Condvar::new(), tell: Box::new(tell) });
        let me = t.clone();
        thread::spawn(move || {
            let mut last = State::Looking;
            while !me.is_stopped() {
                let found = program.clone().or_else(|| if cfg!(target_os = "macos") { None } else { session::tailscale() });
                let s = match &found {
                    Some(p) => me.serve(p, port),
                    None => State::Missing,
                };
                if s != last {
                    log(&format!("web: {s:?}"), false);
                }
                last = s.clone();
                me.say(s);
                // Tried again: Tailscale may be started later. At once when it had worked.
                let pause = if last == State::Looking { FIRST / 3 } else { Duration::from_secs(10) };
                let now = me.now.lock().unwrap();
                drop(me.more.wait_timeout_while(now, pause, |n| !n.0));
            }
        });
        t
    }
    pub fn stop(&self) {
        let mut now = self.now.lock().unwrap();
        now.0 = true;
        // It ends with its input.
        if let Some(c) = &mut now.1 {
            c.stdin = None;
            #[cfg(windows)]
            let _ = c.kill();
        }
        self.more.notify_all();
    }
    fn is_stopped(&self) -> bool {
        self.now.lock().unwrap().0
    }
    fn say(&self, s: State) {
        if !self.is_stopped() {
            (self.tell)(s);
        }
    }

    /// Returns why it is over.
    fn serve(&self, program: &str, port: u16) -> State {
        let status = ask(program, &["status", "--json"]);
        let name = match name(&status) {
            Ok(n) => n,
            Err(s) => return s,
        };
        let look = || used(&ask(program, &["serve", "status", "--json"]));
        let (o, mut taken) = (&self.outside, look());
        if o.was && o.ports.first().is_some_and(|p| taken.contains(p)) {
            // Perhaps by the carTerm before this one, which is just leaving.
            thread::sleep(Duration::from_secs(2));
            taken = look();
        }
        let Some(outside) = o.ports.iter().copied().find(|p| !taken.contains(p) && !(o.gives_way && answers(&status, *p))) else { return State::Taken };
        let url = if outside == 443 { format!("https://{name}") } else { format!("https://{name}:{outside}") };
        let mut c = serving(program, outside, port);
        c.stdin(Stdio::piped()).stdout(Stdio::piped());
        let mut out = {
            let mut now = self.now.lock().unwrap();
            if now.0 {
                return State::Looking;
            }
            // Its end of the input is ours alone, or it would never end.
            let mut child = match pty::alone(|| c.spawn()) {
                Ok(c) => c,
                Err(e) => return State::Failed { why: e.to_string() },
            };
            #[cfg(windows)]
            os::tie(&child);
            let out = Output::new(child.stdout.take().expect("piped"));
            now.1 = Some(child);
            match out {
                Ok(o) => o,
                Err(e) => return State::Failed { why: e.to_string() },
            }
        };
        let (mut said, mut b, mut at) = (String::new(), [0; 4096], None);
        let mut net = sys::Network::watch();
        // Whether Tailscale has said that it serves us: only then can it have stopped.
        let (mut listed, ours) = (false, format!("127.0.0.1:{port}\""));
        let (mut pause, mut next, start) = (FIRST, Instant::now() + FIRST, Instant::now());
        loop {
            let left = if at == Some(Ok(())) { next.saturating_duration_since(Instant::now()).as_millis() as i32 + 1 } else { -1 };
            let (says, changed) = out.wait(net.as_ref(), left);
            if changed {
                net.iter_mut().for_each(sys::Network::seen);
                (pause, next) = (FIRST, Instant::now() + FIRST);
            }
            if says {
                let n = out.read(&mut b);
                if n == 0 {
                    break;
                }
                said += &String::from_utf8_lossy(&b[..n]);
                let now = outcome(&said);
                if now == at {
                    continue;
                }
                match &now {
                    Some(Ok(())) => {
                        log(&format!("web: served by Tailscale, {outside}"), false);
                        (pause, next) = (FIRST, Instant::now() + FIRST);
                        self.say(State::Ready { url: url.clone() });
                    }
                    Some(Err(page)) => self.say(State::ToAllow { url: page.clone() }),
                    None => {}
                }
                at = now;
            } else if at == Some(Ok(())) && Instant::now() >= next {
                // It may go on running with nothing served, after the network was away.
                let s = ask(program, &["serve", "status", "--json"]);
                if listed && s.trim_start().starts_with('{') && !s.contains(&ours) {
                    log("web: no longer served by Tailscale", false);
                    break;
                }
                listed |= s.contains(&ours);
                pause = (pause * 2).min(MOST);
                next = Instant::now() + pause;
            }
        }
        let child = self.now.lock().unwrap().1.take();
        if let Some(c) = child {
            end(c);
        }
        match at {
            // After it had worked: Tailscale was quit or restarted, or the network was away.
            Some(Ok(())) if start.elapsed() > FIRST => State::Looking,
            Some(Ok(())) => State::NotConnected,
            Some(Err(url)) => State::ToAllow { url },
            None => State::Failed { why: said.lines().rfind(|l| !l.trim().is_empty()).unwrap_or("").into() },
        }
    }
}

#[cfg(unix)]
fn serving(program: &str, outside: u16, port: u16) -> Command {
    let mut c = command("/bin/sh");
    c.args(["-c", SERVE, program, &outside.to_string(), &port.to_string()]);
    c
}
/// There it is tied to us by the system.
#[cfg(windows)]
fn serving(program: &str, outside: u16, port: u16) -> Command {
    let mut c = command(program);
    c.args(["serve", &format!("--https={outside}"), &port.to_string()]);
    c
}

/// It ends with its input; and if it does not, all the same.
fn end(mut c: Child) {
    c.stdin = None;
    for _ in 0..30 {
        if !matches!(c.try_wait(), Ok(None)) {
            return;
        }
        thread::sleep(Duration::from_millis(100));
    }
    let _ = c.kill();
    let _ = c.wait();
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::sync::mpsc;

    #[test]
    fn who_is_near() {
        let status = r#"{"BackendState":"Running","Self":{"DNSName":"nas.tail1234.ts.net.","OS":"linux","Online":true},"Peer":{
            "a":{"DNSName":"win-studio.tail1234.ts.net.","HostName":"WIN-STUDIO","OS":"windows","Online":true},
            "b":{"DNSName":"build-box.tail1234.ts.net.","OS":"linux","Online":true},
            "c":{"DNSName":"iphone.tail1234.ts.net.","OS":"iOS","Online":true},
            "d":{"DNSName":"old-mini.tail1234.ts.net.","OS":"macOS","Online":false},
            "e":{"DNSName":"us-nyc-wg-301.mullvad.ts.net.","OS":"linux","Online":true},
            "f":{"DNSName":"","OS":"linux","Online":true}}}"#;
        assert_eq!(peers(status), [json!({ "name": "build-box", "system": "linux", "url": "https://build-box.tail1234.ts.net" }), json!({ "name": "win-studio", "system": "windows", "url": "https://win-studio.tail1234.ts.net" })]);
        assert!(peers("").is_empty() && peers("{}").is_empty());
    }

    #[test]
    fn what_it_says() {
        let on = r#"{"BackendState":"Running","Self":{"DNSName":"mac.tail1.ts.net."},"CertDomains":["mac.tail1.ts.net"]}"#;
        assert_eq!(name(on), Ok("mac.tail1.ts.net".into()));
        assert_eq!(name(&on.replace("Running", "Stopped")), Err(State::NotConnected));
        assert_eq!(name(r#"{"BackendState":"Running","Self":{"DNSName":"mac."},"CertDomains":null}"#), Err(State::NoCertificates));
        assert_eq!(name("no JSON"), Err(State::NotConnected));
        assert!(used("{}").is_empty() && used("").is_empty());
        assert_eq!(used(r#"{"TCP":{"443":{}},"Foreground":{"a":{"TCP":{"8443":{}}},"b":{"TCP":{"10443":{}}}}}"#), BTreeSet::from([443, 8443, 10443]));
        assert_eq!(outcome("Available within your tailnet:\n\nhttps://mac/\n|-- proxy"), Some(Ok(())));
        assert_eq!(outcome("Serve is not enabled on your tailnet.\nTo enable, visit:\n\n  https://login.tailscale.com/f/serve?node=1\n"), Some(Err("https://login.tailscale.com/f/serve?node=1".into())));
        assert_eq!(outcome("Serve is not en"), None);
    }

    /// A Tailscale whose `serve` does `serves`, in a folder of its own ($d).
    fn fake(serves: &str) -> (std::path::PathBuf, Arc<Tailscale>, mpsc::Receiver<State>) {
        fake_at(serves, Outside::page())
    }
    fn fake_at(serves: &str, outside: Outside) -> (std::path::PathBuf, Arc<Tailscale>, mpsc::Receiver<State>) {
        let dir = std::env::temp_dir().join(format!("ts-{}", sys::uuid()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("tailscale");
        let s = format!(
            r#"#!/bin/sh
d='{}'
case "$1 $2" in
"status --json") echo '{{"BackendState":"Running","Self":{{"DNSName":"m.","TailscaleIPs":["127.0.0.1"]}},"CertDomains":["m"]}}';;
"serve status") cat $d/list 2>/dev/null || echo '{{}}';;
*) echo "$@" > $d/args; echo $$ >> $d/pids; {serves};;
esac
"#,
            dir.display()
        );
        std::fs::write(&p, s).unwrap();
        std::fs::set_permissions(&p, std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
        let (tell, told) = mpsc::channel();
        let tell = Mutex::new(tell);
        let t = Tailscale::start(Some(p.display().to_string()), 4567, outside, move |s| _ = tell.lock().unwrap().send(s));
        (dir, t, told)
    }
    fn next(told: &mpsc::Receiver<State>) -> State {
        told.recv_timeout(Duration::from_secs(5)).expect("something new")
    }
    fn pids(dir: &std::path::Path) -> Vec<i32> {
        std::fs::read_to_string(dir.join("pids")).unwrap().lines().map(|l| l.parse().unwrap()).collect()
    }
    fn is_gone(pid: i32) -> bool {
        // SAFETY: plain call.
        (0..100).any(|_| { thread::sleep(Duration::from_millis(20)); unsafe { libc::kill(pid, 0) != 0 } })
    }
    fn ready() -> State {
        State::Ready { url: "https://m".into() }
    }

    /// `serve` goes when its input does.
    #[test]
    fn it_ends_with_us() {
        let (dir, t, told) = fake("echo '|-- proxy'; exec sleep 60");
        assert_eq!(next(&told), ready());
        assert_eq!(std::fs::read_to_string(dir.join("args")).unwrap(), "serve --https=443 4567\n");
        t.stop();
        assert!(is_gone(pids(&dir)[0]));
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// Not where a program listens for all: devices would no longer reach that.
    #[test]
    fn it_gives_way() {
        let (l, free) = (std::net::TcpListener::bind("127.0.0.1:0").unwrap(), std::net::TcpListener::bind("127.0.0.1:0").unwrap());
        let ports = [&l, &free].map(|l| l.local_addr().unwrap().port()).to_vec();
        drop(free);
        let (dir, t, told) = fake_at("echo '|-- proxy'; exec sleep 60", Outside { ports: ports.clone(), was: false, gives_way: true });
        assert_eq!(next(&told), State::Ready { url: format!("https://m:{}", ports[1]) });
        t.stop();
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// Tailscale lets go of it, as it does when the Mac changes to another Wi-Fi: it is there
    /// again at once, even where nothing that we start can be told to end.
    #[test]
    fn it_comes_back() {
        let (dir, t, told) = thread::spawn(|| {
            // SAFETY: this thread's own, and of those that it starts.
            unsafe {
                let mut s = std::mem::zeroed();
                libc::sigemptyset(&mut s);
                libc::sigaddset(&mut s, libc::SIGTERM);
                libc::pthread_sigmask(libc::SIG_BLOCK, &s, std::ptr::null_mut());
            }
            fake("echo '|-- proxy'; [ $(wc -l < $d/pids) -gt 1 ] || { sleep .3; exit 0; }; exec sleep 5")
        }).join().unwrap();
        assert_eq!([next(&told), next(&told), next(&told)], [ready(), State::Looking, ready()]);
        t.stop();
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// It runs on, but nothing is served any more.
    #[test]
    fn it_is_asked_for() {
        let (dir, t, told) = fake(r#"echo '{"Foreground":{"a":{"Web":{"m:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:4567"}}}}}}}' > $d/list; echo '|-- proxy'; exec sleep 60"#);
        assert_eq!(next(&told), ready());
        // It is asked several times, and says yes.
        assert!(told.recv_timeout(Duration::from_millis(500)).is_err());
        std::fs::write(dir.join("list"), "{}").unwrap();
        assert_eq!([next(&told), next(&told)], [State::Looking, ready()]);
        let all = pids(&dir);
        assert!(all.len() == 2 && is_gone(all[0]));
        t.stop();
        assert!(is_gone(all[1]));
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// Allowed on Tailscale's page while `serve` waits for it.
    #[test]
    fn it_is_allowed() {
        let (dir, t, told) = fake("echo 'Serve is not enabled on your tailnet. https://login.tailscale.com/f/serve?node=1 '; sleep .2; echo 'Available within your tailnet:'; exec sleep 60");
        assert_eq!([next(&told), next(&told)], [State::ToAllow { url: "https://login.tailscale.com/f/serve?node=1".into() }, ready()]);
        t.stop();
        assert!(is_gone(pids(&dir)[0]));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
