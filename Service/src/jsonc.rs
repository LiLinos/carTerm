//! A JSON file that a person edits too (technical-design.md §16.4, §23.12): comments and a comma
//! after the last member are fine, and a change touches only the members that changed, so the
//! rest keeps its comments, order and layout. As `JSONText` in the app: `tests/jsonc.json` is what
//! that makes of the same.
use serde_json::{Map, Value};
use std::ops::Range;

#[derive(Clone, Debug, PartialEq)]
pub struct Problem {
    pub line: usize,
    /// In Chinese and in English.
    pub what: [String; 2],
}

struct Node {
    value: Value,
    range: Range<usize>,
    members: Vec<Member>,
}
struct Member {
    key: String,
    at: Range<usize>,
    node: Node,
    /// Where its comma is.
    comma: Option<usize>,
}

pub fn read(text: &str) -> Result<Value, Problem> {
    parse(text).map(|n| n.value)
}
/// A new file.
pub fn new(o: &Value) -> String {
    laid_out(o, 0, 0) + "\n"
}

/// Changes the members in which `new` differs from `old`; what the text has beside them stays.
pub fn change(text: &str, old: &Value, new: &Value) -> Result<String, Problem> {
    let (root, b) = (parse(text)?, text.as_bytes());
    let mut edits = vec![];
    let none = Map::new();
    collect(&root, old.as_object().unwrap_or(&none), new.as_object().unwrap_or(&none), 0, b, &mut edits);
    edits.sort_by_key(|e: &(Range<usize>, String)| e.0.start);
    let (mut out, mut at) = (vec![], 0);
    for (r, s) in edits {
        out.extend(&b[at..at.max(r.start)]);
        out.extend(s.as_bytes());
        at = at.max(r.end);
    }
    out.extend(&b[at..]);
    Ok(String::from_utf8_lossy(&out).into_owned())
}

// Writing.

/// On one line.
fn flat(v: &Value) -> String {
    match v {
        Value::Array(a) => format!("[{}]", a.iter().map(flat).collect::<Vec<_>>().join(", ")),
        Value::Object(o) if o.is_empty() => "{}".into(),
        Value::Object(o) => format!("{{ {} }}", o.iter().map(|(k, v)| format!("{}: {}", quoted(k), flat(v))).collect::<Vec<_>>().join(", ")),
        _ => v.to_string(),
    }
}
fn quoted(s: &str) -> String {
    Value::from(s).to_string()
}
/// As a person would lay it out: the file and what stands right in it one member a line, smaller
/// things on one line while they fit. `indent`: of the line it starts on.
fn laid_out(v: &Value, indent: usize, depth: usize) -> String {
    let (pad, end, one) = (" ".repeat(indent + 2), format!("\n{}", " ".repeat(indent)), flat(v));
    let fits = indent + one.chars().count() <= 110;
    match v {
        Value::Object(o) if !o.is_empty() && !(depth > 1 && fits) => {
            format!("{{\n{}{end}}}", o.iter().map(|(k, v)| format!("{pad}{}: {}", quoted(k), laid_out(v, indent + 2, depth + 1))).collect::<Vec<_>>().join(",\n"))
        }
        Value::Array(a) if !a.is_empty() && !(fits && !a.iter().any(Value::is_object)) => {
            format!("[\n{}{end}]", a.iter().map(|v| pad.clone() + &laid_out(v, indent + 2, depth + 2)).collect::<Vec<_>>().join(",\n"))
        }
        _ => one,
    }
}

