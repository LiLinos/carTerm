//! What `carterm` and its MCP server do (technical-design.md §24), with services in home folders of
//! the test's: tabs, commands and files, on the machine itself and through another service.
#![cfg(unix)]
mod one;
use one::{One, PROGRAM, comes};
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::time::{Duration, Instant};
use std::{fs, thread};

/// `carterm …` as `who` would call it: a person, an agent.
fn command(o: &One, who: &str, args: &[&str]) -> Command {
    let mut c = Command::new(PROGRAM);
    c.arg("cli").args(args).env_clear().env("HOME", &o.home).env("USER", "me").env("PATH", "/usr/bin:/bin").env("LANG", "en_US.UTF-8").env("CARTERM_AGENT_SOCKET", o.socket()).env("CARTERM_TEST_WHO", who).current_dir(&o.home);
    if who == "agent" {
        c.env("CARTERM_TAB_ID", "3f2504e0-4f89-41d3-9a0c-0305e82c3309");
    }
    c.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    c
}
fn carterm(o: &One, who: &str, args: &[&str]) -> (i32, String, String) {
    done(command(o, who, args).spawn().unwrap())
}
fn done(c: Child) -> (i32, String, String) {
    let o = c.wait_with_output().unwrap();
    (o.status.code().unwrap_or(-1), String::from_utf8_lossy(&o.stdout).into_owned(), String::from_utf8_lossy(&o.stderr).into_owned())
}
fn ok(o: &One, args: &[&str]) -> String {
    let (s, out, err) = carterm(o, "person", args);
    assert_eq!(s, 0, "{args:?}: {out}{err}");
    out
}
fn fed(o: &One, args: &[&str], input: &str) -> (i32, String, String) {
    let mut c = command(o, "person", args).stdin(Stdio::piped()).spawn().unwrap();
    c.stdin.take().unwrap().write_all(input.as_bytes()).unwrap();
    done(c)
}

/// A line to the service, as carTerm has one.
struct Desk(UnixStream, Receiver<Value>);
impl Desk {
    /// One that knows of nothing itself: it only shows what is asked.
    fn shows(o: &One) -> Desk {
        let mut d = Desk::new(o);
        let mut to = d.0.try_clone().unwrap();
        d.says(json!({ "t": "desk", "said": {} }));
        let (tell, all) = mpsc::channel();
        let from = std::mem::replace(&mut d.1, all);
        thread::spawn(move || for v in from {
            if v["t"] == "call" {
                let q = json!({ "t": "answer", "n": v["n"], "v": { "why": "none" } }).to_string();
                let _ = to.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat());
            } else if tell.send(v).is_err() {
                return;
            }
        });
        d
    }
    fn new(o: &One) -> Desk {
        let s = UnixStream::connect(o.socket()).unwrap();
        let mut from = s.try_clone().unwrap();
        let (to, all) = mpsc::channel();
        thread::spawn(move || {
            loop {
                let mut head = [0; 5];
                if from.read_exact(&mut head).is_err() {
                    return;
                }
                let mut b = vec![0; u32::from_be_bytes(head[..4].try_into().unwrap()) as usize - 1];
                if from.read_exact(&mut b).is_err() || to.send(serde_json::from_slice(&b).unwrap_or_default()).is_err() {
                    return;
                }
            }
        });
        Desk(s, all)
    }
    fn says(&mut self, v: Value) {
        let q = v.to_string();
        self.0.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
    }
    /// The next that is so, within a few seconds.
    fn hears(&self, what: &str, is: impl Fn(&Value) -> bool) -> Value {
        let until = Instant::now() + Duration::from_secs(15);
        loop {
            let v = self.1.recv_timeout(until.saturating_duration_since(Instant::now())).unwrap_or_else(|_| panic!("it does not hear: {what}"));
            if is(&v) {
                return v;
            }
        }
    }
}

