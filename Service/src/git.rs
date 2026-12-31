//! Git on the page (technical-design.md §22.12): one script of carTerm's (`GitPage` in the app),
//! run where the repository is. What it says is read by the page itself.
use crate::own;
use serde::Deserialize;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::time::Duration;

/// They only look; they change the repository; they are for a tab of their own.
const LOOKS: [&str; 3] = ["look", "commit", "branches"];
const CHANGES: [&str; 8] = ["stage", "unstage", "discard", "clean", "save", "checkout", "track", "create"];
const SHOWS: [&str; 5] = ["diff", "show", "pull", "push", "fetch"];

#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Asked {
    pub path: String,
    #[serde(rename = "do")]
    pub what: String,
    pub args: Vec<String>,
    /// Of the tab.
    pub title: String,
}
impl Asked {
    fn is_sound(&self) -> bool {
        self.path.starts_with('/') && self.args.len() <= 5000 && ![&self.path].into_iter().chain(&self.args).any(|s| s.contains('\0'))
    }
    /// Whether it changes something; None: it is nothing that is answered.
    pub fn changes(&self) -> Option<bool> {
        let is = |l: &[&str]| self.is_sound() && l.contains(&self.what.as_str());
        if is(&LOOKS) { Some(false) } else { is(&CHANGES).then_some(true) }
    }
    pub fn shows(&self) -> bool {
        self.is_sound() && SHOWS.contains(&self.what.as_str())
    }
    /// The script has a limit of its own, which comes first.
    pub fn patience(&self) -> Duration {
        Duration::from_secs(if self.changes() == Some(true) { 70 } else { 20 })
    }
    /// On this machine.
    pub fn argv(&self) -> Vec<String> {
        ["/bin/sh", "-c", &own::built().git, "sh", &self.what, &self.path].into_iter().chain(self.args.iter().map(String::as_str)).map(String::from).collect()
    }
    /// The same elsewhere.
    pub fn command(&self) -> String {
        command(&self.argv())
    }
}
/// For the login shell of any machine.
pub fn command(argv: &[String]) -> String {
    "exec ".to_string() + &argv.iter().map(|a| quoted(a)).collect::<Vec<_>>().join(" ")
}

/// Read back the same by every login shell: inside single quotes fish still takes `\\` and `\'`
/// for others, so these stand outside (`SSHCommandLine.portableQuote`).
pub fn quoted(s: &str) -> String {
    if s.is_empty() {
        return "''".into();
    }
    s.split_inclusive(['\'', '\\']).map(|p| {
        let (plain, end) = p.strip_suffix(['\'', '\\']).map_or((p, ""), |t| (t, &p[t.len()..]));
        let plain = if plain.is_empty() { String::new() } else { format!("'{plain}'") };
        if end.is_empty() { plain } else { format!("{plain}\\{end}") }
    }).collect()
}

/// What an answer is known by.
pub fn tag(status: i32, out: &[u8]) -> String {
    let mut h = DefaultHasher::new();
    (status, out).hash(&mut h);
    format!("{:x}", h.finish())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::process::Command;

    fn asked(what: &str, path: &str, args: &[&str]) -> Asked {
        Asked { path: path.into(), what: what.into(), args: args.iter().map(|a| a.to_string()).collect(), ..Default::default() }
    }

    #[test]
    fn what_may_be_asked() {
        assert_eq!([asked("look", "/", &[]).changes(), asked("save", "/", &["x"]).changes(), asked("diff", "/", &[]).changes(), asked("rm", "/", &[]).changes()], [Some(false), Some(true), None, None]);
        assert!(asked("pull", "/x", &[]).shows() && !asked("look", "/x", &[]).shows());
        assert!(!asked("pull", "x", &[]).shows() && asked("look", "/a\0b", &[]).changes().is_none() && asked("look", "/", &["\0"]).changes().is_none());
    }

    #[test]
    fn for_any_shell() {
        assert_eq!([quoted(""), quoted("a b"), quoted("it's"), quoted(r"\'x"), quoted("'")], ["''", "'a b'", r"'it'\''s'", r"\\\''x'", r"\'"]);
        // The script comes through it whole, and what it is given.
        let dir = std::env::temp_dir().join(format!("carterm it's {}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let sh = |c: &str| Command::new("/bin/sh").args(["-c", c]).env("GIT_CONFIG_GLOBAL", "/dev/null").output().unwrap();
        let path = dir.to_str().unwrap();
        if sh("command -v git").status.success() {
            let asked = |what, args| asked(what, path, args).command();
            assert_eq!(sh(&asked("look", &["", "60", ""])).status.code(), Some(3));
            assert!(Command::new("git").args(["init", "-q", path]).env("GIT_CONFIG_GLOBAL", "/dev/null").status().unwrap().success());
            std::fs::write(dir.join("a'\\b"), "1").unwrap();
            let o = sh(&asked("look", &["", "60", ""]));
            assert!(o.status.success() && String::from_utf8_lossy(&o.stdout).contains("\0? a'\\b\0"));
            assert!(sh(&asked("stage", &["a'\\b"])).status.success());
        }
        std::fs::remove_dir_all(dir).unwrap();
        assert!(tag(0, b"a") == tag(0, b"a") && tag(0, b"a") != tag(1, b"a"));
    }
}
