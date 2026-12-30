//! `carterm`: the service as its user knows it on a Linux of their own (technical-design.md
//! §23.12). The same program by another name.
use crate::boot::{self, By};
use crate::os::DirBuilderExt;
use crate::shell;
use crate::tailscale::home;
use crate::{own, qr, sys, wsl};
use serde_json::{Value, json};
use std::io::{self, IsTerminal, Write};
#[cfg(unix)]
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio, exit};
use std::time::Duration;
use std::{env, fs, thread};

/// Where new versions are.
const FROM: &str = "https://github.com/LiLinos/carTerm/releases/latest/download";
/// Whose they are: the key that signs carTerm's updates, as ssh writes it.
const SIGNER: &str = "carterm ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINlyu7JEMBDbO16m3qrk6ajdiwqrheXb1oqUufFl5Yk5";
const LIST: &str = "carterm-linux.txt";

fn zh() -> bool {
    let of = |k| env::var(k).ok().filter(|v| !v.is_empty());
    of("LC_ALL").or(of("LC_MESSAGES")).or(of("LANG")).is_some_and(|l| l.starts_with("zh"))
}
macro_rules! say {
    ($zh:literal, $en:literal $(, $a:expr)*) => { if zh() { format!($zh $(, $a)*) } else { format!($en $(, $a)*) } };
}

pub fn run(args: &[&str]) -> ! {
    // `carterm | head`: whoever read has gone, and that is no fault.
    std::panic::set_hook(Box::new(|p| {
        let s = p.to_string();
        if s.contains("Broken pipe") {
            exit(0);
        }
        eprintln!("carterm: {s}");
    }));
    let r = match args {
        [] => status(),
        ["pair"] => pair(true),
        ["update"] => update(false),
        // For the page: which one there is.
        ["update", "check"] => update(true),
        ["remove"] => remove(),
        // The installer: from the folder that all was unpacked in.
        ["install"] => install(),
        ["version" | "--version" | "-v"] => Ok(println!("{}", version())),
        _ => {
            help();
            exit(if matches!(args, ["help" | "--help" | "-h"]) { 0 } else { 2 })
        }
    };
    exit(match r {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("carterm: {e}");
            1
        }
    })
}

/// How it is called: not every login looks into ~/.local/bin.
fn me() -> &'static str {
    let bin = Path::new(&home()).join(".local/bin");
    if env::var_os("PATH").is_some_and(|p| env::split_paths(&p).any(|d| d == bin)) { "carterm" } else { "~/.local/bin/carterm" }
}
fn help() {
    let l = [
        ("", say!("地址、会话、配对过的设备", "Addresses, sessions, paired devices")),
        (" pair", say!("配对一台新设备", "Pair a new device")),
        (" update", say!("更新到新版，正在运行的程序不断", "Update; what is running goes on")),
        (" remove", say!("停止并删掉", "Stop it and take it away")),
    ];
    let n = l.iter().map(|(c, _)| me().len() + c.len()).max().unwrap_or(0);
    l.iter().for_each(|(c, what)| println!("  {:n$}   {what}", me().to_string() + c));
}
pub fn version() -> String {
    fs::read_to_string(all().join("bin/version")).unwrap_or_default().trim().into()
}
fn all() -> PathBuf {
    Path::new(&home()).join(".carterm")
}
fn count(v: &Value) -> usize {
    v["terms"].as_array().map_or(0, |a| a.iter().filter(|t| t["ended"] != true).count())
}
fn sessions() -> io::Result<usize> {
    Ok(shell::about("list", json!({}))?.map_or(0, |v| count(&v)))
}

/// As it stands; None: it does not run, or has no page.
fn page() -> io::Result<Option<Value>> {
    Ok(shell::about("pagestate", json!({}))?.filter(|a| a["port"].as_u64().is_some_and(|p| p > 0)))
}
/// It runs from here on, with the page.
fn begin() -> io::Result<Value> {
    match page()? {
        Some(a) => Ok(a),
        None => shell::page_with(own::environment(), json!([])),
    }
}

