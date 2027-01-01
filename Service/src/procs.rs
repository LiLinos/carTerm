//! What runs in a terminal, while no carTerm is there to look: as `TerminalSurface` and
//! `WorkActivity` do it in the app.
use crate::os::{arguments, children, directory, environment, name, path, quietly, tty};
use crate::pty;
use serde::Serialize;
use std::collections::VecDeque;
use std::io::Read;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

#[derive(Clone, Debug, Default)]
pub struct Process {
    pub pid: i32,
    pub name: String,
    pub args: Vec<String>,
    /// Where it says that it is, if only that tells (`os::place`).
    pub place: Option<String>,
}

impl Process {
    pub fn find(pid: i32) -> Option<Process> {
        name(pid).map(|name| Process { pid, name, args: arguments(pid), place: None })
    }
    pub fn directory(&self) -> Option<String> {
        self.place.clone().or_else(|| directory(self.pid))
    }
    pub fn effective(&self) -> String {
        effective(&self.name, &self.args)
    }
}

/// Of a program and those below it, the first that `f` has something for.
pub fn first<T>(from: i32, f: impl Fn(i32) -> Option<T>) -> Option<T> {
    let mut queue = VecDeque::from([from]);
    for _ in 0..200 {
        let pid = queue.pop_front()?;
        if let Some(t) = f(pid) {
            return Some(t);
        }
        queue.extend(children(pid));
    }
    None
}

/// What it prints; None: it does not end in time.
pub fn output(c: &mut Command, within: Duration) -> Option<Vec<u8>> {
    ended(c, within).map(|(_, b)| b)
}
/// With its status.
pub fn ended(c: &mut Command, within: Duration) -> Option<(i32, Vec<u8>)> {
    c.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    let mut child = pty::alone(|| quietly(c).spawn()).ok()?;
    let (tell, told) = mpsc::channel();
    let mut out = child.stdout.take()?;
    thread::spawn(move || {
        let mut b = vec![];
        let _ = out.read_to_end(&mut b);
        let _ = tell.send(b);
    });
    let b = told.recv_timeout(within).ok();
    if b.is_none() {
        let _ = child.kill();
    }
    let status = child.wait().ok()?.code().unwrap_or(-1);
    Some((status, b?))
}

/// What is in front in a tab's terminal on another machine, and the folder it is in, as the
/// probe says it (`DirectoryProbe` in the app). In tmux its number is not known: 0.
pub fn there(said: &[u8]) -> Option<(String, Process)> {
    let s = String::from_utf8_lossy(said);
    let mut f = s.lines().next()?.split('\t').map(String::from);
    let folder = f.next().filter(|d| d.starts_with('/'))?;
    let (name, pid, args) = (f.next().unwrap_or_default(), f.next().and_then(|p| p.parse().ok()).unwrap_or(0), f.next().unwrap_or_default());
    Some((folder, Process { pid, name, args: args.split('\x1f').filter(|a| !a.is_empty()).map(String::from).collect(), place: None }))
}

impl Process {
    /// The same of a terminal here: the folder, the name, the number and the words of what is in
    /// front; in tmux of what is in front in its pane. And whether it is tmux that says so.
    pub fn said(&self) -> Option<(String, bool)> {
        let one = |s: &str| s.replace(['\t', '\n', '\r'], " ");
        if let Some(s) = Tmux::find(self.pid).and_then(|t| t.own("#{pane_current_path}\t#{pane_current_command}\t")) {
            return Some((s, true));
        }
        let mut words = self.args.iter().map(|a| one(a)).collect::<Vec<_>>().join("\x1f");
        words.truncate(words.floor_char_boundary(512));
        Some((format!("{}\t{}\t{}\t{words}", one(&self.directory()?), one(&self.name), self.pid), false))
    }
}

/// A tmux client that draws in the terminal: the program in front, or one below it that passes
/// tmux through. Control-mode clients draw nothing.
pub struct Tmux {
    pid: i32,
    program: String,
    args: Vec<String>,
}

