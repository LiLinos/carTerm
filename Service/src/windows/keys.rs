//! The keys that another program of the user's holds: Windows' own ssh-agent, 1Password and the
//! like (technical-design.md §23.13). They answer on a named pipe; the ssh that comes along only
//! knows the sockets of Cygwin. One of those is here, and leads there. No key passes through:
//! only questions, and what they answer.
use crate::{mux, os, shell::folder, sys};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::windows::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;
use std::{env, thread};

const NAME: &str = "SSH_AUTH_SOCK";

fn place() -> PathBuf {
    folder().join("ssh/agent")
}
/// Where they answer. None: the user has a socket, which that ssh knows by itself.
fn pipe(said: Option<String>) -> Option<String> {
    let p = said.unwrap_or_default().replace('/', "\\");
    if p.is_empty() { Some(r"\\.\pipe\openssh-ssh-agent".into()) } else { p.to_lowercase().starts_with(r"\\.\pipe\").then_some(p) }
}
/// For the environment of ssh.
pub fn told() -> Option<(&'static str, String)> {
    pipe(env::var(NAME).ok()).map(|_| (NAME, place().to_string_lossy().replace('\\', "/")))
}
/// In the service, for as long as it runs.
pub fn listen() {
    if let Some(p) = pipe(env::var(NAME).ok()) {
        let _ = leads(&place(), p);
    }
}

/// As Cygwin has them: a file, which only this user may read, says the port and a secret.
fn leads(file: &Path, pipe: String) -> io::Result<()> {
    let l = TcpListener::bind("127.0.0.1:0")?;
    let secret = sys::random::<16>();
    let words: Vec<_> = secret.chunks(4).map(|c| format!("{:08X}", u32::from_le_bytes(c.try_into().expect("four")))).collect();
    fs::create_dir_all(file.parent().unwrap_or(file))?;
    let _ = fs::remove_file(file);
    // It is known by being a "system" file.
    OpenOptions::new().write(true).create_new(true).attributes(4).open(file)?.write_all(format!("!<socket >{} s {}\0", l.local_addr()?.port(), words.join("-")).as_bytes())?;
    thread::spawn(move || {
        loop {
            os::comes(&l);
            let Ok((s, _)) = crate::pty::alone(|| l.accept()) else { continue };
            let pipe = pipe.clone();
            thread::spawn(move || answers(s, secret, &pipe));
        }
    });
    Ok(())
}
fn answers(mut s: TcpStream, secret: [u8; 16], pipe: &str) -> io::Result<()> {
    s.set_nodelay(true)?;
    s.set_read_timeout(Some(Duration::from_secs(5)))?;
    let (mut theirs, mut who) = ([0; 16], [0; 12]);
    s.read_exact(&mut theirs)?;
    if theirs != secret {
        return Ok(());
    }
    s.write_all(&secret)?;
    s.read_exact(&mut who)?;
    s.write_all(&who)?;
    s.set_read_timeout(None)?;
    // None is there: ssh is told by the end of this, and goes on without.
    let mut it = opened(pipe)?;
    loop {
        // The user may be asked before there is an answer.
        it.write_all(&framed(mux::next(&mut s)?))?;
        s.write_all(&framed(mux::next(&mut it)?))?;
    }
}
fn framed(b: Vec<u8>) -> Vec<u8> {
    [&(b.len() as u32).to_be_bytes()[..], &b].concat()
}
fn opened(pipe: &str) -> io::Result<File> {
    let mut n = 0;
    loop {
        // Whoever has made that pipe may know who we are, not act for us (SECURITY_IDENTIFICATION).
        match OpenOptions::new().read(true).write(true).security_qos_flags(0x1_0000).open(pipe) {
            // ERROR_PIPE_BUSY: another one is just being answered.
            Err(e) if e.raw_os_error() == Some(231) && n < 40 => thread::sleep(Duration::from_millis(50)),
            r => return r,
        }
        n += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::win::{CreateNamedPipeW, wide};
    use std::os::windows::io::FromRawHandle;
    use std::ptr::null;

    #[test]
    fn whose_word_holds() {
        let of = |s: &str| pipe(Some(s.into()));
        assert_eq!([pipe(None), of(""), of("//./pipe/mine"), of("/tmp/ssh-x/agent.1"), of("C:/x/agent")], [Some(r"\\.\pipe\openssh-ssh-agent".into()), Some(r"\\.\pipe\openssh-ssh-agent".into()), Some(r"\\.\pipe\mine".into()), None, None]);
    }
    #[test]
    fn one_answers_through_it() {
        let id = sys::hex(&sys::random::<4>());
        let (file, pipe) = (env::temp_dir().join(format!("carterm-agent-{id}")), format!(r"\\.\pipe\carterm-test-{id}"));
        leads(&file, pipe.clone()).unwrap();
        // Nobody is there: the end, at once.
        let mut s = mux::reach(&file).unwrap();
        s.write_all(&framed(vec![11])).unwrap();
        assert!(mux::next(&mut s).is_err());
        // SAFETY: the name ends with a zero; the handle is this one's alone.
        let mut p = unsafe { File::from_raw_handle(CreateNamedPipeW(wide(&pipe).as_ptr(), 3, 0, 1, 4096, 4096, 0, null()) as _) };
        let one = thread::spawn(move || {
            // Whoever connects before it is waited for is there already.
            let q = loop {
                match mux::next(&mut p) { Ok(q) => break q, Err(_) => thread::sleep(Duration::from_millis(5)) }
            };
            assert_eq!(q, [11]);
            p.write_all(&framed(b"two keys".to_vec())).unwrap();
            assert_eq!(mux::next(&mut p).unwrap(), [13, 1]);
            p.write_all(&framed(vec![5])).unwrap();
        });
        let mut s = mux::reach(&file).unwrap();
        s.write_all(&framed(vec![11])).unwrap();
        assert_eq!(mux::next(&mut s).unwrap(), b"two keys");
        s.write_all(&framed(vec![13, 1])).unwrap();
        assert_eq!(mux::next(&mut s).unwrap(), [5]);
        one.join().unwrap();
        fs::remove_file(&file).unwrap();
    }
}