/// Where the page is, and what is missing for other devices.
fn places(a: &Value) {
    let far = match a["state"].as_str().unwrap_or("") {
        "ready" => a["url"].as_str().unwrap_or("").to_string(),
        "missing" if wsl::is() => say!("要用 Tailscale，在 Windows 上装：https://tailscale.com/download/windows", "need Tailscale on Windows: https://tailscale.com/download/windows"),
        "notconnected" if wsl::is() => say!("Tailscale 没有连接，在 Windows 上打开它登录", "Tailscale is not connected: open it on Windows and log in"),
        "missing" => say!("要用 Tailscale，这里还没有装：https://tailscale.com/download/linux", "need Tailscale, which is not installed here: https://tailscale.com/download/linux"),
        "notconnected" => say!("Tailscale 没有连接，运行 sudo tailscale up", "Tailscale is not connected: sudo tailscale up"),
        "nocertificates" => say!("要先打开 HTTPS Certificates：https://login.tailscale.com/admin/dns", "need HTTPS Certificates turned on: https://login.tailscale.com/admin/dns"),
        "toallow" => say!("要先在这里允许一次：{}", "have to be allowed once, here: {}", a["url"].as_str().unwrap_or("")),
        "taken" => say!("443、8443、10443 都被别的服务占用了", "443, 8443 and 10443 are all taken by other services"),
        "failed" if ["operator", "Access denied"].iter().any(|w| a["why"].as_str().unwrap_or("").contains(w)) => say!("要先运行 sudo tailscale set --operator=$USER", "need this once: sudo tailscale set --operator=$USER"),
        "failed" => say!("Tailscale 没能转发：{}", "Tailscale does not pass them on: {}", a["why"].as_str().unwrap_or("")),
        _ => say!("Tailscale 没有回答", "Tailscale does not answer"),
    };
    line(&say!("在这台机器上", "On this machine"), &format!("http://localhost:{}", a["port"]));
    line(&say!("别的设备", "Other devices"), &far);
}
/// Chinese letters are two columns wide.
fn line(what: &str, is: &str) {
    let wide: usize = what.chars().map(|c| if c as u32 > 0x2e80 { 2 } else { 1 }).sum();
    println!("  {what}{}{is}", " ".repeat(18usize.saturating_sub(wide)));
}

fn status() -> io::Result<()> {
    let Some(a) = page()? else {
        begin()?;
        return welcome();
    };
    println!("{}", say!("carTerm {}，运行在 {} 上", "carTerm {} on {}", version(), own::load().name));
    println!();
    places(&a);
    line(&say!("会话", "Sessions"), &sessions()?.to_string());
    let here: Vec<_> = a["here"].as_array().into_iter().flatten().collect();
    let names: Vec<_> = a["devices"].as_array().into_iter().flatten().map(|d| {
        let n = d["name"].as_str().unwrap_or("?");
        if here.contains(&&d["id"]) { say!("{}（连着）", "{} (connected)", n) } else { n.to_string() }
    }).collect();
    line(&say!("配对过的设备", "Paired devices"), &if names.is_empty() { say!("还没有", "none") } else { names.join(&say!("、", ", ")) });
    for p in own::load().problems {
        println!("\n  {}", p[!zh() as usize]);
    }
    println!();
    help();
    Ok(())
}

/// After it was set up.
fn welcome() -> io::Result<()> {
    if wsl::is() {
        return welcome_to_windows();
    }
    println!("{}", match boot::how() {
        #[cfg(windows)]
        Some(By::Login) => say!("carTerm 在运行，登录 Windows 后会自己启动。", "carTerm is running, and starts when you log in to Windows."),
        #[cfg(unix)]
        Some(By::Systemd) => say!("carTerm 在运行，开机后会自己启动（systemd 用户服务）。", "carTerm is running, and starts with the computer (a systemd user service)."),
        #[cfg(unix)]
        Some(By::Cron) => say!("carTerm 在运行，开机后会自己启动（crontab）。", "carTerm is running, and starts with the computer (crontab)."),
        None => say!("carTerm 在运行。这台机器重启后要再运行一次 {}。", "carTerm is running. After a restart of this machine, run {} again.", me()),
    });
    pair(false)
}

