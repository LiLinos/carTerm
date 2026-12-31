//! A Mac at the service of another machine without ssh (technical-design.md §23.13): both ends
//! are the program itself, in a home folder of the test's, with a keychain of the test's.
#![cfg(target_os = "macos")]
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::os::fd::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use std::{fs, thread};

const PROGRAM: &str = env!("CARGO_BIN_EXE_carterm-service");
const MAC: &str = "3F2504E0-4F89-41D3-9A0C-0305E82C3301";

/// What is between the two, and breaks.
#[derive(Clone, Default)]
struct Way(Arc<Mutex<(Option<Instant>, Vec<TcpStream>)>>);
impl Way {
    /// The port of this end.
    fn to(&self, there: String) -> u16 {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let (port, way) = (l.local_addr().unwrap().port(), self.clone());
        thread::spawn(move || for a in l.incoming().flatten() {
            let mut now = way.0.lock().unwrap();
            if now.0.is_some_and(|t| t.elapsed() < Duration::from_millis(700)) {
                continue;
            }
            let b = TcpStream::connect(&there).unwrap();
            for (mut from, mut to) in [(a.try_clone().unwrap(), b.try_clone().unwrap()), (b.try_clone().unwrap(), a.try_clone().unwrap())] {
                thread::spawn(move || {
                    let _ = std::io::copy(&mut from, &mut to);
                    let _ = to.shutdown(Shutdown::Write);
                });
            }
            now.1.extend([a, b]);
        });
        port
    }
    /// For a moment nobody comes through either.
    fn breaks(&self) {
        let mut now = self.0.lock().unwrap();
        now.0 = Some(Instant::now());
        now.1.drain(..).for_each(|s| _ = s.shutdown(Shutdown::Both));
    }
}

