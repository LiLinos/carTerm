//! The way from the user's devices to the page (technical-design.md §21.5): `tailscale serve` in
//! the foreground, which leaves nothing behind in Tailscale's settings.
use crate::{log, pty};
use serde::Serialize;
use serde_json::Value;
use std::collections::BTreeSet;
use std::ffi::CStr;
use std::io::Read;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Condvar, Mutex, mpsc};
use std::thread;
use std::time::Duration;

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

pub struct Tailscale {
    /// Stopped; and `serve`, while it runs.
    now: Mutex<(bool, Option<Child>)>,
    more: Condvar,
    tell: Box<dyn Fn(State) + Send + Sync>,
}

/// `serve` for as long as standard input stays open: when we are gone, however it went, so is
/// the way to us. $0: tailscale, $1: its port, $2: ours.
const SERVE: &str = r#"
exec 3<&0
"$0" serve --https="$1" "$2" 2>&1 & p=$!
( read -r _ <&3; kill $p ) 2>/dev/null & r=$!
wait $p; s=$?
kill $r 2>/dev/null
exit $s
"#;

pub fn home() -> String {
    // SAFETY: the entry is copied before anybody asks again; only its text is used.
    unsafe {
        let p = libc::getpwuid(libc::getuid());
        if p.is_null() { "/".into() } else { CStr::from_ptr((*p).pw_dir).to_string_lossy().into_owned() }
    }
}

/// The app's own binary is the command as well, when told so.
fn command(program: &str) -> Command {
    let mut c = Command::new(program);
    c.env_clear().env("TAILSCALE_BE_CLI", "1").env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin").env("HOME", home()).stderr(Stdio::null());
    c
}

