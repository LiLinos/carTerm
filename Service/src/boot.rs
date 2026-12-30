//! Started with the computer (technical-design.md §23.12): by the user's own systemd where there
//! is one that goes on without a session, else by a line in the user's table of cron.
use crate::tailscale::home;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::{env, fs};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum By {
    Systemd,
    Cron,
}

/// It has everything that the service runs, terminals and all: one program too large for the
/// computer is not to take the others along.
const UNIT: &str = "# Written by carTerm; `carterm remove` takes it away.
[Unit]
Description=carTerm

[Service]
Type=forking
ExecStart=%h/.carterm/bin/carterm-service again
Restart=on-failure
RestartSec=2
OOMPolicy=continue
TasksMax=infinity

[Install]
WantedBy=default.target
";
/// Written behind that when its user went on without a session only since then.
const SINCE: &str = "# Lingering since then.\n";

fn unit() -> PathBuf {
    Path::new(&home()).join(".config/systemd/user/carterm.service")
}
fn user() -> String {
    env::var("USER").or_else(|_| env::var("LOGNAME")).unwrap_or_default()
}
fn lingers() -> bool {
    let u = user();
    !u.is_empty() && !u.contains('/') && Path::new("/var/lib/systemd/linger").join(u).exists()
}
fn quietly(c: &mut Command) -> bool {
    c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success())
}
fn systemctl(args: &[&str]) -> bool {
    let mut c = Command::new("systemctl");
    // Not everybody who becomes this user is told where its systemd is.
    if env::var_os("XDG_RUNTIME_DIR").is_none() {
        // SAFETY: plain call.
        c.env("XDG_RUNTIME_DIR", format!("/run/user/{}", unsafe { libc::getuid() }));
    }
    quietly(c.arg("--user").args(args))
}
fn loginctl(what: &str) -> bool {
    let ask = |who: &[&str]| quietly(Command::new("loginctl").args(["--no-ask-password", what]).args(who));
    // In WSL no session is known to it, so it has to be told whose.
    ask(&[]) || ask(&[&user()])
}

/// By which of them it is.
pub fn how() -> Option<By> {
    if unit().exists() && lingers() { return Some(By::Systemd) }
    table().filter(|t| with_line(t, true).is_none()).map(|_| By::Cron)
}

/// From now on, by the better one; None: neither is there, or lets us.
pub fn on() -> Option<By> {
    if by_systemd() {
        cron(false);
        return Some(By::Systemd);
    }
    cron(true).then_some(By::Cron)
}
pub fn by_systemd() -> bool {
    if !systemctl(&["show-environment"]) {
        return false;
    }
    let (file, had) = (unit(), lingers());
    // Without it all ends with the last session.
    if !had && !(loginctl("enable-linger") && lingers()) {
        return false;
    }
    let before = fs::read_to_string(&file).unwrap_or_default();
    let text = if had && !before.ends_with(SINCE) { UNIT.to_string() } else { UNIT.to_string() + SINCE };
    if text != before {
        let write = || -> io::Result<()> { fs::create_dir_all(file.parent().expect("has one"))?; fs::write(&file, &text) };
        if write().is_err() {
            return false;
        }
    }
    systemctl(&["daemon-reload"]) && systemctl(&["enable", "carterm"])
}
/// Starts it there; false: it is to be started as our own.
pub fn start() -> bool {
    unit().exists() && lingers() && systemctl(&["start", "carterm"])
}

pub fn off() {
    let file = unit();
    if let Ok(t) = fs::read_to_string(&file) {
        systemctl(&["disable", "carterm"]);
        let _ = fs::remove_file(&file);
        systemctl(&["daemon-reload"]);
        if t.ends_with(SINCE) {
            loginctl("disable-linger");
        }
    }
    cron(false);
}

// Cron.

/// The user's table with our line in it, or without; None: as it is.
fn with_line(table: &str, on: bool) -> Option<String> {
    const LINE: &str = r#"@reboot "$HOME/.carterm/bin/carterm-service" again"#;
    let (is_ours, has) = (|l: &str| l.trim() == LINE, table.lines().any(|l| l.trim() == LINE));
    if has == on {
        return None;
    }
    Some(match on {
        true => format!("{table}{}{LINE}\n", if table.is_empty() || table.ends_with('\n') { "" } else { "\n" }),
        false => table.split_inclusive('\n').filter(|l| !is_ours(l)).collect(),
    })
}
fn crontab() -> Command {
    let mut c = Command::new("crontab");
    c.env("LC_ALL", "C").stderr(Stdio::null());
    c
}
/// None: it cannot be read, or there is no cron.
fn table() -> Option<String> {
    let old = crontab().arg("-l").stderr(Stdio::piped()).output().ok()?;
    let said = String::from_utf8_lossy(&old.stderr).to_lowercase();
    if !old.status.success() && !said.contains("no crontab") && !said.contains("no such file") {
        return None;
    }
    String::from_utf8(old.stdout).ok()
}
/// Whether it is so now. A table that cannot be read is left alone.
pub fn cron(on: bool) -> bool {
    let Some(table) = table() else { return !on };
    let Some(new) = with_line(&table, on) else { return true };
    if new.is_empty() {
        return quietly(crontab().arg("-r"));
    }
    let write = || -> io::Result<bool> {
        let mut c = crontab().arg("-").stdin(Stdio::piped()).stdout(Stdio::null()).spawn()?;
        c.stdin.take().ok_or(io::ErrorKind::BrokenPipe)?.write_all(new.as_bytes())?;
        Ok(c.wait()?.success())
    };
    write().unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_line_in_the_table_of_cron() {
        let ours = "@reboot \"$HOME/.carterm/bin/carterm-service\" again\n";
        assert_eq!(with_line("", true).unwrap(), ours);
        for t in ["# mine\n0 3 * * * /srv/backup.sh\n", "0 3 * * * x %a\n\n"] {
            let with = with_line(t, true).unwrap();
            assert_eq!(with, t.to_string() + ours);
            assert_eq!((with_line(&with, true), with_line(&with, false), with_line(t, false)), (None, Some(t.into()), None));
        }
        assert_eq!(with_line("@daily x", true).unwrap(), "@daily x\n".to_string() + ours);
        assert_eq!(with_line(&format!("{ours}@daily x"), false).unwrap(), "@daily x");
    }
}