#[test]
fn tabs() {
    let (a, b) = (One::new("aa"), One::new("ab"));
    a.lets_in(&b, "two");
    // A tab of its own, and one on the other.
    let id = ok(&a, &["open", "--name", "first"]).trim().to_string();
    assert_eq!(id.len(), 8);
    let there = ok(&a, &["open", "two", "--name", "second"]).trim().to_string();
    let list = || serde_json::from_str::<Vec<Value>>(&ok(&a, &["tabs", "--json"])).unwrap();
    comes("both", || { let l = list(); l.len() == 2 && l.iter().all(|t| t["at_prompt"] == true) });
    let l = list();
    assert!(l[0]["id"].as_str().unwrap().starts_with(&id) && l[0]["title"] == "first" && l[1]["id"].as_str().unwrap().starts_with(&there) && l[1]["service"] == "two", "{l:?}");
    assert_eq!(ok(&a, &["tabs", "--here"]).lines().count(), 1);
    // What is typed there is done there, whatever the tab is named by.
    for (tab, says) in [(&id[..], "one"), ("second", "two")] {
        ok(&a, &["send", tab, &format!("echo is-$((40 + 2))-{says}"), "--enter"]);
        ok(&a, &["wait", tab, "--text", &format!("is-42-{says}"), "--timeout", "10"]);
        assert!(ok(&a, &["read", tab]).contains(&format!("is-42-{says}")));
    }
    // A command that runs is waited for, and not closed by mistake.
    ok(&a, &["send", "first", "sleep 1.5; echo over", "--enter"]);
    comes("that it runs", || list()[0]["at_prompt"] == false);
    assert_eq!(carterm(&a, "person", &["wait", "first", "--timeout", "0.2"]).0, 124);
    let (s, _, e) = carterm(&a, "person", &["close", "first"]);
    assert!(s == 1 && e.contains("sleep"), "{s} {e}");
    assert!(ok(&a, &["read", "first", "--wait", "prompt", "--timeout", "10"]).contains("\nover"));
    ok(&a, &["rename", "second", "renamed"]);
    comes("the name", || list()[1]["title"] == "renamed");
    for t in [&id, &there] {
        ok(&a, &["close", t]);
    }
    comes("that they are gone", || list().is_empty());
    assert_eq!(carterm(&a, "person", &["read", "nothing"]).0, 4);
    // One that lasts as long as its command.
    // From where it is run, as any other program has it.
    let d = a.home.join("a folder");
    std::fs::create_dir_all(&d).unwrap();
    for (from, cwd) in [(&a.home, "a folder"), (&d, ".")] {
        let (s, ..) = done(command(&a, "person", &["open", "--cwd", cwd, "--wait", "--", "sh", "-c", "pwd > its; exit 6"]).current_dir(from).spawn().unwrap());
        assert_eq!((s, std::fs::read_to_string(d.join("its")).unwrap().trim_end().ends_with("/a folder")), (6, true));
        std::fs::remove_file(d.join("its")).unwrap();
    }
    let (s, ..) = carterm(&a, "person", &["open", "--wait", "--", "sh", "-c", "exit 7"]);
    assert_eq!(s, 7);
    assert_eq!(carterm(&a, "person", &["nothing"]).0, 2);
    assert_eq!(carterm(&a, "person", &["tabs", "--nothing"]).0, 2);
}

