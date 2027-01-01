//! What the user is asked before a program does it, and what a program asks them itself
//! (technical-design.md §24.5). It shows in carTerm's window, on the pages that are connected, and
//! in the windows of the network's other services; the first answer counts, and the rest go.
use crate::term::Line;
use crate::{api, mesh, sys, web};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

/// Nobody answers for so long: then it is not allowed.
const PATIENCE: Duration = Duration::from_secs(120);

/// Whoever shows it has the words for its `kind`: `type` and `close` a tab; `run`, `job`, `write`,
/// `new` and `edit` on a machine; `ask`: the program's own question, in `title`.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Question {
    pub id: String,
    pub kind: String,
    /// Who asks (`claude`), and the name of the tab that it runs in.
    pub by: String,
    pub from: String,
    /// What it is about: the name of a tab, a machine, a file or a job.
    pub machine: String,
    pub what: String,
    pub title: String,
    /// What would be typed, or run.
    pub detail: String,
    /// The machine is tagged red.
    pub red: bool,
    /// It can be allowed until the service ends.
    pub always: bool,
    /// Of `ask`.
    pub options: Vec<String>,
}

#[derive(Debug, PartialEq)]
pub enum Answer {
    /// Of `ask`: which option. Of the others: 0 yes, 1 from now on.
    Is(usize),
    No,
    Nobody,
}

#[derive(Default)]
struct Asked {
    ours: Vec<(Question, Option<i64>)>,
    /// Those of the other services, by their ids.
    theirs: BTreeMap<String, Vec<Question>>,
}
static ASKED: Mutex<Asked> = Mutex::new(Asked { ours: vec![], theirs: BTreeMap::new() });
static SAID: Condvar = Condvar::new();

/// Until somebody answers; or whoever wants to know has gone.
pub fn ask(mut q: Question, line: &Line) -> Answer {
    q.id = sys::uuid();
    let id = q.id.clone();
    ASKED.lock().unwrap().ours.push((q, None));
    told();
    let until = Instant::now() + PATIENCE;
    let mut a = ASKED.lock().unwrap();
    let said = loop {
        let Some(i) = a.ours.iter().position(|(q, _)| q.id == id) else { break None };
        if a.ours[i].1.is_some() || line.is_over() || Instant::now() >= until {
            break a.ours.remove(i).1;
        }
        a = SAID.wait_timeout(a, Duration::from_millis(250)).unwrap().0;
    };
    drop(a);
    told();
    match said {
        None => Answer::Nobody,
        Some(n) => usize::try_from(n).map_or(Answer::No, Answer::Is),
    }
}

/// `n`: which; -1: no. One of another service goes there.
pub fn answer(id: &str, n: i64) {
    let mut a = ASKED.lock().unwrap();
    if let Some(q) = a.ours.iter_mut().find(|q| q.0.id == id) {
        q.1.get_or_insert(n);
        SAID.notify_all();
        return;
    }
    let to: Vec<String> = a.theirs.iter().filter(|(_, l)| l.iter().any(|q| q.id == id)).map(|(k, _)| k.clone()).collect();
    a.theirs.values_mut().for_each(|l| l.retain(|q| q.id != id));
    drop(a);
    to.iter().for_each(|s| _ = mesh::send(s, &json!({ "t": "answered", "id": id, "n": n })));
    told();
}

/// What is asked here and not answered yet, for the others.
pub fn ours() -> Value {
    ASKED.lock().unwrap().ours.iter().filter(|q| q.1.is_none()).map(|q| json!(q.0)).collect()
}
/// What another service is asking; `Null`: nothing, or it does not say.
pub fn theirs(service: &str, list: &Value) {
    let l: Vec<Question> = serde_json::from_value(list.clone()).unwrap_or_default();
    let mut a = ASKED.lock().unwrap();
    if a.theirs.get(service).map_or(l.is_empty(), |had| *had == l) {
        return;
    }
    if l.is_empty() { _ = a.theirs.remove(service) } else { _ = a.theirs.insert(service.into(), l) }
    drop(a);
    here();
}
/// That one is gone: whoever asked there waits for nobody here.
pub fn gone(service: &str) {
    theirs(service, &Value::Null);
}
/// All that can be answered here.
pub fn all() -> Value {
    let a = ASKED.lock().unwrap();
    a.ours.iter().filter(|q| q.1.is_none()).map(|q| &q.0).chain(a.theirs.values().flatten()).map(|q| json!(q)).collect()
}
/// For a page: it has lines of its own to the other services.
pub fn page() -> Value {
    json!({ "t": "asks", "list": ours() })
}

fn here() {
    api::to_desk(json!({ "t": "asks", "list": all() }));
}
fn told() {
    here();
    web::web().says(page());
    mesh::changed();
}