/// What it prints within ten seconds.
fn ask(program: &str, args: &[&str]) -> String {
    let mut c = command(program);
    c.args(args).stdin(Stdio::null()).stdout(Stdio::piped());
    let Ok(mut child) = pty::alone(|| c.spawn()) else { return String::new() };
    let (tell, told) = mpsc::channel();
    let mut out = child.stdout.take().expect("piped");
    thread::spawn(move || {
        let mut s = vec![];
        let _ = out.read_to_end(&mut s);
        let _ = tell.send(String::from_utf8_lossy(&s).into_owned());
    });
    let s = told.recv_timeout(Duration::from_secs(10)).unwrap_or_default();
    let _ = child.kill();
    let _ = child.wait();
    s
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

/// The first of our ports that nothing is served on yet, of `serve status --json`.
fn free_port(json: &str) -> Option<u16> {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let nested = v["Foreground"].as_object().into_iter().flat_map(|o| o.values());
    let used: BTreeSet<&str> = std::iter::once(&v).chain(nested).filter_map(|o| o["TCP"].as_object()).flat_map(|o| o.keys()).map(String::as_str).collect();
    [443, 8443, 10443].into_iter().find(|p| !used.contains(p.to_string().as_str()))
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
    /// `program`: None: there is no Tailscale here.
    pub fn start(program: Option<String>, port: u16, tell: impl Fn(State) + Send + Sync + 'static) -> Arc<Tailscale> {
        let t = Arc::new(Tailscale { now: Mutex::default(), more: Condvar::new(), tell: Box::new(tell) });
        let me = t.clone();
        thread::spawn(move || {
            let mut last = State::Looking;
            while !me.is_stopped() {
                let s = match &program {
                    Some(p) => me.serve(p, port),
                    None => State::Missing,
                };
                if s != last {
                    log(&format!("web: {s:?}"), false);
                }
                last = s.clone();
                me.say(s);
                // Tried again: Tailscale may be started later.
                let now = me.now.lock().unwrap();
                drop(me.more.wait_timeout_while(now, Duration::from_secs(10), |n| !n.0));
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
        let name = match name(&ask(program, &["status", "--json"])) {
            Ok(n) => n,
            Err(s) => return s,
        };
        let free = || free_port(&ask(program, &["serve", "status", "--json"]));
        let mut outside = free();
        if outside != Some(443) {
            // Perhaps by the carTerm before this one, which is just leaving.
            thread::sleep(Duration::from_secs(2));
            outside = free();
        }
        let Some(outside) = outside else { return State::Taken };
        let url = if outside == 443 { format!("https://{name}") } else { format!("https://{name}:{outside}") };
        let mut c = command("/bin/sh");
        c.args(["-c", SERVE, program, &outside.to_string(), &port.to_string()]).stdin(Stdio::piped()).stdout(Stdio::piped());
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
            let out = child.stdout.take().expect("piped");
            now.1 = Some(child);
            out
        };
        let (mut said, mut b, mut at) = (String::new(), [0; 4096], None);
        while let Ok(n) = out.read(&mut b) && n > 0 {
            said += &String::from_utf8_lossy(&b[..n]);
            if at.is_none() {
                at = outcome(&said);
                match &at {
                    Some(Ok(())) => {
                        log("web: served by Tailscale", false);
                        self.say(State::Ready { url: url.clone() });
                    }
                    Some(Err(page)) => self.say(State::ToAllow { url: page.clone() }),
                    None => {}
                }
            }
        }
        if let Some(mut c) = self.now.lock().unwrap().1.take() {
            let _ = c.wait();
        }
        match at {
            // After it had worked: Tailscale was quit or restarted.
            Some(Ok(())) => State::NotConnected,
            Some(Err(url)) => State::ToAllow { url },
            None => State::Failed { why: said.lines().rfind(|l| !l.trim().is_empty()).unwrap_or("").into() },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_it_says() {
        let on = r#"{"BackendState":"Running","Self":{"DNSName":"mac.tail1.ts.net."},"CertDomains":["mac.tail1.ts.net"]}"#;
        assert_eq!(name(on), Ok("mac.tail1.ts.net".into()));
        assert_eq!(name(&on.replace("Running", "Stopped")), Err(State::NotConnected));
        assert_eq!(name(r#"{"BackendState":"Running","Self":{"DNSName":"mac."},"CertDomains":null}"#), Err(State::NoCertificates));
        assert_eq!(name("no JSON"), Err(State::NotConnected));
        assert_eq!(free_port("{}"), Some(443));
        assert_eq!(free_port(r#"{"TCP":{"443":{"HTTPS":true}}}"#), Some(8443));
        assert_eq!(free_port(r#"{"TCP":{"443":{}},"Foreground":{"a":{"TCP":{"8443":{}}},"b":{"TCP":{"10443":{}}}}}"#), None);
        assert_eq!(outcome("Available within your tailnet:\n\nhttps://mac/\n|-- proxy"), Some(Ok(())));
        assert_eq!(outcome("Serve is not enabled on your tailnet.\nTo enable, visit:\n\n  https://login.tailscale.com/f/serve?node=1\n"), Some(Err("https://login.tailscale.com/f/serve?node=1".into())));
        assert_eq!(outcome("Serve is not en"), None);
    }

    /// `serve` goes when its input does.
    #[test]
    fn it_ends_with_us() {
        let dir = std::env::temp_dir().join(format!("ts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("tailscale");
        let s = format!(
            "#!/bin/sh\ncase \"$1 $2\" in \"status --json\") echo '{{\"BackendState\":\"Running\",\"Self\":{{\"DNSName\":\"m.\"}},\"CertDomains\":[\"m\"]}}';; \"serve status\") echo '{{}}';; *) echo \"$@\" > {0}/args; echo $$ > {0}/pid; echo '|-- proxy'; exec sleep 60;; esac\n",
            dir.display()
        );
        std::fs::write(&p, s).unwrap();
        std::fs::set_permissions(&p, std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
        let (tell, told) = mpsc::channel();
        let tell = Mutex::new(tell);
        let t = Tailscale::start(Some(p.display().to_string()), 4567, move |s| _ = tell.lock().unwrap().send(s));
        assert_eq!(told.recv_timeout(Duration::from_secs(5)), Ok(State::Ready { url: "https://m".into() }));
        assert_eq!(std::fs::read_to_string(dir.join("args")).unwrap(), "serve --https=443 4567\n");
        let pid: i32 = std::fs::read_to_string(dir.join("pid")).unwrap().trim().parse().unwrap();
        t.stop();
        // SAFETY: plain call.
        let gone = (0..100).any(|_| { thread::sleep(Duration::from_millis(20)); unsafe { libc::kill(pid, 0) != 0 } });
        assert!(gone);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