/// What has gone off the top of the pane that a client shows, for a device that looks at it
/// (§21.13; `TmuxRows` in the app).
#[derive(Debug, PartialEq, Serialize)]
pub struct Rows {
    pane: String,
    /// How many rows tmux had when this was taken, and rows of its status line under the pane.
    to: i64,
    under: i64,
    /// There is nothing before these.
    end: bool,
    /// Not what comes after or before what was seen, but the last rows: too much has come since.
    fresh: bool,
    /// A line that goes on in the next row as one.
    text: String,
}
impl Rows {
    /// Of a tmux on another machine, as `TmuxRows.script` in the app sends them.
    pub fn there(said: &[u8]) -> Option<Rows> {
        let s = String::from_utf8_lossy(said);
        let (head, text) = s.split_once('\n').unwrap_or((&s, ""));
        let ["tmux", pane, to, under, end, fresh] = head.split(' ').collect::<Vec<_>>()[..] else { return None };
        Some(Rows { pane: pane.into(), to: to.parse().ok()?, under: under.parse().ok()?, end: end == "1", fresh: fresh == "1", text: text.strip_suffix('\n').unwrap_or(text).into() })
    }
}

impl Tmux {
    pub fn find(from: i32) -> Option<Tmux> {
        let t = first(from, |pid| path(pid).filter(|p| p.ends_with("/tmux")).map(|program| Tmux { pid, program, args: arguments(pid) }));
        t.filter(|t| !t.args.iter().any(|a| a.starts_with("-C")))
    }
    /// The socket of its own tmux.
    fn socket(&self) -> Vec<&str> {
        let (mut out, mut i) = (vec![], 1);
        while let Some(a) = self.args.get(i).filter(|a| a.starts_with('-')) {
            match a.as_str() {
                "-L" | "-S" => {
                    out.push(a.as_str());
                    out.extend(self.args.get(i + 1).map(String::as_str));
                    i += 1;
                }
                "-c" | "-f" | "-T" => i += 1,
                a if a.starts_with("-L") || a.starts_with("-S") => out.push(a),
                _ => {}
            }
            i += 1;
        }
        out
    }
    fn say(&self, words: &[&str]) -> Option<String> {
        let mut c = Command::new(&self.program);
        c.arg("-u").args(self.socket()).args(words);
        if let Some(d) = environment(self.pid, "TMUX_TMPDIR") {
            c.env("TMUX_TMPDIR", d);
        }
        output(&mut c, Duration::from_secs(3)).map(|b| String::from_utf8_lossy(&b).into_owned())
    }
    /// Ends this client only; the session goes on (§21.11).
    pub fn detach(&self) {
        let _ = tty(self.pid).map(|t| self.say(&["detach-client", "-t", &t]));
    }
    /// The words that `format` gives for this client, behind its number.
    fn own(&self, format: &str) -> Option<String> {
        let (s, own) = (self.say(&["list-clients", "-F", &format!("#{{client_pid}} {format}")])?, format!("{} ", self.pid));
        s.lines().find_map(|l| l.strip_prefix(&own)).map(String::from)
    }
    /// The process its pane was made with.
    pub fn process(&self) -> Option<i32> {
        self.own("#{pane_pid}")?.parse().ok()
    }
    /// The directory of the pane at a row and column of the client's terminal; of the active
    /// pane when there is none.
    pub fn directory(&self, at: Option<(i64, i64)>) -> Option<String> {
        directory_at(&self.own(PANES)?, at)
    }