fn is_blank(c: u8) -> bool {
    c == b' ' || c == b'\t'
}
/// The start of the line when only blanks stand before `i` on it.
fn line_start(b: &[u8], i: usize) -> Option<usize> {
    let s = b[..i].iter().rposition(|c| !is_blank(*c)).map_or(0, |n| n + 1);
    (s == 0 || b[s - 1] == b'\n').then_some(s)
}
/// Past the blanks and a comment that end the line, to its line feed (not past it); None when
/// something else follows.
fn line_end(b: &[u8], i: usize) -> Option<usize> {
    let mut e = i;
    while e < b.len() && (is_blank(b[e]) || b[e] == b'\r') {
        e += 1;
    }
    if b[e..].starts_with(b"//") {
        while e < b.len() && b[e] != b'\n' {
            e += 1;
        }
    }
    (e == b.len() || b[e] == b'\n').then_some(e)
}
fn closing_indent(n: &Node, b: &[u8]) -> usize {
    let close = n.range.end - 1;
    line_start(b, close).filter(|s| *s > 0).map_or(0, |s| close - s)
}
fn indent_of(m: &Member, n: &Node, b: &[u8]) -> usize {
    line_start(b, m.at.start).map_or_else(|| closing_indent(n, b) + 2, |s| m.at.start - s)
}

fn collect(node: &Node, old: &Map<String, Value>, new: &Map<String, Value>, depth: usize, b: &[u8], edits: &mut Vec<(Range<usize>, String)>) {
    let (mut removed, mut added) = (vec![], vec![]);
    let keys = old.keys().chain(new.keys().filter(|k| !old.contains_key(*k)));
    for k in keys.filter(|k| old.get(*k) != new.get(*k)) {
        match (node.members.iter().rposition(|m| m.key == *k), new.get(k)) {
            (Some(i), Some(v)) => {
                let m = &node.members[i];
                match (&m.node.value, v, old.get(k)) {
                    (Value::Object(_), Value::Object(n), Some(Value::Object(o))) => collect(&m.node, o, n, depth + 1, b, edits),
                    _ => edits.push((m.node.range.clone(), laid_out(v, indent_of(m, node, b), depth + 1))),
                }
            }
            (Some(i), None) => removed.push(i),
            (None, Some(_)) => added.push(k),
            (None, None) => {}
        }
    }
    // A renamed host: its name changes, in its place.
    while let (Some(i), Some(k)) = (removed.first(), added.first()) {
        let m = &node.members[*i];
        let (Some(Value::Object(o)), Some(Value::Object(n))) = (old.get(&m.key), new.get(*k)) else { break };
        edits.push((m.at.clone(), quoted(k)));
        collect(&m.node, o, n, depth + 1, b, edits);
        removed.remove(0);
        added.remove(0);
    }
    if removed.is_empty() && added.is_empty() {
        return;
    }
    let close = node.range.end - 1;
    for i in &removed {
        let m = &node.members[*i];
        let after = m.comma.map_or(m.node.range.end, |c| c + 1);
        edits.push(match line_start(b, m.at.start).zip(line_end(b, after)) {
            // Its line, with the comment at its end.
            Some((s, e)) => (s..(e + 1).min(close), String::new()),
            None => (m.at.start..after + b[after..close.max(after)].iter().take_while(|c| is_blank(**c)).count(), String::new()),
        });
    }
    let pad = node.members.first().map_or_else(|| closing_indent(node, b) + 2, |m| indent_of(m, node, b));
    let lines: Vec<_> = added.iter().map(|k| format!("{}: {}", quoted(k), laid_out(&new[*k], pad, depth + 1))).collect();
    let block = || lines.iter().map(|l| " ".repeat(pad) + l).collect::<Vec<_>>().join(",\n");
    if let Some(i) = (0..node.members.len()).rfind(|i| !removed.contains(i)) {
        let last = &node.members[i];
        let end = last.node.range.end;
        if lines.is_empty() {
            // Nothing follows any more: nor may a comma, unless the file ends its lists so.
            if let Some(c) = last.comma.filter(|_| i + 1 < node.members.len() && node.members.last().is_some_and(|m| m.comma.is_none())) {
                edits.push((c..c + 1, String::new()));
            }
        } else if line_start(b, last.at.start).is_none() {
            // Several on one line: on that line.
            edits.push((end..end, format!(", {}", lines.join(", "))));
        } else {
            if last.comma.is_none() {
                edits.push((end..end, ",".into()));
            }
            let after = last.comma.map_or(end, |c| c + 1);
            let at = line_end(b, after).unwrap_or(after);
            edits.push((at..at, format!("\n{}", block())));
        }
    } else if !lines.is_empty() {
        edits.push(match line_start(b, close) {
            Some(s) => (s..s, block() + "\n"),
            None => (close..close, format!("\n{}\n{}", block(), " ".repeat(pad.saturating_sub(2)))),
        });
    }
}

