//! Who belongs to this user's network of services (technical-design.md §23.14): this service's
//! key, the signed records that the list of members is worked out from (`list.rs` has the rules),
//! and how a member shows who it is. Signing and checking are `ssh-keygen -Y`, as for updates
//! (`setup.rs`); a page signs with what its browser has, in the same format.
use crate::list::{List, Record};
use crate::os::{self, OpenOptionsExt};
use crate::{pty, sys};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering::SeqCst};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

/// What every signature of ours is for.
const SPACE: &str = "carterm-link";
const KIND: &str = "ecdsa-sha2-nistp256";
/// A question is answered within this, once.
const ASKED: Duration = Duration::from_secs(60);
const MOST_ASKED: usize = 64;

/// One signed record, as it is stored and passed on. `what`: `found` (by), `add` (key, service,
/// id, name, by), `remove` (key, keep, by), or `said`: what a service says of itself (id, name,
/// url, mark, system), the one with the most `times` counting.
#[derive(Clone, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Entry {
    pub what: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub key: String,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub service: bool,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub id: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub name: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub keep: Vec<String>,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub times: u64,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub url: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub mark: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub system: String,
    pub by: String,
    #[serde(default)]
    pub sig: String,
}
fn is_zero(n: &u64) -> bool {
    *n == 0
}

/// A public key as OpenSSH writes it, without what follows it.
/// What a service is drawn with (§13 主机记号), as the first word of its mark.
const SHAPES: [&str; 4] = ["circle", "square", "diamond", "triangle"];
fn shape_of(mark: &str) -> Option<&'static str> {
    let w = mark.split(' ').next()?;
    SHAPES.iter().find(|s| **s == w).copied()
}
pub fn is_key(k: &str) -> bool {
    k.strip_prefix(KIND).and_then(|r| r.strip_prefix(' ')).is_some_and(|b| (100..200).contains(&b.len()) && b.bytes().all(|c| c.is_ascii_alphanumeric() || b"+/=".contains(&c)))
}
pub fn is_id(i: &str) -> bool {
    i.len() == 36 && i.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
}

impl Entry {
    /// What is signed: every field at its place, so that none can stand for another.
    fn text(&self) -> String {
        let mut keep = self.keep.clone();
        keep.sort();
        keep.dedup();
        let keep: String = keep.iter().map(|k| format!("{k}\n")).collect();
        format!("{SPACE} 1\n{}\n{}\n{}\n{}\n{}\n{}\n{keep}{}\n{}\n{}\n{}\n{}\n", self.what, self.key, self.service as u8, self.id, self.name, self.keep.len(), self.times, self.url, self.mark, self.system, self.by)
    }
    fn is_sound(&self) -> bool {
        let plain = |s: &str, most: usize| s.chars().count() <= most && !s.chars().any(char::is_control);
        let fields = plain(&self.name, 64) && plain(&self.url, 200) && plain(&self.mark, 64) && plain(&self.system, 16) && plain(&self.sig, 2000) && (self.id.is_empty() || is_id(&self.id));
        let subject = match self.what.as_str() {
            "found" => self.key.is_empty(),
            "add" => is_key(&self.key) && is_id(&self.id),
            "remove" => is_key(&self.key) && self.keep.len() <= 256 && self.keep.iter().all(|k| is_key(k)),
            "said" => is_id(&self.id) && (self.url.is_empty() || self.url.starts_with("https://") || self.url.starts_with("http://127.0.0.1:")),
            _ => false,
        };
        fields && subject && is_key(&self.by)
    }
    fn record(&self) -> Option<Record<String>> {
        Some(match self.what.as_str() {
            "found" => Record::Found { by: self.by.clone() },
            "add" => Record::Add { key: self.key.clone(), service: self.service, by: self.by.clone() },
            "remove" => Record::Remove { key: self.key.clone(), keep: self.keep.iter().cloned().collect(), by: self.by.clone() },
            _ => return None,
        })
    }
}

/// A member, as the list has it.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Member {
    pub key: String,
    pub id: String,
    pub name: String,
    pub service: bool,
    /// The id of the service that let it in; empty: the first.
    pub by: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub url: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub mark: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub system: String,
}

#[derive(Default)]
struct State {
    /// Our socket's file: the key and the list are beside it.
    place: Option<PathBuf>,
    /// A Mac's, as carTerm knows it: id and name; and how it is drawn.
    me: Option<(String, String)>,
    mark: String,
    /// The shape that this one is drawn with, since it has said one: its own from then on,
    /// whatever it is called (§23.14).
    shape: Option<&'static str>,
    key: Option<String>,
    list: List<String>,
    /// Those that were checked, by what they say; the newest of what each service says of itself.
    entries: BTreeMap<Record<String>, Entry>,
    said: BTreeMap<String, Entry>,
    /// What we asked whoever wants in to sign, and until when.
    asked: Vec<(String, Instant)>,
}

#[derive(Default)]
pub struct Link {
    state: Mutex<State>,
}

pub fn link() -> &'static Link {
    static LINK: OnceLock<Link> = OnceLock::new();
    LINK.get_or_init(Link::default)
}

#[derive(Default, Serialize, Deserialize)]
struct Saved {
    #[serde(default)]
    records: Vec<Entry>,
    #[serde(default)]
    said: Vec<Entry>,
}

static RUNS: AtomicU64 = AtomicU64::new(0);