/// An agent reads first, and its user is asked: in the window of whichever machine they sit at.
#[test]
fn an_agent_types() {
    let (a, b) = (One::new("ba"), One::new("bb"));
    a.lets_in(&b, "two");
    let id = ok(&a, &["open", "--name", "shell"]).trim().to_string();
    comes("its prompt", || ok(&a, &["tabs", "--json"]).contains("\"at_prompt\":true"));
    let send = |text: &str| command(&a, "agent", &["send", &id, text, "--enter"]).spawn().unwrap();
    let (s, _, e) = done(send("echo no"));
    assert!(s == 1 && e.contains("read"), "{s} {e}");
    assert_eq!(carterm(&a, "agent", &["read", &id]).0, 0);
    let mut window = Desk::shows(&b);
    let asked = |w: &Desk| w.hears("the question", |v| v["t"] == "asks" && v["list"].as_array().is_some_and(|l| !l.is_empty()))["list"][0].clone();
    let c = send("echo said-$((1 + 1))");
    let q = asked(&window);
    assert_eq!((&q["kind"], &q["by"], &q["detail"]), (&json!("type"), &json!("agent"), &json!("echo said-$((1 + 1))\n[enter]")), "{q}");
    window.says(json!({ "t": "answered", "id": q["id"], "n": 0 }));
    assert_eq!(done(c).0, 0);
    window.hears("that it is over", |v| v["t"] == "asks" && v["list"] == json!([]));
    ok(&a, &["wait", &id, "--text", "said-2", "--timeout", "10"]);
    // It has to look again at what its typing did; and a no is a no.
    assert_eq!(carterm(&a, "agent", &["read", &id, "--wait", "quiet"]).0, 0);
    let c = send("echo never");
    let q = asked(&window);
    window.says(json!({ "t": "answered", "id": q["id"], "n": -1 }));
    assert_eq!(done(c).0, 3);
    // A screen that waited for an answer, and is another one when the answer comes.
    thread::sleep(Duration::from_secs(3));
    assert_eq!(carterm(&a, "agent", &["read", &id]).0, 0);
    ok(&a, &["send", &id, "echo changed", "--enter"]);
    ok(&a, &["wait", &id, "--text", "\nchanged", "--timeout", "10"]);
    let (s, _, e) = done(send("echo never"));
    assert!(s == 1 && e.contains("again"), "{s} {e}");
    assert!(!ok(&a, &["read", &id, "--all"]).contains("never"));
    // A question of the program's own.
    let c = command(&a, "agent", &["ask", "Which?", "red", "blue"]).spawn().unwrap();
    let q = asked(&window);
    assert_eq!((&q["kind"], &q["options"]), (&json!("ask"), &json!(["red", "blue"])));
    window.says(json!({ "t": "answered", "id": q["id"], "n": 1 }));
    assert_eq!(done(c), (0, "blue\n".into(), String::new()));
}