/// Its window opens, and is paired already.
fn welcome_to_windows() -> io::Result<()> {
    if !wsl::is_on() {
        println!("{}", say!("carTerm 在运行，但没能放进 Windows 的开始菜单和启动应用：WSL 停下时它也会停。", "carTerm is running, but could not be put into Windows' Start menu and startup apps: when WSL stops, so does it."));
        return pair(false);
    }
    println!("{}", say!("carTerm 在运行，登录 Windows 后会自己启动。以后从开始菜单打开它。", "carTerm is running, and starts when you log in to Windows. Open it from the Start menu."));
    let before = begin()?;
    let digits = digits();
    let a = shell::about("pagecode", json!({ "digits": digits }))?.unwrap_or(before);
    println!();
    places(&a);
    println!();
    wsl::show(a["port"].as_u64().unwrap_or(0), Some(&digits));
    println!("{}", say!("窗口已经打开。手机和别的电脑，在窗口的设置里配对。", "Its window is open. Pair phones and other computers in its settings."));
    Ok(())
}

fn digits() -> String {
    sys::random::<6>().iter().map(|b| char::from(b'0' + b % 10)).collect()
}
/// Digits, and where they go; `waits`: until they are used.
fn pair(waits: bool) -> io::Result<()> {
    let before = begin()?;
    let digits = digits();
    let a = shell::about("pagecode", json!({ "digits": digits }))?.unwrap_or(before);
    println!();
    places(&a);
    println!();
    let ready = a["state"] == "ready";
    match ready {
        true => println!("{}", say!("用手机扫一扫，或者打开上面的地址，输入 {} {}", "Scan this, or open the address above and enter {} {}", &digits[..3], &digits[3..])),
        false => println!("{}", say!("打开上面的地址，输入 {} {}", "Open the address above and enter {} {}", &digits[..3], &digits[3..])),
    }
    if ready && let Some(q) = qr::drawn(&format!("{}/#{digits}", a["url"].as_str().unwrap_or(""))) {
        print!("\n{q}");
    }
    println!();
    println!("{}", say!("数字 5 分钟内有效。再配对一台：{} pair", "The digits are good for 5 minutes. For another device: {} pair", me()));
    if !waits || !io::stdout().is_terminal() {
        return Ok(());
    }
    let ids = |v: &Value| v["devices"].as_array().into_iter().flatten().map(|d| d["id"].clone()).collect::<Vec<_>>();
    let had = ids(&a);
    for _ in 0..300 {
        thread::sleep(Duration::from_secs(1));
        let Some(now) = page()? else { break };
        if let Some(d) = now["devices"].as_array().into_iter().flatten().find(|d| !had.contains(&d["id"])) {
            println!("{}", say!("已配对：{}", "Paired: {}", d["name"].as_str().unwrap_or("?")));
            return Ok(());
        }
        if now["code"] != true {
            break;
        }
    }
    println!("{}", say!("这组数字已经失效", "The digits are no longer valid"));
    Ok(())
}

fn remove() -> io::Result<()> {
    let n = sessions()?;
    println!("{}", match n {
        0 => say!("会删掉 ~/.carterm 里的程序和配对过的设备。", "This takes away the program in ~/.carterm and the paired devices."),
        _ => say!("会结束 {} 个会话，删掉 ~/.carterm 里的程序和配对过的设备。", "This ends {} sessions and takes away the program in ~/.carterm and the paired devices.", n),
    });
    if wsl::is_on() {
        println!("{}", say!("Windows 开始菜单和启动应用里的 carTerm 也会拿掉。", "carTerm also goes from Windows' Start menu and startup apps."));
    }
    print!("{} [y/N] ", say!("机器列表和设置留在 ~/.config/carterm。继续？", "The machines and settings stay in ~/.config/carterm. Go on?"));
    io::stdout().flush()?;
    let mut s = String::new();
    io::stdin().read_line(&mut s)?;
    if !["y", "yes"].contains(&s.trim().to_lowercase().as_str()) {
        return Ok(());
    }
    shell::quit()?;
    take_away();
    println!("{}", say!("已删掉。", "It is gone."));
    Ok(())
}
pub fn take_away() {
    shell::remove();
    let link = link();
    if fs::read_link(&link).is_ok_and(|t| t == all().join("bin/carterm-service")) {
        let _ = fs::remove_file(&link);
    }
}

// Versions.