/// `ssh-keygen` in the folder of our files, by their names only: so it finds them on every system.
fn keygen(dir: &Path, words: &[&str], input: &[u8]) -> io::Result<(bool, Vec<u8>)> {
    let mut c = os::ssh("ssh-keygen", words);
    // The key is a file of ours, so no agent is asked for it. On Windows, where the system's agent
    // is off unless the user turns it on, the asking ended ssh-keygen before it had signed: it
    // wrote to a connection that had closed (SIGPIPE).
    c.env_remove("SSH_AUTH_SOCK");
    os::quietly(&mut c).current_dir(dir).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
    let mut child = pty::alone(|| c.spawn())?;
    if let Some(mut i) = child.stdin.take() {
        let _ = i.write_all(input);
    }
    let o = child.wait_with_output()?;
    Ok((o.status.success(), o.stdout))
}
fn armoured(sig: &str) -> String {
    let lines: Vec<&str> = sig.as_bytes().chunks(70).map(|c| std::str::from_utf8(c).unwrap_or("")).collect();
    format!("-----BEGIN SSH SIGNATURE-----\n{}\n-----END SSH SIGNATURE-----\n", lines.join("\n"))
}
fn bare(armoured: &str) -> String {
    armoured.lines().map(str::trim).filter(|l| !l.starts_with("-----")).collect()
}
/// Whether `sig` is `key`'s signature of `text`.
fn checks(place: &Path, key: &str, text: &str, sig: &str) -> bool {
    let (Some(dir), Some(stem)) = (place.parent(), place.file_name().and_then(|n| n.to_str())) else { return false };
    if !is_key(key) || sig.is_empty() || !sig.bytes().all(|c| c.is_ascii_alphanumeric() || b"+/=".contains(&c)) {
        return false;
    }
    let n = RUNS.fetch_add(1, SeqCst);
    let (signers, signature) = (format!("{stem}.signers.{n}"), format!("{stem}.sig.{n}"));
    let written = std::fs::write(dir.join(&signers), format!("m {key}\n")).and_then(|()| std::fs::write(dir.join(&signature), armoured(sig)));
    let sound = written.is_ok() && keygen(dir, &["-Y", "verify", "-f", &signers, "-I", "m", "-n", SPACE, "-s", &signature], text.as_bytes()).is_ok_and(|r| r.0);
    let _ = std::fs::remove_file(dir.join(signers));
    let _ = std::fs::remove_file(dir.join(signature));
    sound
}