#[test]
fn commands_and_files() {
    let (a, b) = (One::new("ca"), One::new("cb"));
    a.lets_in(&b, "two");
    let there = |f: &str| b.home.join(f);
    assert!(ok(&a, &["hosts"]).starts_with(""));
    // Both outputs and the exit code are the command's own; `$HOME` says whose it is.
    let (s, o, e) = carterm(&a, "person", &["run", "two", "--", "echo $HOME; echo bad >&2; exit 5"]);
    assert_eq!((s, o.trim(), e.trim()), (5, b.home.to_str().unwrap(), "bad"));
    assert_eq!(carterm(&a, "person", &["run", "two", "--timeout", "0.5", "--", "sleep", "20"]).0, 124);
    assert_eq!(fed(&a, &["run", "two", "-i", "--", "tr a-z A-Z"], "abc"), (0, "ABC".into(), String::new()));
    fs::create_dir(there("a dir")).unwrap();
    assert_eq!(ok(&a, &["run", "two", "--cwd", "~/a dir", "--", "pwd"]).trim(), there("a dir").to_str().unwrap());
    // Called off, it is stopped there.
    let mut c = command(&a, "person", &["run", "two", "--", "echo $$ > ~/pid; exec sleep 30"]).spawn().unwrap();
    let pid = || fs::read_to_string(there("pid")).ok().and_then(|p| p.trim().parse::<i32>().ok());
    comes("that it runs", || pid().is_some());
    unsafe { libc::kill(c.id() as i32, libc::SIGINT) };
    assert!(c.wait().is_ok());
    comes("that it is stopped there", || unsafe { libc::kill(pid().unwrap(), 0) } != 0);
    // Jobs: by their names.
    assert_eq!(carterm(&a, "person", &["run", "two", "--job", "j1", "--timeout", "0", "--", "echo began; sleep 1; echo ended; exit 3"]).0, 124);
    assert!(ok(&a, &["jobs", "two"]).starts_with("j1\trunning\t"));
    assert_eq!(carterm(&a, "person", &["run", "two", "--job", "j1"]), (3, "began\nended\n".into(), String::new()));
    assert_eq!(carterm(&a, "person", &["run", "two", "--job", "j1", "--", "echo other"]).0, 1);
    assert_eq!(carterm(&a, "person", &["run", "two", "--job", "none"]).0, 4);
    // Files, by the same way.
    assert_eq!(fed(&a, &["put", "two:x.txt"], "one two\nthree\n").0, 0);
    assert_eq!(fs::read_to_string(there("x.txt")).unwrap(), "one two\nthree\n");
    assert_eq!(fed(&a, &["put", "two:x.txt"], "no").0, 1);
    assert_eq!(ok(&a, &["cat", "two:~/x.txt"]), "one two\nthree\n");
    ok(&a, &["edit", "two:x.txt", "two", "2"]);
    assert_eq!(carterm(&a, "person", &["edit", "two:x.txt", "e", "E"]).0, 1);
    let large: Vec<u8> = (0..3_000_000u32).flat_map(|n| n.to_le_bytes()).collect();
    fs::write(a.home.join("large"), &large).unwrap();
    ok(&a, &["cp", "large", "two:a dir"]);
    assert!(fs::read(there("a dir/large")).unwrap() == large);
    ok(&a, &["cp", "two:a dir/large", "back"]);
    assert!(fs::read(a.home.join("back")).unwrap() == large);
    assert_eq!(carterm(&a, "person", &["cp", "large", "two:a dir/large"]).0, 1);
    assert_eq!(ok(&a, &["ls", "two:a dir"]), "large\n");
    assert!(ok(&a, &["ls", "two:"]).contains("a dir/\n"));
    assert_eq!(carterm(&a, "person", &["cat", "two:nothing"]).0, 4);
    assert_eq!(carterm(&a, "person", &["run", "nowhere", "--", "true"]).0, 4);
}

