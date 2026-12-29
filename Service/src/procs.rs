//! What runs in a terminal, while no carTerm is there to look: as `TerminalSurface` and
//! `WorkActivity` do it in the app.
use crate::os::{arguments, children, directory, name, path, tty};
use std::collections::VecDeque;

#[derive(Clone, Debug, Default)]
pub struct Process {
    pub pid: i32,
    pub name: String,
    pub args: Vec<String>,
}

impl Process {
    pub fn find(pid: i32) -> Option<Process> {
        name(pid).map(|name| Process { pid, name, args: arguments(pid) })
    }
    pub fn directory(&self) -> Option<String> {
        directory(self.pid)
    }
    pub fn effective(&self) -> String {
        effective(&self.name, &self.args)
    }
}

/// A tmux client that draws in the terminal: the program in front, or one below it that passes
/// tmux through. Control-mode clients draw nothing.
pub struct Tmux {
    pub program: String,
    pub args: Vec<String>,
    pub tty: String,
}

impl Tmux {
    pub fn find(from: i32) -> Option<Tmux> {
        let mut queue = VecDeque::from([from]);
        for _ in 0..200 {
            let pid = queue.pop_front()?;
            if let Some(program) = path(pid).filter(|p| p.ends_with("/tmux")) {
                let args = arguments(pid);
                return (!args.iter().any(|a| a.starts_with("-C"))).then_some(()).and_then(|_| Some(Tmux { program, args, tty: tty(pid)? }));
            }
            queue.extend(children(pid));
        }
        None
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
    /// Ends this client only; the session goes on (§21.11).
    pub fn detach(&self) {
        let _one = std::process::Command::new(&self.program).args(self.socket()).args(["detach-client", "-t", &self.tty]).output();
    }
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
    is_in(SHELLS, &n) || is_in(" tcsh csh nu xonsh login tmux ", &n)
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

const AGENTS: &str = " claude codex gemini opencode aider goose amp crush droid auggie copilot cursor-agent qwen kimi kiro-cli grok agy openhands ";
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
    /// A full-screen program of running text: its lines may be folded (§21.4).
    pub fn writes_text(&self) -> bool {
        self.is_agent() || is_in(" ssh mosh mosh-client less more most man git bat delta journalctl systemctl ", &self.effective())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(name: &str, line: &str) -> Process {
        Process { pid: 0, name: name.into(), args: line.split(' ').map(String::from).collect() }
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
        assert!(p("less", "less x").writes_text() && !p("vim", "vim x").writes_text());
        assert!(is_shell("-zsh") && is_shell("login") && !is_shell("vim"));
    }

    #[test]
    fn this_one() {
        let me = Process::find(std::process::id() as i32).unwrap();
        assert!(!me.name.is_empty() && !me.args.is_empty());
        assert_eq!(me.directory(), std::env::current_dir().ok().map(|d| d.to_string_lossy().into_owned()));
        assert!(Tmux::find(std::process::id() as i32).is_none());
    }
}
