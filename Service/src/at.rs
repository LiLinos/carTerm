//! A Mac uses the service of another machine without ssh (technical-design.md §23.13): by the
//! address of its page, as a device that was paired. `carterm-service at <address> …` there says
//! to it what it would say to one of its own machine (`wire.rs`), or has it run its words. The
//! key of the device is in the environment, where no list of processes shows it to others.
use crate::os::UnixStream;
use crate::term::Line;
use crate::wire::{Frame, Incoming, Tell};
#[cfg(unix)]
use crate::wire;
use crate::{PLACE, os, pty};
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::{env, thread};

fn pass(mut from: impl Read, mut to: impl Write) {
    let mut b = vec![0; 64 << 10];
    while let Ok(n) = from.read(&mut b) {
        if n == 0 || to.write_all(&b[..n]).is_err() {
            break;
        }
    }
}

/// From the page's port to the service itself; `rest`: what came with the request already.
pub fn comes(s: TcpStream, rest: Vec<u8>) {
    let ends = || -> io::Result<_> {
        s.set_read_timeout(None)?;
        let own = UnixStream::connect(PLACE.get().ok_or(io::ErrorKind::NotFound)?)?;
        Ok((s.try_clone()?, os::End::from(own.try_clone()?), os::End::from(own)))
    };
    let Ok((to, from, own)) = ends() else { return };
    thread::spawn(move || {
        pass(&from, &to);
        let _ = to.shutdown(Shutdown::Both);
    });
    if (&own).write_all(&rest).is_ok() {
        pass(&s, &own);
    }
    own.over();
}

/// Runs one of our own commands for whoever is on the line: what follows are bytes for its input,
/// none are the end of that.
pub fn here(words: &[String], line: &Arc<Line>, from: &mut Incoming) -> io::Result<()> {
    let mut c = Command::new(env::current_exe()?);
    os::quietly(&mut c).args(words).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = pty::alone(|| c.spawn())?;
    let (mut input, out, err) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
    let l = line.clone();
    thread::spawn(move || {
        let says = l.clone();
        let errors = thread::spawn(move || {
            let mut b = vec![];
            let _ = err.map(|mut e| e.read_to_end(&mut b));
            let _ = says.json(&Tell::Failed { why: String::from_utf8_lossy(&b).into_owned() });
        });
        let mut b = vec![0; 64 << 10];
        let mut out = out;
        while let Some(Ok(n)) = out.as_mut().map(|o| o.read(&mut b)) {
            if n == 0 || !l.bytes(&b[..n]) {
                break;
            }
        }
        drop(out);
        let _ = errors.join();
        l.json(&Tell::Exit { status: child.wait().ok().and_then(|s| s.code()).unwrap_or(255), ms: 0 });
        let _ = l.socket.shutdown(Shutdown::Both);
    });
    while let Some(Frame::Bytes(b)) = from.frame() {
        if b.is_empty() || input.as_mut().is_some_and(|i| i.write_all(&b).is_err()) {
            input = None;
        }
    }
    Ok(())
}

#[cfg(unix)]
pub use there::*;
#[cfg(unix)]
mod there {
    use super::*;
    use crate::shell::{ask, gone, service};
    use serde_json::{Value, json};
    use std::os::fd::OwnedFd;
    use std::sync::OnceLock;
    use std::time::Duration;

    static AT: OnceLock<String> = OnceLock::new();
    const KEY: &str = "CARTERM_KEY";

