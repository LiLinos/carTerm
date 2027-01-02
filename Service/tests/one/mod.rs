//! A service for a test: the program itself, in a home folder of the test's (`mesh.rs`, `api.rs`).
#![allow(dead_code)]
use serde_json::{Value, json};
use std::io::{Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};
use std::{fs, thread};

pub const PROGRAM: &str = env!("CARGO_BIN_EXE_carterm-service");
pub const PHONE: &str = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEUxh3PYDg0ZP6oIqSbL2B5lUu7c7Ss4VQdmQHGIgBtl5WKPCuJWdUTCTAU9u2ZxcZDErXmmIgxdT0O2LOX6qkU=";

pub struct One {
    pub home: PathBuf,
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
    pub fn new(name: &str) -> One {
        let one = One::bare(name);
        one.page();
        one
    }
    /// Without a page yet: as carTerm's own service on a Mac that gives none out.
    pub fn bare(name: &str) -> One {
        let home = PathBuf::from(format!("/tmp/ct-{:x}-{name}", std::process::id()));
        fs::create_dir_all(home.join(".carterm/server")).unwrap();
        let mut one = One { home: fs::canonicalize(home).unwrap(), service: None, port: Default::default() };
        one.starts();
        one
    }
    /// As `carterm-service page on` has it on a server, without what that looks for there.
    pub fn page(&self) {
        let said = self.ask(json!({ "t": "page", "page": "/nowhere", "tailscale": null, "env": { "HOME": self.home, "USER": "me", "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin" }, "shell": { "argv": ["/bin/sh"], "cwd": self.home } }));
        assert!(said["port"].as_u64().is_some_and(|p| p > 0), "{said}");
        self.port.set(said["port"].as_u64().unwrap() as u16);
    }
    /// Where its page is, before the services say that to each other.
    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port.get())
    }
    /// A line that stays, as carTerm has one: a service without a page ends when nobody is there.
    pub fn line(&self) -> UnixStream {
        let mut its = UnixStream::connect(self.socket()).unwrap();
        let q = json!({ "t": "members", "watch": true }).to_string();
        its.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
        its
    }
    pub fn socket(&self) -> PathBuf {
        self.home.join(".carterm/server/service")
    }
    pub fn starts(&mut self) {
        let _ = fs::remove_file(self.socket());
        let listener = UnixListener::bind(self.socket()).unwrap();
        let fd = listener.as_raw_fd();
        // As an installation has it: from a folder that is gone once it runs (`ask`), with the
        // program that stays in its place.
        let (bin, from) = (self.home.join(".carterm/bin"), self.home.join("unpacked"));
        for d in [&bin, &from] {
            fs::create_dir_all(d).unwrap();
            let to = d.join("carterm-service");
            let _ = fs::remove_file(&to);
            fs::hard_link(PROGRAM, &to).or_else(|_| fs::copy(PROGRAM, &to).map(|_| ())).unwrap();
        }
        let mut c = Command::new(from.join("carterm-service"));
        c.env_clear().env("HOME", &self.home).env("USER", "me").env("PATH", "/usr/bin:/bin").env("CARTERM_NEAR", "1").stdin(Stdio::null()).stderr(Stdio::null());
        // As its descriptor 3, which it may have here too.
        unsafe { c.pre_exec(move || { if fd == 3 { libc::fcntl(3, libc::F_SETFD, 0) } else { libc::dup2(fd, 3) }; Ok(()) }) };
        self.service = Some(c.spawn().unwrap());
    }
    pub fn ends(&mut self) {
        if let Some(mut s) = self.service.take() {
            let _ = s.kill();
            let _ = s.wait();
        }
    }
    /// What it answers, after its greeting.
    pub fn ask(&self, q: Value) -> Value {
        let mut its = UnixStream::connect(self.socket()).unwrap();
        its.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        let q = q.to_string();
        its.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
        loop {
            let mut head = [0; 5];
            its.read_exact(&mut head).unwrap();
            let _ = fs::remove_dir_all(self.home.join("unpacked"));
            let mut b = vec![0; u32::from_be_bytes(head[..4].try_into().unwrap()) as usize - 1];
            its.read_exact(&mut b).unwrap();
            let v: Value = serde_json::from_slice(&b).unwrap();
            if v["t"] != "hello" {
                return v;
            }
        }
    }
    pub fn members(&self) -> Value {
        self.ask(json!({ "t": "members" }))
    }
    /// The other one is of its network from now on, by the name `name`.
    pub fn lets_in(&self, other: &One, name: &str) {
        for (o, name) in [(self, "one"), (other, name)] {
            fs::create_dir_all(o.home.join(".config/carterm")).unwrap();
            fs::write(o.home.join(".config/carterm/settings.json"), json!({ "name": name }).to_string()).unwrap();
            o.ask(json!({ "t": "machines", "theirs": { "items": {} } }));
        }
        let m = other.members();
        let said = self.ask(json!({ "t": "admit", "key": m["key"], "service": true, "id": m["id"], "name": name }));
        assert_eq!(other.ask(json!({ "t": "join", "records": said["records"] }))["standing"], "member");
        let (ours, theirs) = (self.members()["id"].as_str().unwrap().to_string(), m["id"].as_str().unwrap().to_string());
        comes("each other", || self.members()["known"][&theirs]["here"] == true && other.members()["known"][&ours]["here"] == true);
    }
    pub fn names(&self) -> Vec<String> {
        let m = self.members();
        m["services"].as_array().into_iter().chain(m["devices"].as_array()).flatten().map(|m| m["name"].as_str().unwrap_or("?").to_string()).collect()
    }
}
/// Within a few seconds.
pub fn comes(what: &str, mut is: impl FnMut() -> bool) -> f64 {
    let began = Instant::now();
    while !is() {
        assert!(began.elapsed() < Duration::from_secs(15), "it does not come: {what}");
        thread::sleep(Duration::from_millis(50));
    }
    began.elapsed().as_secs_f64()
}
