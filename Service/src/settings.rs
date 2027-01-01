//! What is set on the page (technical-design.md §23.12): machines, how it looks, who may come
//! in, and the service itself. A Mac with carTerm open answers the same questions itself
//! (`WebSettings` in the app).
use crate::own::{self, Wrong};
use crate::peer::Peer;
use crate::web::Web;
use crate::{os, sys, tailscale};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::process::Stdio;
use std::sync::Arc;
use std::thread;
use std::time::Duration;

#[derive(Default, Deserialize)]
#[serde(default)]
struct Asked {
    t: String,
    n: i64,
    name: String,
    was: Option<String>,
    set: Map<String, Value>,
    what: String,
    value: Option<String>,
}

/// One of ours; what it is.
fn asked(text: &str) -> Option<Asked> {
    serde_json::from_str::<Asked>(text).ok().filter(|a| ["machine", "keep", "drop", "settings", "set"].contains(&a.t.as_str()))
}

/// false: it is about something else.
pub fn said(web: &'static Web, p: &Arc<Peer>, text: &str) -> bool {
    let Some(a) = asked(text) else { return false };
    let p = p.clone();
    thread::spawn(move || {
        // Only while no carTerm is there: on a Mac it keeps all that itself.
        let r = if web.is_a_server() { answer(web, &p, &a) } else { Err(["closed".into(), "closed".into()]) };
        let mut v = r.unwrap_or_else(|why| if why[0] == why[1] { json!({ "why": why[0] }) } else { json!({ "why": why }) });
        (v["t"], v["n"]) = (a.t.into(), a.n.into());
        p.send(crate::away::json(v));
    });
    true
}

fn answer(web: &'static Web, p: &Arc<Peer>, a: &Asked) -> Result<Value, Wrong> {
    match a.t.as_str() {
        "machine" => Ok(machine(&a.name)),
        "keep" => {
            own::keep(a.was.as_deref(), &a.name, a.set.clone())?;
            if let Some(w) = a.was.as_deref().filter(|w| *w != a.name) {
                web.away.renamed(w, &a.name);
                crate::machines::renamed(w, &a.name);
            }
            // A tab there may be asked for next.
            web.look_again();
            Ok(json!({}))
        }
        "drop" => {
            own::edit("hosts.json", |all| { all.remove(&a.name); Ok(()) })?;
            web.look_again();
            Ok(json!({}))
        }
        "settings" => {
            let o = own::load();
            Ok(json!({ "server": true, "name": o.name, "theme": o.theme, "themes": own::themes(), "devices": web.devices(p), "macs": crate::macs::load().macs.into_values().collect::<Vec<_>>(), "sessions": web.away.sessions(), "version": crate::setup::version(), "problems": o.problems }))
        }
        _ => set(web, a),
    }
}

/// A machine, for whoever changes it; '': a new one.
fn machine(name: &str) -> Value {
    let (o, entry) = (own::load(), own::entry(name));
    let its = o.machines.iter().find(|m| m.name == name);
    let kind = if name == o.name { "here" } else if its.is_some_and(|m| m.host.is_none()) { "file" } else { "own" };
    let others: Vec<_> = o.machines.iter().map(|m| &m.name).filter(|n| *n != name).collect();
    // With Windows here: no login shell, but those that there are; and no tmux.
    #[cfg(windows)]
    let shells = (kind == "here").then(|| [(String::new(), "PowerShell".into())].into_iter().chain(crate::session::shells().into_iter().map(|s| (s.1, s.0))).collect::<Vec<_>>());
    #[cfg(unix)]
    let shells = None::<()>;
    json!({ "kind": kind, "entry": entry, "detail": its.map(|m| &m.detail), "others": others, "shells": shells, "themes": own::themes() })
}

fn set(web: &'static Web, a: &Asked) -> Result<Value, Wrong> {
    let value = a.value.as_deref().unwrap_or("");
    match a.what.as_str() {
        "theme" => {
            if own::built().is_theme(value) {
                own::edit("settings.json", |s| { s.insert("theme".into(), value.into()); Ok(()) })?;
                web.look_again();
            }
            Ok(json!({}))
        }
        "part" => {
            web.part_with(value);
            Ok(json!({}))
        }
        // '': no longer shown.
        "code" => {
            let digits: Option<String> = (value != "end").then(|| sys::random::<6>().iter().map(|b| char::from(b'0' + b % 10)).collect());
            web.show(digits.clone());
            let url = match web.way() { tailscale::State::Ready { url } => Some(url), _ => None };
            Ok(json!({ "digits": digits, "url": url }))
        }
        "login" => {
            let Some(host) = web.away.host_of(value) else { return Ok(json!({})) };
            own::put_key(&host)?;
            web.away.logged_in(&host);
            Ok(json!({}))
        }
        "check" => carterm(&["update", "check"], value).map(|new| json!({ "new": Some(new.trim()).filter(|n| !n.is_empty()) })),
        // Once it works, it is the new one that goes on, and nobody answers this.
        "update" => carterm(&["update"], value).map(|_| json!({})),
        "stop" => {
            thread::spawn(|| {
                thread::sleep(Duration::from_millis(400));
                crate::quit(true);
            });
            Ok(json!({}))
        }
        _ => Ok(json!({})),
    }
}

/// What the user could run here as well. `lang`: that of its words.
fn carterm(args: &[&str], lang: &str) -> Result<String, Wrong> {
    let mut c = os::called(own::program().as_ref(), "carterm");
    os::quietly(&mut c).args(args).env("LC_ALL", if lang == "zh" { "zh_CN.UTF-8" } else { "C" }).stdin(Stdio::null()).stderr(Stdio::piped());
    // It goes on once we are another program, and then nobody reads that.
    c.stdout(if args.len() > 1 { Stdio::piped() } else { Stdio::null() });
    let of = |s: String| [s.clone(), s];
    let o = c.spawn().and_then(|c| c.wait_with_output()).map_err(|e| of(e.to_string()))?;
    if o.status.success() {
        return Ok(String::from_utf8_lossy(&o.stdout).into_owned());
    }
    let said = String::from_utf8_lossy(&o.stderr);
    Err(of(said.trim().rsplit("carterm: ").next().unwrap_or("").to_string()))
}