struct There {
    /// No longer than a socket's name may be.
    home: PathBuf,
    service: Child,
    way: Way,
    address: String,
}
impl Drop for There {
    fn drop(&mut self) {
        let _ = self.service.kill();
        let _ = self.service.wait();
        let _ = fs::remove_dir_all(&self.home);
    }
}
impl There {
    /// As `carterm-service page on` has it on a server, without what that looks for there.
    fn new() -> There {
        let home = PathBuf::from(format!("/tmp/ct-{:x}", std::process::id()));
        let dir = home.join(".carterm/server");
        fs::create_dir_all(&dir).unwrap();
        fs::create_dir(home.join("my proj")).unwrap();
        let home = fs::canonicalize(home).unwrap();
        let listener = UnixListener::bind(dir.join("service")).unwrap();
        let fd = listener.as_raw_fd();
        let mut c = Command::new(PROGRAM);
        c.env_clear().env("HOME", &home).env("USER", "me").stdin(Stdio::null()).stderr(Stdio::null());
        // As its descriptor 3, which it may have here too.
        unsafe { c.pre_exec(move || { if fd == 3 { libc::fcntl(3, libc::F_SETFD, 0) } else { libc::dup2(fd, 3) }; Ok(()) }) };
        let service = c.spawn().unwrap();
        // Nobody waits for one that is not there.
        drop(listener);
        let mut its = UnixStream::connect(dir.join("service")).unwrap();
        its.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        let q = format!(r#"{{"t":"page","page":"/nowhere","tailscale":null,"env":{{"HOME":"{0}","USER":"me","SHELL":"/bin/sh","PATH":"/usr/bin:/bin"}},"shell":{{"argv":["/bin/sh"],"cwd":"{0}"}}}}"#, home.display());
        its.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
        let mut said = String::new();
        while !said.contains("\"port\":") {
            let mut head = [0; 5];
            its.read_exact(&mut head).unwrap();
            let mut b = vec![0; u32::from_be_bytes(head[..4].try_into().unwrap()) as usize - 1];
            its.read_exact(&mut b).unwrap();
            said = String::from_utf8(b).unwrap();
        }
        let port: String = said.split("\"port\":").nth(1).unwrap().chars().take_while(char::is_ascii_digit).collect();
        let way = Way::default();
        let address = format!("http://127.0.0.1:{}", way.to(format!("127.0.0.1:{port}")));
        let t = There { home, service, way, address };
        let keys = t.keys();
        assert!(Command::new("/usr/bin/security").args(["create-keychain", "-p", "x", &keys]).status().unwrap().success());
        t
    }
    fn keys(&self) -> String {
        self.home.join("t.keychain-db").to_string_lossy().into_owned()
    }
    fn command(&self, words: &[&str]) -> Command {
        let mut c = Command::new(PROGRAM);
        c.args(["at", &self.address]).args(words).env("CARTERM_KEYCHAIN", self.keys()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        c
    }
    fn starts(&self, words: &[&str]) -> (Child, BufReader<std::process::ChildStdout>) {
        let mut c = self.command(words).spawn().unwrap();
        let out = BufReader::new(c.stdout.take().unwrap());
        (c, out)
    }
    /// Its status, and what it says and complains of.
    fn asked(&self, words: &[&str], input: &str) -> (i32, String, String) {
        let mut c = self.command(words).spawn().unwrap();
        c.stdin.take().unwrap().write_all(input.as_bytes()).unwrap();
        let o = c.wait_with_output().unwrap();
        (o.status.code().unwrap(), String::from_utf8(o.stdout).unwrap(), String::from_utf8(o.stderr).unwrap())
    }
    /// What the user does there.
    fn shows(&self, digits: &str) {
        assert!(Command::new(PROGRAM).args(["page", "code", digits]).env("HOME", &self.home).stdout(Stdio::null()).status().unwrap().success());
    }
}
fn until(from: &mut impl Read, end: &str) -> String {
    let (mut said, mut b) = (vec![], [0]);
    while !String::from_utf8_lossy(&said).ends_with(end) {
        assert!(from.read(&mut b).unwrap() == 1, "{}", String::from_utf8_lossy(&said));
        said.push(b[0]);
    }
    String::from_utf8_lossy(&said).into_owned()
}
fn line(from: &mut impl BufRead) -> String {
    let mut s = String::new();
    from.read_line(&mut s).unwrap();
    s.trim_end().into()
}

/// carTerm has asked something and quit: no crash, and no report of one.
#[test]
fn whoever_asked_has_gone() {
    let (gone, out) = std::io::pipe().unwrap();
    drop(gone);
    assert_eq!(Command::new(PROGRAM).arg("probe").env("HOME", "/nowhere").stdout(out).status().unwrap().code(), Some(0));
}

#[test]
fn all_of_it() {
    // Whoever waits for something that does not come does not wait for ever.
    thread::spawn(|| { thread::sleep(Duration::from_secs(40)); eprintln!("stands still"); std::process::abort() });
    let t = There::new();

    // Who may come.
    let (status, said, _) = t.asked(&["who"], "");
    assert!(status == 0 && said.contains(r#""paired":false"#) && said.contains(r#""id":""#) && said.contains(r#""server":"#), "{said}");
    assert_eq!((t.asked(&["list"], "").0, t.asked(&["pair", "123456", "Mac", MAC], "")), (254, (1, "none\n".into(), String::new())));
    t.shows("123456");
    assert_eq!(t.asked(&["pair", "111111", "Mac", MAC], ""), (1, "wrong\n".into(), String::new()));
    assert_eq!(t.asked(&["pair", "123456", "Mac", MAC], ""), (0, String::new(), String::new()));
    assert!(t.asked(&["who"], "").1.contains(r#""paired":true"#));
    // Once more, it is still one.
    t.shows("654321");
    assert_eq!(t.asked(&["pair", "654321", "Mac", MAC], "").0, 0);
    let (_, page, _) = t.asked(&["page"], "");
    assert!(page.matches(r#""name":"Mac""#).count() == 1 && page.contains(&format!(r#""here":["{MAC}"]"#)), "{page}");

    // What is run there: as if they had logged in.
    let home = t.home.to_string_lossy().into_owned();
    assert_eq!(t.asked(&["exec", "echo $HOME $PATH; pwd; cat; echo no >&2; exit 7"], "typed"), (7, format!("{home} /usr/bin:/bin\n{home}\ntyped"), "no\n".into()));
    let (_, probe, _) = t.asked(&["probe"], "");
    assert!(["system macos\n", "\nbuild ", "\nid ", "\nsince 1", "\nterminals []\n"].iter().all(|w| probe.contains(w)), "{probe}");
    let hello = [&5u32.to_be_bytes()[..], &[1, 0, 0, 0, 3]].concat();
    let mut files = t.command(&["files"]).spawn().unwrap();
    files.stdin.take().unwrap().write_all(&hello).unwrap();
    assert_eq!(files.wait_with_output().unwrap().stdout[4..9], [2, 0, 0, 0, 3]);

    // The line that says what there is; and a terminal.
    let (mut watch, mut says) = t.starts(&["watch"]);
    assert_eq!([line(&mut says), line(&mut says)], ["on macos", "terminals []"]);
    let id = "11111111-1111-4111-8111-111111111111";
    let its = format!("{home}/my proj");
    let (mut shell, mut out) = t.starts(&["shell", id, "in", &its, "run", "echo $LC_CARTERM_SESSION; exec cat"]);
    // For this Mac's service, that it looks out for the others.
    let first = "\x1b]6973;carterm-front=\x07";
    assert_eq!([until(&mut out, "\u{7}"), until(&mut out, "\u{7}")], [first, "\x1b]6973;carterm-again=new\x07"]);
    assert!(until(&mut out, "\r\n").contains(id));
    let front = until(&mut out, "\u{7}");
    assert!(front.contains(&format!("\x1b]6973;carterm-front={its}\tcat\t")), "{front:?}");
    let there = line(&mut says);
    assert!(there.contains(id) && there.contains(r#""shown":true"#), "{there}");
    // What a device asks that Mac about it.
    let past = |id: &str| t.asked(&["passed", &format!(r#"{{"t":"past","n":7,"tab":"{id}"}}"#)], "");
    assert_eq!([past(id), past(MAC)], [(0, r#"{"n":7,"t":"past"}"#.into(), String::new()), (0, String::new(), String::new())]);
    // It stays when we go, and we come back to it.
    shell.kill().unwrap();
    assert!(line(&mut says).contains(r#""shown":false"#));
    let (mut shell, mut out) = t.starts(&["shell", id, "again"]);
    assert_eq!(until(&mut out, "\u{7}"), first);
    assert!(!until(&mut out, "\u{7}").contains("none"));
    // The connection breaks: the same goes on, with what was typed meanwhile.
    assert!(line(&mut says).contains(r#""shown":true"#));
    t.way.breaks();
    assert!(line(&mut says).starts_with("off "));
    let mut typed = shell.stdin.take().unwrap();
    typed.write_all(b"meanwhile\n").unwrap();
    until(&mut out, "meanwhile\r\n");
    assert_eq!(line(&mut says), "on macos");
    typed.write_all(b"\x04").unwrap();
    assert_eq!(shell.wait().unwrap().code(), Some(0));
    while line(&mut says) != "terminals []" {}

    // What a program asks has one answer: ours when we show it, also as it starts; and what was
    // answered there while the connection was broken we are not asked again.
    let asks = "stty raw -echo; printf '\\033[c'; a=$(dd bs=1 count=5 2>/dev/null); stty sane; echo \"$a\" | cat -v";
    let (mut shell, mut out) = t.starts(&["shell", "22222222-2222-4222-8222-222222222222", "run", &format!("{asks}; read x; sleep 0.3; {asks}; read x")]);
    let mut typed = shell.stdin.take().unwrap();
    until(&mut out, "\x1b[c");
    typed.write_all(b"ours!").unwrap();
    until(&mut out, "ours!\r\n");
    typed.write_all(b"\n").unwrap();
    until(&mut out, "\r\n");
    t.way.breaks();
    let past = until(&mut out, "\u{7}");
    assert!(past.starts_with("\x1b]6973;carterm-again=") && !past.contains("new"), "{past:?}");
    typed.write_all(b"\n").unwrap();
    let mut rest = vec![];
    out.read_to_end(&mut rest).unwrap();
    assert!(!rest.windows(3).any(|w| w == b"\x1b[c"));
    assert_eq!(shell.wait().unwrap().code(), Some(0));
    while line(&mut says) != "terminals []" {}

    // A machine that was written into its list by hand, while no device looks at its page.
    fs::create_dir_all(t.home.join(".config/carterm")).unwrap();
    fs::write(t.home.join(".config/carterm/hosts.json"), r#"{ "late": { "hostName": "127.0.0.1", "port": 1 } }"#).unwrap();
    let (mut shell, mut out) = t.starts(&["shell", "33333333-3333-4333-8333-333333333333", "to", "late"]);
    let typed = shell.stdin.take();
    until(&mut out, "port 1: Connection refused");
    until(&mut out, "\n");
    assert_eq!(shell.wait().unwrap().code(), Some(255));
    drop(typed);

    // Programs that listen there.
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    thread::spawn(move || for mut s in l.incoming().flatten() {
        let mut b = String::new();
        s.read_to_string(&mut b).unwrap();
        s.write_all(b.to_uppercase().as_bytes()).unwrap();
    });
    let (mut way, mut says_way) = t.starts(&["forward", &format!("0:localhost:{port}")]);
    let own = line(&mut says_way).strip_prefix("on ").unwrap().to_string();
    let mut s = TcpStream::connect(format!("127.0.0.1:{own}")).unwrap();
    s.write_all("ab".repeat(200_000).as_bytes()).unwrap();
    s.shutdown(std::net::Shutdown::Write).unwrap();
    let mut back = String::new();
    s.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    s.read_to_string(&mut back).unwrap();
    assert!(back == "AB".repeat(200_000));
    drop(way.stdin.take());
    assert_eq!(way.wait().unwrap().code(), Some(0));
    // The same from a socket, for this Mac's service.
    let door = t.home.join("door").to_string_lossy().into_owned();
    let (mut way, mut says_way) = t.starts(&["forward", &format!("{door}:localhost:{port}")]);
    assert_eq!(line(&mut says_way), format!("on {door}"));
    let ask = || {
        let (mut s, mut b) = (UnixStream::connect(&door).unwrap(), String::new());
        let _ = (s.write_all(b"abc"), s.shutdown(std::net::Shutdown::Write), s.read_to_string(&mut b));
        b
    };
    assert_eq!(ask(), "ABC");
    assert!(t.asked(&["listeners"], "").1.contains(&port.to_string()));

    // No longer: the line is cut, and nothing is left on either side.
    assert_eq!(t.asked(&["forget"], "").0, 0);
    assert_eq!((ask(), way.wait().unwrap().code()), (String::new(), Some(254)));
    assert!(line(&mut says).starts_with("off ") && line(&mut says) == "unpaired");
    drop(watch.stdin.take());
    assert_eq!(watch.wait().unwrap().code(), Some(0));
    assert_eq!(t.asked(&["list"], "").0, 254);
    // Nobody there, and none but this machine without TLS.
    let ends = |a: &str| Command::new(PROGRAM).args(["at", a, "list"]).env("CARTERM_KEY", "x").stderr(Stdio::null()).status().unwrap().code().unwrap();
    assert_eq!([ends("http://127.0.0.1:1"), ends("http://example.org")], [255, 1]);
}
