//! What happens in the terminals of this service, for programs and scripts that wait for it
//! (technical-design.md §24.3, §24.6). Looked for a few times a second, and only while somebody
//! wants to know.
use crate::status::{BLOCKED, DONE};
use crate::term::Line;
use crate::{ALL, away, link::link, web};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Mutex, Weak};
use std::thread;
use std::time::Duration;

pub const ALL_OF_THEM: [&str; 9] = ["opened", "closed", "connected", "disconnected", "finished", "waiting", "done", "bell", "directory"];
const OFTEN: Duration = Duration::from_millis(250);

type Watcher = (Weak<Line>, Vec<String>);
static WATCH: Mutex<Vec<Watcher>> = Mutex::new(vec![]);
static RUNS: AtomicBool = AtomicBool::new(false);

/// In place of what was told there before.
pub fn watch(line: &Arc<Line>, which: Vec<String>) {
    let mut w = WATCH.lock().unwrap();
    w.retain(|(l, _)| l.as_ptr() != Arc::as_ptr(line));
    if which.is_empty() {
        return;
    }
    w.push((Arc::downgrade(line), which));
    drop(w);
    if !RUNS.swap(true, SeqCst) {
        thread::spawn(run);
    }
}

/// A terminal as it was when this last looked.
struct Was {
    tab: Value,
    bells: u32,
    ran: u64,
    state: i32,
    place: Vec<u8>,
    connected: bool,
    ended: bool,
}

fn look(had: &BTreeMap<String, Was>) -> (BTreeMap<String, Was>, Vec<Value>) {
    let (mut now, mut news) = (BTreeMap::new(), vec![]);
    let names: BTreeMap<String, String> = web::web().away.kit().into_iter().flat_map(|k| k.tabs).filter(|t| t.named).filter_map(|t| Some((t.id.to_lowercase(), t.web.get("title")?.as_str()?.to_string()))).collect();
    let me = link().who().map(|w| w.1).unwrap_or_else(crate::os::hostname);
    for t in ALL.get().map(|a| a.all()).unwrap_or_default() {
        let id = t.id.to_lowercase();
        let (w, ran) = {
            let mut n = t.now.lock().unwrap();
            let title = names.get(&id).cloned().unwrap_or_else(|| away::plain(&String::from_utf8_lossy(n.core.title())));
            let machine = t.host.clone().unwrap_or_else(|| me.clone());
            let name = if title.is_empty() { machine.clone() } else { format!("{machine} · {title}") };
            let (ended, place, printed) = (n.ended.is_some() || n.closed, n.core.place().to_vec(), n.end > 0);
            let news = n.core.news();
            let ran: Vec<_> = news.ran.iter().cloned().collect();
            let w = Was {
                tab: json!({ "id": id, "name": name, "machine": machine, "title": title, "host": t.host }),
                bells: news.bells, ran: ran.last().map_or(0, |r| r.n), state: news.board.top().map_or(0, |r| r.state),
                place, connected: t.host.is_some() && printed && !ended, ended,
            };
            (w, ran)
        };
        let old = had.get(&id);
        let mut say = |what: &str, mut e: Value| {
            (e["event"], e["tab"]) = (what.into(), w.tab.clone());
            news.push(e);
        };
        if old.is_none() && !w.ended {
            say("opened", json!({}));
        }
        if w.connected && !old.is_some_and(|o| o.connected) {
            say("connected", json!({ "machine": t.host }));
        }
        if let Some(o) = old {
            for r in ran.iter().filter(|r| r.n > o.ran) {
                say("finished", json!({ "command": r.command, "code": r.code, "seconds": (r.seconds * 10.0).round() / 10.0 }));
            }
            if w.bells != o.bells {
                say("bell", json!({}));
            }
            if w.place != o.place && !w.place.is_empty() {
                say("directory", json!({ "folder": folder(&w.place) }));
            }
            if w.state != o.state && [BLOCKED, DONE].contains(&w.state) {
                say(if w.state == DONE { "done" } else { "waiting" }, json!({}));
            }
            if o.connected && !w.connected {
                say("disconnected", json!({ "machine": t.host }));
            }
            if w.ended && !o.ended {
                say("closed", json!({}));
            }
        }
        now.insert(id, w);
    }
    for (_, w) in had.iter().filter(|(id, w)| !now.contains_key(*id) && !w.ended) {
        if w.connected {
            news.push(json!({ "event": "disconnected", "tab": w.tab, "machine": w.tab["host"] }));
        }
        news.push(json!({ "event": "closed", "tab": w.tab }));
    }
    (now, news)
}
/// `file://host/a%20b` as a path.
fn folder(place: &[u8]) -> String {
    let s = String::from_utf8_lossy(place);
    let Some(p) = s.strip_prefix("file://").or_else(|| s.strip_prefix("kitty-shell-cwd://")) else { return s.into_owned() };
    let p = p.find('/').map_or("", |i| &p[i..]).as_bytes();
    let (mut out, mut i) = (vec![], 0);
    while i < p.len() {
        match (p[i], p.get(i + 1..i + 3).and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok())) {
            (b'%', Some(b)) => { out.push(b); i += 3; }
            (b, _) => { out.push(b); i += 1; }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn run() {
    // What there is already is no news.
    let (mut had, _) = look(&BTreeMap::new());
    loop {
        thread::sleep(OFTEN);
        let all: Vec<(Arc<Line>, Vec<String>)> = {
            let mut w = WATCH.lock().unwrap();
            w.retain(|(l, _)| l.upgrade().is_some_and(|l| !l.is_over()));
            if w.is_empty() {
                RUNS.store(false, SeqCst);
                return;
            }
            w.iter().filter_map(|(l, e)| Some((l.upgrade()?, e.clone()))).collect()
        };
        let (now, news) = look(&had);
        had = now;
        for mut e in news {
            e["t"] = "event".into();
            let what = e["event"].as_str().unwrap_or("").to_string();
            all.iter().filter(|(_, w)| w.contains(&what)).for_each(|(l, _)| _ = l.json(&e));
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn folders() {
        for (p, is) in [("file://pc/home/a%20b", "/home/a b"), ("file:///C:/x", "/C:/x"), ("/plain", "/plain"), ("file://pc/%E4%B8%AD", "/中")] {
            assert_eq!(super::folder(p.as_bytes()), is);
        }
    }
}