    pub fn run(address: &str, words: &[&str]) -> io::Result<i32> {
        let _ = AT.set(address.trim_end_matches('/').into());
        match words {
            ["pair", digits, name] => pair(digits, name).map(|key| println!("{key}")).map(|()| 0),
            ["shell", ..] => crate::shell::does(words),
            _ => relayed(words),
        }
    }
    /// None: this process has to do with the service here.
    pub fn address() -> Option<&'static str> {
        AT.get().map(String::as_str)
    }

    /// To the page's port. A name is asked for by TLS, the system's own.
    fn port(a: &str) -> io::Result<(UnixStream, String)> {
        let s = |f: OwnedFd| UnixStream::from(f);
        if let Some(h) = a.strip_prefix("https://") {
            let (host, port) = h.split_once(':').unwrap_or((h, "443"));
            return Ok((s(os::secure(host, port)?), h.into()));
        }
        let h = a.strip_prefix("http://").ok_or(io::ErrorKind::InvalidInput)?;
        let t = TcpStream::connect(h)?;
        t.set_nodelay(true)?;
        Ok((s(t.into()), h.into()))
    }
    /// What it answers, up to the empty line.
    fn head(s: &mut UnixStream) -> io::Result<String> {
        let (mut b, mut one) = (vec![], [0]);
        s.set_read_timeout(Some(Duration::from_secs(15)))?;
        while !b.ends_with(b"\r\n\r\n") {
            if b.len() > 16 << 10 || s.read(&mut one)? == 0 {
                return Err(gone());
            }
            b.push(one[0]);
        }
        s.set_read_timeout(None)?;
        Ok(String::from_utf8_lossy(&b).into_owned())
    }
    fn is(head: &str, status: &str) -> bool {
        head.split(' ').nth(1) == Some(status)
    }
    /// The service there, as `UnixStream::connect` gives the one here.
    pub fn connect(a: &str) -> io::Result<UnixStream> {
        let (mut s, host) = port(a)?;
        let key = env::var(KEY).unwrap_or_default();
        s.write_all(format!("GET /line HTTP/1.1\r\nHost: {host}\r\nAuthorization: Bearer {key}\r\nConnection: Upgrade\r\nUpgrade: carterm\r\n\r\n").as_bytes())?;
        let h = head(&mut s)?;
        if is(&h, "101") { Ok(s) } else { Err(io::Error::other(if is(&h, "401") { "this Mac is not paired".into() } else { format!("no service there: {}", h.lines().next().unwrap_or("")) })) }
    }
    /// By the digits that the other machine shows; the key it is let in with from then on.
    fn pair(digits: &str, name: &str) -> io::Result<String> {
        let a = address().unwrap_or_default();
        let (mut s, host) = port(a)?;
        let b = json!({ "code": digits, "name": name }).to_string();
        s.write_all(format!("POST /api/pair HTTP/1.1\r\nHost: {host}\r\nOrigin: {a}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{b}", b.len()).as_bytes())?;
        let h = head(&mut s)?;
        let mut b = String::new();
        let _ = s.read_to_string(&mut b);
        let said: Value = serde_json::from_str(&b).unwrap_or_default();
        let cookie = h.lines().find_map(|l| l.split_once(": carterm=")?.1.split(';').next());
        said["key"].as_str().or(cookie).filter(|_| is(&h, "200")).map(String::from).ok_or_else(|| io::Error::other(said["error"].to_string()))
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
        let mut out = io::stdout().lock();
        loop {
            match from.frame().ok_or_else(gone)? {
                Frame::Json(j) => {
                    let v: Value = serde_json::from_slice(&j).unwrap_or_default();
                    match v["t"].as_str() {
                        Some("exit") => return Ok(v["status"].as_i64().unwrap_or(255) as i32),
                        _ => eprint!("{}", v["why"].as_str().unwrap_or("")),
                    }
                }
                Frame::Bytes(b) | Frame::Web(b) => out.write_all(&b).and_then(|()| out.flush())?,
            }
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;

    #[test]
    fn who_is_let_in() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let a = format!("http://{}", l.local_addr().unwrap());
        // What comes right behind the answer is of the line already.
        let answers = ["101 Switching Protocols\r\nUpgrade: carterm\r\n\r\nfirst", "401 Unauthorized\r\n\r\n", "404 Not Found\r\n\r\n"];
        let t = std::thread::spawn(move || answers.map(|s| {
            let (mut c, _) = l.accept().unwrap();
            let mut b = [0; 4096];
            let n = c.read(&mut b).unwrap();
            c.write_all(format!("HTTP/1.1 {s}").as_bytes()).unwrap();
            String::from_utf8_lossy(&b[..n]).into_owned()
        }));
        let mut said = String::new();
        super::connect(&a).unwrap().read_to_string(&mut said).unwrap();
        let why = || super::connect(&a).unwrap_err().to_string();
        assert_eq!((said.as_str(), why().as_str(), why().as_str()), ("first", "this Mac is not paired", "no service there: HTTP/1.1 404 Not Found"));
        let asked = &t.join().unwrap()[0];
        assert!(asked.starts_with("GET /line HTTP/1.1\r\n") && asked.contains("\r\nAuthorization: Bearer ") && asked.ends_with("\r\nUpgrade: carterm\r\n\r\n"), "{asked}");
    }
}
