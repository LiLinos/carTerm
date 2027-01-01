//! Two services of one network (technical-design.md §23.14): both are the program itself, each in
//! a home folder of the test's, reaching each other by their pages' ports on this machine.
#![cfg(unix)]
use serde_json::{Value, json};
use std::io::{Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};
use std::{fs, thread};

const PROGRAM: &str = env!("CARGO_BIN_EXE_carterm-service");
const PHONE: &str = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEUxh3PYDg0ZP6oIqSbL2B5lUu7c7Ss4VQdmQHGIgBtl5WKPCuJWdUTCTAU9u2ZxcZDErXmmIgxdT0O2LOX6qkU=";

struct One {
    home: PathBuf,
    service: Option<Child>,
    /// Of its page.
    port: std::cell::Cell<u16>,
}
impl Drop for One {
    fn drop(&mut self) {
        self.ends();
        let _ = fs::remove_dir_all(&self.home);
    }
}
impl One {
    fn new(name: &str) -> One {
        let one = One::bare(name);
        one.page();
        one
    }
    /// Without a page yet: as carTerm's own service on a Mac that gives none out.
    fn bare(name: &str) -> One {
        let home = PathBuf::from(format!("/tmp/ct-{:x}-{name}", std::process::id()));
        fs::create_dir_all(home.join(".carterm/server")).unwrap();
        let mut one = One { home: fs::canonicalize(home).unwrap(), service: None, port: Default::default() };
        one.starts();
        one
    }
    /// As `carterm-service page on` has it on a server, without what that looks for there.
    fn page(&self) {
        let said = self.ask(json!({ "t": "page", "page": "/nowhere", "tailscale": null, "env": { "HOME": self.home, "USER": "me", "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin" }, "shell": { "argv": ["/bin/sh"], "cwd": self.home } }));
        assert!(said["port"].as_u64().is_some_and(|p| p > 0), "{said}");
        self.port.set(said["port"].as_u64().unwrap() as u16);
    }
    /// Where its page is, before the services say that to each other.
    fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port.get())
    }
    /// A line that stays, as carTerm has one: a service without a page ends when nobody is there.
    fn line(&self) -> UnixStream {
        let mut its = UnixStream::connect(self.socket()).unwrap();
        let q = json!({ "t": "members", "watch": true }).to_string();
        its.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
        its
    }
    fn socket(&self) -> PathBuf {
        self.home.join(".carterm/server/service")
    }
    fn starts(&mut self) {
        let _ = fs::remove_file(self.socket());
        let listener = UnixListener::bind(self.socket()).unwrap();
        let fd = listener.as_raw_fd();
        let mut c = Command::new(PROGRAM);
        c.env_clear().env("HOME", &self.home).env("USER", "me").env("PATH", "/usr/bin:/bin").env("CARTERM_NEAR", "1").stdin(Stdio::null()).stderr(Stdio::null());
        // As its descriptor 3, which it may have here too.
        unsafe { c.pre_exec(move || { if fd == 3 { libc::fcntl(3, libc::F_SETFD, 0) } else { libc::dup2(fd, 3) }; Ok(()) }) };
        self.service = Some(c.spawn().unwrap());
    }
    fn ends(&mut self) {
        if let Some(mut s) = self.service.take() {
            let _ = s.kill();
            let _ = s.wait();
        }
    }
    /// What it answers, after its greeting.
    fn ask(&self, q: Value) -> Value {
        let mut its = UnixStream::connect(self.socket()).unwrap();
        its.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        let q = q.to_string();
        its.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
        loop {
            let mut head = [0; 5];
            its.read_exact(&mut head).unwrap();
            let mut b = vec![0; u32::from_be_bytes(head[..4].try_into().unwrap()) as usize - 1];
            its.read_exact(&mut b).unwrap();
            let v: Value = serde_json::from_slice(&b).unwrap();
            if v["t"] != "hello" {
                return v;
            }
        }
    }
    fn members(&self) -> Value {
        self.ask(json!({ "t": "members" }))
    }
    fn names(&self) -> Vec<String> {
        let m = self.members();
        m["services"].as_array().into_iter().chain(m["devices"].as_array()).flatten().map(|m| m["name"].as_str().unwrap_or("?").to_string()).collect()
    }
}
/// Within a few seconds.
fn comes(what: &str, mut is: impl FnMut() -> bool) -> f64 {
    let began = Instant::now();
    while !is() {
        assert!(began.elapsed() < Duration::from_secs(15), "it does not come: {what}");
        thread::sleep(Duration::from_millis(50));
    }
    began.elapsed().as_secs_f64()
}

