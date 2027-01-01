//! Where the user's scripts run (technical-design.md §24.6): a process beside the service, with a
//! thread and an interpreter for each file. A function of a script is a coroutine: what it asks of
//! the services is done on another thread while the script's other functions go on.
use crate::api::{By, No, no};
use crate::cli::{self, Until, why};
use crate::client::{self, Client};
use crate::remote::{self, Kept, State, Stop, There};
use crate::setup::say;
use crate::term::Line;
use mlua::{ChunkMode, Function, HookTriggers, IntoLua, Lua, LuaOptions, MultiValue, StdLib, Table, Thread, ThreadStatus, Value as Any, VmState};
use serde_json::{Map, Value, json};
use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::rc::Rc;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, Weak};
use std::thread;
use std::time::{Duration, Instant};

const MODULE: &str = include_str!("carterm.lua");
/// So long a script may work on something without waiting for anything.
const LONG: Duration = Duration::from_secs(5);
const MEMORY: usize = 256 << 20;
/// So many functions of one script run at a time; of what happens meanwhile, more is not told.
const MANY: usize = 100;
/// How often the time is looked at, in instructions.
const OFTEN: u32 = 10_000;

enum Msg {
    Event(Value),
    Do { id: u64, command: String, tab: Value, text: Value },
    Done(u64, Result<Value, No>),
}

/// The line to the service.
#[derive(Clone)]
struct Says(Arc<Line>, By, String);
impl Says {
    fn says(&self, mut v: Value) {
        (v["t"], v["n"], v["verb"], v["by"], v["file"]) = ("api".into(), 0.into(), "script".into(), json!(self.1), self.2.clone().into());
        self.0.json(&v);
    }
    fn log(&self, text: &str) {
        self.says(json!({ "do": "log", "text": text }));
    }
}

/// `carterm-service scripts`: the service says which ones to run, and what happens; when it goes,
/// so do they.
pub fn run() -> i32 {
    let by = By { who: "script".into(), key: client::key("scripts"), ..By::default() };
    let Ok(mut c) = Client::here(&by) else { return 1 };
    c.asks("script", json!({ "do": "serve" }));
    let mut files: BTreeMap<String, (Sender<Msg>, Stop, Lines)> = BTreeMap::new();
    while let Some(v) = c.heard() {
        let name = v["file"].as_str().unwrap_or("").to_string();
        let gone = |f: Option<(Sender<Msg>, Stop, Lines)>| if let Some((_, stop, lines)) = f {
            stop.now();
            lines.lock().unwrap().iter().filter_map(Weak::upgrade).for_each(|l| _ = l.socket.shutdown(std::net::Shutdown::Both));
        };
        match v["t"].as_str() {
            Some("load") => {
                gone(files.remove(&name));
                let (to, from) = mpsc::channel();
                let (stop, lines) = (Stop::default(), Lines::default());
                let f = File {
                    says: Says(c.line.clone(), By { name: name.clone(), key: client::key(&name), ..by.clone() }, name.clone()),
                    every: v["every"] == true, to: to.clone(), stop: stop.clone(), lines: lines.clone(),
                };
                let text = v["text"].as_str().unwrap_or("").to_string();
                files.insert(name, (to, stop, lines));
                thread::spawn(move || f.runs(&text, from));
            }
            Some("unload") => gone(files.remove(&name)),
            Some("do") => {
                let id = v["id"].as_u64().unwrap_or(0);
                let m = Msg::Do { id, command: v["command"].as_str().unwrap_or("").into(), tab: v["tab"].clone(), text: v["text"].clone() };
                if files.get(&name).is_none_or(|f| f.0.send(m).is_err()) {
                    Says(c.line.clone(), by.clone(), name).says(json!({ "do": "over", "id": id, "why": say!("这个脚本没有在运行", "this script does not run") }));
                }
            }
            Some("event") => files.values().for_each(|f| _ = f.0.send(Msg::Event(v.clone()))),
            // `failed`: it is a service of before.
            Some("end" | "failed") => break,
            _ => {}
        }
    }
    0
}
type Lines = Arc<Mutex<Vec<Weak<Line>>>>;

