//! What was said in a session of Claude Code or Pi (technical-design.md §21.13), from the file that
//! it keeps: a line of JSON for each event. `Conversation` in the app; `tests/said.json` is what
//! both make of the same.
use crate::os::{self, FileExt};
use crate::procs::{self, Process};
use crate::tailscale::home;
use serde::Serialize;
use serde_json::Value;
use std::collections::HashMap;
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

pub struct Conversation {
    pub id: String,
    file: PathBuf,
    /// Of Pi, and where that runs.
    pi: Option<String>,
    /// It may be another one: the page looks whether this is what the screen shows.
    pub maybe: bool,
}
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Item {
    /// you; claude: the answer, whoever gave it; tool: one was used; note: what a command
    /// answered; cut: here the conversation was compacted.
    k: &'static str,
    s: String,
    /// The tool's.
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
}
/// The part of the file from one line's beginning to another's; `from` 0: nothing before it.
#[derive(Debug, PartialEq, Serialize)]
pub struct Piece {
    pub from: u64,
    pub to: u64,
    pub items: Vec<Item>,
}

/// Enough for one answer: letters, items; and how much of the file is looked at for it.
const LETTERS: usize = 30_000;
const ITEMS: usize = 150;
const MOST: u64 = 64 << 20;

impl Conversation {
    /// Of a program or one below it. `not`: what the page has found to be another's.
    pub fn below(pid: i32, not: &[String]) -> Option<Conversation> {
        procs::first(pid, |p| {
            let folder = |name, own| os::environment(p, name).map_or_else(|| Path::new(&home()).join(own), PathBuf::from);
            Conversation::of(p, &folder("CLAUDE_CONFIG_DIR", ".claude")).or_else(|| {
                let pi = Process::find(p).filter(Process::is_pi)?;
                Conversation::of_pi(&folder("PI_CODING_AGENT_DIR", ".pi/agent"), &pi.directory()?, os::since(p)?, not)
            })
        })
    }
    /// The session that a process runs, if it is Claude Code. `config`: where that keeps its files.
    pub fn of(pid: i32, config: &Path) -> Option<Conversation> {
        let v: Value = serde_json::from_slice(&fs::read(config.join(format!("sessions/{pid}.json"))).ok()?).ok()?;
        let id = v["sessionId"].as_str().filter(|s| is_session(s))?.to_string();
        // A session may have moved to another folder: the file it writes to now.
        let files = fs::read_dir(config.join("projects")).ok()?.flatten().map(|d| d.path().join(format!("{id}.jsonl")));
        let file = files.filter_map(|f| Some((fs::metadata(&f).ok()?.modified().ok()?, f))).max()?.1;
        Some(Conversation { id, file, pi: None, maybe: false })
    }
    /// The session of a Pi that runs in a folder since a time. It says nowhere which one that is,
    /// but the files of a folder are together, and it has written to its own since it began. Before
    /// that it may have taken up the last one; and there may be several at work in the folder.
    fn of_pi(config: &Path, place: &str, since: SystemTime, not: &[String]) -> Option<Conversation> {
        let name = place.strip_prefix(['/', '\\']).unwrap_or(place).replace(['/', '\\', ':'], "-");
        let files = fs::read_dir(config.join("sessions").join(format!("--{name}--"))).ok()?.flatten();
        let mut all: Vec<_> = files.filter_map(|f| {
            let id = format!("pi:{}", f.file_name().to_str()?.strip_suffix(".jsonl")?.split_once('_')?.1);
            Some((f.metadata().ok()?.modified().ok()?, f.path(), id)).filter(|f| is_session(&f.2))
        }).collect();
        all.sort_by(|a, b| b.0.cmp(&a.0));
        let own = all.iter().take_while(|f| f.0 >= since).count();
        all.truncate(own.max(1));
        let (_, file, id) = all.into_iter().find(|f| !not.contains(&f.2))?;
        Some(Conversation { id, file, pi: Some(place.into()), maybe: own != 1 })
    }