/// What an MCP client says and hears.
struct Mcp(Child, std::process::ChildStdin, Receiver<Value>, u64);
impl Mcp {
    fn new(o: &One, tab: Option<&str>) -> Mcp {
        let mut c = Command::new(PROGRAM);
        c.arg("mcp").env_clear().env("HOME", &o.home).env("PATH", "/usr/bin:/bin").env("CARTERM_TEST_WHO", "agent").stdin(Stdio::piped()).stdout(Stdio::piped());
        if let Some(t) = tab {
            c.env("CARTERM_AGENT_SOCKET", o.socket()).env("CARTERM_TAB_ID", t);
        }
        let mut c = c.spawn().unwrap();
        let (to, all) = mpsc::channel();
        let out = BufReader::new(c.stdout.take().unwrap());
        thread::spawn(move || out.lines().map_while(Result::ok).for_each(|l| _ = to.send(serde_json::from_str(&l).unwrap())));
        let to = c.stdin.take().unwrap();
        let mut m = Mcp(c, to, all, 0);
        let v = m.asks("initialize", json!({ "protocolVersion": "2025-06-18", "clientInfo": { "name": "claude-code", "version": "2.2.0" } }));
        assert_eq!(v["result"]["serverInfo"]["name"], "carterm");
        assert_eq!(v["result"]["instructions"].as_str().unwrap().starts_with("carTerm is"), tab.is_some());
        m
    }
    fn says(&mut self, method: &str, params: Value) -> u64 {
        self.3 += 1;
        writeln!(self.1, "{}", json!({ "jsonrpc": "2.0", "id": self.3, "method": method, "params": params })).unwrap();
        self.3
    }
    fn hears(&self, id: u64) -> Value {
        loop {
            let v = self.2.recv_timeout(Duration::from_secs(20)).unwrap();
            if v["id"] == id {
                return v;
            }
        }
    }
    fn asks(&mut self, method: &str, params: Value) -> Value {
        let id = self.says(method, params);
        self.hears(id)
    }
    /// Whether it went well, and what it says.
    fn calls(&mut self, tool: &str, a: Value) -> (bool, String) {
        let v = self.asks("tools/call", json!({ "name": tool, "arguments": a }));
        (v["result"]["isError"] == false, v["result"]["content"][0]["text"].as_str().unwrap_or_else(|| panic!("{v}")).into())
    }
}
impl Drop for Mcp {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
fn mcp() {
    let (a, b) = (One::new("da"), One::new("db"));
    a.lets_in(&b, "two");
    ok(&a, &["open", "--name", "its own"]);
    let id = ok(&a, &["open", "two", "--name", "other"]).trim().to_string();
    let mine = serde_json::from_str::<Value>(&ok(&a, &["tabs", "--here", "--json"])).unwrap()[0]["id"].as_str().unwrap().to_string();
    let mut m = Mcp::new(&a, Some(&mine));
    let (is, t) = m.calls("where_am_i", json!({}));
    assert!(is && t.contains("\"") && t.contains("its own"), "{t}");
    comes("its prompt", || m.calls("list_tabs", json!({})).1.contains("shell at its prompt"));
    let (_, t) = m.calls("list_tabs", json!({}));
    assert!(t.lines().any(|l| l.starts_with(&id) && l.contains("\ttwo\t")) && t.contains("the tab you run in"), "{t}");
    assert!(m.calls("list_hosts", json!({})).1.contains("two\t"));
    let (is, t) = m.calls("run_command", json!({ "host": "two", "command": "echo out; echo err >&2; exit 2" }));
    assert!(is && t.starts_with("exit code: 2 (took ") && t.contains("--- stdout ---\nout\n--- stderr ---\nerr\n") && t.contains("Your first command on two"), "{t}");
    assert!(!m.calls("run_command", json!({ "host": "two", "command": "true" })).1.contains("Your first command"));
    // Two at once; one that is called off says nothing, and is stopped there.
    let slow = m.says("tools/call", json!({ "name": "run_command", "arguments": { "host": "two", "command": "echo $$ > ~/pid; exec sleep 30" } }));
    let pid = || fs::read_to_string(b.home.join("pid")).ok().and_then(|p| p.trim().parse::<i32>().ok());
    comes("that it runs", || pid().is_some());
    assert!(m.calls("run_command", json!({ "host": "two", "command": "echo meanwhile" })).1.contains("meanwhile"));
    m.says("notifications/cancelled", json!({ "requestId": slow }));
    comes("that it is stopped there", || unsafe { libc::kill(pid().unwrap(), 0) } != 0);
    // Files: what it has not read it does not write over.
    fs::write(b.home.join("f.txt"), "one\ntwo\n").unwrap();
    assert!(m.calls("write_file", json!({ "host": "two", "path": "~/f.txt", "content": "x" })).1.contains("read_file first"));
    assert_eq!(m.calls("read_file", json!({ "host": "two", "path": "~/f.txt" })), (true, "     1\tone\n     2\ttwo".into()));
    assert!(m.calls("edit_file", json!({ "host": "two", "path": "~/f.txt", "old_string": "two", "new_string": "2" })).0);
    assert!(m.calls("write_file", json!({ "host": "two", "path": "~/f.txt", "content": "three\n" })).0);
    fs::write(b.home.join("f.txt"), "somebody else\n").unwrap();
    assert!(m.calls("write_file", json!({ "host": "two", "path": "~/f.txt", "content": "x" })).1.contains("changed since you read it"));
    assert!(m.calls("write_file", json!({ "host": "two", "path": "~/new.txt", "content": "new\n" })).1.starts_with("Created"));
    // Claude Code asks before each, so nobody is asked again; but it has to have read it.
    let t = m.calls("send_to_tab", json!({ "id": id, "tab_name": "no such", "text": "x" })).1;
    assert!(t.contains("tab_name"), "{t}");
    let (_, t) = m.calls("read_tab", json!({ "id": id, "wait_seconds": 10 }));
    let name = t.lines().next().unwrap().split_once('\t').unwrap().1.to_string();
    let (is, t) = m.calls("send_to_tab", json!({ "id": id, "tab_name": name, "text": "echo typed-$((2 + 2))", "keys": ["enter"], "wait_for": "prompt", "wait_seconds": 10 }));
    assert!(is && t.contains("typed-4"), "{t}");
    assert!(m.calls("close_tab", json!({ "id": &mine[..8] })).1.contains("the tab it runs in") && ok(&a, &["tabs"]).lines().count() == 2);
    // Outside carTerm it only says so.
    let mut out = Mcp::new(&a, None);
    assert!(out.calls("where_am_i", json!({})).1.starts_with("Not inside carTerm") && !out.calls("list_tabs", json!({})).0);
}

/// Tagged red: a program asks first, and its tabs are only to be looked at.
#[test]
fn red_machines() {
    let (a, b) = (One::new("ga"), One::new("gb"));
    a.lets_in(&b, "two");
    fs::write(a.home.join(".config/carterm/hosts.json"), r#"{ "prod": { "hostName": "127.0.0.1", "port": 9, "user": "me", "color": "red" } }"#).unwrap();
    let mut window = Desk::shows(&b);
    // Whoever asked is stopped: nobody is asked any more.
    let c = command(&a, "agent", &["run", "prod", "--", "echo x"]).spawn().unwrap();
    window.hears("the question", |v| v["t"] == "asks" && v["list"].as_array().is_some_and(|l| !l.is_empty()));
    std::process::Command::new("/bin/kill").args(["-INT", &c.id().to_string()]).status().unwrap();
    window.hears("that it is gone", |v| v["t"] == "asks" && v["list"].as_array().is_some_and(|l| l.is_empty()));
    done(c);
    let mut run = |n: i64| {
        let c = command(&a, "agent", &["run", "prod", "--", "echo x"]).spawn().unwrap();
        let q = window.hears("the question", |v| v["t"] == "asks" && v["list"].as_array().is_some_and(|l| !l.is_empty()))["list"][0].clone();
        assert_eq!((&q["kind"], &q["machine"], &q["red"], &q["always"], &q["detail"]), (&json!("run"), &json!("prod"), &json!(true), &json!(true), &json!("echo x")), "{q}");
        window.says(json!({ "t": "answered", "id": q["id"], "n": n }));
        done(c).0
    };
    // Nobody answers at that address: with a yes it gets as far as that.
    assert_eq!((run(-1), run(0), run(1)), (3, 255, 255));
    // From now on.
    assert_eq!(carterm(&a, "agent", &["run", "prod", "--", "echo y"]).0, 255);
    // Without carTerm's window it is not opened at all.
    assert_eq!(carterm(&a, "person", &["open", "prod"]).0, 1);
}

/// On a Mac carTerm is asked for what it alone knows, and hears what runs.
#[test]
fn a_window() {
    let o = One::bare("ea");
    let mut window = Desk::new(&o);
    let old = o.home.join("agent-r1.sock");
    window.says(json!({ "t": "desk", "said": { "version": "9.9", "before": [old] } }));
    // A program of before 0.23 still asks where carTerm was then: it is told what to do.
    comes("the one of before", || old.exists());
    let mut s = UnixStream::connect(&old).unwrap();
    s.write_all(b"{\"token\":\"x\",\"tool\":\"list_tabs\",\"args\":{}}\n").unwrap();
    let mut said = String::new();
    s.read_to_string(&mut said).unwrap();
    assert!(said.contains("\"ok\":false") && said.contains("/mcp"), "{said}");
    let c = command(&o, "person", &["tabs", "--json"]).spawn().unwrap();
    let q = window.hears("the question", |v| v["t"] == "call" && v["verb"] == "tabs");
    window.says(json!({ "t": "answer", "n": q["n"], "v": { "v": [{ "id": "3F2504E0-4F89-41D3-9A0C-0305E82C3301", "machine": "pc", "title": "me@pc: ~", "host": "pc", "program": "vim", "command": "vim a", "at_prompt": false }] } }));
    let (s, out, e) = done(c);
    let l: Value = serde_json::from_str(&out).unwrap_or_default();
    assert!(s == 0 && l[0]["name"].as_str().is_some_and(|n| n.starts_with("pc · ")) && l[0]["program"] == "vim", "{out}{e}");
    let c = command(&o, "person", &["run", "pc", "--", "true"]).spawn().unwrap();
    let q = window.hears("the question", |v| v["verb"] == "hosts");
    window.says(json!({ "t": "answer", "n": q["n"], "v": { "v": [{ "name": "pc", "detail": "me@pc", "red": false }] } }));
    let q = window.hears("the question", |v| v["verb"] == "way");
    window.says(json!({ "t": "answer", "n": q["n"], "v": { "why": "connect", "more": "pc" } }));
    let (s, _, e) = done(c);
    assert!(s == 255 && e.contains("pc"), "{s} {e}");
    // What a program runs shows there, and may be stopped there.
    let mut c = command(&o, "agent", &["run", "local", "--", "echo shown; sleep 30"]).spawn().unwrap();
    let w = window.hears("what runs", |v| v["t"] == "works" && v["list"][0]["what"] == "echo shown; sleep 30");
    window.hears("what it prints", |v| v["t"] == "work" && v["work"]["output"] == "shown\n");
    window.says(json!({ "t": "stopwork", "id": w["list"][0]["id"] }));
    assert_eq!(c.wait().unwrap().code(), Some(1));
    window.hears("that it is over", |v| v["t"] == "works" && !v["list"][0]["ended"].is_null() && v["list"][0]["stopped"] == true);
}

/// What a tab was opened for is in front there, and Ctrl-C ends that alone: its shell comes after it.
#[test]
fn a_command_of_its_own() {
    let o = One::new("fc");
    let id = ok(&o, &["open", "--", "sleep", "300"]).trim().to_string();
    let tab = || serde_json::from_str::<Value>(&ok(&o, &["tabs", "--json"])).unwrap()[0].clone();
    comes("what was asked for", || tab()["program"] == "sleep");
    ok(&o, &["send", &id, "--key", "ctrl-z"]);
    thread::sleep(Duration::from_millis(300));
    assert_eq!(tab()["program"], "sleep");
    ok(&o, &["send", &id, "--key", "ctrl-c"]);
    comes("a shell", || tab()["at_prompt"] == true);
    ok(&o, &["send", &id, "echo is-$((40 + 2))", "--enter"]);
    comes("that it answers", || ok(&o, &["read", &id]).contains("is-42"));
}

#[test]
fn events() {
    let o = One::new("fa");
    let mut c = command(&o, "person", &["watch", "--json"]).spawn().unwrap();
    let (to, all) = mpsc::channel();
    let out = BufReader::new(c.stdout.take().unwrap());
    thread::spawn(move || out.lines().map_while(Result::ok).for_each(|l| _ = to.send(serde_json::from_str::<Value>(&l).unwrap())));
    thread::sleep(Duration::from_millis(700));
    let id = ok(&o, &["open", "--", "sh", "-c", "sleep 0.5; exit 4"]).trim().to_string();
    let next = |what: &str| loop {
        let v = all.recv_timeout(Duration::from_secs(10)).unwrap_or_else(|_| panic!("no {what}"));
        if v["event"] == what {
            return v;
        }
    };
    let v = next("opened");
    assert!(v["tab"]["id"].as_str().unwrap().starts_with(&id), "{id} {v}");
    let v = next("finished");
    assert_eq!((&v["code"], &v["command"]), (&json!(4), &json!("sh -c 'sleep 0.5; exit 4'")), "{v}");
    ok(&o, &["send", &id, "printf '\\a'", "--enter"]);
    next("bell");
    ok(&o, &["close", &id, "--force"]);
    next("closed");
    let _ = c.kill();
    let _ = c.wait();
}
