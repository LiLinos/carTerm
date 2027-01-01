//! The user's scripts (technical-design.md §24.6): allowed first, run beside the service, the same
//! on every service of the network.
#![cfg(unix)]
mod one;
use one::{One, PROGRAM, comes};
use serde_json::{Value, json};
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::process::{Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::time::Duration;
use std::{fs, thread};

fn carterm(o: &One, args: &[&str]) -> (i32, String, String) {
    let c = Command::new(PROGRAM).arg("cli").args(args).env_clear().env("HOME", &o.home).env("USER", "me").env("PATH", "/usr/bin:/bin").env("LANG", "en_US.UTF-8").env("CARTERM_AGENT_SOCKET", o.socket()).env("CARTERM_TEST_WHO", "person").current_dir(&o.home).stdin(Stdio::null()).output().unwrap();
    (c.status.code().unwrap_or(-1), String::from_utf8_lossy(&c.stdout).into_owned(), String::from_utf8_lossy(&c.stderr).into_owned())
}
fn write(o: &One, name: &str, text: &str) {
    let d = o.home.join(".config/carterm/scripts");
    fs::create_dir_all(&d).unwrap();
    fs::write(d.join(name), text).unwrap();
}
fn read(o: &One, name: &str) -> String {
    fs::read_to_string(o.home.join(".config/carterm/scripts").join(name)).unwrap_or_default()
}
/// By its name; `Null`: there is none.
fn script(o: &One, name: &str) -> Value {
    let (s, out, err) = carterm(o, &["script", "--json"]);
    assert_eq!(s, 0, "{err}");
    serde_json::from_str::<Vec<Value>>(&out).unwrap().into_iter().find(|s| s["file"] == name).unwrap_or_default()
}
/// As the window does.
fn ui(o: &One, v: Value) -> Receiver<Value> {
    let mut s = UnixStream::connect(o.socket()).unwrap();
    let mut from = s.try_clone().unwrap();
    let mut a = v;
    a["t"] = "script".into();
    let q = a.to_string();
    s.write_all(&[&(q.len() as u32 + 1).to_be_bytes()[..], &[0], q.as_bytes()].concat()).unwrap();
    let (to, all) = mpsc::channel();
    thread::spawn(move || {
        let _keep = s;
        let mut head = [0; 5];
        while from.read_exact(&mut head).is_ok() {
            let mut b = vec![0; u32::from_be_bytes(head[..4].try_into().unwrap()) as usize - 1];
            if from.read_exact(&mut b).is_err() || to.send(serde_json::from_slice(&b).unwrap_or_default()).is_err() {
                return;
            }
        }
    });
    all
}
fn answer(from: &Receiver<Value>) -> Value {
    loop {
        let v = from.recv_timeout(Duration::from_secs(10)).unwrap();
        if v["t"] == "script" {
            return v;
        }
    }
}
fn log(o: &One) -> String {
    carterm(o, &["script", "log"]).1
}

const WORK: &str = r#"
local c = require "carterm"
c.command("work", function(tab, text)
  local t = c.open { name = "made", cwd = "~" }
  assert(t:wait("prompt", 10))
  t:send("echo is-$((40 + 2))", "enter")
  assert(t:wait { text = "is-42", timeout = 10 })
  local r = c.run("", "echo out; echo err >&2; exit 3", { cwd = "/" })
  c.write("~/made.txt", r.code .. r.out .. r.err .. tostring(text))
  c.log(c.read("~/made.txt"):gsub("\n", ","), #c.list("~") > 0, c.here().machine ~= nil, c.tab("nothing there"))
  t:rename("named")
  t:close { force = true }
end)
c.command("fails", function() c.read("~/is not there") end)
c.command("loops", function() while true do end end)
c.on("opened", function(tab, e) c.log("opened", e.event, tab.title) end)
c.on("started", function() c.log("started") end)
local n = 0
c.every(1, function() n = n + 1; if n == 1 then c.log("by the clock") end end)
"#;

#[test]
fn runs_what_was_allowed() {
    let o = One::new("sa");
    write(&o, "work.lua", WORK);
    comes("that it is seen", || script(&o, "work.lua")["state"] == "new");
    // By its user's own hand it is allowed, a new one and another text of one that waits for it.
    let text = |s: &str| format!("local c = require \"carterm\"\nc.command(\"{s}\", function() end)\n");
    for (had, now) in [(Value::Null, "one"), (json!(""), "two")] {
        let had = if had.is_null() { had } else { script(&o, "hand.lua")["hash"].clone() };
        ui(&o, json!({ "do": "save", "file": "hand.lua", "hash": had, "text": text(now) }));
        comes("what was saved", || script(&o, "hand.lua")["commands"] == json!([now]) && script(&o, "hand.lua")["state"] == "on");
    }
    ui(&o, json!({ "do": "save", "file": "hand.lua", "text": text("three") }));
    thread::sleep(Duration::from_millis(200));
    assert_eq!(script(&o, "hand.lua")["commands"], json!(["two"]));
    ui(&o, json!({ "do": "remove", "file": "hand.lua" }));
    // A command line says nothing of that.
    assert_eq!(carterm(&o, &["script", "run", "work"]).0, 4);
    ui(&o, json!({ "do": "allow", "file": "work.lua", "hash": "another" }));
    thread::sleep(Duration::from_millis(300));
    assert_eq!(script(&o, "work.lua")["state"], "new");
    let hash = script(&o, "work.lua")["hash"].clone();
    ui(&o, json!({ "do": "allow", "file": "work.lua", "hash": hash }));
    comes("its commands", || script(&o, "work.lua")["commands"] == json!(["fails", "loops", "work"]));
    let (s, _, err) = carterm(&o, &["script", "run", "work", "a text"]);
    assert_eq!((s, &err[..]), (0, ""), "{}", log(&o));
    assert_eq!(fs::read_to_string(o.home.join("made.txt")).unwrap(), "3out\nerr\na text");
    let (s, _, err) = carterm(&o, &["script", "run", "fails"]);
    assert!(s == 1 && err.contains("work.lua:14:") && err.contains("is not there"), "{err}");
    // It is stopped, and the others go on.
    let (s, _, err) = carterm(&o, &["script", "run", "loops"]);
    assert!(s == 1 && err.contains("work.lua:15:") && err.contains("5 seconds"), "{err}");
    comes("the clock", || log(&o).contains("by the clock"));
    let l = log(&o);
    for what in ["started", "opened\topened\tmade", "3out,err,a text\ttrue\ttrue\tnil"] {
        assert!(l.contains(what), "{what}: {l}");
    }
    assert!(script(&o, "work.lua")["error"].as_str().unwrap().contains("work.lua:15:"));
    // Another text is another script.
    write(&o, "work.lua", "this is none");
    comes("that it is another", || { let s = script(&o, "work.lua"); s["state"] == "new" && s["commands"] == json!([]) });
    ui(&o, json!({ "do": "allow", "file": "work.lua" }));
    comes("what is wrong with it", || script(&o, "work.lua")["error"].as_str().is_some_and(|e| e.contains("work.lua:1:")));
    write(&o, "bad.txt", "");
    assert_eq!(carterm(&o, &["script", "check", ".config/carterm/scripts/work.lua"]).0, 1);
}

#[test]
fn the_same_everywhere() {
    let (a, b) = (One::new("sb"), One::new("sc"));
    a.lets_in(&b, "two");
    // Written on a page: allowed with that, and there as well.
    let text = "local c = require 'carterm'\nc.command('here', function() c.log('ran') end)\nc.every(1, function() c.log('tick') end)";
    let saved = answer(&ui(&a, json!({ "do": "save", "file": "both.lua", "text": text })));
    assert!(saved["do"] == "saved" && saved["why"].is_null(), "{saved}");
    comes("it there", || read(&b, "both.lua") == text && script(&b, "both.lua")["commands"] == json!(["here"]));
    assert_eq!(carterm(&b, &["script", "run", "here"]).0, 0);
    // By the clock only where it was written.
    comes("the clock", || log(&a).contains("tick"));
    assert!(log(&b).contains("ran") && !log(&b).contains("tick"));
    // One that somebody has changed meanwhile is not written over.
    let none = answer(&ui(&a, json!({ "do": "save", "file": "both.lua", "hash": "old", "text": "" })));
    assert_eq!(none["why"], "changed");
    // Switched off there, and here.
    ui(&b, json!({ "do": "off", "file": "both.lua", "off": true }));
    comes("that it is off", || script(&a, "both.lua")["state"] == "off");
    assert_eq!(carterm(&a, &["script", "run", "here"]).0, 4);
    // Changed by hand there: both wait for the user's word.
    write(&b, "both.lua", "-- another");
    comes("the change", || read(&a, "both.lua") == "-- another" && script(&a, "both.lua")["state"] == "new");
    assert_eq!(fs::read_to_string(a.home.join(".config/carterm/scripts/old/both.lua")).unwrap(), text);
    ui(&a, json!({ "do": "remove", "file": "both.lua" }));
    comes("that it is gone", || read(&b, "both.lua").is_empty() && script(&b, "both.lua").is_null());
}
