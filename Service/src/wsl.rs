//! carTerm in the Linux of a Windows computer (WSL2; technical-design.md §23.13). Such a Linux
//! ends 15 seconds after the last program of Windows that uses it, with all that runs in it: so
//! one stays, from the login on, and `carTerm` stands in the Start menu.
use crate::sys::base64;
use crate::{own, procs, shell};
use serde_json::json;
use std::io::{self, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::Duration;
use std::{env, fs, thread};

/// Told by what WSL puts there; a container in it has the same kernel, but not that.
pub fn is() -> bool {
    static IS: OnceLock<bool> = OnceLock::new();
    *IS.get_or_init(|| fs::read_to_string("/proc/sys/kernel/osrelease").is_ok_and(|r| r.to_lowercase().contains("microsoft")) && Path::new("/run/WSL").exists())
}

fn wslpath(args: &[&str]) -> Option<String> {
    let b = procs::output(Command::new("wslpath").args(args), Duration::from_secs(10))?;
    Some(String::from_utf8(b).ok()?.trim_end().to_string()).filter(|s| !s.is_empty())
}
/// Windows' own drive, as it is seen from here.
fn drive() -> Option<PathBuf> {
    static IS: OnceLock<Option<PathBuf>> = OnceLock::new();
    IS.get_or_init(|| wslpath(&["-u", r"C:\"]).map(PathBuf::from).filter(|d| d.join("Windows").is_dir())).clone()
}
/// What this Linux is called there: `\\wsl.localhost\<name>\`. The variable is not everywhere.
fn name() -> Option<String> {
    let of = |p: &str| p.trim_start_matches('\\').split('\\').nth(1).map(String::from);
    env::var("WSL_DISTRO_NAME").ok().or_else(|| of(&wslpath(&["-w", "/"])?)).filter(|n| is_plain(n))
}

/// WSL itself allows no others.
fn is_plain(name: &str) -> bool {
    !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
}

/// Windows' own Tailscale serves what listens here, and nothing else has to be installed.
pub fn tailscale() -> Option<String> {
    let p = drive()?.join("Program Files/Tailscale/tailscale.exe");
    p.is_file().then(|| p.to_string_lossy().into_owned())
}

/// Of the folders where programs are found: those that WSL has added to a Linux's own.
pub fn added(path: &str) -> impl Iterator<Item = &str> {
    path.split(':').filter(|p| p.starts_with("/mnt/") || p.starts_with("/usr/lib/wsl/"))
}

fn powershell(script: &str) -> Option<String> {
    let all = format!("$ErrorActionPreference='Stop';$ProgressPreference='SilentlyContinue';[Console]::OutputEncoding=[Text.Encoding]::UTF8;{script}");
    let b: Vec<u8> = all.encode_utf16().flat_map(u16::to_le_bytes).collect();
    let drive = drive()?;
    let mut c = Command::new(drive.join("Windows/System32/WindowsPowerShell/v1.0/powershell.exe"));
    let b = procs::output(c.args(["-NoProfile", "-NonInteractive", "-EncodedCommand", &base64(&b)]).current_dir(drive), Duration::from_secs(40))?;
    Some(String::from_utf8_lossy(&b).trim().to_string())
}

/// A picture is one as it is, behind a list of one. `size`: how wide and high it is.
fn icon(png: &[u8], size: u8) -> Vec<u8> {
    let mut b = vec![0, 0, 1, 0, 1, 0, size, size, 0, 0, 1, 0, 32, 0];
    b.extend((png.len() as u32).to_le_bytes());
    b.extend(22u32.to_le_bytes());
    b.extend(png);
    b
}

/// For `conhost`, which gives it a console that nobody sees. WSL has a launcher without one, but
/// that says on the screen what goes wrong, and so whenever this Linux is stopped. Nothing is in
/// quotes: WSL would take them for a part of the name. No shell looks at it.
fn line(name: &str, program: &str, what: &str) -> String {
    format!("--headless wsl.exe -d {name} --cd ~ --exec {program} {what}")
}
/// `icon`: of this Linux, as Windows sees it: it goes to where it is there without WSL.
fn put(name: &str, program: &str, icon: &str) -> String {
    let q = |s: &str| format!("'{}'", s.replace('\'', "''"));
    let (window, hold) = (q(&line(name, program, "window")), q(&line(name, program, "hold")));
    format!(
        "$w=\"$env:SystemRoot\\System32\\conhost.exe\";\
        $d=\"$env:LOCALAPPDATA\\carTerm\";$null=New-Item -ItemType Directory -Force $d;\
        Copy-Item -LiteralPath {} \"$d\\carTerm.ico\" -Force;\
        $s=New-Object -ComObject WScript.Shell;\
        foreach($p in @(@('Programs',{window}),@('Startup',{hold}))){{\
        $l=$s.CreateShortcut((Join-Path ([Environment]::GetFolderPath($p[0],'Create')) 'carTerm.lnk'));\
        $l.TargetPath=$w;$l.Arguments=$p[1];$l.IconLocation=\"$d\\carTerm.ico\";$l.Description='carTerm';$l.Save()}};\
        Start-Process $w -ArgumentList {hold};'done'",
        q(icon)
    )
}
/// Only those that lead here: another Linux of the same Windows may have its own.
fn take(name: &str, program: &str) -> String {
    let end = line(name, program, "").replace('\'', "''");
    format!(
        "$s=New-Object -ComObject WScript.Shell;$n=0;\
        foreach($p in 'Programs','Startup'){{$f=Join-Path ([Environment]::GetFolderPath($p,'DoNotVerify')) 'carTerm.lnk';\
        if((Test-Path $f) -and $s.CreateShortcut($f).Arguments.StartsWith('{end}')){{Remove-Item $f;$n++}}}};\
        if($n){{$d=\"$env:LOCALAPPDATA\\carTerm\";Remove-Item \"$d\\carTerm.ico\" -ErrorAction SilentlyContinue;\
        if((Test-Path $d) -and !(Get-ChildItem $d)){{Remove-Item $d}}}};'done'"
    )
}

fn program() -> String {
    Path::new(&crate::tailscale::home()).join(".carterm/bin/carterm-service").to_string_lossy().into_owned()
}
/// Once: what the user takes away there stays away.
fn mark() -> PathBuf {
    shell::folder().join("windows")
}
/// Whether Windows starts it.
pub fn is_on() -> bool {
    mark().exists()
}

/// What stands in Windows for us, and the one that stays, from now on.
pub fn on() {
    if !is() || is_on() {
        return;
    }
    let Some(name) = name().filter(|_| !program().contains([' ', '"'])) else { return };
    let ico = shell::folder().join("carterm.ico");
    let png = fs::read(Path::new(&crate::tailscale::home()).join(".carterm/page/web/icon-180.png")).unwrap_or_default();
    // Before the other one looks.
    if fs::write(&ico, icon(&png, 180)).is_err() || fs::write(mark(), "").is_err() {
        return;
    }
    let done = wslpath(&["-w", &ico.to_string_lossy()]).and_then(|i| powershell(&put(&name, &program(), &i)));
    let _ = fs::remove_file(ico);
    if done.as_deref() != Some("done") {
        // Not one without the other.
        powershell(&take(&name, &program()));
        let _ = fs::remove_file(mark());
    }
}
pub fn off() {
    if is() && fs::remove_file(mark()).is_ok() && let Some(n) = name() {
        powershell(&take(&n, &program()));
    }
    let held = shell::folder().join("held");
    // Whoever has the lock has written who it is.
    if let Ok(f) = fs::File::open(&held) {
        // SAFETY: plain call.
        let is_held = unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_SH | libc::LOCK_NB) } != 0;
        let pid = fs::read_to_string(&held).ok().and_then(|s| s.trim().parse::<i32>().ok()).filter(|p| is_held && *p > 1);
        if let Some(p) = pid {
            // SAFETY: plain call.
            unsafe { libc::kill(p, libc::SIGTERM) };
        }
    }
    let _ = fs::remove_file(held);
}

/// It runs, and its terminals find what one that Windows opens here finds: WSL has told us.
fn begin() -> io::Result<u64> {
    let a = shell::page_with(own::environment(), json!([]))?;
    a["port"].as_u64().filter(|p| *p > 0).ok_or_else(|| io::Error::other("no page"))
}
/// The service runs, and WSL with it, for as long as this does.
pub fn hold() -> io::Result<()> {
    begin()?;
    stay()
}
/// What the entry in the Start menu does.
pub fn window() -> io::Result<()> {
    match begin() {
        Ok(p) => show(p, None),
        Err(e) => _ = powershell(&format!("$null=(New-Object -ComObject WScript.Shell).Popup('{}',0,'carTerm',48)", e.to_string().replace('\'', "’"))),
    }
    stay()
}
/// One is enough.
fn stay() -> io::Result<()> {
    let mut f = fs::OpenOptions::new().create(true).append(true).mode(0o600).open(shell::folder().join("held"))?;
    // SAFETY: plain call.
    if unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Ok(());
    }
    f.set_len(0)?;
    write!(f, "{}", std::process::id())?;
    loop {
        thread::sleep(Duration::from_secs(3600));
    }
}

fn chrome() -> Option<PathBuf> {
    const AT: &str = "Google/Chrome/Application/chrome.exe";
    let all = ["Program Files", "Program Files (x86)"].map(|p| Some(drive()?.join(p).join(AT)));
    // Installed for one user only.
    let own = || Some(PathBuf::from(wslpath(&["-u", &powershell("$env:LOCALAPPDATA")?])?).join(AT));
    all.into_iter().flatten().find(|p| p.is_file()).or_else(|| own().filter(|p| p.is_file()))
}
/// A window of its own by Chrome; where there is none, the browser that the user has.
pub fn show(port: u64, digits: Option<&str>) {
    let Some(drive) = drive() else { return };
    let url = format!("http://localhost:{port}/{}", digits.map_or(String::new(), |d| format!("#{d}")));
    let mut c = match chrome() {
        Some(p) => {
            let mut c = Command::new(p);
            c.arg(format!("--app={url}"));
            c
        }
        None => {
            let mut c = Command::new(drive.join("Windows/explorer.exe"));
            c.arg(url);
            c
        }
    };
    // SAFETY: only a call that is allowed there.
    unsafe { c.pre_exec(|| { libc::setsid(); Ok(()) }) };
    let _ = c.current_dir(drive).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_of_windows() {
        let p = "/home/a/venv/bin:/usr/local/bin:/usr/bin:/usr/lib/wsl/lib:/mnt/c/WINDOWS/system32:/mnt/c/Program Files/dotnet/";
        assert_eq!(added(p).collect::<Vec<_>>(), ["/usr/lib/wsl/lib", "/mnt/c/WINDOWS/system32", "/mnt/c/Program Files/dotnet/"]);
    }
    #[test]
    fn an_icon() {
        let b = icon(b"\x89PNG", 180);
        assert_eq!((b.len(), &b[..8], &b[14..22]), (26, &[0, 0, 1, 0, 1, 0, 180, 180][..], &[4, 0, 0, 0, 22, 0, 0, 0][..]));
    }
    #[test]
    fn what_windows_is_told() {
        let s = put("Ubuntu-24.04", "/home/o'b/.carterm/bin/carterm-service", r"\\wsl.localhost\U\a");
        assert!(s.contains("'--headless wsl.exe -d Ubuntu-24.04 --cd ~ --exec /home/o''b/.carterm/bin/carterm-service window'") && s.contains(r"'\\wsl.localhost\U\a'"));
        assert!(take("U", "/p").contains("StartsWith('--headless wsl.exe -d U --cd ~ --exec /p ')"));
        assert!(is_plain("Ubuntu-24.04") && !is_plain("a b") && !is_plain(""));
    }
}