    /// The last rows; what has come since tmux had `seen` of them; or, with `have` of those
    /// already shown, what comes before them. One of these comes along, to tell whether it fits:
    /// the oldest go a tenth at a time, uncounted. None: a full-screen program, several panes.
    pub fn rows(&self, seen: Option<i64>, have: Option<i64>) -> Option<Rows> {
        let pane = self.own("#{pane_id}")?;
        for last in [false, false, true] {
            let s = self.say(&["display-message", "-p", "-t", &pane, "#{history_size} #{history_limit} #{alternate_on} #{window_panes} #{window_zoomed_flag} #{status-position} #{status}"])?;
            let w: Vec<&str> = s.split_whitespace().collect();
            let [had, limit, "0", panes, zoomed, position, status] = w[..] else { return None };
            let under = match status { "off" => 0, "on" => 1, n => n.parse().ok()? };
            if panes != "1" && zoomed != "1" || under != 0 && position != "bottom" {
                return None;
            }
            let (had, limit): (i64, i64) = (had.parse().ok()?, limit.parse().ok()?);
            let (mut fresh, mut s, mut e) = (true, 1000, 1);
            if let Some(seen) = seen {
                let mut new = had - seen.max(0);
                if new < 0 {
                    new += limit / 10;
                }
                if (0..=3000).contains(&new) {
                    fresh = false;
                    match have.unwrap_or(0) {
                        h if h > 0 => (s, e) = (h + new + 2000, h + new),
                        _ => s = if new > 0 { new + 1 } else { 0 },
                    }
                }
            }
            let end = s >= had;
            s = s.min(had);
            let mut text = String::new();
            if s >= e {
                let (from, to) = (format!("-{s}"), format!("-{e}"));
                let said = self.say(&["display-message", "-p", "-t", &pane, "#{history_size}", ";", "capture-pane", "-p", "-e", "-J", "-q", "-t", &pane, "-S", &from, "-E", &to]);
                let (n, t) = said.as_ref().and_then(|s| s.split_once('\n')).unwrap_or_default();
                // Written to in between: once more.
                if n != had.to_string() && !last {
                    continue;
                }
                text = t.strip_suffix('\n').unwrap_or(t).into();
            }
            return Some(Rows { pane, to: had, under, end, fresh, text });
        }
        None
    }
}

const PANES: &str = "#{window_zoomed_flag}\t#{status}\t#{status-position}#{P:\t#{pane_active} #{pane_left} #{pane_top} #{pane_right} #{pane_bottom} #{pane_current_path}}";
fn directory_at(line: &str, at: Option<(i64, i64)>) -> Option<String> {
    let f: Vec<&str> = line.split('\t').collect();
    let (zoomed, status, position, panes) = (*f.first()?, *f.get(1)?, *f.get(2)?, f.get(3..)?);
    // Status lines above the panes: "on" is one, else their number.
    let top = match status { _ if position != "top" => 0, "on" => 1, n => n.parse().unwrap_or(0) };
    let mut active = None;
    for p in panes {
        let p: Vec<&str> = p.splitn(6, ' ').collect();
        let [is_active, x0, y0, x1, y1, path] = p[..] else { continue };
        let n = |s: &str| s.parse::<i64>().unwrap_or(-1);
        if is_active == "1" {
            active = Some(path);
        }
        // A zoomed window shows the active pane alone.
        if let Some((row, column)) = at && zoomed != "1" && (n(x0)..=n(x1)).contains(&column) && (n(y0)..=n(y1)).contains(&(row - top)) {
            return Some(path.into());
        }
    }
    active.map(String::from)
}

// Names of programs (`WorkActivity`, `AgentPrograms`, `RunningText`).

fn last(path: &str) -> &str {
    path.trim_end_matches('/').rsplit('/').next().unwrap_or(path)
}
fn normal(command: &str) -> String {
    let c = command.trim().to_lowercase();
    last(c.strip_prefix('-').unwrap_or(&c)).split(':').next().unwrap_or("").to_string()
}
const SHELLS: &str = " sh bash zsh dash ksh fish ash ";
fn is_in(list: &str, w: &str) -> bool {
    !w.is_empty() && list.contains(&format!(" {w} "))
}
pub fn is_shell(command: &str) -> bool {
    let n = normal(command);
    is_in(SHELLS, &n) || is_in(" tcsh csh nu xonsh pwsh powershell cmd login tmux ", &n)
}

