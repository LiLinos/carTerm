//! How the service is started on Windows, and what its helpers do; `session.rs` is that for the
//! other systems. No ssh session shows a terminal here: Windows' own ssh server has a console of
//! its own between, which would draw all of it once more.
use crate::os::{self, UnixStream};
use crate::shell::{ask, gone, next, service};
use crate::{own, ssh};
use serde_json::json;
use std::io;
use std::path::Path;
use std::process::exit;
use std::time::Duration;
use std::{env, fs, thread};

pub fn start(dir: &Path, socket: &Path) -> io::Result<UnixStream> {
    fs::create_dir_all(dir)?;
    let lock = fs::OpenOptions::new().create(true).read(true).append(true).open(dir.join("starting.lock"))?;
    // One of those who come at the same time.
    lock.lock()?;
    if let Ok(s) = UnixStream::connect(socket) {
        return Ok(s);
    }
    // Whichever of our names this is.
    let (p, _) = os::set_free(&env::current_exe()?.with_file_name("carterm-service.exe"), &[])?;
    for _ in 0..500 {
        if let Ok(s) = UnixStream::connect(socket) {
            return Ok(s);
        }
        if os::has_ended(&p) {
            break;
        }
        thread::sleep(Duration::from_millis(20));
    }
    Err(gone())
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
    let (line, mut from, _) = service(false)?;
    ask(&line, "lead", json!({ "machine": machine }))?;
    let (v, ..) = next(&mut from).ok_or_else(gone)?;
    let Some(control) = v["control"].as_str() else { return Err(io::Error::other(v["why"].as_str().unwrap_or("not connected").to_string())) };
    match rest {
        // A door has its own way there (`ssh::way`).
        ["forward" | "cancel", _] => Ok(0),
        _ => ssh::run(Path::new(control), rest),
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

fn powershell() -> String {
    let at = [("ProgramFiles", r"PowerShell\7\pwsh.exe"), ("SystemRoot", r"System32\WindowsPowerShell\v1.0\powershell.exe")];
    at.into_iter().filter_map(|(k, p)| Some(Path::new(&env::var_os(k)?).join(p))).find(|p| p.is_file()).map_or("powershell.exe".into(), |p| p.to_string_lossy().into_owned())
}
pub fn argv(host: Option<&str>, command: Option<&str>) -> Vec<String> {
    if let Some(h) = host {
        return [&own::program(), "to", h].into_iter().chain(command.iter().flat_map(|c| ["run", c])).map(String::from).collect();
    }
    let own: &[&str] = match &command { Some(c) => &["-Command", c], None => &["-NoExit", "-Command", TELLS] };
    [powershell(), "-NoLogo".into()].into_iter().chain(own.iter().map(|w| w.to_string())).collect()
}

pub fn over() {}
pub fn show(_: &str, _: bool, _: Option<&str>, _: Option<&str>) -> io::Result<i32> {
    Err(io::Error::other("not on Windows"))
}
