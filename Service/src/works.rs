//! The commands that programs run through carTerm, for the user to see and to stop
//! (technical-design.md §24.8). Whoever runs one says so on a line that stays; when that goes, the
//! command is over.
use crate::term::{Line, milliseconds};
use crate::{api, procs, sys, web};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, Weak};
use std::thread;
use std::time::Duration;

/// So many are kept that have ended.
const KEPT: usize = 200;
/// So much of what one has printed.
const OUTPUT: usize = 16 << 10;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Work {
    pub id: String,
    /// run, edit, write, script.
    pub kind: String,
    /// As its user calls it; the one that runs here as well.
    pub machine: String,
    /// The command, or the file.
    pub what: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub job: Option<String>,
    /// Who runs it, and in which tab.
    pub by: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tab: Option<String>,
    /// Milliseconds since 1970.
    pub began: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ended: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<i32>,
    /// By the user.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub stopped: bool,
    /// Nobody waits for it any more; it goes on there.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub left: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub output: String,
    /// It was there before whoever waits for it now.
    #[serde(skip)]
    known: bool,
}

#[derive(Default)]
struct Works {
    all: Vec<Work>,
    lines: BTreeMap<String, Weak<Line>>,
}
static WORKS: Mutex<Works> = Mutex::new(Works { all: vec![], lines: BTreeMap::new() });

/// Returns its id: that of the same job, if it is known; who only waits for one says its name alone.
pub fn begins(mut w: Work, line: &Arc<Line>) -> String {
    let mut a = WORKS.lock().unwrap();
    let at = w.job.as_ref().and_then(|j| a.all.iter().position(|x| x.job.as_ref() == Some(j) && x.machine == w.machine && x.ended.is_none() && (w.what == *j || w.what == x.what)));
    let id = match at {
        Some(i) => {
            (a.all[i].left, a.all[i].known) = (false, true);
            a.all[i].id.clone()
        }
        None => {
            (w.id, w.began) = (sys::uuid(), milliseconds());
            a.all.push(w.clone());
            w.id
        }
    };
    a.lines.insert(id.clone(), Arc::downgrade(line));
    let over = a.all.iter().filter(|w| w.ended.is_some()).count().saturating_sub(KEPT);
    let mut n = 0;
    a.all.retain(|w| w.ended.is_none() || { n += 1; n > over });
    drop(a);
    told();
    id
}

/// What is new of it: `output`, and with `status` its end; `left`: nobody waits for it; `drop`: it
/// was none, or, with `status`, had ended before.
pub fn says(id: &str, v: &Value) {
    let mut a = WORKS.lock().unwrap();
    let Some(i) = a.all.iter().position(|w| w.id == id) else { return };
    if v["drop"] == true && !(a.all[i].known && v["status"].is_i64()) {
        a.all.remove(i);
        a.lines.remove(id);
        drop(a);
        return told();
    }
    let w = &mut a.all[i];
    if let Some(o) = v["output"].as_str() {
        w.output = o[o.ceil_char_boundary(o.len().saturating_sub(OUTPUT))..].into();
    }
    let now = w.clone();
    let status = v["status"].as_i64();
    if let Some(s) = status {
        (w.status, w.ended, w.left) = (Some(s as i32), Some(milliseconds()), false);
        w.stopped |= v["stopped"] == true;
    }
    let left = v["left"] == true;
    w.left |= left;
    if status.is_some() || left {
        a.lines.remove(id);
        drop(a);
        return told();
    }
    drop(a);
    api::to_desk(json!({ "t": "work", "work": now }));
}

/// Its line is gone: so is the command.
pub fn over(line: &Arc<Line>) {
    let gone: Vec<String> = {
        let a = WORKS.lock().unwrap();
        a.lines.iter().filter(|(_, l)| l.as_ptr() == Arc::as_ptr(line)).map(|(id, _)| id.clone()).collect()
    };
    for id in gone {
        let is_job = WORKS.lock().unwrap().all.iter().any(|w| w.id == id && w.job.is_some());
        says(&id, &if is_job { json!({ "left": true }) } else { json!({ "status": -1 }) });
    }
}

/// The user does not want it any more. Whoever runs it is told; a job that nobody waits for is
/// stopped where it is, as `carterm run --job … --stop` does.
pub fn stop(id: &str) -> bool {
    let (w, line) = {
        let mut a = WORKS.lock().unwrap();
        let line = a.lines.get(id).and_then(Weak::upgrade);
        let Some(w) = a.all.iter_mut().find(|w| w.id == id && w.ended.is_none()) else { return false };
        w.stopped = true;
        (w.clone(), line)
    };
    if let Some(l) = &line {
        l.json(&json!({ "t": "stop", "id": id }));
    }
    if let Some(job) = w.job.clone().filter(|_| line.is_none()) {
        thread::spawn(move || {
            let r = procs::ended(&mut api::command(&["run", &w.machine, "--job", &job, "--stop"]), Duration::from_secs(60));
            let ok = r.is_some_and(|r| r.0 == 0);
            if !ok && let Some(w) = WORKS.lock().unwrap().all.iter_mut().find(|x| x.id == w.id) {
                // It may be tried again.
                w.stopped = false;
            }
            says(&w.id, &if ok { json!({ "status": 143, "stopped": true }) } else { json!({ "left": true }) });
        });
    }
    told();
    true
}

pub fn list() -> Value {
    json!(WORKS.lock().unwrap().all)
}
/// For a page: the latest, without what they have printed; that it asks for.
pub fn page() -> Value {
    let a = WORKS.lock().unwrap();
    let list: Vec<Value> = a.all.iter().rev().take(30).map(|w| json!(Work { output: String::new(), ..w.clone() })).collect();
    json!({ "t": "works", "list": list, "now": milliseconds() })
}
pub fn one(id: &str) -> Value {
    WORKS.lock().unwrap().all.iter().find(|w| w.id == id).map_or(Value::Null, |w| json!(w))
}
fn told() {
    api::to_desk(json!({ "t": "works", "list": list() }));
    web::web().says(page());
}