/// What is really running: `sudo -u root vim` is vim, `bash build.sh` is build.sh.
fn effective(command: &str, args: &[String]) -> String {
    let (mut words, mut name) = (args, normal(command));
    for _ in 0..4 {
        let Some(head) = words.first().map(|w| normal(w)) else { return name };
        const WRAPPERS: &str = " sudo doas nohup time env nice ionice timeout stdbuf exec ";
        if is_in(WRAPPERS, &head) || is_in(WRAPPERS, &name) {
            let Some(inner) = inner(&head, words) else { return name };
            words = inner;
            name = normal(&words[0]);
            continue;
        }
        if is_in(SHELLS, &head) || is_in(SHELLS, &name) {
            return script(words).unwrap_or(name);
        }
        return name;
    }
    name
}
fn inner<'a>(wrapper: &str, words: &'a [String]) -> Option<&'a [String]> {
    let valued = match wrapper {
        "sudo" => " -u -g -p -C -D -r -t -U -T -h ",
        "doas" => " -u -C ",
        "env" => " -u -C -S ",
        "nice" => " -n ",
        "ionice" => " -c -n -p ",
        "timeout" => " -s -k ",
        "stdbuf" => " -i -o -e ",
        "time" => " -f -o ",
        _ => "",
    };
    let (mut i, mut duration) = (1, wrapper == "timeout");
    while let Some(w) = words.get(i) {
        if w == "--" {
            i += 1;
            break;
        } else if w.starts_with('-') && w.len() > 1 {
            i += if is_in(valued, w) { 2 } else { 1 };
        } else if wrapper == "env" && w.contains('=') {
            i += 1;
        } else if duration {
            duration = false;
            i += 1;
        } else {
            break;
        }
    }
    words.get(i..).filter(|w| !w.is_empty())
}
fn script(words: &[String]) -> Option<String> {
    let mut rest = words.iter().skip(1);
    while let Some(w) = rest.next() {
        if w == "-c" {
            return rest.next()?.split([' ', '\t', ';']).find(|s| !s.is_empty()).map(normal);
        }
        if !w.starts_with(['-', '+']) {
            return Some(last(w).to_string());
        }
    }
    None
}