impl Link {
    /// Before anybody connects.
    pub fn begin(&self, place: PathBuf) {
        let saved: Saved = std::fs::read(place.with_extension("members")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let mut s = self.state.lock().unwrap();
        s.key = std::fs::read_to_string(place.with_extension("link.pub")).ok().map(|k| k.split(' ').take(2).collect::<Vec<_>>().join(" ").trim().to_string()).filter(|k| is_key(k) && place.with_extension("link").is_file());
        s.place = Some(place);
        // Our own file: what is in it was checked when it came.
        for e in saved.records {
            if let Some(r) = e.record().filter(|_| e.is_sound()) {
                s.list.take(r.clone());
                s.entries.insert(r, e);
            }
        }
        for e in saved.said.into_iter().filter(Entry::is_sound) {
            s.said.insert(e.by.clone(), e);
        }
        s.shape = s.key.as_ref().and_then(|k| s.said.get(k)).and_then(|e| shape_of(&e.mark));
        // What carTerm said last: the Mac's service may be started without it, at login.
        let me: Value = std::fs::read(s.place.as_ref().expect("just set").with_extension("me")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        if let (Some(id), Some(name)) = (me["id"].as_str().filter(|i| is_id(i)), me["name"].as_str()) {
            s.me = Some((id.into(), name.into()));
            s.mark = me["mark"].as_str().unwrap_or("").into();
        }
    }
    /// A Mac's service is told by carTerm which one it is. `mark`: its shape and colours.
    pub fn me(&self, id: &str, name: &str, mark: &str) {
        if is_id(id) {
            let mut s = self.state.lock().unwrap();
            let had = (s.me.clone(), s.mark.clone());
            s.me = Some((id.into(), name.chars().filter(|c| !c.is_control()).take(64).collect()));
            s.mark = mark.chars().filter(|c| !c.is_control()).take(64).collect();
            // Kept beside the key, for when it is started without carTerm.
            if had != (s.me.clone(), s.mark.clone()) && let (Some(p), Some((id, name))) = (&s.place, &s.me) {
                let _ = std::fs::write(p.with_extension("me"), json!({ "id": id, "name": name, "mark": s.mark }).to_string());
            }
            drop(s);
            self.says();
        }
    }
    /// The others are to know how this one is reached and how it looks, when that is new.
    pub fn says(&self) {
        self.tell(false);
    }
    /// `joining`: it has just come into a network of others.
    fn tell(&self, joining: bool) {
        if self.standing() != Standing::Member {
            return;
        }
        let web = crate::web::web();
        let server = web.away.kit().and_then(|k| k.server);
        let mut mark = match &server {
            Some(m) => ["shape", "color", "light"].iter().filter_map(|w| m.get(*w).and_then(|v| v.as_str())).collect::<Vec<_>>().join(" "),
            None => self.state.lock().unwrap().mark.clone(),
        };
        // Its colours are as they are now; its shape is its own (§23.14).
        let mut moved = false;
        if let Some((by_name, colours)) = mark.split_once(' ').and_then(|(s, c)| Some((shape_of(s)?, c.to_string()))) {
            let (was, shape) = self.choose(by_name, joining);
            (mark, moved) = (format!("{shape} {colours}"), was != Some(shape));
        }
        // For tests, which have no Tailscale: the port itself.
        let near = || std::env::var_os("CARTERM_NEAR").and_then(|_| web.port()).map(|p| format!("http://127.0.0.1:{p}"));
        if let Err(e) = self.say(&web.url().or_else(near).unwrap_or_default(), &mark) {
            crate::log(&format!("link: {e}"), true);
        }
        crate::mesh::changed();
        // Its own pages draw it so as well.
        if moved && server.is_some() {
            web.look_again();
        }
    }
    /// How this one is drawn, once it has said so.
    pub fn shape(&self) -> Option<&'static str> {
        self.state.lock().unwrap().shape
    }
    /// The shape that this one has from here on, and the one before: its own for good, at first
    /// that of its name. One that another service of the network has too is left to that one
    /// while another is free: always by the one that has just joined, later by the one with the
    /// larger id, so that of two only one moves.
    fn choose(&self, by_name: &'static str, joining: bool) -> (Option<&'static str>, &'static str) {
        let me = self.who().map(|w| w.0.to_lowercase()).unwrap_or_default();
        let mut s = self.state.lock().unwrap();
        let (was, services) = (s.shape, s.list.services());
        let others: Vec<(String, &'static str)> = s.said.iter().filter(|(k, _)| Some(*k) != s.key.as_ref() && services.contains(*k)).filter_map(|(_, e)| Some((e.id.to_lowercase(), shape_of(&e.mark)?))).collect();
        let mut mine = was.unwrap_or(by_name);
        if others.iter().any(|(id, shape)| *shape == mine && (joining || *id < me)) {
            let at = SHAPES.iter().position(|c| *c == mine).unwrap_or(0);
            mine = (1..SHAPES.len()).map(|i| SHAPES[(at + i) % SHAPES.len()]).find(|c| !others.iter().any(|(_, shape)| shape == c)).unwrap_or(mine);
        }
        s.shape = Some(mine);
        (was, mine)
    }
    /// The id and the name of this service.
    pub fn who(&self) -> Option<(String, String)> {
        if let Some(m) = self.state.lock().unwrap().me.clone() {
            return Some(m);
        }
        // A Mac's own waits for carTerm to say; every other is the one of its folder.
        let web = crate::web::web();
        if cfg!(target_os = "macos") && !web.is_a_server() {
            return None;
        }
        let name = web.away.kit().map(|k| k.mac).filter(|n| !n.is_empty()).unwrap_or_else(os::hostname);
        Some((crate::own::id_here(), name))
    }
    fn place(&self) -> io::Result<PathBuf> {
        self.state.lock().unwrap().place.clone().ok_or_else(|| io::ErrorKind::NotFound.into())
    }
    /// A file of this service beside its key.
    pub fn beside(&self, kind: &str) -> Option<PathBuf> {
        self.place().ok().map(|p| p.with_extension(kind))
    }
    /// A Mac's own, whose list of machines is carTerm's: every other has its own files.
    pub fn is_carterms(&self) -> bool {
        cfg!(target_os = "macos") && !crate::web::web().is_a_server()
    }

    // The key.

    /// Our public key; the pair is made when it is first asked for.
    pub fn key(&self) -> io::Result<String> {
        if let Some(k) = self.state.lock().unwrap().key.clone() {
            return Ok(k);
        }
        let place = self.place()?;
        let (dir, file) = (place.parent().ok_or(io::ErrorKind::NotFound)?, place.with_extension("link"));
        let name = file.file_name().and_then(|n| n.to_str()).ok_or(io::ErrorKind::NotFound)?.to_string();
        let read = || std::fs::read_to_string(file.with_extension("link.pub")).ok().map(|s| s.split(' ').take(2).collect::<Vec<_>>().join(" ").trim().to_string()).filter(|k| is_key(k));
        // One at a time: two would write over each other.
        static ONE: Mutex<()> = Mutex::new(());
        let _one = ONE.lock().unwrap();
        let key = match read().filter(|_| file.is_file()) {
            Some(k) => k,
            None => {
                let _ = std::fs::remove_file(&file);
                let _ = std::fs::remove_file(file.with_extension("link.pub"));
                let made = keygen(dir, &["-q", "-t", "ecdsa", "-b", "256", "-N", "", "-C", "carterm", "-f", &name], b"")?;
                read().filter(|_| made.0).ok_or_else(|| io::Error::other("ssh-keygen made no key: OpenSSH 8.1 or newer is needed"))?
            }
        };
        self.state.lock().unwrap().key = Some(key.clone());
        Ok(key)
    }
    fn sign(&self, text: &str) -> io::Result<String> {
        let place = self.place()?;
        let (dir, name) = (place.parent().ok_or(io::ErrorKind::NotFound)?, place.with_extension("link"));
        let name = name.file_name().and_then(|n| n.to_str()).ok_or(io::ErrorKind::NotFound)?.to_string();
        let (ok, out) = keygen(dir, &["-Y", "sign", "-f", &name, "-n", SPACE], text.as_bytes())?;
        let sig = bare(&String::from_utf8_lossy(&out));
        if ok && !sig.is_empty() { Ok(sig) } else { Err(io::Error::other("ssh-keygen does not sign: OpenSSH 8.1 or newer is needed")) }
    }
    fn signed(&self, mut e: Entry) -> io::Result<Entry> {
        e.by = self.key()?;
        e.sig = self.sign(&e.text())?;
        Ok(e)
    }

    // The list.

    /// Records from anybody: each says by its signature whose it is. How many were new.
    pub fn take(&self, entries: Vec<Entry>) -> usize {
        let Ok(place) = self.place() else { return 0 };
        let mut new = 0;
        for e in entries.into_iter().filter(Entry::is_sound) {
            let known = {
                let s = self.state.lock().unwrap();
                match e.record() {
                    Some(r) => s.entries.get(&r).is_some_and(|h| *h >= e),
                    None => s.said.get(&e.by).is_some_and(|h| h.times >= e.times),
                }
            };
            if known || !checks(&place, &e.by, &e.text(), &e.sig) {
                continue;
            }
            let mut s = self.state.lock().unwrap();
            match e.record() {
                // Of another network: not ours to keep.
                Some(r) => {
                    if s.list.take(r.clone()) {
                        s.entries.insert(r, e);
                        new += 1;
                    }
                }
                None if s.said.get(&e.by).is_none_or(|h| h.times < e.times) => {
                    s.said.insert(e.by.clone(), e);
                    new += 1;
                }
                None => {}
            }
        }
        if new > 0 {
            self.changed();
            // Another one may say the shape of this one.
            self.says();
        }
        new
    }
    /// All that is known here, for whoever is to know it too.
    pub fn all(&self) -> Vec<Entry> {
        let s = self.state.lock().unwrap();
        s.list.all().filter_map(|r| s.entries.get(r)).chain(s.said.values()).cloned().collect()
    }
    fn changed(&self) {
        let Ok(place) = self.place() else { return };
        let saved = {
            let s = self.state.lock().unwrap();
            Saved { records: s.list.all().filter_map(|r| s.entries.get(r)).cloned().collect(), said: s.said.values().cloned().collect() }
        };
        let (file, new) = (place.with_extension("members"), place.with_extension("members.new"));
        let write = || {
            let mut f = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?;
            f.write_all(&serde_json::to_vec(&saved).expect("plain values"))?;
            std::fs::rename(&new, &file)
        };
        if let Err(e) = write() {
            crate::log(&format!("link: {}: {e}", file.display()), true);
        }
        // Somebody has taken this one away.
        if self.standing() == Standing::Removed {
            crate::log("link: taken away from the network; alone from here on", false);
            return self.leave();
        }
        crate::web::web().members_changed();
        crate::mesh::changed();
    }
    /// The first of a network: this one, if it is in none.
    pub fn found(&self) -> io::Result<()> {
        if self.state.lock().unwrap().list.founder().is_some() {
            return Ok(());
        }
        let e = self.signed(Entry { what: "found".into(), ..Entry::default() })?;
        let mut s = self.state.lock().unwrap();
        if let Some(r) = e.record().filter(|_| s.list.founder().is_none()) {
            s.list.take(r.clone());
            s.entries.insert(r, e);
        }
        drop(s);
        self.changed();
        self.says();
        Ok(())
    }
    fn add(&self, e: Entry) -> io::Result<()> {
        let e = self.signed(e)?;
        let mut s = self.state.lock().unwrap();
        if let Some(r) = e.record() {
            s.list.take(r.clone());
            s.entries.insert(r, e);
        }
        drop(s);
        self.changed();
        Ok(())
    }
    /// Lets a device or another service in.
    pub fn admit(&self, key: &str, service: bool, id: &str, name: &str) -> io::Result<()> {
        if !is_key(key) || !is_id(id) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        self.found()?;
        if self.standing() != Standing::Member {
            return Err(io::Error::other("this service was taken away from its network"));
        }
        // What the first one has of machines counts before anybody comes (`machines.rs`).
        crate::machines::look();
        let name: String = name.chars().filter(|c| !c.is_control()).take(64).collect();
        self.add(Entry { what: "add".into(), key: key.into(), service, id: id.into(), name, ..Entry::default() })
    }
    /// Takes a member away, for good. `keep`: of the devices that it has let in, the ones that
    /// stay. The services that it has let in stay whatever is asked, this one among them: who
    /// takes one service away has said nothing of the others, and a network would lose every
    /// one that came by it (§23.14).
    pub fn remove(&self, key: &str, mut keep: Vec<String>) -> io::Result<()> {
        if !is_key(key) || self.standing() != Standing::Member {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        {
            let s = self.state.lock().unwrap();
            let now = s.list.members().members;
            for r in s.list.all() {
                if let Record::Add { key: k, service: true, by } = r && by == key && now.contains(k) && !keep.contains(k) {
                    keep.push(k.clone());
                }
            }
        }
        self.add(Entry { what: "remove".into(), key: key.into(), keep, ..Entry::default() })
    }
    /// What this service says of itself, if that is something new.
    pub fn say(&self, url: &str, mark: &str) -> io::Result<()> {
        let (Some((id, name)), Ok(key)) = (self.who(), self.key()) else { return Ok(()) };
        let had = self.state.lock().unwrap().said.get(&key).cloned();
        let system = std::env::consts::OS;
        if had.as_ref().is_some_and(|h| h.id == id && h.name == name && h.url == url && h.mark == mark && h.system == system) {
            return Ok(());
        }
        let e = self.signed(Entry { what: "said".into(), id, name, times: had.map_or(1, |h| h.times + 1), url: url.into(), mark: mark.into(), system: system.into(), ..Entry::default() })?;
        self.state.lock().unwrap().said.insert(key, e);
        self.changed();
        Ok(())
    }

    /// Whether this service is in a network, and how it stands there.
    pub fn standing(&self) -> Standing {
        let s = self.state.lock().unwrap();
        let (Some(key), Some(_)) = (s.key.clone(), s.list.founder()) else { return Standing::Alone };
        let m = s.list.members();
        if m.members.contains(&key) { Standing::Member } else if m.removed.contains(&key) { Standing::Removed } else { Standing::Alone }
    }
    fn member(s: &State, key: &str, ids: &BTreeMap<&str, &str>) -> Member {
        let said = s.said.get(key);
        let add = s.entries.iter().filter(|(r, _)| matches!(r, Record::Add { key: k, .. } if k == key)).map(|(_, e)| e).max();
        let pick = |of: fn(&Entry) -> &String| said.map(of).filter(|v| !v.is_empty()).or_else(|| add.map(of)).cloned().unwrap_or_default();
        let service = add.map_or(true, |a| a.service);
        Member {
            key: key.into(),
            id: pick(|e| &e.id),
            name: pick(|e| &e.name),
            service,
            by: add.and_then(|a| ids.get(a.by.as_str())).map_or(String::new(), |i| i.to_string()),
            url: said.filter(|_| service).map_or(String::new(), |e| e.url.clone()),
            mark: said.filter(|_| service).map_or(String::new(), |e| e.mark.clone()),
            system: said.filter(|_| service).map_or(String::new(), |e| e.system.clone()),
        }
    }
    /// Who is in, services first, each kind by name.
    pub fn members(&self) -> Vec<Member> {
        let s = self.state.lock().unwrap();
        let ids: BTreeMap<&str, &str> = s.said.iter().map(|(k, e)| (k.as_str(), e.id.as_str())).collect();
        let mut all: Vec<Member> = s.list.members().members.iter().map(|k| Self::member(&s, k, &ids)).collect();
        all.sort_by(|a, b| (!a.service, a.name.to_lowercase(), &a.id).cmp(&(!b.service, b.name.to_lowercase(), &b.id)));
        all
    }
    pub fn member_with(&self, key: &str) -> Option<Member> {
        self.members().into_iter().find(|m| m.key == key)
    }
    /// The ids of those that were taken away and are no member under another key.
    pub fn removed(&self) -> BTreeSet<String> {
        let s = self.state.lock().unwrap();
        let ids = BTreeMap::new();
        let m = s.list.members();
        let now: BTreeSet<String> = m.members.iter().map(|k| Self::member(&s, k, &ids).id).collect();
        m.removed.iter().chain(&m.void).map(|k| Self::member(&s, k, &ids).id).filter(|i| !i.is_empty() && !now.contains(i)).collect()
    }
    /// The service with that id was taken away and is not in now: with the key it has since,
    /// it comes back only when the user says so.
    pub fn was_taken_out(&self, id: &str, key: &str) -> bool {
        self.removed().contains(id) && !self.members().iter().any(|m| m.key == key)
    }
    /// Those that `key` has let in (whoever asks reads it off the members' `by`).
    #[cfg(test)]
    pub fn let_in_by(&self, key: &str) -> Vec<Member> {
        let s = self.state.lock().unwrap();
        let ids = BTreeMap::new();
        s.list.let_in_by(&key.to_string()).iter().map(|k| Self::member(&s, k, &ids)).collect()
    }
    /// As a page, or carTerm, is told. `records`: with all of them, for a service that is to
    /// begin with them.
    pub fn told(&self, records: bool) -> Value {
        let key = self.key().ok();
        let all = self.members();
        let (services, devices): (Vec<_>, Vec<_>) = all.iter().partition(|m| m.service);
        let who = self.who();
        let mut v = json!({ "t": "members", "key": key, "id": who.as_ref().map(|w| &w.0), "name": who.as_ref().map(|w| &w.1), "standing": self.standing(), "services": services, "devices": devices });
        if records {
            v["records"] = json!(self.all());
        }
        v
    }
    /// The records that let the one with this id in: it shows them where it is not known yet.
    pub fn adds_of(&self, id: &str) -> Vec<Entry> {
        let s = self.state.lock().unwrap();
        let m = s.list.members().members;
        s.entries.values().filter(|e| e.what == "add" && e.id == id && m.contains(&e.key)).cloned().collect()
    }

    /// Another service has let this one into its network: its list from here on. Those that this
    /// one had let in by itself come along. Err: why not.
    pub fn join(&self, theirs: Vec<Entry>) -> Result<(), &'static str> {
        let (Ok(place), Ok(key)) = (self.place(), self.key()) else { return Err("no key") };
        let mut new = State::default();
        for e in theirs.into_iter().filter(Entry::is_sound) {
            if !checks(&place, &e.by, &e.text(), &e.sig) {
                continue;
            }
            match e.record() {
                Some(r) => {
                    if new.list.take(r.clone()) {
                        new.entries.insert(r, e);
                    }
                }
                None if new.said.get(&e.by).is_none_or(|h| h.times < e.times) => _ = new.said.insert(e.by.clone(), e),
                None => {}
            }
        }
        if !new.list.members().members.contains(&key) {
            return Err("not in it");
        }
        let mine: Vec<Entry> = {
            let s = self.state.lock().unwrap();
            if s.list.founder() == new.list.founder() {
                drop(s);
                self.take(new.entries.into_values().chain(new.said.into_values()).collect());
                return Ok(());
            }
            // With others already: it is taken out there first.
            if s.list.services().iter().any(|k| *k != key) {
                return Err("linked");
            }
            s.list.let_in_by(&key).iter().filter_map(|k| s.entries.iter().find(|(r, _)| matches!(r, Record::Add { key: a, by, .. } if a == k && *by == key)).map(|(_, e)| e.clone())).collect()
        };
        {
            let mut s = self.state.lock().unwrap();
            let own = s.said.remove(&key);
            (s.list, s.entries, s.said) = (new.list, new.entries, new.said);
            if let Some(o) = own {
                s.said.insert(key, o);
            }
        }
        // Signed before: they stand as they are, now that this one is in.
        let mut s = self.state.lock().unwrap();
        for e in mine {
            if let Some(r) = e.record() {
                s.list.take(r.clone());
                s.entries.insert(r, e);
            }
        }
        drop(s);
        // Before the others hear of it: with a shape that none of them has.
        self.tell(true);
        self.changed();
        crate::machines::joined();
        Ok(())
    }
    /// Taken away, this service is by itself again: no list, and another key the next time.
    pub fn leave(&self) {
        let Ok(place) = self.place() else { return };
        {
            let mut s = self.state.lock().unwrap();
            (s.list, s.key, s.shape) = (List::default(), None, None);
            s.entries.clear();
            s.said.clear();
        }
        for kind in ["link", "link.pub", "members"] {
            let _ = std::fs::remove_file(place.with_extension(kind));
        }
        crate::machines::left();
        crate::web::web().left_network();
        crate::mesh::changed();
    }

    // Who is it.

    /// What whoever wants in is to sign, and our own answer to what it asked: `nonce` is its.
    pub fn greet(&self, key: &str, nonce: &str) -> io::Result<Value> {
        let sound = |n: &str| (16..=64).contains(&n.len()) && n.bytes().all(|b| b.is_ascii_hexdigit());
        if !is_key(key) || !sound(nonce) || self.standing() != Standing::Member {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let mine = self.key()?;
        let sig = self.sign(&format!("{SPACE} greet\n{nonce}\n{key}\n{mine}\n"))?;
        let ours = sys::hex(&sys::random::<16>());
        let mut s = self.state.lock().unwrap();
        let now = Instant::now();
        s.asked.retain(|a| a.1 > now);
        if s.asked.len() >= MOST_ASKED {
            s.asked.remove(0);
        }
        s.asked.push((ours.clone(), now + ASKED));
        drop(s);
        Ok(json!({ "key": mine, "id": self.who().map(|w| w.0), "nonce": ours, "sig": sig }))
    }
    /// The member that answered what `greet` asked; or why it is none: `wrong`, `unknown`, or
    /// `removed`: it was taken away.
    pub fn passes(&self, key: &str, nonce: &str, sig: &str) -> Result<Member, &'static str> {
        let (Ok(place), Ok(mine)) = (self.place(), self.key()) else { return Err("wrong") };
        {
            let mut s = self.state.lock().unwrap();
            let now = Instant::now();
            let Some(i) = s.asked.iter().position(|a| a.0 == nonce && a.1 > now) else { return Err("wrong") };
            s.asked.remove(i);
        }
        if !checks(&place, key, &format!("{SPACE} pass\n{nonce}\n{mine}\n{key}\n"), sig) {
            return Err("wrong");
        }
        self.member_with(key).ok_or_else(|| if self.removals_of(key).is_empty() { "unknown" } else { "removed" })
    }
    /// The records that took the one with this key away: it is to hear of them.
    pub fn removals_of(&self, key: &str) -> Vec<Entry> {
        let s = self.state.lock().unwrap();
        s.entries.values().filter(|e| e.what == "remove" && e.key == key).cloned().collect()
    }
    /// Whether `sig` is what the service with `key` answers to our `nonce`, as `greet` gives it.
    #[cfg_attr(windows, allow(dead_code))]
    pub fn greeted(&self, key: &str, nonce: &str, sig: &str) -> bool {
        let (Ok(place), Ok(mine)) = (self.place(), self.key()) else { return false };
        checks(&place, key, &format!("{SPACE} greet\n{nonce}\n{mine}\n{key}\n"), sig)
    }
    /// Our answer to what another service asked.
    #[cfg_attr(windows, allow(dead_code))]
    pub fn answer(&self, key: &str, nonce: &str) -> io::Result<String> {
        let mine = self.key()?;
        self.sign(&format!("{SPACE} pass\n{nonce}\n{key}\n{mine}\n"))
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Standing {
    /// In no network.
    Alone,
    Member,
    /// Taken away from the one it was in.
    Removed,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn one(name: &str) -> (Link, PathBuf) {
        let dir = std::env::temp_dir().join(format!("ct-link-{}-{}-{name}", std::process::id(), RUNS.fetch_add(1, SeqCst)));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let l = Link::default();
        l.begin(dir.join("service"));
        l.me(&sys::uuid(), name, "circle #5b8def");
        (l, dir)
    }
    const PHONE: &str = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEUxh3PYDg0ZP6oIqSbL2B5lUu7c7Ss4VQdmQHGIgBtl5WKPCuJWdUTCTAU9u2ZxcZDErXmmIgxdT0O2LOX6qkU=";

    /// Each service has a shape of its own (§23.14): chosen when it joins, kept whatever it is called.
    #[test]
    fn a_shape_of_its_own() {
        let ((a, _da), (b, db), (c, _dc)) = (one("mac"), one("nas"), one("pc"));
        let said = |l: &Link, of: &Link| l.member_with(&of.key().unwrap()).unwrap().mark;
        a.found().unwrap();
        b.found().unwrap();
        assert_eq!((said(&a, &a), said(&b, &b)), ("circle #5b8def".to_string(), "circle #5b8def".to_string()));
        // The one that comes takes a shape that nobody there has; those that were there stay as they are.
        a.admit(&b.key().unwrap(), true, &b.who().unwrap().0, "nas").unwrap();
        b.join(a.all()).unwrap();
        a.take(b.all());
        assert_eq!((said(&a, &a), said(&a, &b), b.shape()), ("circle #5b8def".to_string(), "square #5b8def".to_string(), Some("square")));
        // Called otherwise, with other colours, and by its name a triangle: its shape stays.
        let idb = b.who().unwrap().0;
        b.me(&idb, "storage", "triangle #ff0000 #00ff00");
        assert_eq!(said(&b, &b), "square #ff0000 #00ff00");
        // As it was written down.
        let again = Link::default();
        again.begin(db.join("service"));
        assert_eq!(again.shape(), Some("square"));
        // The third one finds two taken.
        a.admit(&c.key().unwrap(), true, &c.who().unwrap().0, "pc").unwrap();
        a.take(b.all());
        c.join(a.all()).unwrap();
        assert_eq!(said(&c, &c), "diamond #5b8def");
        // Two that say the same shape, as before there was this rule: the one with the larger id
        // takes another, the other one stays; and so it is whoever hears of it first.
        let ((d, _dd), (e, _de)) = (one("one"), one("two"));
        d.found().unwrap();
        d.admit(&e.key().unwrap(), true, &e.who().unwrap().0, "two").unwrap();
        e.join(d.all()).unwrap();
        e.state.lock().unwrap().shape = Some("circle");
        e.says();
        let (first, second) = if d.who().unwrap().0.to_lowercase() < e.who().unwrap().0.to_lowercase() { (&d, &e) } else { (&e, &d) };
        for _ in 0..3 {
            d.take(e.all());
            e.take(d.all());
        }
        assert_eq!((said(&d, first), said(&e, first), said(&d, second), said(&e, second)), ("circle #5b8def".to_string(), "circle #5b8def".to_string(), "square #5b8def".to_string(), "square #5b8def".to_string()));
    }

    /// The services that one has let in stay when it is taken away (§23.14), also the one that
    /// takes it away; its devices go with it unless they are kept.
    #[test]
    fn the_services_that_one_let_in_stay_when_it_is_taken_away() {
        let ((a, _da), (b, _db), (c, _dc)) = (one("nas"), one("mac"), one("pc"));
        let (ka, kb, kc) = (a.key().unwrap(), b.key().unwrap(), c.key().unwrap());
        let names = |l: &Link| {
            let mut n: Vec<_> = l.members().iter().map(|m| m.name.clone()).collect();
            n.sort();
            n.join(" ")
        };
        // nas is the first one: a page of it lets mac and pc in, and it pairs a phone.
        a.found().unwrap();
        a.admit(&kb, true, &b.who().unwrap().0, "mac").unwrap();
        b.join(a.all()).unwrap();
        a.admit(&kc, true, &c.who().unwrap().0, "pc").unwrap();
        c.join(a.all()).unwrap();
        a.admit(PHONE, false, &sys::uuid(), "phone").unwrap();
        for l in [&b, &c] {
            l.take(a.all());
            assert_eq!(names(l), "mac nas pc phone");
        }
        // mac takes nas away and keeps none of its devices.
        b.remove(&ka, vec![]).unwrap();
        assert_eq!((b.standing(), names(&b)), (Standing::Member, "mac pc".to_string()));
        let kept: Vec<_> = b.all().into_iter().filter(|e| e.what == "remove").flat_map(|e| e.keep).collect();
        assert!(kept.contains(&kb) && kept.contains(&kc) && !kept.iter().any(|k| k == PHONE), "{kept:?}");
        // pc hears it from mac and is in as before; nas hears it and is by itself.
        c.take(b.all());
        assert_eq!((c.standing(), names(&c)), (Standing::Member, "mac pc".to_string()));
        a.take(b.all());
        assert_eq!(a.standing(), Standing::Alone);
        // One that the asker keeps is kept as well, and named once.
        let ((d, _dd), (e, _de)) = (one("one"), one("two"));
        let (kd, ke) = (d.key().unwrap(), e.key().unwrap());
        d.found().unwrap();
        d.admit(&ke, true, &e.who().unwrap().0, "two").unwrap();
        e.join(d.all()).unwrap();
        d.admit(PHONE, false, &sys::uuid(), "phone").unwrap();
        e.take(d.all());
        e.remove(&kd, vec![PHONE.into(), ke.clone()]).unwrap();
        assert_eq!((e.standing(), names(&e)), (Standing::Member, "phone two".to_string()));
        assert_eq!(e.all().into_iter().filter(|x| x.what == "remove").map(|x| x.keep.len()).collect::<Vec<_>>(), [2]);
    }

    #[test]
    fn a_key_and_what_it_signs() {
        let (a, dir) = one("a");
        let key = a.key().unwrap();
        assert!(is_key(&key) && a.key().unwrap() == key);
        let sig = a.sign("some text\n").unwrap();
        let place = dir.join("service");
        assert!(checks(&place, &key, "some text\n", &sig));
        assert!(!checks(&place, &key, "other text\n", &sig) && !checks(&place, PHONE, "some text\n", &sig) && !checks(&place, &key, "some text\n", "AAAA"));
        // Nothing is left of the checking.
        let left: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        assert!(left.iter().all(|n| ["service.link", "service.link.pub", "service.me"].contains(&n.as_str())), "{left:?}");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn letting_in_and_taking_away() {
        let ((a, da), (b, db)) = (one("mac"), one("nas"));
        let (ka, kb) = (a.key().unwrap(), b.key().unwrap());
        assert_eq!((a.standing(), a.members().len()), (Standing::Alone, 0));
        let phone = sys::uuid();
        a.admit(PHONE, false, &phone, "iPhone").unwrap();
        a.say("https://mac.example.ts.net", "circle blue").unwrap();
        assert_eq!(a.standing(), Standing::Member);
        let names = |l: &Link| l.members().iter().map(|m| m.name.clone()).collect::<Vec<_>>();
        assert_eq!(names(&a), ["mac", "iPhone"]);
        // The other one is let in and begins with this list; it had let nobody in.
        let idb = b.who().unwrap().0;
        a.admit(&kb, true, &idb, "nas").unwrap();
        assert_eq!(b.join(vec![]), Err("not in it"));
        b.join(a.all()).unwrap();
        b.say("", "").unwrap();
        assert_eq!((b.standing(), names(&b)), (Standing::Member, vec!["mac".to_string(), "nas".into(), "iPhone".into()]));
        assert_eq!(b.member_with(&ka).unwrap().url, "https://mac.example.ts.net");
        assert_eq!(b.member_with(PHONE).map(|m| (m.id, m.service)), Some((phone.clone(), false)));
        // What one changes reaches the other, whoever carries it; a record that was changed on
        // the way does not.
        b.remove(PHONE, vec![]).unwrap();
        let mut forged = b.all();
        forged.iter_mut().filter(|e| e.what == "remove").for_each(|e| e.key = ka.clone());
        assert_eq!(a.take(forged), 1, "only what it says of itself is new");
        assert!(a.member_with(PHONE).is_some());
        assert!(a.take(b.all()) >= 1 && a.take(b.all()) == 0);
        assert_eq!((names(&a), a.removed()), (vec!["mac".to_string(), "nas".into()], BTreeSet::from([phone])));
        // As it was written down.
        let again = Link::default();
        again.begin(da.join("service"));
        assert_eq!((again.key().unwrap(), names(&again)), (ka.clone(), names(&a)));
        // And who carTerm said it is: it may be started without carTerm the next time.
        assert_eq!((again.who(), again.state.lock().unwrap().mark.clone()), (a.who(), "circle #5b8def".to_string()));
        // Taken away, it is by itself, with another key; it is still the same machine.
        let idb = b.who().unwrap().0;
        assert!(!a.was_taken_out(&idb, &kb));
        a.remove(&kb, vec![]).unwrap();
        b.take(a.all());
        assert!(b.standing() == Standing::Alone && b.key().unwrap() != kb);
        assert!(db.join("service.me").is_file());
        // It does not come back by itself; once the user has let it in again, it is one of them.
        let new = b.key().unwrap();
        assert!(a.was_taken_out(&idb, &new) && !a.was_taken_out(&sys::uuid(), &new));
        a.admit(&new, true, &idb, "nas").unwrap();
        assert!(!a.was_taken_out(&idb, &new) && names(&a) == ["mac", "nas"]);
        let _ = [da, db].map(std::fs::remove_dir_all);
    }

    #[test]
    fn one_with_devices_of_its_own_joins() {
        let ((a, da), (b, db), (c, dc)) = (one("mac"), one("pc"), one("mini"));
        let pad = sys::uuid();
        b.admit(PHONE, false, &pad, "iPad").unwrap();
        a.found().unwrap();
        a.admit(&b.key().unwrap(), true, &b.who().unwrap().0, "pc").unwrap();
        b.join(a.all()).unwrap();
        a.take(b.all());
        // The device it had let in is in, without pairing again.
        assert_eq!(a.member_with(PHONE).map(|m| m.id), Some(pad));
        assert_eq!(a.let_in_by(&b.key().unwrap()).len(), 1);
        // One that is with others already is not taken over.
        c.found().unwrap();
        c.admit(&b.key().unwrap(), true, &b.who().unwrap().0, "pc").unwrap();
        assert_eq!(b.join(c.all()), Err("linked"));
        let _ = [da, db, dc].map(std::fs::remove_dir_all);
    }

    #[test]
    fn who_it_is() {
        let ((a, da), (b, db)) = (one("mac"), one("nas"));
        let (ka, kb) = (a.key().unwrap(), b.key().unwrap());
        a.admit(&kb, true, &b.who().unwrap().0, "nas").unwrap();
        b.join(a.all()).unwrap();
        // b comes to a: a answers b's question, b answers a's.
        let mine = sys::hex(&sys::random::<16>());
        let g = a.greet(&kb, &mine).unwrap();
        assert!(b.greeted(&ka, &mine, g["sig"].as_str().unwrap()) && !b.greeted(&ka, "00", g["sig"].as_str().unwrap()));
        let theirs = g["nonce"].as_str().unwrap();
        let sig = b.answer(&ka, theirs).unwrap();
        assert_eq!(a.passes(&kb, theirs, &sig).map(|m| m.name), Ok("nas".into()));
        // Once only; and nobody else's answer.
        assert_eq!(a.passes(&kb, theirs, &sig).err(), Some("wrong"));
        let g = a.greet(PHONE, &mine).unwrap();
        assert_eq!(a.passes(PHONE, g["nonce"].as_str().unwrap(), &sig).err(), Some("wrong"));
        let _ = [da, db].map(std::fs::remove_dir_all);
    }
}