    /// The end of it, or what comes before a place, as much as makes a few screens; or all there is
    /// after a place. Where that is too much, or the place is not in the file: the end again.
    pub fn read(&self, before: Option<i64>, after: Option<i64>) -> Option<Piece> {
        let f = File::open(&self.file).ok()?;
        let (size, pi) = (f.metadata().ok()?.len(), self.pi.as_deref());
        if let Some(a) = after.and_then(|a| u64::try_from(a).ok()).filter(|a| *a <= size && size - a <= MOST) {
            if a == size {
                return Some(Piece { from: a, to: a, items: vec![] });
            }
            // Pi may have gone back to before that place: then what the page has is no longer all of it.
            let p = read(&f, if pi.is_some() { 0 } else { a }, size, Some(a), pi)?;
            if p.from == a {
                return Some(p);
            }
        }
        read(&f, 0, before.map_or(size, |b| b.max(0) as u64).min(size), None, pi)
    }
}

/// What a script found on another machine (`Conversation.script` in the app): the session, the
/// part of its file, and the lines in it that say something; of Pi whether it may be another one,
/// and where it runs.
pub fn there(found: &[u8]) -> Option<(String, bool, Piece)> {
    let mut lines = found.split(|c| *c == b'\n');
    let head = String::from_utf8_lossy(lines.next()?).into_owned();
    let (id, from, to, pi) = match head.splitn(5, ' ').collect::<Vec<_>>()[..] {
        [id, from, to] if !id.starts_with(PI) => (id, from, to, None),
        [id, from, to, sure, place] if id.starts_with(PI) => (id, from, to, Some((sure, place))),
        _ => return None,
    };
    let (from, to) = (from.parse().ok()?, to.parse().ok()?);
    if !is_session(id) || from > to {
        return None;
    }
    let mut told = Told::default();
    // What Pi has left is left out there, and so are the lines between.
    lines.rev().for_each(|l| told.add(Line { at: None, ..line(l, pi.map(|p| p.1)) }));
    told.items.reverse();
    Some((id.into(), pi.is_some_and(|p| p.0 != "sure"), Piece { from, to, items: told.items }))
}
const PI: &str = "pi:";
/// Pi's can be given a name.
pub fn is_session(id: &str) -> bool {
    match id.strip_prefix(PI) {
        Some(id) => (1..=128).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b)),
        None => id.len() == 36 && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-'),
    }
}

/// Backwards, line by line: until there is enough, or all after a place.
fn read(f: &File, least: u64, end: u64, after: Option<u64>, pi: Option<&str>) -> Option<Piece> {
    let (mut told, mut position, mut from, mut to, mut block, mut over) = (Told::default(), end, end, None, 1u64 << 20, false);
    // The beginning of a line whose end was read before.
    let mut rest: Vec<u8> = vec![];
    while position > least {
        let n = block.min(position - least);
        position -= n;
        let mut b = vec![0; n as usize + rest.len()];
        b[n as usize..].copy_from_slice(&rest);
        let mut at = 0;
        while at < n as usize {
            at += f.read_at(&mut b[at..n as usize], position + at as u64).ok().filter(|m| *m > 0)?;
        }
        let mut e = b.len();
        if to.is_none() {
            // The last line may still be being written.
            match b.iter().rposition(|c| *c == b'\n') {
                Some(i) => {
                    e = i + 1;
                    from = position + e as u64;
                    to = Some(from);
                }
                None => {
                    (rest, block) = (b, block * 2);
                    continue;
                }
            }
        }
        while e > 0 {
            let s = b[..e - 1].iter().rposition(|c| *c == b'\n').map_or(0, |i| i + 1);
            if s == 0 && position > least {
                break;
            }
            let l = line(&b[s..e - 1], pi);
            let enough = match after {
                Some(a) => from <= a,
                None => told.weight >= LETTERS || told.items.len() >= ITEMS || end - from >= MOST,
            };
            // Not in the middle of what Pi has left: whoever goes on from here could not tell.
            over = enough && told.goes_on(&l);
            if over {
                break;
            }
            told.add(l);
            e = s;
            from = position + s as u64;
        }
        if over {
            break;
        }
        block = if e == b.len() { block * 2 } else { 1 << 20 };
        b.truncate(e);
        rest = b;
    }
    told.items.reverse();
    // Not one whole line: nothing yet.
    Some(Piece { from: if to.is_none() { least } else { from }, to: to.unwrap_or(least), items: told.items })
}