const AGENTS: &str = " claude codex gemini opencode aider goose amp crush droid auggie copilot cursor-agent qwen kimi kiro-cli grok agy openhands pi pi-coding-agent ";
fn is_agent_name(s: &str) -> bool {
    let mut n = normal(s);
    for end in [".js", ".mjs", ".py", "-code", "-cli"] {
        if !is_in(AGENTS, &n) && let Some(s) = n.strip_suffix(end) {
            n = s.to_string();
        }
    }
    is_in(AGENTS, &n)
}
impl Process {
    pub fn is_agent(&self) -> bool {
        let n = self.effective();
        if is_agent_name(&n) || self.args.first().is_some_and(|a| is_agent_name(a)) {
            return true;
        }
        if !["node", "bun", "deno", "python", "npx", "uv"].iter().any(|p| n.starts_with(p)) {
            return false;
        }
        let Some(s) = self.args.iter().skip(1).find(|a| !a.starts_with('-')) else { return false };
        is_agent_name(s) || s.contains("node_modules/") && s.rsplit('/').skip(1).any(is_agent_name)
    }
    /// It names itself so, and hides what it was started with.
    pub fn is_pi(&self) -> bool {
        self.args.first().is_some_and(|a| normal(a) == "pi") || self.args.iter().any(|a| a.replace('\\', "/").contains("/pi-coding-agent/"))
    }
    /// What its user calls it.
    pub fn called(&self) -> String {
        if self.is_pi() {
            return "pi".into();
        }
        let n = self.effective();
        if is_agent_name(&n) { n } else { self.args.iter().map(|a| normal(a)).find(|a| is_agent_name(a)).unwrap_or(n) }
    }
    /// A full-screen program of running text: its lines may be folded (§21.4).
    pub fn writes_text(&self) -> bool {
        self.is_agent() || is_in(" ssh mosh mosh-client less more most man git bat delta journalctl systemctl ", &self.effective())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(name: &str, line: &str) -> Process {
        Process { pid: 0, name: name.into(), args: line.split(' ').map(String::from).collect(), place: None }
    }

    #[test]
    fn what_is_really_running() {
        for (name, line, is) in [
            ("sudo", "sudo -u root vim /etc/hosts", "vim"), ("bash", "bash build.sh", "build.sh"), ("bash", "-bash", "bash"),
            ("env", "env A=1 nice -n 5 make", "make"), ("timeout", "timeout -k 1 5 curl x", "curl"), ("zsh", "zsh -c ls;x", "ls"), ("tmux", "tmux a", "tmux"),
        ] {
            assert_eq!(p(name, line).effective(), is);
        }
        assert!(p("2.1.358", "claude --resume").is_agent() && p("node", "node /opt/homebrew/bin/codex").is_agent());
        assert!(p("node", "node /x/node_modules/@google/gemini-cli/dist/index.js").is_agent() && !p("node", "node server.js").is_agent());
        assert!(p("node", "pi").is_agent() && p("node", "pi").is_pi() && p("node", r"node C:\x\node_modules\@earendil-works\pi-coding-agent\dist\cli.js").is_pi() && !p("node", "node pi.js").is_pi());
        assert!(p("less", "less x").writes_text() && !p("vim", "vim x").writes_text());
        assert!(is_shell("-zsh") && is_shell("login") && !is_shell("vim"));
    }

    #[test]
    fn on_another_machine() {
        let (d, p) = there("/srv/my app\tnode\t812\t/usr/bin/node\x1f/opt/codex\n".as_bytes()).unwrap();
        assert!(d == "/srv/my app" && p.pid == 812 && p.is_agent() && p.args.len() == 2);
        let (d, p) = there(b"/srv\tvim\t\n").unwrap();
        assert!(d == "/srv" && p.pid == 0 && !p.writes_text());
        assert!(there(b"").is_none() && there(b"no such thing\n").is_none());
        let r = Rows::there("tmux %3 1492 1 0 1\nline 1 中\n\x1b[31mred\n".as_bytes()).unwrap();
        assert_eq!(r, Rows { pane: "%3".into(), to: 1492, under: 1, end: false, fresh: true, text: "line 1 中\n\x1b[31mred".into() });
        assert!(Rows::there(b"tmux %3 7 0 1 0\n").is_some_and(|r| r.text.is_empty() && r.end) && Rows::there(b"tmux %3 x 0 1 0\n").is_none());
        #[cfg(unix)]
        let sh = |s: &str| ended(Command::new("/bin/sh").args(["-c", s]), Duration::from_millis(500));
        #[cfg(unix)]
        assert!(sh("echo a; exit 5") == Some((5, b"a\n".to_vec())) && sh("exec sleep 3").is_none());
    }

    #[test]
    fn where_a_pane_is() {
        let at = |l: &str, p| directory_at(l, p);
        let two = "0\ton\ttop\t0 0 0 49 20 /srv/left\t1 51 0 99 20 /srv/my right";
        assert_eq!([at(two, Some((1, 3))), at(two, Some((21, 60))), at(two, Some((0, 3))), at(two, None)].map(Option::unwrap), ["/srv/left", "/srv/my right", "/srv/my right", "/srv/my right"]);
        assert_eq!(at("1\ton\tbottom\t0 0 0 49 20 /a\t1 0 0 99 20 /zoomed", Some((1, 3))).unwrap(), "/zoomed");
    }

    #[test]
    fn said_and_heard() {
        let mut me = Process::find(std::process::id() as i32).unwrap();
        me.args = vec!["a\tb".into(), "c\nd".into(), "ü".repeat(400)];
        let (s, in_tmux) = me.said().unwrap();
        let (d, p) = there(s.as_bytes()).unwrap();
        assert_eq!((Some(d), p.pid, p.name, in_tmux), (me.directory(), me.pid, me.name, false));
        assert_eq!((&p.args[..2], p.args[2].starts_with("üüü"), s.lines().count()), (&["a b".to_string(), "c d".into()][..], true, 1));
    }

    #[test]
    fn this_one() {
        let me = Process::find(std::process::id() as i32).unwrap();
        assert!(!me.name.is_empty() && !me.args.is_empty());
        assert_eq!(me.directory(), std::env::current_dir().ok().map(|d| crate::os::said(&d)));
        assert!(Tmux::find(std::process::id() as i32).is_none());
    }
}
