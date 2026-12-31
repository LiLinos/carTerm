//! How the service is started on Windows, and what its helpers do; `session.rs` is that for the
//! other systems. No ssh session shows a terminal here: Windows' own ssh server has a console of
//! its own between, which would draw all of it once more.
use crate::os::{self, UnixStream};
use crate::shell::{ask, gone, next, service};
use crate::{boot, own, ssh, wsl};
use serde_json::json;
use std::io;
use std::path::Path;
use std::process::exit;
use std::{env, fs};

pub fn start(dir: &Path, socket: &Path) -> io::Result<UnixStream> {
    fs::create_dir_all(dir)?;
    let lock = fs::OpenOptions::new().create(true).read(true).append(true).open(dir.join("starting.lock"))?;
    // One of those who come at the same time.
    lock.lock()?;
    UnixStream::connect(socket).or_else(|_| boot::starts(socket))
}

/// `carterm-service to <machine> …`: for the service itself, over the connection that it keeps.
pub fn to(machine: &str, rest: &[&str]) -> io::Result<i32> {
    if let ["try"] = rest {
        let dir = own::ssh_folder(&own::load())?;
        let m = own::one(machine).unwrap_or(own::Machine::named(machine));
        let (config, label) = (ssh::slashed(&dir.join("config")), m.label());
        let at: Vec<String> = m.at(&dir).into_iter().flatten().filter(|o| !o.starts_with("ControlPath=")).collect();
        let mut words = vec!["-F", &config, "-T"];
        words.extend(["BatchMode=yes", "ConnectTimeout=8", "RemoteCommand=none", "PasswordAuthentication=no"].into_iter().chain(at.iter().map(String::as_str)).flat_map(|o| ["-o", o]));
        words.extend(["--", &label, "true"]);
        return Ok(os::ssh("ssh", &words).status()?.code().unwrap_or(255));
    }
    // A door has its own way there (`ssh::way`): it only has to be connected.
    if let ["cancel", _] = rest {
        return Ok(0);
    }
    let (line, mut from, _) = service(false)?;
    let mut lead = |n: usize| {
        ask(&line, "lead", json!({ "machine": machine, "n": n }))?;
        let (v, ..) = next(&mut from).ok_or_else(gone)?;
        let control = v["control"].as_str().ok_or_else(|| io::Error::other(v["why"].as_str().unwrap_or("not connected").to_string()))?;
        Ok((control.into(), (), v["new"] == true))
    };
    match rest {
        ["forward", _] => lead(0).map(|_| 0),
        _ => ssh::run(lead, rest),
    }
}

/// ssh wants to know something: whoever looks at the tab that it is for says it.
pub fn asks(token: &str) -> ! {
    let text = env::args().nth(1).unwrap_or_default();
    let answer = || -> io::Result<Option<String>> {
        let (line, mut from, _) = service(false)?;
        ask(&line, "question", json!({ "login": token, "text": text }))?;
        Ok(next(&mut from).and_then(|(v, ..)| v["text"].as_str().map(String::from)))
    };
    match answer() {
        Ok(Some(a)) => {
            println!("{a}");
            exit(0)
        }
        _ => exit(1),
    }
}

pub fn tailscale() -> Option<String> {
    let p = Path::new(&env::var_os("ProgramFiles")?).join(r"Tailscale\tailscale.exe");
    p.is_file().then(|| p.to_string_lossy().into_owned())
}

/// Says after each command where it is: PowerShell tells that nobody but its own prompt.
const TELLS: &str = r#"$global:CarTermPrompt=$function:prompt;function global:prompt{$l=$executionContext.SessionState.Path.CurrentLocation;$o='';if($l.Provider.Name -eq 'FileSystem'){$o="$([char]27)]7;file:///$($l.ProviderPath.Replace('%','%25').Replace('\','/').TrimStart('/'))$([char]7)"};"$o$(&$global:CarTermPrompt)"}"#;

/// PowerShell 7, where the user has it, and the one of Windows. The Store, winget and scoop have
/// their places for it, which are in the user's PATH.
fn powershells() -> [Option<String>; 2] {
    [at(("ProgramFiles", r"PowerShell\7\pwsh.exe")).or_else(|| os::in_path("pwsh.exe")), at(("SystemRoot", r"System32\WindowsPowerShell\v1.0\powershell.exe"))]
}
fn at((folder, p): (&str, &str)) -> Option<String> {
    Some(Path::new(&env::var_os(folder)?).join(p)).filter(|p| p.is_file()).map(|p| p.to_string_lossy().into_owned())
}
/// The shells that this computer has beside the usual one: the name, what a tab is told to run,
/// and how that is started with nothing between.
pub fn shells() -> Vec<(String, String, Vec<String>)> {
    let system = |p| at(("SystemRoot", p));
    let mut all: Vec<(String, String, Vec<String>)> = vec![];
    let mut has = |name: &str, command: String, program: String, words: &[&str]| all.push((name.into(), command, [program.as_str()].iter().chain(words).map(|w| w.to_string()).collect()));
    if let [Some(_), Some(p)] = powershells() {
        has("Windows PowerShell", "powershell".into(), p, &["-NoLogo", "-NoExit", "-Command", TELLS]);
    }
    if let Some(p) = system(r"System32\cmd.exe") {
        has("cmd", "cmd".into(), p, &[]);
    }
    if let Some(p) = os::of_git("bash.exe") {
        has("Git Bash", format!("& \"{p}\" -l -i"), p, &["-l", "-i"]);
    }
    if let Some(p) = system(r"System32\wsl.exe") {
        // In the home folder of its own.
        wsl::linuxes().iter().for_each(|n| has(&format!("WSL {n}"), format!("wsl -d {n} --cd ~"), p.clone(), &["-d", n, "--cd", "~"]));
    }
    all
}
pub fn argv(host: Option<&str>, command: Option<&str>) -> Vec<String> {
    if let Some(h) = host {
        return [&own::program(), "to", h].into_iter().chain(command.iter().flat_map(|c| ["run", c])).map(String::from).collect();
    }
    if let Some(s) = command.and_then(|c| shells().into_iter().find(|s| s.1 == c.trim())) {
        return s.2;
    }
    let own: &[&str] = match &command { Some(c) => &["-Command", c], None => &["-NoExit", "-Command", TELLS] };
    let shell = powershells().into_iter().flatten().next().unwrap_or("powershell.exe".into());
    [shell, "-NoLogo".into()].into_iter().chain(own.iter().map(|w| w.to_string())).collect()
}

pub fn over() {}
pub fn show(_: &str, _: bool, _: Option<&str>, _: Option<&str>, _: Option<&str>) -> io::Result<i32> {
    Err(io::Error::other("not on Windows"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shells_that_there_are() {
        let all = shells();
        assert!(all.iter().any(|s| s.1 == "cmd") && all.iter().all(|s| Path::new(&s.2[0]).is_file()), "{all:?}");
        // One of them has nothing between; the rest is for PowerShell to read.
        assert!(all.iter().all(|s| argv(None, Some(&s.1)) == s.2));
        assert!(argv(None, None)[2..] == ["-NoExit", "-Command", TELLS] && argv(None, Some("cmd /c dir"))[2..] == ["-Command", "cmd /c dir"]);
    }
}