/// What lines say, the last one first.
#[derive(Default)]
struct Told {
    items: Vec<Item>,
    weight: usize,
    /// By what each question follows, the number of items from it on.
    asked: HashMap<String, usize>,
    /// Pi goes back within its file, and on from there: the line that the last one goes on from.
    next: Option<String>,
}
impl Told {
    fn goes_on(&self, l: &Line) -> bool {
        !matches!((&self.next, &l.at), (Some(n), Some((id, _))) if n != id)
    }
    fn add(&mut self, l: Line) {
        if !self.goes_on(&l) {
            return;
        }
        let Line { items: new, follows, at } = l;
        if let Some((_, before)) = at {
            self.next = Some(before);
        }
        if let Some(n) = follows.as_ref().and_then(|f| self.asked.get(f)) {
            // Asked again after going back: the first try, and what came of it, is gone.
            return self.items.truncate(*n);
        }
        self.weight += new.iter().map(|i| i.s.encode_utf16().count() + 40).sum::<usize>();
        self.items.extend(new.into_iter().rev());
        if let Some(f) = follows {
            self.asked.insert(f, self.items.len());
        }
    }
}

fn item(k: &'static str, s: String) -> Item {
    Item { k, s, name: None }
}
fn clean(s: &str) -> Option<String> {
    let s = s.trim();
    match s.char_indices().nth(20_000) {
        Some((n, _)) => Some(format!("{} …", &s[..n])),
        None => (!s.is_empty()).then(|| s.into()),
    }
}
/// Not from another agent, or from the program itself.
fn by_hand(o: &Value) -> bool {
    o["origin"]["kind"].as_str().is_none_or(|k| k == "human")
}
fn each(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}

/// What one line says.
#[derive(Default)]
struct Line {
    items: Vec<Item>,
    /// A question: what it follows.
    follows: Option<String>,
    /// Of Pi: which one it is, and which it goes on from.
    at: Option<(String, String)>,
}

/// `pi`: of Pi, and where that runs.
fn line(b: &[u8], pi: Option<&str>) -> Line {
    let Ok(s) = std::str::from_utf8(b) else { return Line::default() };
    if let Some(place) = pi {
        return of_pi(s, place);
    }
    let (items, follows) = of_claude(s);
    Line { items, follows, at: None }
}