fn link() -> PathBuf {
    Path::new(&home()).join(".local/bin/carterm")
}

#[cfg(windows)]
fn install() -> io::Result<()> {
    Err(io::ErrorKind::Unsupported.into())
}
/// Puts what stands beside this program where it belongs, in place of what is there; what runs
/// goes on.
#[cfg(unix)]
fn install() -> io::Result<()> {
    let from = env::current_exe()?.parent().and_then(Path::parent).map(Path::to_path_buf).ok_or(io::ErrorKind::NotFound)?;
    let (new, all) = (fs::read_to_string(from.join("bin/version"))?.trim().to_string(), all());
    if from == all {
        return Err(io::Error::other(say!("已经装好了", "it is installed already")));
    }
    let was = page()?.is_some();
    fs::DirBuilder::new().recursive(true).mode(0o700).create(all.join("bin"))?;
    for f in ["carterm-service", "version"] {
        let (to, beside) = (all.join("bin").join(f), all.join("bin/new"));
        fs::copy(from.join("bin").join(f), &beside)?;
        fs::set_permissions(&beside, fs::Permissions::from_mode(if f == "version" { 0o600 } else { 0o700 }))?;
        fs::rename(&beside, &to)?;
    }
    let (page, beside) = (all.join("page"), all.join("page.new"));
    let _ = fs::remove_dir_all(&beside);
    copy(&from.join("page"), &beside)?;
    let _ = fs::remove_dir_all(&page);
    fs::rename(&beside, &page)?;
    let link = link();
    // Somebody else's of that name stays.
    if fs::symlink_metadata(&link).is_err() || fs::read_link(&link).is_ok() {
        fs::create_dir_all(link.parent().expect("has one"))?;
        let _ = fs::remove_file(&link);
        symlink(all.join("bin/carterm-service"), &link)?;
    }
    // From here on it is the new one that speaks.
    let program = all.join("bin/carterm-service");
    if !Command::new(&program).arg("update").status()?.success() {
        return Err(io::Error::other(say!("新版没有换上去，旧版还在运行", "the new version did not take over; the old one goes on")));
    }
    shell::page_with(own::environment(), json!([]))?;
    if was {
        let n = sessions()?;
        println!("{}", say!("已更新到 {}，{} 个会话都还在。", "Updated to {}; all {} sessions are still there.", new, n));
        return Ok(());
    }
    println!("{}", say!("carTerm {} 装好了，都在 ~/.carterm 里。", "carTerm {} is installed, all of it in ~/.carterm.", new));
    welcome()
}
#[cfg(unix)]
fn copy(from: &Path, to: &Path) -> io::Result<()> {
    fs::DirBuilder::new().recursive(true).mode(0o700).create(to)?;
    for e in fs::read_dir(from)? {
        let e = e?;
        let its = to.join(e.file_name());
        if e.file_type()?.is_dir() { copy(&e.path(), &its)? } else { _ = fs::copy(e.path(), its)? }
    }
    Ok(())
}

/// By what the system has.
fn fetch(name: &str, to: &Path) -> io::Result<()> {
    let from = env::var("CARTERM_FROM").unwrap_or(FROM.into());
    let url = format!("{from}/{name}");
    let shows = io::stderr().is_terminal() && name.ends_with(".gz");
    let curl = Command::new("curl").args(["-fL", "--retry", "2", "--connect-timeout", "15", if shows { "--progress-bar" } else { "-sS" }, "-o"]).arg(to).arg(&url).status();
    let done = match curl {
        Ok(s) => s.success(),
        Err(_) => Command::new("wget").args([if shows { "-nv" } else { "-q" }, "-T", "15", "-O"]).arg(to).arg(&url).status().map_err(|_| io::Error::other(say!("要有 curl 或者 wget", "curl or wget is needed")))?.success(),
    };
    if done { Ok(()) } else { Err(io::Error::other(say!("下载不了 {}", "{} cannot be downloaded", url))) }
}