#[test]
fn two_services_of_one_network() {
    let (a, mut b) = (One::new("a"), One::new("b"));
    let (ma, mb) = (a.members(), b.members());
    assert_eq!((ma["standing"].as_str(), ma["services"].as_array().map(Vec::len)), (Some("alone"), Some(0)));
    let (ida, idb) = (ma["id"].as_str().unwrap().to_string(), mb["id"].as_str().unwrap().to_string());
    // The user adds b where a is; b begins with a's list.
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": idb, "name": "b" }));
    assert_eq!(said["standing"], "member", "{said}");
    assert_eq!(b.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
    // Each comes to know where the other is, over a line of their own, and that it is there.
    let url = |m: &Value, id: &str| m["services"].as_array().unwrap().iter().find(|s| s["id"] == id).and_then(|s| s["url"].as_str().map(String::from)).unwrap_or_default();
    let took = comes("their addresses", || url(&a.members(), &idb).starts_with("http://127.0.0.1:") && url(&b.members(), &ida).starts_with("http://127.0.0.1:"));
    comes("each other", || a.members()["known"][&idb]["here"] == true && b.members()["known"][&ida]["here"] == true);
    eprintln!("linked after {took:.1} s");
    // A device that one lets in is known to the other; taken away by that one, it is gone from both.
    let phone = "3F2504E0-4F89-41D3-9A0C-0305E82C3301";
    a.ask(json!({ "t": "admit", "key": PHONE, "id": phone, "name": "iPhone" }));
    comes("the phone", || b.names().contains(&"iPhone".to_string()));
    b.ask(json!({ "t": "expel", "key": PHONE }));
    comes("that it is gone", || !a.names().contains(&"iPhone".to_string()));
    // One of them ends: the other knows at once. It comes back as what it was, and is there again.
    b.ends();
    comes("that it is away", || a.members()["known"][&idb]["here"] == false);
    b.starts();
    assert_eq!(b.members()["standing"], "member");
    let took = comes("that it is back", || a.members()["known"][&idb]["here"] == true);
    eprintln!("back after {took:.1} s");
    // Taken away, it hears of it and is by itself.
    a.ask(json!({ "t": "expel", "key": mb["key"] }));
    comes("that it was taken away", || b.members()["standing"] != "member");
    assert_eq!(a.members()["services"].as_array().map(Vec::len), Some(1));
}

/// One lets the other in before it gives out a page, and opens its page later. Where a service
/// is, is in what it says of itself, and that goes over the lines: without one, neither comes to
/// know the other's address. carTerm takes the records of each to the other (`Linked.link`).
#[test]
fn records_that_carterm_carries() {
    let (a, b) = (One::bare("g"), One::new("h"));
    let _carterm = a.line();
    let ida = "0A1B2C3D-0000-4000-8000-00000000000A";
    a.ask(json!({ "t": "me", "id": ida, "name": "g", "mark": "", "version": "0.22.0" }));
    let mb = b.members();
    let idb = mb["id"].as_str().unwrap().to_string();
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": idb, "name": "h" }));
    // What the one that joins answers has its own records: its address among them.
    let theirs = b.ask(json!({ "t": "join", "records": said["records"] }));
    assert!(theirs["records"].as_array().is_some_and(|r| r.iter().any(|e| e["what"] == "said" && e["url"].as_str().is_some_and(|u| u.starts_with("http://127.0.0.1:")))), "{theirs}");
    a.page();
    let url = |m: &Value, id: &str| m["services"].as_array().unwrap().iter().find(|s| s["id"] == id).and_then(|s| s["url"].as_str().map(String::from)).unwrap_or_default();
    comes("its own address", || url(&a.members(), ida).starts_with("http://127.0.0.1:"));
    // Nobody has carried anything since: each knows only where it is itself.
    thread::sleep(Duration::from_secs(3));
    assert_eq!((url(&a.members(), &idb), url(&b.members(), ida)), (String::new(), String::new()));
    // carTerm, connected to both: all of a's to b, and what b answers back to a.
    let mine = a.ask(json!({ "t": "members", "records": true }));
    assert!(mine["records"].as_array().is_some_and(|r| !r.is_empty()) && a.members()["records"].is_null(), "{mine}");
    let theirs = b.ask(json!({ "t": "join", "records": mine["records"] }));
    assert_eq!(a.ask(json!({ "t": "join", "records": theirs["records"] }))["standing"], "member");
    let took = comes("each other", || a.members()["known"][&idb]["here"] == true && b.members()["known"][ida]["here"] == true);
    eprintln!("found each other {took:.1} s after the records were carried");
    // Each says which version it is, on a Mac as carTerm told it; one that does not know says nothing.
    assert_eq!((&b.members()["known"][ida]["version"], &a.members()["known"][&idb]["version"]), (&json!("0.22.0"), &Value::Null));
}

/// The machines of both are one list (§23.14, step 3, `machines.rs`): each has its own
/// hosts.json, and what is changed in one is changed in the other over their line.
#[test]
fn machines_of_one_network() {
    let (a, b) = (One::new("m"), One::new("n"));
    let file = |o: &One| o.home.join(".config/carterm/hosts.json");
    let write = |o: &One, v: Value| { fs::create_dir_all(o.home.join(".config/carterm")).unwrap(); fs::write(file(o), v.to_string()).unwrap() };
    let read = |o: &One| fs::read_to_string(file(o)).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).unwrap_or_default();
    // As when a hand has changed the file: the next one who asks finds it.
    let look = |o: &One| o.ask(json!({ "t": "machines", "theirs": { "items": {} } }));
    write(&a, json!({ "nas": { "hostName": "10.0.0.1", "identityFile": "~/.ssh/id" }, "web": { "hostName": "10.0.0.2", "color": "red", "theme": "dracula" } }));
    write(&b, json!({ "nas": { "hostName": "192.168.1.5" }, "gpu": { "hostName": "10.0.0.3", "user": "ml" } }));
    // What each is called.
    for (o, name) in [(&a, "m"), (&b, "n")] {
        fs::write(o.home.join(".config/carterm/settings.json"), json!({ "name": name }).to_string()).unwrap();
        look(o);
    }
    let (ma, mb) = (a.members(), b.members());
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": mb["id"], "name": "n" }));
    assert_eq!(b.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
    let names = |o: &One| read(o).as_object().map(|m| m.keys().cloned().collect::<Vec<_>>()).unwrap_or_default();
    // Two of one name that are two machines both stay; the one that came gives the name.
    let took = comes("one list", || names(&a) == ["gpu", "nas", "nas@n", "web"] && names(&b) == names(&a));
    eprintln!("one list after {took:.1} s");
    let (fa, fb) = (read(&a), read(&b));
    assert_eq!(fa["nas"], json!({ "hostName": "10.0.0.1", "identityFile": "~/.ssh/id" }));
    assert_eq!(fb["nas"], json!({ "hostName": "10.0.0.1", "user": "me" }));
    assert_eq!(fb["nas@n"], json!({ "hostName": "192.168.1.5" }));
    // Who logs in is said to the other, and how it looks on one screen is not.
    assert_eq!((&fb["web"], &fa["gpu"]), (&json!({ "hostName": "10.0.0.2", "user": "me", "color": "red" }), &json!({ "hostName": "10.0.0.3", "user": "ml" })));
    // Changed by hand on one, deleted on the other.
    write(&a, { let mut v = read(&a); v["gpu"]["remoteCommand"] = "htop".into(); v });
    write(&b, { let mut v = read(&b); v.as_object_mut().unwrap().remove("web"); v });
    look(&a);
    look(&b);
    comes("what was changed", || read(&b)["gpu"]["remoteCommand"] == "htop" && !names(&a).contains(&"web".to_string()));
    assert_eq!(read(&a)["nas"]["identityFile"], "~/.ssh/id");
    // carTerm's own list, on a Mac: said to its service, which says what it is to be.
    if cfg!(target_os = "macos") {
        let c = One::bare("o");
        let _carterm = c.line();
        c.ask(json!({ "t": "me", "id": "0A1B2C3D-0000-4000-8000-00000000000C", "name": "o", "mark": "" }));
        let mc = c.members();
        let said = a.ask(json!({ "t": "admit", "key": mc["key"], "service": true, "id": mc["id"], "name": "o" }));
        assert_eq!(c.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
        let mine = json!({ "list": { "mac-only": { "hostName": "10.0.0.9", "user": "me" } } });
        let first = c.ask(json!({ "t": "machines", "said": mine }));
        assert_eq!(first["list"].as_object().map(|l| l.keys().cloned().collect::<Vec<_>>()), Some(vec!["mac-only".to_string()]), "{first}");
        // It has no page, so nobody has a line to it: carTerm carries what each has to the other.
        let theirs = a.ask(json!({ "t": "machines", "theirs": first["state"] }));
        let second = c.ask(json!({ "t": "machines", "said": mine, "seen": first["mark"], "theirs": theirs["state"] }));
        assert_eq!(second["list"].as_object().map(|l| l.keys().cloned().collect::<Vec<_>>()), Some(["gpu", "mac-only", "nas", "nas@n"].map(String::from).to_vec()), "{second}");
        assert_eq!(second["list"]["gpu"]["remoteCommand"], "htop");
        comes("the Mac's machine", || names(&b).contains(&"mac-only".to_string()) && names(&a).contains(&"mac-only".to_string()));
        // What the machines are called there, by which each is.
        assert_eq!(theirs["names"][second["borns"]["gpu"].as_str().unwrap()], "gpu");
    }
    // Taken away, one is by itself: its list stays as it is, and is no longer told.
    a.ask(json!({ "t": "expel", "key": mb["key"] }));
    comes("that it was taken away", || b.members()["standing"] != "member");
    assert!(!b.home.join(".carterm/server/service.machines").exists() && names(&b).contains(&"gpu".to_string()));
    let _ = ma;
}

/// Taken away from its machine (`carterm-service remove`), a service of a network leaves no
/// file of its own there: also not what it kept of the network's machines.
#[test]
fn removed_it_leaves_nothing() {
    // Only where the folder of the command line is the one of this test (`shell::folder`: by
    // the host's name, which a Mac does not say).
    if !cfg!(target_os = "macos") {
        return;
    }
    let (a, b) = (One::new("r"), One::new("s"));
    fs::create_dir_all(a.home.join(".config/carterm")).unwrap();
    fs::write(a.home.join(".config/carterm/hosts.json"), json!({ "nas": { "hostName": "10.0.0.1" } }).to_string()).unwrap();
    let mb = b.members();
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": mb["id"], "name": "s" }));
    assert_eq!(b.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
    let ours = a.home.join(".carterm");
    comes("what it keeps of the machines", || ours.join("server/service.machines").exists());
    // Never the table of whoever runs the test.
    let bin = a.home.join("bin");
    fs::create_dir_all(&bin).unwrap();
    fs::write(bin.join("crontab"), "#!/bin/sh\necho 'no crontab for me' >&2\nexit 1\n").unwrap();
    fs::set_permissions(bin.join("crontab"), std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
    let done = Command::new(PROGRAM).arg("remove").env_clear().env("HOME", &a.home).env("USER", "me").env("PATH", format!("{}:/usr/bin:/bin", bin.display())).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status().unwrap();
    assert!(done.success(), "{done}");
    fn all(dir: &std::path::Path, found: &mut Vec<String>) {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            found.push(e.path().display().to_string());
            all(&e.path(), found);
        }
    }
    let mut left = vec![];
    all(&ours, &mut left);
    assert!(left.is_empty() && !ours.exists(), "{left:?}");
}

/// One of them keeps a tab on another machine; the other takes it over, and the first lets go.
#[test]
fn a_tab_goes_from_one_to_the_other() {
    let (a, b) = (One::new("c"), One::new("d"));
    let (ma, mb) = (a.members(), b.members());
    let (ida, idb) = (ma["id"].as_str().unwrap().to_string(), mb["id"].as_str().unwrap().to_string());
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": idb, "name": "d" }));
    assert_eq!(b.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
    // A machine that only the first one has in its list, and where nobody answers.
    fs::create_dir_all(a.home.join(".config/carterm")).unwrap();
    fs::write(a.home.join(".config/carterm/hosts.json"), r#"{ "box": { "hostName": "127.0.0.1", "port": 9, "user": "me", "tmuxSession": "work" } }"#).unwrap();
    let tab = "3f2504e0-4f89-41d3-9a0c-0305e82c3302";
    assert_eq!(a.ask(json!({ "t": "new", "id": tab, "host": "box", "cols": 80, "rows": 24, "width": 800, "height": 480 }))["t"], "done");
    let of = |m: &Value, id: &str| m["known"][id]["tabs"].as_array().into_iter().flatten().find(|t| t["id"] == tab).cloned();
    // The other one hears of it: where it is, what its program hangs on, and the way there.
    let mut its = Value::Null;
    comes("the tab", || { its = of(&b.members(), &ida).unwrap_or_default(); !its.is_null() });
    assert_eq!((its["host"].as_str(), its["hangs"].as_str(), its["entry"]["hostName"].as_str(), its["times"].as_u64()), (Some("box"), Some("tmux"), Some("127.0.0.1"), None), "{its}");
    // It takes the tab: the machine comes into its list, and the first one lets go.
    assert_eq!(b.ask(json!({ "t": "adopt", "tab": tab, "from": ida, "its": its, "text": "from c" }))["t"], "done");
    let took = comes("that it has it", || of(&a.members(), &idb).is_some_and(|t| t["times"] == 1 && t["hangs"] == "tmux"));
    comes("that the first lets go", || of(&b.members(), &ida).is_none());
    eprintln!("handed over after {took:.1} s");
    let theirs = fs::read_to_string(b.home.join(".config/carterm/hosts.json")).unwrap();
    assert!(theirs.contains("\"box\"") && theirs.contains("\"work\""), "{theirs}");
    // Asked again, it is the same tab. One of the service's own machine stays where it is.
    assert_eq!(b.ask(json!({ "t": "adopt", "tab": tab, "from": ida, "its": its }))["t"], "done");
    assert_eq!(b.ask(json!({ "t": "adopt", "tab": "3f2504e0-4f89-41d3-9a0c-0305e82c3303", "from": ida, "its": { "title": "sh" } }))["why"], "here");
    // Back again: it counts on.
    let mut its = of(&a.members(), &idb).unwrap();
    its["entry"] = Value::Null;
    assert_eq!(a.ask(json!({ "t": "adopt", "tab": tab, "from": idb, "its": its }))["t"], "done");
    comes("that it is back", || of(&b.members(), &ida).is_some_and(|t| t["times"] == 2) && of(&a.members(), &idb).is_none());
}

/// One request to a page's port: the status, the headers in small letters, what it says.
fn http(url: &str, method: &str, path: &str, headers: &[(&str, &str)], body: &str) -> (u16, String, Value) {
    let host = url.strip_prefix("http://").unwrap();
    let mut s = std::net::TcpStream::connect(host).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let more: String = headers.iter().map(|(k, v)| format!("{k}: {v}\r\n")).collect();
    write!(s, "{method} {path} HTTP/1.1\r\nHost: {host}\r\nContent-Length: {}\r\n{more}\r\n{body}", body.len()).unwrap();
    let (mut all, mut one) = (vec![], [0; 4096]);
    let cut = loop {
        if let Some(i) = all.windows(4).position(|w| w == b"\r\n\r\n") {
            break i;
        }
        let n = s.read(&mut one).unwrap();
        assert!(n > 0, "it says nothing to {method} {path}");
        all.extend_from_slice(&one[..n]);
    };
    let head = String::from_utf8_lossy(&all[..cut]).to_lowercase();
    let long: usize = head.lines().find_map(|l| l.strip_prefix("content-length: ")).and_then(|l| l.parse().ok()).unwrap_or(0);
    while all.len() < cut + 4 + long {
        let n = s.read(&mut one).unwrap();
        assert!(n > 0);
        all.extend_from_slice(&one[..n]);
    }
    let status = head.split(' ').nth(1).and_then(|c| c.parse().ok()).unwrap_or(0);
    (status, head, serde_json::from_slice(&all[cut + 4..]).unwrap_or(Value::Null))
}
/// A page's line to a service, with its pass: what the service says on it.
struct Heard {
    line: std::net::TcpStream,
    kept: Vec<u8>,
}
impl Heard {
    fn new(url: &str, origin: &str, pass: &str) -> Heard {
        let host = url.strip_prefix("http://").unwrap();
        let mut line = std::net::TcpStream::connect(host).unwrap();
        line.set_read_timeout(Some(Duration::from_millis(200))).unwrap();
        write!(line, "GET /ws HTTP/1.1\r\nHost: {host}\r\nOrigin: {origin}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Protocol: carterm, {pass}\r\n\r\n").unwrap();
        let (mut h, began) = (Heard { line, kept: vec![] }, Instant::now());
        let cut = loop {
            if let Some(i) = h.kept.windows(4).position(|w| w == b"\r\n\r\n") {
                break i;
            }
            assert!(began.elapsed() < Duration::from_secs(10), "no line for the page");
            h.more();
        };
        assert!(h.kept.starts_with(b"HTTP/1.1 101"), "{}", String::from_utf8_lossy(&h.kept[..cut]));
        h.kept.drain(..cut + 4);
        h
    }
    fn more(&mut self) {
        let mut one = [0; 4096];
        if let Ok(n) = self.line.read(&mut one) {
            self.kept.extend_from_slice(&one[..n]);
        }
    }
    /// How long until it says something for which that holds. A service masks nothing: a frame
    /// is its kind, its length, and what it carries.
    fn comes(&mut self, what: &str, is: impl Fn(&Value) -> bool) -> f64 {
        let began = Instant::now();
        loop {
            let k = &self.kept;
            let whole = match k.get(1).map(|n| (n & 127) as usize) {
                Some(126) if k.len() >= 4 => Some((4, u16::from_be_bytes([k[2], k[3]]) as usize)),
                Some(127) if k.len() >= 10 => Some((10, u64::from_be_bytes(k[2..10].try_into().unwrap()) as usize)),
                Some(n) if n < 126 => Some((2, n)),
                _ => None,
            };
            if let Some((head, long)) = whole.filter(|(head, long)| k.len() >= head + long) {
                let said: Value = if k[0] & 15 == 1 { serde_json::from_slice(&k[head..head + long]).unwrap_or(Value::Null) } else { Value::Null };
                self.kept.drain(..head + long);
                if is(&said) {
                    return began.elapsed().as_secs_f64();
                }
                continue;
            }
            assert!(began.elapsed() < Duration::from_secs(15), "the page does not hear: {what}");
            self.more();
        }
    }
    /// What it answers to a question of the page. A browser masks what it sends.
    fn asks(&mut self, q: Value) -> Value {
        let (text, mask) = (q.to_string().into_bytes(), [7u8, 11, 13, 17]);
        let mut frame = vec![0x81];
        match text.len() {
            n @ ..126 => frame.push(0x80 | n as u8),
            n @ ..65536 => frame.extend([&[0x80 | 126][..], &(n as u16).to_be_bytes()].concat()),
            n => frame.extend([&[0x80 | 127][..], &(n as u64).to_be_bytes()].concat()),
        }
        frame.extend(mask);
        frame.extend(text.iter().enumerate().map(|(i, b)| b ^ mask[i & 3]));
        self.line.write_all(&frame).unwrap();
        let got = std::cell::RefCell::new(Value::Null);
        self.comes(&format!("an answer to {}", q["t"]), |m| {
            let is = m["t"] == q["t"] && m["n"] == q["n"];
            if is {
                *got.borrow_mut() = m.clone();
            }
            is
        });
        got.into_inner()
    }
}

/// A device's key, as its browser has one: what `ssh-keygen` makes and signs with.
struct Key {
    file: PathBuf,
    line: String,
}
impl Key {
    fn new(at: &One, name: &str) -> Key {
        let file = at.home.join(name);
        assert!(Command::new("ssh-keygen").args(["-q", "-t", "ecdsa", "-b", "256", "-N", "", "-C", "", "-f"]).arg(&file).status().unwrap().success());
        let line = fs::read_to_string(file.with_extension("pub")).unwrap().split(' ').take(2).collect::<Vec<_>>().join(" ");
        Key { file, line }
    }
    /// One line, as the page sends it.
    fn sign(&self, text: &str) -> String {
        let mut c = Command::new("ssh-keygen").args(["-q", "-Y", "sign", "-n", "carterm-link", "-f"]).arg(&self.file).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().unwrap();
        c.stdin.take().unwrap().write_all(text.as_bytes()).unwrap();
        let out = String::from_utf8(c.wait_with_output().unwrap().stdout).unwrap();
        out.lines().filter(|l| !l.starts_with("-----")).collect()
    }
}

/// A device shows its key (§23.14): paired where its page is from, it has a pass at the other
/// service, whose answers that page may read; taken away, it has none any more.
#[test]
fn a_device_with_its_key() {
    let (mut a, b) = (One::new("e"), One::new("f"));
    let (ma, mb) = (a.members(), b.members());
    let (ida, idb) = (ma["id"].as_str().unwrap().to_string(), mb["id"].as_str().unwrap().to_string());
    let said = a.ask(json!({ "t": "admit", "key": mb["key"], "service": true, "id": idb, "name": "f" }));
    assert_eq!(b.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
    let url = |m: &Value, id: &str| m["services"].as_array().unwrap().iter().find(|s| s["id"] == id).and_then(|s| s["url"].as_str().map(String::from)).unwrap_or_default();
    comes("their addresses", || url(&a.members(), &idb).starts_with("http://") && url(&b.members(), &ida).starts_with("http://"));
    let (at_a, at_b) = (url(&b.members(), &ida), url(&a.members(), &idb));
    // Paired at a, by the digits and with its key.
    let (key, phone) = (Key::new(&a, "phone"), "3f2504e0-4f89-41d3-9a0c-0305e82c3302");
    a.ask(json!({ "t": "pagecode", "digits": "246810" }));
    let own = [("Origin", at_a.as_str())];
    let (status, _, paired) = http(&at_a, "POST", "/api/pair", &own, &json!({ "code": "246810", "name": "iPhone", "id": phone, "key": key.line }).to_string());
    assert_eq!((status, &paired["paired"], &paired["member"]), (200, &json!(true), &json!(true)), "{paired}");
    comes("the phone at the other one", || b.names().contains(&"iPhone".to_string()));
    // At b it asks who that is, and shows who it is itself.
    let nonce = "00112233445566778899aabbccddeeff";
    let (status, head, greeted) = http(&at_b, "POST", "/api/greet", &own, &json!({ "key": key.line, "nonce": nonce }).to_string());
    assert_eq!(status, 200, "{greeted}");
    assert!(head.contains(&format!("access-control-allow-origin: {at_a}")), "{head}");
    assert_eq!((&greeted["key"], &greeted["id"]), (&mb["key"], &json!(idb)));
    let (its_key, its_nonce) = (greeted["key"].as_str().unwrap(), greeted["nonce"].as_str().unwrap());
    let text = format!("carterm-link pass\n{its_nonce}\n{its_key}\n{}\n", key.line);
    // Another one's signature is none; neither is this one's a second time.
    let stranger = Key::new(&a, "stranger");
    let pass = |sig: String, with: &Key| http(&at_b, "POST", "/api/pass", &own, &json!({ "key": with.line, "nonce": its_nonce, "sig": sig }).to_string());
    assert_eq!(pass(stranger.sign(&text), &key).0, 403);
    let (_, _, greeted) = http(&at_b, "POST", "/api/greet", &own, &json!({ "key": key.line, "nonce": nonce }).to_string());
    let its_nonce = greeted["nonce"].as_str().unwrap();
    let text = format!("carterm-link pass\n{its_nonce}\n{its_key}\n{}\n", key.line);
    let pass = |sig: String, with: &Key| http(&at_b, "POST", "/api/pass", &own, &json!({ "key": with.line, "nonce": its_nonce, "sig": sig }).to_string());
    let (status, _, passed) = pass(key.sign(&text), &key);
    assert_eq!((status, &passed["id"]), (200, &json!(phone)), "{passed}");
    assert_eq!(pass(key.sign(&text), &key).0, 403, "a nonce is good once");
    // With the pass it is a device there: that page may read the answer, another site's page may not.
    let word = format!("Bearer {}", passed["pass"].as_str().unwrap());
    let (status, head, session) = http(&at_b, "GET", "/api/session", &[("Origin", &at_a), ("Authorization", &word)], "");
    assert_eq!((status, &session["paired"], &session["id"]), (200, &json!(true), &json!(idb)), "{session}");
    assert!(head.contains(&format!("access-control-allow-origin: {at_a}")), "{head}");
    let (_, head, _) = http(&at_b, "GET", "/api/session", &[("Origin", "https://elsewhere.example"), ("Authorization", &word)], "");
    assert!(!head.contains("access-control-allow-origin"), "{head}");
    // A line for what its tabs show, by the pass in the only place a page can put it.
    let line = |pass: &str| http(&at_b, "GET", "/ws", &[("Origin", &at_a), ("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Version", "13"), ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="), ("Sec-WebSocket-Protocol", &format!("carterm, {pass}"))], "").0;
    assert_eq!((line(passed["pass"].as_str().unwrap()), line("0123456789abcdef0123456789abcdef")), (101, 401));
    // On such a line the page hears at once when another service goes away, and when it is back:
    // it need not wait for its own next try to go there again.
    let mut page = Heard::new(&at_b, &at_a, passed["pass"].as_str().unwrap());
    let its = ida.as_str();
    let other = |here: bool| move |m: &Value| m["t"] == "members" && m["known"][its]["here"] == here;
    page.comes("who is there", other(true));
    a.ends();
    let away = page.comes("that the other one is away", other(false));
    a.starts();
    let back = page.comes("that the other one is back", other(true));
    eprintln!("a page hears that another service is away after {away:.1} s, that it is back after {back:.1} s");
    // Whoever is no member is told so, and is none with a key of its own.
    let (status, _, why) = http(&at_b, "POST", "/api/greet", &own, &json!({ "key": stranger.line, "nonce": nonce }).to_string());
    assert!(status == 403 || why["nonce"].as_str().is_some_and(|n| pass_of(&at_b, &own, &stranger, n, its_key) == 403), "{status} {why}");
    // Taken away where it was paired: its pass is worth nothing at the other one, and it gets no new one.
    a.ask(json!({ "t": "expel", "key": key.line }));
    comes("that its pass is void", || http(&at_b, "GET", "/api/session", &[("Origin", &at_a), ("Authorization", &word)], "").2["paired"] == false);
    let (_, _, greeted) = http(&at_b, "POST", "/api/greet", &own, &json!({ "key": key.line, "nonce": nonce }).to_string());
    if let Some(n) = greeted["nonce"].as_str() {
        let text = format!("carterm-link pass\n{n}\n{its_key}\n{}\n", key.line);
        let (status, _, why) = http(&at_b, "POST", "/api/pass", &own, &json!({ "key": key.line, "nonce": n, "sig": key.sign(&text) }).to_string());
        assert_eq!((status, &why["error"]), (403, &json!("removed")), "{why}");
        assert!(why["records"].as_array().is_some_and(|r| !r.is_empty()), "{why}");
    }
}
/// A page brings another service into the network, and takes it out again (§23.14). The page is
/// no device of the other one: for the digits that are shown there, that one says who it is and
/// gives a ticket; the page's own service lets it in; with the ticket it takes that one's list.
#[test]
fn a_page_brings_a_service_in() {
    let (a, b) = (One::new("p"), One::new("q"));
    let (at_a, at_b, ma, mb) = (a.url(), b.url(), a.members(), b.members());
    let has = |one: &One, who: &Value| one.members()["services"].as_array().is_some_and(|s| s.iter().any(|m| m["id"] == who["id"]));
    // A device of a's, and its page's line there.
    let (key, phone) = (Key::new(&a, "phone"), "3f2504e0-4f89-41d3-9a0c-0305e82c3302");
    a.ask(json!({ "t": "pagecode", "digits": "246810" }));
    let own = [("Origin", at_a.as_str())];
    let (status, _, paired) = http(&at_a, "POST", "/api/pair", &own, &json!({ "code": "246810", "name": "iPhone", "id": phone, "key": key.line }).to_string());
    assert_eq!(status, 200, "{paired}");
    let (_, _, greeted) = http(&at_a, "POST", "/api/greet", &own, &json!({ "key": key.line, "nonce": "00112233445566778899aabbccddeeff" }).to_string());
    let (its_key, its_nonce) = (greeted["key"].as_str().unwrap(), greeted["nonce"].as_str().unwrap());
    let text = format!("carterm-link pass\n{its_nonce}\n{its_key}\n{}\n", key.line);
    let (status, _, passed) = http(&at_a, "POST", "/api/pass", &own, &json!({ "key": key.line, "nonce": its_nonce, "sig": key.sign(&text) }).to_string());
    assert_eq!(status, 200, "{passed}");
    let mut page = Heard::new(&at_a, &at_a, passed["pass"].as_str().unwrap());
    // The other one answers the page of another place: for this alone, and to anybody.
    let (status, head, _) = http(&at_b, "OPTIONS", "/api/join", &[("Origin", &at_a), ("Access-Control-Request-Method", "POST"), ("Access-Control-Request-Headers", "content-type")], "");
    assert!(status == 204 && head.contains("access-control-allow-origin: *") && head.contains("access-control-allow-headers: content-type"), "{status} {head}");
    let (_, head, _) = http(&at_b, "GET", "/api/session", &own, "");
    assert!(!head.contains("access-control-allow-origin"), "{head}");
    let join = |body: Value| {
        let (status, head, said) = http(&at_b, "POST", "/api/join", &own, &body.to_string());
        assert!(head.contains("access-control-allow-origin: *"), "{head}");
        (status, said)
    };
    // No digits are shown there; then other ones than those shown; then the right ones, once.
    assert_eq!(join(json!({})), (403, json!({ "error": "none" })));
    assert_eq!(join(json!({ "code": "135790" })), (403, json!({ "error": "none" })));
    b.ask(json!({ "t": "pagecode", "digits": "135790" }));
    assert_eq!(join(json!({ "code": "135791" })), (403, json!({ "error": "wrong" })));
    let (status, it) = join(json!({ "code": "135790" }));
    assert_eq!((status, &it["key"], &it["id"], &it["name"], &it["alone"]), (200, &mb["key"], &mb["id"], &mb["name"], &json!(true)), "{it}");
    assert!(it["name"].is_string(), "{it}");
    assert_eq!(join(json!({ "code": "135790" })), (403, json!({ "error": "none" })));
    // Whoever only asks whether carTerm is there leaves the ticket as it is.
    assert_eq!(join(json!({})).0, 403);
    // The page's own service lets it in; with the ticket, which is good once, it takes the list.
    let let_in = page.asks(json!({ "t": "admit", "n": 1, "key": it["key"], "id": it["id"], "name": it["name"] }));
    assert!(let_in["records"].as_array().is_some_and(|r| !r.is_empty()), "{let_in}");
    let (status, joined) = join(json!({ "ticket": it["ticket"], "records": let_in["records"] }));
    assert_eq!(status, 200, "{joined}");
    assert_eq!(join(json!({ "ticket": it["ticket"], "records": let_in["records"] })), (403, json!({ "error": "none" })));
    assert_eq!(page.asks(json!({ "t": "records", "n": 2, "records": joined["records"] }))["why"], Value::Null);
    comes("both know both, and the device", || has(&a, &mb) && has(&b, &ma) && b.names().contains(&"iPhone".to_string()));
    assert_eq!(b.members()["standing"], "member");
    // With others now, its ticket says so: the page goes no further.
    b.ask(json!({ "t": "pagecode", "digits": "135792" }));
    assert_eq!(join(json!({ "code": "135792" })).1["alone"], false);
    // No Tailscale here: nobody is found.
    assert_eq!(page.asks(json!({ "t": "near", "n": 3 }))["near"], json!([]));
    // The page takes it out: it is by itself again, with another key, and comes back only when
    // the user says so.
    assert_eq!(page.asks(json!({ "t": "expel", "n": 4, "key": it["key"], "keep": [] }))["why"], Value::Null);
    comes("it is by itself again", || b.members()["standing"] == "alone" && !has(&a, &mb));
    b.ask(json!({ "t": "pagecode", "digits": "135793" }));
    let (_, it) = join(json!({ "code": "135793" }));
    assert!(it["key"].is_string() && it["key"] != mb["key"] && it["alone"] == true, "{it}");
    assert_eq!(page.asks(json!({ "t": "admit", "n": 5, "key": it["key"], "id": it["id"], "name": it["name"] }))["why"], "taken out");
    let again = page.asks(json!({ "t": "admit", "n": 6, "key": it["key"], "id": it["id"], "name": it["name"], "again": true }));
    // By now the list is longer than what else is sent to a service in one piece.
    eprintln!("a list of {} records is {} bytes", again["records"].as_array().map_or(0, Vec::len), again["records"].to_string().len());
    let (status, joined) = join(json!({ "ticket": it["ticket"], "records": again["records"] }));
    assert_eq!(status, 200, "{joined}");
    page.asks(json!({ "t": "records", "n": 7, "records": joined["records"] }));
    comes("both know both again", || has(&a, &mb) && has(&b, &ma) && b.members()["standing"] == "member");
}

fn pass_of(at: &str, own: &[(&str, &str)], key: &Key, nonce: &str, its_key: &str) -> u16 {
    let text = format!("carterm-link pass\n{nonce}\n{its_key}\n{}\n", key.line);
    http(at, "POST", "/api/pass", own, &json!({ "key": key.line, "nonce": nonce, "sig": key.sign(&text) }).to_string()).0
}
