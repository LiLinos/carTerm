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
}
impl Drop for One {
    fn drop(&mut self) {
        self.ends();
        let _ = fs::remove_dir_all(&self.home);
    }
}
impl One {
    fn new(name: &str) -> One {
        let home = PathBuf::from(format!("/tmp/ct-{:x}-{name}", std::process::id()));
        fs::create_dir_all(home.join(".carterm/server")).unwrap();
        let mut one = One { home: fs::canonicalize(home).unwrap(), service: None };
        one.starts();
        // As `carterm-service page on` has it on a server, without what that looks for there.
        let said = one.ask(json!({ "t": "page", "page": "/nowhere", "tailscale": null, "env": { "HOME": one.home, "USER": "me", "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin" }, "shell": { "argv": ["/bin/sh"], "cwd": one.home } }));
        assert!(said["port"].as_u64().is_some_and(|p| p > 0), "{said}");
        one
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