struct File {
    says: Says,
    /// What `c.every` asks for is done here, and not by another service.
    every: bool,
    to: Sender<Msg>,
    stop: Stop,
    lines: Lines,
}

/// What a script has added.
#[derive(Default)]
struct Made {
    commands: BTreeMap<String, Function>,
    on: Vec<(String, Function)>,
    /// How often, when next, and the task that does it now.
    every: Vec<(Duration, Function, Instant, Option<u64>)>,
}
struct Task {
    thread: Thread,
    /// Whoever wants to know how that command ends.
    of: Option<u64>,
}
struct Script {
    lua: Lua,
    made: Rc<RefCell<Made>>,
    until: Rc<Cell<Option<Instant>>>,
    /// Makes a task of a function; and a tab of what is known of one.
    task: Function,
    tab: Function,
    tasks: BTreeMap<u64, Task>,
    sleeps: Vec<(Instant, u64)>,
    last: u64,
}

impl File {
    fn runs(&self, text: &str, from: Receiver<Msg>) {
        let made = Rc::new(RefCell::new(Made::default()));
        let until = Rc::new(Cell::new(None));
        let mut s = match self.begins(&made, &until) {
            Ok(s) => s,
            Err(e) => return self.says.says(json!({ "do": "ready", "error": text_of(&e) })),
        };
        let first = match compiled(&s.lua, &self.says.2, text) {
            Ok(f) => f,
            Err(e) => return self.says.says(json!({ "do": "ready", "error": text_of(&e) })),
        };
        let mut told = Value::Null;
        self.starts(&mut s, first, MultiValue::new(), None);
        let mut started = false;
        loop {
            // The file itself is the first task.
            if !started && !s.tasks.contains_key(&1) {
                started = true;
                self.event(&mut s, &json!({ "event": "started" }));
            }
            let now = {
                let m = made.borrow();
                let mut events: Vec<&str> = m.on.iter().map(|o| &o.0[..]).filter(|e| *e != "started").collect();
                events.sort();
                events.dedup();
                json!({ "do": "ready", "commands": m.commands.keys().collect::<Vec<_>>(), "events": events })
            };
            if now != told {
                self.says.says(now.clone());
                told = now;
            }
            let next = s.sleeps.iter().map(|x| x.0).chain(made.borrow().every.iter().filter(|e| self.every && e.3.is_none()).map(|e| e.2)).min();
            let m = match next {
                Some(t) => from.recv_timeout(t.saturating_duration_since(Instant::now())),
                None => from.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            if self.stop.is() {
                return;
            }
            match m {
                Ok(Msg::Event(e)) => self.event(&mut s, &e),
                Ok(Msg::Do { id, command, tab, text }) => {
                    let f = made.borrow().commands.get(&command).cloned();
                    match f {
                        Some(f) => {
                            let args = (|| Ok::<_, mlua::Error>(MultiValue::from_vec(vec![known_tab(&s, &tab)?, lua_of(&s.lua, &text)?])))();
                            self.starts(&mut s, f, args.unwrap_or_default(), Some(id));
                        }
                        None => self.says.says(json!({ "do": "over", "id": id, "why": why(&no("script")) })),
                    }
                }
                Ok(Msg::Done(id, r)) => self.goes_on(&mut s, id, r),
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => return,
            }
            let now = Instant::now();
            while let Some(i) = s.sleeps.iter().position(|x| x.0 <= now) {
                let (_, id) = s.sleeps.remove(i);
                self.goes_on(&mut s, id, Ok(Value::Null));
            }
            if self.every {
                let due: Vec<(usize, Function)> = made.borrow().every.iter().enumerate().filter(|(_, e)| e.3.is_none() && e.2 <= now).map(|(i, e)| (i, e.1.clone())).collect();
                for (i, f) in due {
                    made.borrow_mut().every[i].3 = Some(s.last + 1);
                    self.starts(&mut s, f, MultiValue::new(), None);
                }
            }
        }
    }

    fn begins(&self, made: &Rc<RefCell<Made>>, until: &Rc<Cell<Option<Instant>>>) -> mlua::Result<Script> {
        let lua = Lua::new_with(StdLib::ALL_SAFE, LuaOptions::default())?;
        lua.set_memory_limit(MEMORY)?;
        let (u, stop) = (until.clone(), self.stop.clone());
        lua.set_global_hook(HookTriggers::new().every_nth_instruction(OFTEN), move |_, d| {
            let over = u.get().map_or(Duration::ZERO, |t| Instant::now().saturating_duration_since(t));
            if over.is_zero() && !stop.is() {
                return Ok(VmState::Continue);
            }
            // It catches what it is told, and goes on and on: it may stay, but without the processor.
            while over > LONG {
                thread::park();
            }
            let at = match (d.source().short_src, d.current_line()) { (Some(s), Some(l)) => format!("{s}:{l}: "), _ => String::new() };
            Err(mlua::Error::runtime(at + &say!("连续运算超过 {} 秒，中止了", "stopped: it has worked for {} seconds without a pause", LONG.as_secs())))
        })?;
        let host = lua.create_table()?;
        let m = made.clone();
        host.set("command", lua.create_function(move |_, (name, f): (String, Function)| { m.borrow_mut().commands.insert(name, f); Ok(()) })?)?;
        let m = made.clone();
        host.set("on", lua.create_function(move |_, (event, f): (String, Function)| {
            let is = event == "started" || crate::events::ALL_OF_THEM.contains(&&event[..]);
            if is {
                m.borrow_mut().on.push((event, f));
            }
            Ok(is)
        })?)?;
        let m = made.clone();
        host.set("every", lua.create_function(move |_, (s, f): (f64, Function)| {
            let d = Duration::from_secs_f64(if s.is_finite() { s.clamp(1.0, 1e8) } else { 1e8 });
            m.borrow_mut().every.push((d, f, Instant::now() + d, None));
            Ok(())
        })?)?;
        let says = self.says.clone();
        host.set("log", lua.create_function(move |_, t: mlua::String| { says.log(&t.to_string_lossy()); Ok(()) })?)?;
        // Where a script cannot be left meanwhile: in a comparison of its own, in a coroutine of its own.
        let (by, stop, u) = (self.says.1.clone(), self.stop.clone(), until.clone());
        host.set("does", lua.create_function(move |lua, (what, a): (String, Any)| {
            let (had, began) = (u.take(), Instant::now());
            let r = if what == "sleep" { thread::sleep(seconds(&json_of(&a, 0))); Ok(Value::Null) } else { does(&by, &what, &json_of(&a, 0), &stop) };
            u.set(had.map(|t| t + began.elapsed()));
            said(lua, r)
        })?)?;
        let (task, tab): (Function, Function) = lua.load(MODULE).set_name("=carterm").call(host)?;
        // Each is one file.
        let package: Table = lua.globals().get("package")?;
        package.set("path", "")?;
        package.set("cpath", "")?;
        Ok(Script { lua, made: made.clone(), until: until.clone(), task, tab, tasks: BTreeMap::new(), sleeps: vec![], last: 0 })
    }

    fn event(&self, s: &mut Script, e: &Value) {
        let all: Vec<Function> = s.made.borrow().on.iter().filter(|o| e["event"] == *o.0).map(|o| o.1.clone()).collect();
        if all.is_empty() {
            return;
        }
        let mut more = e.clone();
        let t = more.as_object_mut().and_then(|o| { o.remove("t"); o.remove("tab") }).unwrap_or_default();
        for f in all {
            if s.tasks.len() >= MANY {
                return self.says.log(&say!("同时运行的太多，略过了 {}", "too much runs at a time: {} is passed over", e["event"].as_str().unwrap_or("")));
            }
            let args = (|| Ok::<_, mlua::Error>(MultiValue::from_vec(vec![known_tab(s, &t)?, lua_of(&s.lua, &more)?])))();
            self.starts(s, f, args.unwrap_or_default(), None);
        }
    }
    fn starts(&self, s: &mut Script, f: Function, args: MultiValue, of: Option<u64>) {
        s.last += 1;
        let id = s.last;
        match s.task.call::<Thread>(f) {
            Ok(thread) => {
                s.tasks.insert(id, Task { thread, of });
                self.steps(s, id, args);
            }
            Err(e) => self.over(s, id, of, Some(text_of(&e))),
        }
    }
    fn goes_on(&self, s: &mut Script, id: u64, r: Result<Value, No>) {
        match said(&s.lua, r) {
            Ok(a) => self.steps(s, id, a),
            Err(e) => { let of = s.tasks.remove(&id).and_then(|t| t.of); self.over(s, id, of, Some(text_of(&e))) }
        }
    }
    /// Until it waits for something, or is over.
    fn steps(&self, s: &mut Script, id: u64, args: MultiValue) {
        let Some(t) = s.tasks.get(&id) else { return };
        let (thread, of) = (t.thread.clone(), t.of);
        s.until.set(Some(Instant::now() + LONG));
        let r = thread.resume::<MultiValue>(args);
        s.until.set(None);
        let asked = match r {
            Ok(v) if thread.status() == ThreadStatus::Resumable => v,
            r => {
                s.tasks.remove(&id);
                return self.over(s, id, of, r.err().map(|e| text_of(&e)));
            }
        };
        let mut a = asked.into_iter();
        let what = match a.next() { Some(Any::String(w)) => w.to_string_lossy(), _ => "sleep".into() };
        let a = a.next().map_or(Value::Null, |v| json_of(&v, 0));
        if what == "sleep" {
            return s.sleeps.push((Instant::now() + seconds(&a), id));
        }
        let (by, to, stop, lines) = (self.says.1.clone(), self.to.clone(), self.stop.clone(), self.lines.clone());
        thread::spawn(move || {
            client::watched(&lines);
            _ = to.send(Msg::Done(id, does(&by, &what, &a, &stop)));
        });
    }
    fn over(&self, s: &Script, id: u64, of: Option<u64>, error: Option<String>) {
        if let Some(e) = s.made.borrow_mut().every.iter_mut().find(|e| e.3 == Some(id)) {
            (e.2, e.3) = (Instant::now() + e.0, None);
        }
        if let Some(e) = &error {
            self.says.says(json!({ "do": "broke", "error": e }));
        }
        if let Some(of) = of {
            self.says.says(json!({ "do": "over", "id": of, "why": error }));
        }
    }
}

/// Not run: only whether it can be read.
pub fn check(name: &str, text: &str) -> Result<(), String> {
    compiled(&Lua::new(), name, text).map(|_| ()).map_err(|e| text_of(&e))
}
fn compiled(lua: &Lua, name: &str, text: &str) -> mlua::Result<Function> {
    lua.load(text).set_name(format!("@{name}")).set_mode(ChunkMode::Text).into_function()
}

/// Without the way that it came.
fn text_of(e: &mlua::Error) -> String {
    let s = match e {
        mlua::Error::RuntimeError(s) | mlua::Error::SyntaxError { message: s, .. } => s.clone(),
        mlua::Error::CallbackError { cause, .. } | mlua::Error::WithContext { cause, .. } => return text_of(cause),
        e => e.to_string(),
    };
    s.split("\nstack traceback:").next().unwrap_or("").trim().into()
}

// Between the two.

fn seconds(a: &Value) -> Duration {
    Duration::from_secs_f64(a["seconds"].as_f64().filter(|s| s.is_finite()).unwrap_or(0.0).clamp(0.0, 1e8))
}
/// As `coroutine.yield` returns it: whether it was done, and what came of it or why not.
fn said(lua: &Lua, r: Result<Value, No>) -> mlua::Result<MultiValue> {
    Ok(match r {
        Ok(v) => MultiValue::from_vec(vec![Any::Boolean(true), lua_of(lua, &v)?]),
        Err(n) => MultiValue::from_vec(vec![Any::Boolean(false), why(&n).into_lua(lua)?]),
    })
}
fn known_tab(s: &Script, t: &Value) -> mlua::Result<Any> {
    if t["id"].is_string() { s.tab.call(lua_of(&s.lua, t)?) } else { Ok(Any::Nil) }
}
fn lua_of(lua: &Lua, v: &Value) -> mlua::Result<Any> {
    Ok(match v {
        Value::Null => Any::Nil,
        Value::Bool(b) => Any::Boolean(*b),
        Value::Number(n) => n.as_i64().map_or_else(|| Any::Number(n.as_f64().unwrap_or(0.0)), Any::Integer),
        Value::String(s) => s.as_str().into_lua(lua)?,
        Value::Array(l) => {
            let t = lua.create_table_with_capacity(l.len(), 0)?;
            for v in l {
                t.raw_push(lua_of(lua, v)?)?;
            }
            Any::Table(t)
        }
        Value::Object(m) => {
            let t = lua.create_table_with_capacity(0, m.len())?;
            for (k, v) in m {
                t.raw_set(k.as_str(), lua_of(lua, v)?)?;
            }
            Any::Table(t)
        }
    })
}
fn json_of(v: &Any, deep: usize) -> Value {
    match v {
        Any::Boolean(b) => (*b).into(),
        Any::Integer(i) => (*i).into(),
        // 3.0 as well.
        Any::Number(n) if n.fract() == 0.0 && n.abs() < 1e15 => (*n as i64).into(),
        Any::Number(n) => json!(n),
        Any::String(s) => s.to_string_lossy().into(),
        Any::Table(t) if deep < 8 => match t.raw_len() {
            0 => Value::Object(t.pairs::<Any, Any>().flatten().filter_map(|(k, v)| Some((k.as_string()?.to_string_lossy(), json_of(&v, deep + 1)))).collect::<Map<_, _>>()),
            _ => t.sequence_values::<Any>().flatten().map(|v| json_of(&v, deep + 1)).collect(),
        },
        _ => Value::Null,
    }
}

// What a script asks.

fn does(by: &By, what: &str, a: &Value, stop: &Stop) -> Result<Value, No> {
    let text = |k: &str| a[k].as_str().unwrap_or("");
    let given = |k: &str| a[k].as_str().filter(|s| !s.is_empty());
    let within = a["timeout"].as_f64().filter(|s| *s >= 0.0 && *s < 1e9).map(Duration::from_secs_f64);
    // A line for the shell, or a program and what it is given.
    let line = |k: &str| match &a[k] {
        Value::String(s) => Some(s.clone()).filter(|s| !s.trim().is_empty()),
        Value::Array(l) => cli::line(&l.iter().map(|w| w.as_str().map_or_else(|| w.to_string(), String::from)).collect::<Vec<_>>()),
        _ => None,
    };
    match what {
        "tabs" => {
            let (all, ..) = cli::all_tabs(by, a["here"] == true)?;
            Ok(all.into_iter().map(|(s, r)| { let mut v = json!(r); v["service"] = s.into(); v }).collect())
        }
        "tab" => match client::tab(by, Some(text("tab"))) {
            Ok(mut f) => f.client.ask("tab", json!({ "tab": f.id, "deep": true })),
            Err(No("tab", _)) => Ok(Value::Null),
            Err(e) => Err(e),
        },
        "open" => {
            let v = cli::opens(by, given("on"), given("host"), json!({ "command": line("run"), "cwd": a["cwd"], "name": a["name"], "split": a["split"], "beside": a["beside"], "focus": a["focus"] == true }))?;
            // It takes carTerm a moment to have its terminal.
            let (id, since) = (v["id"].as_str().unwrap_or("").to_lowercase(), Instant::now());
            while since.elapsed() < Duration::from_secs(5) && !stop.is() {
                if let Ok(mut f) = client::tab(by, Some(&id)) && let Ok(r) = f.client.ask("tab", json!({ "tab": f.id, "deep": false })) {
                    return Ok(r);
                }
                thread::sleep(Duration::from_millis(100));
            }
            Ok(json!({ "id": id, "name": text("name") }))
        }
        "look" => {
            let mut f = client::tab(by, given("tab"))?;
            let v = f.client.ask("look", json!({ "tab": f.id, "lines": a["lines"].as_u64().unwrap_or(0), "last": a["last"] == true, "coloured": a["ansi"] == true }))?;
            Ok(cli::trimmed(v["text"].as_str().unwrap_or("")).into())
        }
        "type" | "rename" | "close" | "select" | "status" => {
            let mut f = client::tab(by, given("tab"))?;
            let mut a = a.clone();
            a["tab"] = f.id.clone().into();
            f.client.ask(what, a)
        }
        "wait" => {
            let mut f = client::tab(by, given("tab"))?;
            let until = match (given("text"), &a["quiet"]) {
                (Some(t), _) => Until::Text(t.into()),
                (None, Value::Number(n)) => Until::Quiet(n.as_f64().unwrap_or(crate::api::QUIET)),
                (None, Value::Bool(true)) => Until::Quiet(crate::api::QUIET),
                _ => Until::Prompt,
            };
            Ok((cli::wait(&mut f.client, &f.id, &until, within, stop)? == 0).into())
        }
        "hosts" => Ok(Client::here(by)?.ask("hosts", Value::Null)?["machines"].take()),
        "here" => {
            let s = Client::here(by)?.ask("state", Value::Null)?;
            Ok(json!({ "machine": s["name"], "service": s["id"], "version": s["version"], "window": s["desk"] }))
        }
        "run" => runs(by, text("host"), line("command"), given("cwd"), given("job"), within, stop),
        "read" => {
            let (f, path) = cli::at(by, text("file"))?;
            remote::text(&f.disk, &path).map(Value::String)
        }
        "write" => {
            let (f, path) = cli::at(by, text("file"))?;
            cli::writes(by, &f, &path, text("text").as_bytes(), true).map(|()| Value::Null)
        }
        "list" => {
            let (f, path) = cli::at(by, text("file"))?;
            let all = f.disk.list(&path).map_err(|e| No("none", format!("{path}: {e}")))?;
            Ok(all.iter().filter(|(n, _)| n != "." && n != "..").map(|(n, l)| json!({ "name": n, "folder": l.is_dir(), "size": l.size, "modified": l.modified })).collect())
        }
        "show" => {
            let (host, path) = cli::split(text("file"));
            cli::show_there(by, host, path, json!({ "edit": a["edit"] == true }))
        }
        "notify" => Client::here(by)?.ask("notify", a.clone()),
        "ask" => match Client::here(by)?.ask("ask", a.clone()) {
            Ok(v) => Ok(match a["options"].as_array() { Some(l) if !l.is_empty() => l.get(v["n"].as_u64().unwrap_or(0) as usize).cloned().unwrap_or_default(), _ => true.into() }),
            Err(No("declined" | "nobody", _)) => Ok(Value::Null),
            Err(e) => Err(e),
        },
        _ => Err(no("old")),
    }
}
fn runs(by: &By, host: &str, command: Option<String>, cwd: Option<&str>, job: Option<&str>, within: Option<Duration>, stop: &Stop) -> Result<Value, No> {
    if command.is_none() && job.is_none() || job.is_some_and(|j| !remote::is_job(j)) {
        return Err(No("usage", say!("c.run 要写命令；任务名只能有字母、数字和 . _ -", "c.run needs a command; a job's name is made of letters, digits, . _ -")));
    }
    if let Some(c) = &command && !host.is_empty() {
        cli::allow(by, host, if job.is_some() { "job" } else { "run" }, job.unwrap_or(""), &cwd.map_or(c.clone(), |d| format!("cd {d}\n{c}")), job)?;
    }
    let (t, mut c) = if host.is_empty() { (There::here(), Client::here(by)?) } else { let mut c = Client::here(by)?; (There::find(&mut c, host)?, c) };
    if let Some(j) = job {
        let r = remote::wait_for(&mut c, &t, j, command.as_deref(), cwd, within.unwrap_or(Duration::from_secs(86_400)), stop)?;
        let state = match &r.state { State::Ended(_) => "ended", State::Running => "running", State::Stopped => "stopped", State::Gone => "gone", State::Other(_) => "other", State::None => "none" };
        return Ok(json!({ "code": if let State::Ended(s) = r.state { Some(s) } else { None }, "out": r.output, "err": "", "state": state }));
    }
    let kept = Arc::new(Mutex::new(Kept::default()));
    let k = kept.clone();
    let r = remote::run(&t, &remote::line(&command.unwrap_or_default(), cwd, false), false, within, stop, Arc::new(move |w, b: &[u8]| k.lock().unwrap().take(w, b))).map_err(|e| No("none", e.to_string()))?;
    let k = kept.lock().unwrap();
    Ok(json!({ "code": r.status, "out": String::from_utf8_lossy(&k.out), "err": String::from_utf8_lossy(&k.err), "timed_out": r.timed_out }))
}