/// Pi's own, which it describes in its session-format.md.
fn of_pi(s: &str, place: &str) -> Line {
    // Most of the file are results of tools, often with pictures: not even parsed.
    let head = &s[..s.floor_char_boundary(400)];
    if let Some((_, r)) = head.split_once(r#"{"type":"message","id":""#).filter(|(a, r)| a.is_empty() && r.contains(r#""message":{"role":"toolResult""#))
        && let Some((id, r)) = r.split_once(r#"","parentId":"#)
    {
        let before = r.strip_prefix('"').and_then(|r| r.split_once('"')).map_or("", |r| r.0);
        return Line { at: Some((id.into(), before.into())), ..Line::default() };
    }
    let Ok(o) = serde_json::from_str::<Value>(s) else { return Line::default() };
    // The first line is about the whole.
    if o["type"] == "session" {
        return Line::default();
    }
    let at = o["id"].as_str().map(|id| (id.into(), o["parentId"].as_str().unwrap_or("").into()));
    let m = &o["message"];
    let items = match (o["type"].as_str().unwrap_or(""), m["role"].as_str().unwrap_or("")) {
        ("message", "user") => skill(&words(&m["content"])).into_iter().collect(),
        ("message", "assistant") => {
            let said = each(&m["content"]).iter().filter_map(|c| match c["type"].as_str()? {
                "text" => clean(c["text"].as_str()?).map(|s| item("claude", s)),
                "toolCall" => Some(tool(c["name"].as_str()?, &c["arguments"], Some(place))),
                _ => None,
            });
            let wrong = m["errorMessage"].as_str().filter(|_| m["stopReason"] == "error").and_then(clean);
            said.chain(wrong.map(|s| item("note", s))).collect()
        }
        ("message", "bashExecution") => {
            let asked = m["command"].as_str().and_then(|c| clean(&format!("! {c}"))).map(|s| item("you", s));
            asked.into_iter().chain(m["output"].as_str().and_then(|s| clean(&without_colours(s))).map(|s| item("note", s))).collect()
        }
        ("custom_message", _) if o["display"] == true => clean(&words(&o["content"])).map(|s| item("note", s)).into_iter().collect(),
        ("compaction", _) => vec![item("cut", String::new())],
        _ => vec![],
    };
    Line { items, follows: None, at }
}
/// A skill is put in whole, before what was said with it.
fn skill(s: &str) -> Option<Item> {
    let whole = s.strip_prefix("<skill name=\"").and_then(|r| Some((r.split_once('"')?.0, r.split_once("\n</skill>")?.1)));
    clean(&whole.map_or(s.into(), |(name, more)| format!("/skill:{name} {}", more.trim()))).map(|s| item("you", s))
}

/// And of a question, what it follows.
fn of_claude(s: &str) -> (Vec<Item>, Option<String>) {
    let none = (vec![], None);
    // Most of the file are results of tools, often with pictures: not even parsed, but for what
    // was chosen when Claude asked.
    let is_result = s.contains(r#""type":"tool_result""#) && !s.contains(r#""toolUseResult":{"questions":["#);
    const KINDS: [&str; 5] = [r#""type":"assistant""#, r#""type":"user""#, r#""queued_command""#, r#""compact_boundary""#, r#""local_command""#];
    if is_result || !KINDS.iter().any(|k| s.contains(k)) {
        return none;
    }
    let Ok(o) = serde_json::from_str::<Value>(s) else { return none };
    if o["isSidechain"] == true {
        return none;
    }
    let content = &o["message"]["content"];
    let items = match o["type"].as_str().unwrap_or("") {
        "assistant" => each(content).iter().filter_map(|c| match c["type"].as_str()? {
            "text" => clean(c["text"].as_str()?).map(|s| item("claude", s)),
            "tool_use" => Some(tool(c["name"].as_str()?, &c["input"], o["cwd"].as_str())),
            _ => None,
        }).collect(),
        "user" => {
            let r = &o["toolUseResult"];
            if r["questions"].is_array() {
                let answers = each(&r["questions"]).iter().filter_map(|q| clean(r["answers"][q["question"].as_str()?].as_str()?));
                return (answers.map(|s| item("you", s)).collect(), None);
            }
            if o["isMeta"] == true || o["isCompactSummary"] == true || !by_hand(&o) {
                return none;
            }
            let Some(i) = said(content) else { return none };
            let follows = if i.k == "you" { o["parentUuid"].as_str().map(String::from) } else { None };
            return (vec![i], follows);
        }
        "attachment" => {
            // Said while it was at work.
            let a = &o["attachment"];
            if a["type"] != "queued_command" || a["commandMode"] != "prompt" || !by_hand(a) {
                return none;
            }
            said(&a["prompt"]).into_iter().collect()
        }
        "system" if o["subtype"] == "compact_boundary" => vec![item("cut", String::new())],
        "system" if o["subtype"] == "local_command" => said(&o["content"]).into_iter().collect(),
        _ => vec![],
    };
    (items, None)
}

/// A text, or the texts among its parts.
fn words(content: &Value) -> String {
    match content.as_str() {
        Some(s) => s.to_string(),
        None => each(content).iter().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join("\n"),
    }
}
fn said(content: &Value) -> Option<Item> {
    let mut s = words(content);
    let inside = |tag: &str| s.split_once(&format!("<{tag}>")).and_then(|(_, r)| r.split_once(&format!("</{tag}>"))).map(|(r, _)| r.to_string());
    if s.starts_with("<task-notification") {
        return None;
    }
    // The first thing in a session that has nothing yet.
    if s.starts_with("<command-") && let Some(c) = inside("command-name") {
        return if c == "/clear" { None } else { clean(&format!("{c} {}", inside("command-args").unwrap_or_default())).map(|s| item("you", s)) };
    }
    if s.starts_with("<bash-input>") && let Some(c) = inside("bash-input") {
        return clean(&format!("! {c}")).map(|s| item("you", s));
    }
    for t in ["local-command-stdout", "local-command-stderr", "bash-stdout"] {
        if s.starts_with(&format!("<{t}>")) {
            let more = if t == "bash-stdout" { inside("bash-stderr") } else { None };
            return clean(&without_colours(&inside(t).into_iter().chain(more).collect::<Vec<_>>().join("\n"))).map(|s| item("note", s));
        }
    }
    s = without(&s, "<system-reminder>", "</system-reminder>");
    for t in ["<pasted_content", "</pasted_content"] {
        s = without(&s, t, ">");
    }
    clean(&s).map(|s| item(if s.starts_with("[Request interrupted") { "note" } else { "you" }, s))
}
/// Without every stretch from one to the other.
fn without(s: &str, from: &str, to: &str) -> String {
    let (mut out, mut rest) = (String::new(), s);
    while let Some((a, r)) = rest.split_once(from) {
        let Some((_, z)) = r.split_once(to) else { break };
        out += a;
        rest = z;
    }
    out + rest
}
fn without_colours(s: &str) -> String {
    let mut parts = s.split("\x1b[");
    let mut out = parts.next().unwrap_or("").to_string();
    for p in parts {
        let n = p.bytes().take_while(|b| b.is_ascii_digit() || b";?".contains(b)).count();
        match p.as_bytes().get(n) {
            Some(b'@'..=b'~') => out += &p[n + 1..],
            _ => { out += "\x1b["; out += p }
        }
    }
    out
}

/// A tool, and in one line what for.
fn tool(name: &str, input: &Value, at: Option<&str>) -> Item {
    const KEYS: [&str; 14] = ["description", "file_path", "notebook_path", "command", "pattern", "query", "url", "path", "skill", "subject", "title", "name", "prompt", "code"];
    let mut s = KEYS.iter().filter_map(|k| input[*k].as_str()).find(|s| !s.is_empty()).unwrap_or("").to_string();
    if s.is_empty() {
        s = each(&input["questions"]).iter().filter_map(|q| q["question"].as_str()).collect::<Vec<_>>().join(" · ");
    }
    if let Some(r) = at.and_then(|d| s.strip_prefix(d)?.strip_prefix('/')) {
        s = r.into();
    }
    let s = s.lines().find(|l| !l.is_empty()).unwrap_or("").chars().take(200).collect();
    let name = name.strip_prefix("mcp__").and_then(|n| n.split_once("__")).map_or(name.into(), |(a, b)| format!("{a} · {b}"));
    Item { k: "tool", s, name: Some(name) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn made(text: &str) -> (PathBuf, Conversation) {
        let dir = std::env::temp_dir().join(format!("said-{}", crate::sys::uuid()));
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("x.jsonl");
        fs::write(&file, text).unwrap();
        (dir, Conversation { id: "x".into(), file, pi: None, maybe: false })
    }

    #[test]
    fn as_in_the_app() {
        let all: Vec<Value> = serde_json::from_str(include_str!("../tests/said.json")).unwrap();
        assert!(all.len() > 2);
        for x in all {
            let text: String = each(&x["lines"]).iter().map(|l| l.as_str().unwrap().to_string() + "\n").collect();
            let (dir, mut c) = made(&text);
            c.pi = x["pi"].as_str().map(String::from);
            assert_eq!(serde_json::to_value(c.read(None, None).unwrap().items).unwrap(), x["is"]);
            let (id, rest) = if c.pi.is_some() { ("pi:own", " maybe /Users/me/project") } else { ("0b9f7c1e-1111-4222-8333-444455556666", "") };
            let (said, maybe, p) = there(format!("{id} 5 900{rest}\n{text}").as_bytes()).unwrap();
            assert!(said == id && maybe == c.pi.is_some() && (p.from, p.to) == (5, 900));
            // Of a script, which leaves out what Pi has left.
            if !text.contains("branch_summary") {
                assert_eq!(serde_json::to_value(p.items).unwrap(), x["is"]);
            }
            fs::remove_dir_all(dir).unwrap();
        }
    }

    #[test]
    fn no_answer() {
        for s in ["", "tmux %1 5 1 0 0\n", "0b9f7c1e-1111-4222-8333-444455556666 9 5\n", "; rm 0 5\n", "pi:a 1 2\n", "pi:a;b 1 2 sure /x\n"] {
            assert!(there(s.as_bytes()).is_none(), "{s}");
        }
    }

    #[test]
    fn of_pi_in_pieces() {
        let says = |id: &str, before: &str, s: &str| format!("{{\"type\":\"message\",\"id\":\"{id}\",\"parentId\":\"{before}\",\"timestamp\":\"x\",\"message\":{{\"role\":\"assistant\",\"content\":[{{\"type\":\"text\",\"text\":\"{s}\"}}]}}}}\n");
        let result = |id: &str, before: &str, s: &str| format!("{{\"type\":\"message\",\"id\":\"{id}\",\"parentId\":\"{before}\",\"timestamp\":\"x\",\"message\":{{\"role\":\"toolResult\",\"content\":\"{s}\"}}}}\n");
        let big = "x".repeat(3 << 20);
        // From 200 to 240 is what was left; it goes on from 199.
        let (mut text, mut before) = (String::new(), String::new());
        for i in 0..400 {
            if i == 240 {
                before = "r199".into();
            }
            text += &says(&format!("a{i}"), &before, &format!("answer {i}"));
            before = format!("r{i}");
            text += &result(&before, &format!("a{i}"), if i % 150 == 0 || i == 220 { &big } else { "ok" });
        }
        let (dir, mut c) = made(&text);
        c.pi = Some("/a".into());
        let mut p = c.read(None, None).unwrap();
        let mut all = std::mem::take(&mut p.items);
        while p.from > 0 {
            let e = c.read(Some(p.from as i64), None).unwrap();
            assert_eq!(e.to, p.from);
            all.splice(..0, e.items.clone());
            p = e;
        }
        assert_eq!(all.iter().map(|i| i.s.clone()).collect::<Vec<_>>(), (0..200).chain(240..400).map(|i| format!("answer {i}")).collect::<Vec<_>>());
        let to = text.len() as i64;
        assert_eq!(c.read(None, Some(to)).unwrap(), Piece { from: to as u64, to: to as u64, items: vec![] });
        text += &says("n1", "r399", "yes");
        fs::write(&c.file, &text).unwrap();
        let new = c.read(None, Some(to)).unwrap();
        assert!(new.from == to as u64 && new.items == [item("claude", "yes".into())]);
        // Gone back to before what the page has: all of it anew.
        fs::write(&c.file, text + &says("n2", "r398", "instead")).unwrap();
        let other = c.read(None, Some(new.to as i64)).unwrap();
        assert!(other.from < to as u64 && other.items.iter().rev().take(2).map(|i| &i.s[..]).eq(["instead", "answer 398"]));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn which_one_is_pis() {
        let dir = std::env::temp_dir().join(format!("said-{}", crate::sys::uuid()));
        let d = dir.join("sessions/--C--Users-me--");
        fs::create_dir_all(&d).unwrap();
        let now = SystemTime::now();
        let ago = |s| now - std::time::Duration::from_secs(s);
        let file = |id: &str, s| File::create(d.join(format!("2027-01-01T13-57-46-916Z_{id}.jsonl"))).unwrap().set_modified(ago(s)).unwrap();
        let found = |not: &[&str]| {
            let not: Vec<String> = not.iter().map(|s| s.to_string()).collect();
            Conversation::of_pi(&dir, "/C:/Users/me", ago(100), &not).map(|c| (c.id, c.maybe))
        };
        assert!(found(&[]).is_none());
        file("old", 900);
        file("older", 1000);
        file("a b", 1);
        // Nothing written yet: it may have taken up the last one, and no other.
        assert!(found(&[]) == Some(("pi:old".into(), true)) && found(&["pi:old"]).is_none());
        file("own", 50);
        assert_eq!(found(&[]), Some(("pi:own".into(), false)));
        file("other", 10);
        assert!(found(&[]) == Some(("pi:other".into(), true)) && found(&["pi:other"]) == Some(("pi:own".into(), true)) && found(&["pi:other", "pi:own"]).is_none());
        // And when one began.
        let t = os::since(std::process::id() as i32).unwrap();
        assert!(t <= now && t > ago(3600));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn in_pieces() {
        let says = |i: usize| format!("{{\"type\":\"assistant\",\"message\":{{\"content\":[{{\"type\":\"text\",\"text\":\"answer {i}\"}}]}}}}\n");
        // Results between them larger than what is read at once.
        let big = format!("{{\"type\":\"user\",\"message\":{{\"content\":[{{\"type\":\"tool_result\",\"content\":\"{}\"}}]}}}}\n", "x".repeat(3 << 20));
        let text: String = (0..400).map(|i| says(i) + if i % 150 == 0 { &big } else { "" }).collect();
        let (dir, c) = made(&(text.clone() + "{\"type\":\"assis"));
        let mut p = c.read(None, None).unwrap();
        assert!(p.to == text.len() as u64 && p.items.len() == ITEMS);
        let mut all = std::mem::take(&mut p.items);
        while p.from > 0 {
            let e = c.read(Some(p.from as i64), None).unwrap();
            assert_eq!(e.to, p.from);
            all.splice(..0, e.items.clone());
            p = e;
        }
        assert!(all.len() == 400 && all.iter().enumerate().all(|(i, x)| x.s == format!("answer {i}")));
        // What has come since.
        let to = text.len() as i64;
        assert_eq!(c.read(None, Some(to)).unwrap(), Piece { from: to as u64, to: to as u64, items: vec![] });
        let mut f = File::create(&c.file).unwrap();
        f.write_all((text + &says(400)).as_bytes()).unwrap();
        assert_eq!(c.read(None, Some(to)).unwrap().items, [item("claude", "answer 400".into())]);
        assert_eq!(c.read(None, Some(1 << 40)).unwrap().items.last().unwrap().s, "answer 400");
        assert_eq!(c.read(Some(-5), None).unwrap(), Piece { from: 0, to: 0, items: vec![] });
        fs::write(&c.file, "{\"type\":").unwrap();
        assert_eq!(c.read(None, None).unwrap(), Piece { from: 0, to: 0, items: vec![] });
        fs::remove_dir_all(dir).unwrap();
    }
}
