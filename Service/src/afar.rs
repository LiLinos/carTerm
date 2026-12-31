//! What the user's Mac gets of this service when it comes by the address of the page and not by
//! ssh (technical-design.md §23.13): what anybody on this machine may say to it (`wire.rs`), our
//! commands, and the programs that listen here. `at.rs` is the Mac's side.
use crate::os::UnixStream;
use crate::tailscale::home;
use crate::term::{Line, Service};
use crate::wire::{Frame, Incoming, Tell};
use crate::{PLACE, doors, os, pty, web};
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::Duration;
use std::{env, iter, thread};

fn pass(mut from: impl Read, mut to: impl Write) {
    let mut b = vec![0; 64 << 10];
    while let Ok(n) = from.read(&mut b) {
        if n == 0 || to.write_all(&b[..n]).is_err() {
            break;
        }
    }
}

/// From the page's port to the service itself; `rest`: what came with the request already.
/// `who`: the id of whoever it is, which the service is told first.
pub fn comes(s: TcpStream, rest: Vec<u8>, who: &str) {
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
    let said = serde_json::json!({ "t": "from", "id": who }).to_string();
    let first = [&(said.len() as u32 + 1).to_be_bytes()[..], &[0], said.as_bytes()].concat();
    if (&own).write_all(&first).is_ok() && (&own).write_all(&rest).is_ok() {
        pass(&s, &own);
    }
    own.over();
}

/// Runs one of our own commands for whoever is on the line, or with `exec` a line for the shell, as
/// sshd has it done: what follows are bytes for its input, none are the end of that.
pub fn here(words: &[String], line: &Arc<Line>, from: &mut Incoming) -> io::Result<()> {
    let kit = web::web().away.kit();
    let by_shell = words.len() == 2 && words[0] == "exec";
    let (argv, more) = if by_shell {
        os::line(&words[1], kit.as_ref().and_then(|k| k.env.get("SHELL")).map(String::as_str))
    } else {
        (iter::once(env::current_exe()?.to_string_lossy().into_owned()).chain(words.iter().cloned()).collect(), None)
    };
    let mut c = Command::new(&argv[0]);
    os::quietly(&mut c).args(&argv[1..]).current_dir(home()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    // As if they had logged in: the service itself was given next to nothing. On Windows it has
    // all that it needs, and only what the user runs is to find theirs.
    if let Some(k) = kit.filter(|_| cfg!(unix) || by_shell) {
        c.env_clear().envs(k.env());
    }
    let mut child = pty::alone(|| c.envs(more).spawn())?;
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

/// To a program that listens: what follows are bytes for it, none are the end of them; and so
/// the other way.
pub fn reach(at: &str, line: &Arc<Line>, from: &mut Incoming) -> io::Result<()> {
    let s = doors::way_to(at).ok_or_else(|| io::Error::other(format!("nobody answers at {at}")))?;
    let (l, its) = (line.clone(), s.try_clone()?);
    line.json(&Tell::Done);
    thread::spawn(move || {
        let mut b = vec![0; 64 << 10];
        loop {
            let n = (&its).read(&mut b).unwrap_or(0);
            if !l.bytes(&b[..n]) || n == 0 {
                break;
            }
        }
    });
    while let Some(Frame::Bytes(b)) = from.frame() {
        if b.is_empty() {
            let _ = s.shutdown(Shutdown::Write);
        } else if (&s).write_all(&b).is_err() {
            break;
        }
    }
    let _ = s.shutdown(Shutdown::Both);
    Ok(())
}

/// Says which terminals there are, now and whenever others are or somebody else shows them.
pub fn watches(line: &Arc<Line>, all: &'static Service) {
    let line = Arc::downgrade(line);
    thread::spawn(move || {
        let mut had = None;
        while let Some(l) = line.upgrade() {
            let now: Vec<_> = all.all().iter().map(|t| { let n = t.now.lock().unwrap(); (t.id.clone(), t.started, n.line.is_some(), n.ended.is_some()) }).collect();
            if had.as_ref() != Some(&now) {
                if !l.json(&all.listed()) {
                    break;
                }
                had = Some(now);
            }
            drop(l);
            thread::sleep(Duration::from_secs(1));
        }
    });
}