struct Pack {
    version: String,
    file: String,
    sum: String,
}
/// `version <version>`, and for each kind of processor its file and SHA-256.
fn pack(list: &str) -> Option<Pack> {
    let of = |k: &str| list.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix(' ')).map(str::trim);
    let (file, sum) = of(env::consts::ARCH)?.split_once(' ')?;
    (!file.contains('/')).then_some(Pack { version: of("version")?.into(), file: file.into(), sum: sum.into() })
}
fn is_newer(a: &str, b: &str) -> bool {
    let n = |s: &str| s.split('.').map(|p| p.parse::<u32>().unwrap_or(0)).collect::<Vec<_>>();
    n(a) > n(b)
}

fn update(only_looks: bool) -> io::Result<()> {
    let dir = all().join("update");
    let _ = fs::remove_dir_all(&dir);
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    let r = update_in(&dir, only_looks);
    let _ = fs::remove_dir_all(&dir);
    r
}
fn update_in(dir: &Path, only_looks: bool) -> io::Result<()> {
    let at = |n: &str| dir.join(n);
    fetch(LIST, &at("list"))?;
    fetch(&format!("{LIST}.sig"), &at("sig"))?;
    fs::write(at("signers"), format!("{SIGNER}\n"))?;
    let sound = Command::new("ssh-keygen").args(["-Y", "verify", "-I", "carterm", "-n", "carterm", "-f"]).arg(at("signers")).arg("-s").arg(at("sig")).stdin(fs::File::open(at("list"))?).stdout(Stdio::null()).stderr(Stdio::piped()).output()?;
    if !sound.status.success() {
        let said = String::from_utf8_lossy(&sound.stderr);
        // Before OpenSSH 8.1 it knows no signatures.
        if said.contains("illegal option") || said.contains("unknown option") || said.contains("usage:") {
            return Err(io::Error::other(say!("这里的 OpenSSH 太旧，核对不了签名。重新安装就能更新：\n  curl -fsSL {}/install.sh | sh", "OpenSSH is too old here to check the signature. Installing it again updates it:\n  curl -fsSL {}/install.sh | sh", FROM)));
        }
        return Err(io::Error::other(say!("签名不对，没有更新", "the signature is wrong; nothing was changed")));
    }
    let p = pack(&fs::read_to_string(at("list"))?).ok_or_else(|| io::Error::other(say!("没有给这种处理器的版本", "there is none for this processor")))?;
    if only_looks {
        if is_newer(&p.version, &version()) {
            println!("{}", p.version);
        }
        return Ok(());
    }
    if !is_newer(&p.version, &version()) {
        println!("{}", say!("已经是最新的（{}）", "It is up to date ({})", version()));
        return Ok(());
    }
    println!("{}", say!("正在下载 {}…", "Downloading {}…", p.version));
    fetch(&p.file, &at("pack.gz"))?;
    if sys::hex(&sys::sha256(&fs::read(at("pack.gz"))?)) != p.sum {
        return Err(io::Error::other(say!("下载的内容不对，没有更新", "what came is not what was announced; nothing was changed")));
    }
    let out = at("out");
    fs::create_dir(&out)?;
    if !Command::new("tar").arg("-xzf").arg(at("pack.gz")).arg("-C").arg(&out).status()?.success() {
        return Err(io::Error::other(say!("解不开下载的包", "the package cannot be unpacked")));
    }
    if Command::new(out.join("bin/carterm")).arg("install").status()?.success() { Ok(()) } else { Err(io::Error::other(say!("没有更新", "nothing was changed"))) }
}

/// How this program is called decides what it is.
pub fn is_called() -> bool {
    env::args_os().next().is_some_and(|a| Path::new(&a).file_stem().is_some_and(|n| n.eq_ignore_ascii_case("carterm")))
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert!(is_newer("0.17.0", "0.16.1") && is_newer("1.0", "0.99.9") && is_newer("0.17.10", "0.17.9") && !is_newer("0.17.0", "0.17.0") && !is_newer("0.9", "0.17.0") && is_newer("0.1", ""));
        let l = format!("version 0.17.0\nx86_64 a.gz 11\naarch64 a.gz 11\n{} b/c 1\n", "other");
        let p = pack(&l).unwrap();
        assert_eq!((p.version.as_str(), p.file.as_str(), p.sum.as_str()), ("0.17.0", "a.gz", "11"));
        assert!(pack("version 1\nx86_64 ../a 1\naarch64 ../a 1\n").is_none() && pack("version 1\n").is_none());
    }
}
