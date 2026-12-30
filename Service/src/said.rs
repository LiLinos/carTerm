//! What was said in a session of Claude Code (technical-design.md §21.13), from the file that it
//! keeps: a line of JSON for each event. `Conversation` in the app; `tests/said.json` is what
//! both make of the same.
use crate::os::{self, FileExt};
use crate::procs;
use crate::tailscale::home;
use serde::Serialize;
use serde_json::Value;
use std::collections::HashMap;
use std::fs::{self, File};
use std::path::{Path, PathBuf};

pub struct Conversation {
    pub id: String,
    file: PathBuf,
}
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Item {
    /// you, claude; tool: one was used; note: what a command answered; cut: here the
    /// conversation was compacted.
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
    /// Of a program or one below it.
    pub fn below(pid: i32) -> Option<Conversation> {
        procs::first(pid, |p| {
            let own = os::environment(p, "CLAUDE_CONFIG_DIR").map(PathBuf::from);
            Conversation::of(p, &own.unwrap_or_else(|| Path::new(&home()).join(".claude")))
        })
    }
    /// The session that a process runs, if it is Claude Code. `config`: where that keeps its files.
    pub fn of(pid: i32, config: &Path) -> Option<Conversation> {
        let v: Value = serde_json::from_slice(&fs::read(config.join(format!("sessions/{pid}.json"))).ok()?).ok()?;
        let id = v["sessionId"].as_str().filter(|s| is_session(s))?.to_string();
        // A session may have moved to another folder: the file it writes to now.
        let files = fs::read_dir(config.join("projects")).ok()?.flatten().map(|d| d.path().join(format!("{id}.jsonl")));
        let file = files.filter_map(|f| Some((fs::metadata(&f).ok()?.modified().ok()?, f))).max()?.1;
        Some(Conversation { id, file })
    }

    /// The end of it, or what comes before a place, as much as makes a few screens; or all there is
    /// after a place. Where that is too much, or the place is not in the file: the end again.
    pub fn read(&self, before: Option<i64>, after: Option<i64>) -> Option<Piece> {
        let f = File::open(&self.file).ok()?;
        let size = f.metadata().ok()?.len();
        match after.and_then(|a| u64::try_from(a).ok()) {
            Some(a) if a <= size && size - a <= MOST => read(&f, a, size, true),
            _ => read(&f, 0, before.map_or(size, |b| b.max(0) as u64).min(size), false),
        }
    }
}

/// What a script found on another machine (`Conversation.script` in the app): the session, the
/// part of its file, and the lines in it that say something.
pub fn there(found: &[u8]) -> Option<(String, Piece)> {
    let mut lines = found.split(|c| *c == b'\n');
    let head = String::from_utf8_lossy(lines.next()?).into_owned();
    let [id, from, to] = head.split(' ').collect::<Vec<_>>()[..] else { return None };
    let (from, to) = (from.parse().ok()?, to.parse().ok()?);
    if !is_session(id) || from > to {
        return None;
    }
    let mut told = Told::default();
    lines.rev().for_each(|l| told.add(line(l)));
    told.items.reverse();
    Some((id.into(), Piece { from, to, items: told.items }))
}
fn is_session(id: &str) -> bool {
    id.len() == 36 && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
}

/// Backwards, line by line.
fn read(f: &File, least: u64, end: u64, all: bool) -> Option<Piece> {
    let (mut told, mut position, mut from, mut to, mut block) = (Told::default(), end, end, None, 1u64 << 20);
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
        let (mut e, mut enough) = (b.len(), false);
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
        while e > 0 && !enough {
            let s = b[..e - 1].iter().rposition(|c| *c == b'\n').map_or(0, |i| i + 1);
            if s == 0 && position > least {
                break;
            }
            told.add(line(&b[s..e - 1]));
            e = s;
            from = position + s as u64;
            enough = !all && (told.weight >= LETTERS || told.items.len() >= ITEMS || end - from >= MOST);
        }
        if enough {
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
}
impl Told {
    fn add(&mut self, (new, follows): (Vec<Item>, Option<String>)) {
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

/// What one line says; and of a question, what it follows.
fn line(b: &[u8]) -> (Vec<Item>, Option<String>) {
    let none = (vec![], None);
    let Ok(s) = std::str::from_utf8(b) else { return none };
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

fn said(content: &Value) -> Option<Item> {
    let mut s = match content.as_str() {
        Some(s) => s.to_string(),
        None => each(content).iter().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join("\n"),
    };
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
    const KEYS: [&str; 13] = ["description", "file_path", "notebook_path", "command", "pattern", "query", "url", "path", "skill", "subject", "title", "name", "prompt"];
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
        (dir, Conversation { id: "x".into(), file })
    }

    #[test]
    fn as_in_the_app() {
        let all: Vec<Value> = serde_json::from_str(include_str!("../tests/said.json")).unwrap();
        assert!(all.len() > 2);
        for x in all {
            let text: String = each(&x["lines"]).iter().map(|l| l.as_str().unwrap().to_string() + "\n").collect();
            let (dir, c) = made(&text);
            assert_eq!(serde_json::to_value(c.read(None, None).unwrap().items).unwrap(), x["is"]);
            let id = "0b9f7c1e-1111-4222-8333-444455556666";
            let (said, p) = there(format!("{id} 5 900\n{text}").as_bytes()).unwrap();
            assert!(said == id && (p.from, p.to) == (5, 900) && serde_json::to_value(p.items).unwrap() == x["is"]);
            fs::remove_dir_all(dir).unwrap();
        }
    }

    #[test]
    fn no_answer() {
        for s in ["", "tmux %1 5 1 0 0\n", "0b9f7c1e-1111-4222-8333-444455556666 9 5\n", "; rm 0 5\n"] {
            assert!(there(s.as_bytes()).is_none(), "{s}");
        }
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