// Reading.

struct Parser<'a> {
    b: &'a [u8],
    i: usize,
}
fn parse(text: &str) -> Result<Node, Problem> {
    let mut p = Parser { b: text.as_bytes(), i: if text.starts_with('\u{feff}') { 3 } else { 0 } };
    p.blanks()?;
    if p.next() != Some(b'{') {
        return Err(if p.next().is_none() { p.no("文件是空的", "the file is empty") } else { p.no("应以 { 开头", "it should begin with {") });
    }
    let n = p.value(0)?;
    p.blanks()?;
    if p.next().is_some() { Err(p.no("最后的 } 后面还有内容", "there is something after the last }")) } else { Ok(n) }
}

impl Parser<'_> {
    fn next(&self) -> Option<u8> {
        self.b.get(self.i).copied()
    }
    fn no(&self, zh: &str, en: &str) -> Problem {
        self.at(self.i, zh, en)
    }
    fn at(&self, i: usize, zh: &str, en: &str) -> Problem {
        let line = |i: usize| self.b[..i].iter().filter(|c| **c == b'\n').count() + 1;
        // What stands in the way may be git's: say that instead.
        let here = self.i.min(self.b.len());
        let s = self.b[..here].iter().rposition(|c| *c == b'\n').map_or(0, |n| n + 1);
        if [&b"<<<<<<<"[..], b"=======", b">>>>>>>"].iter().any(|m| self.b[s..].starts_with(m)) {
            return Problem { line: line(s), what: ["还有没解决的 git 冲突".into(), "a conflict of git's is not resolved".into()] };
        }
        Problem { line: line(i.min(self.b.len())), what: [zh.into(), en.into()] }
    }

    fn blanks(&mut self) -> Result<(), Problem> {
        loop {
            match self.next() {
                Some(b' ' | b'\t' | b'\n' | b'\r') => self.i += 1,
                Some(b'/') if self.b.get(self.i + 1) == Some(&b'/') => {
                    while self.next().is_some_and(|c| c != b'\n') {
                        self.i += 1;
                    }
                }
                Some(b'/') if self.b.get(self.i + 1) == Some(&b'*') => {
                    let start = self.i;
                    let Some(n) = self.b[start + 2..].windows(2).position(|w| w == b"*/") else { return Err(self.at(start, "这里的注释没有结束", "this comment does not end")) };
                    self.i = start + n + 4;
                }
                _ => return Ok(()),
            }
        }
    }

    fn value(&mut self, depth: usize) -> Result<Node, Problem> {
        if depth > 63 {
            return Err(self.no("嵌套太深", "nested too deeply"));
        }
        let start = self.i;
        let done = |p: &Self, value: Value, members: Vec<Member>| Ok(Node { value, range: start..p.i, members });
        match self.next() {
            Some(b'{') => {
                self.i += 1;
                let (mut members, mut o) = (vec![], Map::new());
                loop {
                    self.blanks()?;
                    match self.next() {
                        Some(b'}') => break,
                        Some(b'"') => {}
                        None => return Err(self.no("少了一个 }", "a } is missing")),
                        _ => return Err(self.no("这里应是带双引号的名字", "a name in double quotes should be here")),
                    }
                    let k = self.i;
                    let key = self.string()?;
                    let at = k..self.i;
                    self.blanks()?;
                    if self.next() != Some(b':') {
                        return Err(self.at(at.end, &format!("“{key}”后面少了冒号"), &format!("a colon is missing after “{key}”")));
                    }
                    self.i += 1;
                    self.blanks()?;
                    let node = self.value(depth + 1)?;
                    let end = self.i;
                    self.blanks()?;
                    let comma = match self.next() {
                        Some(b',') => {
                            self.i += 1;
                            Some(self.i - 1)
                        }
                        Some(b'}') => None,
                        None => return Err(self.no("少了一个 }", "a } is missing")),
                        _ => return Err(self.at(end, &format!("“{key}”这一项后面少了逗号"), &format!("a comma is missing after the entry “{key}”"))),
                    };
                    o.insert(key.clone(), node.value.clone());
                    members.push(Member { key, at, node, comma });
                }
                self.i += 1;
                done(self, Value::Object(o), members)
            }
            Some(b'[') => {
                self.i += 1;
                let mut a = vec![];
                loop {
                    self.blanks()?;
                    match self.next() {
                        Some(b']') => break,
                        None => return Err(self.no("少了一个 ]", "a ] is missing")),
                        _ => a.push(self.value(depth + 1)?.value),
                    }
                    let end = self.i;
                    self.blanks()?;
                    match self.next() {
                        Some(b',') => self.i += 1,
                        Some(b']') => {}
                        None => return Err(self.no("少了一个 ]", "a ] is missing")),
                        _ => return Err(self.at(end, "列表里少了逗号", "a comma is missing in the list")),
                    }
                }
                self.i += 1;
                done(self, Value::Array(a), vec![])
            }
            Some(b'"') => {
                let s = self.string()?;
                done(self, s.into(), vec![])
            }
            _ => {
                while self.next().is_some_and(|c| c.is_ascii_alphanumeric() || b"+-.".contains(&c)) {
                    self.i += 1;
                }
                let word = String::from_utf8_lossy(&self.b[start..self.i]).into_owned();
                match serde_json::from_str::<Value>(&word) {
                    Ok(v) if !word.is_empty() => done(self, v, vec![]),
                    _ if word.is_empty() => Err(self.at(start, "这里少了一个值", "a value is missing here")),
                    _ => Err(self.at(start, &format!("“{word}”要加双引号"), &format!("“{word}” needs double quotes"))),
                }
            }
        }
    }

    fn string(&mut self) -> Result<String, Problem> {
        let start = self.i;
        self.i += 1;
        while let Some(c) = self.next().filter(|c| ![b'"', b'\n'].contains(c)) {
            self.i += if c == b'\\' { 2 } else { 1 };
        }
        if self.next() != Some(b'"') {
            return Err(self.at(start, "这一行的双引号没有成对", "a double quote is missing on this line"));
        }
        self.i += 1;
        // A tab may stand in it as it is.
        let s = String::from_utf8_lossy(&self.b[start..self.i]).replace('\t', "\\t");
        serde_json::from_str(&s).map_err(|_| self.at(start, "双引号里的 \\ 要写成 \\\\", "a \\ in double quotes is written \\\\"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn as_the_app_does() {
        let all: Vec<Value> = serde_json::from_str(include_str!("../tests/jsonc.json")).unwrap();
        assert!(all.len() > 40);
        for c in all {
            let text = c["text"].as_str().unwrap();
            match c["line"].as_u64() {
                Some(l) => assert_eq!(read(text).unwrap_err().line as u64, l, "{text}"),
                None => {
                    let (old, of) = (read(text).unwrap(), |k: &str| serde_json::from_str::<Value>(c[k].as_str().unwrap()).unwrap());
                    assert_eq!(old, of("old"), "{text}");
                    let new = change(text, &old, &of("new")).unwrap();
                    assert_eq!(new, c["result"].as_str().unwrap(), "{text}\n→ {}", of("new"));
                    assert_eq!(read(&new).unwrap(), of("new"));
                }
            }
        }
    }

    #[test]
    fn a_file_from_nothing() {
        let o = json!({ "web": { "hostName": "10.0.0.1", "port": 22 } });
        assert_eq!(new(&o), "{\n  \"web\": {\n    \"hostName\": \"10.0.0.1\",\n    \"port\": 22\n  }\n}\n");
        assert_eq!(change("{}", &json!({}), &o).unwrap(), "{\n  \"web\": {\n    \"hostName\": \"10.0.0.1\",\n    \"port\": 22\n  }\n}");
        assert_eq!(read(&change("// mine\n{\n}\n", &json!({}), &o).unwrap()).unwrap(), o);
    }
}
