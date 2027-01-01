//! `carterm`: the service as its user knows it on a Linux or Windows of their own
//! (technical-design.md §23.12, §23.13). The same program by another name.
#[cfg(unix)]
use crate::boot::{self, By};
use crate::os::{self, DirBuilderExt, helper};
use crate::shell;
#[cfg(unix)]
use crate::tailscale::home;
use crate::{cli, own, qr, sys, wsl};
use serde_json::{Value, json};
use std::io::{self, IsTerminal, Write};
#[cfg(unix)]
use std::os::unix::fs::symlink;
use std::path::Path;
use std::process::{Stdio, exit};
use std::time::Duration;
use std::{env, fs, thread};

/// Where new versions are.
const FROM: &str = "https://github.com/LiLinos/carTerm/releases/latest/download";
/// Whose they are: the key that signs carTerm's updates, as ssh writes it.
const SIGNER: &str = "carterm ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINlyu7JEMBDbO16m3qrk6ajdiwqrheXb1oqUufFl5Yk5";
const LIST: &str = "carterm-linux.txt";

static ENGLISH: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// For a program that reads it.
pub fn in_english() {
    ENGLISH.store(true, std::sync::atomic::Ordering::SeqCst);
}
pub fn zh() -> bool {
    if ENGLISH.load(std::sync::atomic::Ordering::SeqCst) {
        return false;
    }
    let of = |k| env::var(k).ok().filter(|v| !v.is_empty());
    of("LC_ALL").or(of("LC_MESSAGES")).or(of("LANG")).map_or_else(os::is_chinese, |l| l.starts_with("zh"))
}
macro_rules! say {
    ($zh:literal, $en:literal $(, $a:expr)*) => { if $crate::setup::zh() { format!($zh $(, $a)*) } else { format!($en $(, $a)*) } };
}
pub(crate) use say;

/// `carterm | head`, a carTerm that has quit: whoever read has gone, and that is no fault.
pub fn nobody_reads(name: &'static str) {
    std::panic::set_hook(Box::new(move |p| {
        let s = p.to_string();
        // Windows says it in its user's language.
        if ["Broken pipe", "os error 109", "os error 232"].iter().any(|w| s.contains(w)) {
            exit(0);
        }
        eprintln!("{name}: {s}");
    }));
}

pub fn run(args: &[&str]) -> ! {
    nobody_reads("carterm");
    let r = match args {
        ["version" | "--version" | "-v"] => Ok(println!("{}", version())),
        // There it comes with carTerm, which sees to all that.
        _ if cfg!(target_os = "macos") => exit(cli::run(args)),
        [] => status(),
        ["pair"] => pair(true),
        ["update"] => update(false),
        // For the page: which one there is.
        ["update", "check"] => update(true),
        ["remove"] => remove(),
        // The installer: from the folder that all was unpacked in.
        ["install"] => install(),
        _ => {
            if matches!(args, ["help" | "--help" | "-h"]) {
                help();
            }
            exit(cli::run(args))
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
#[cfg(windows)]
fn me() -> &'static str {
    "carterm"
}
#[cfg(unix)]
fn me() -> &'static str {
    let bin = Path::new(&home()).join(".local/bin");
    if env::var_os("PATH").is_some_and(|p| env::split_paths(&p).any(|d| d == bin)) { "carterm" } else { "~/.local/bin/carterm" }
}
fn help() {
    let l = [
        ("", say!("地址、会话、配对过的设备", "Addresses, sessions, paired devices")),
        (" pair", say!("配对一台新设备", "Pair a new device")),
        (" update", say!("更新到新版，正在运行的程序不断", "Update; what is running goes on")),
        (" remove", say!("停止并移除", "Stop it and take it away")),
    ];
    let n = l.iter().map(|(c, _)| me().len() + c.len()).max().unwrap_or(0);
    l.iter().for_each(|(c, what)| println!("  {:n$}   {what}", me().to_string() + c));
}
pub fn version() -> String {
    // carTerm's own.
    #[cfg(target_os = "macos")]
    if let Some(v) = env::current_exe().and_then(fs::canonicalize).ok().and_then(|p| fs::read_to_string(p.ancestors().nth(2)?.join("Info.plist")).ok()).and_then(|s| {
        Some(s.split_once("<key>CFBundleShortVersionString</key>")?.1.split_once("<string>")?.1.split_once('<')?.0.to_string())
    }) {
        return v;
    }
    fs::read_to_string(os::ours().join("bin/version")).unwrap_or_default().trim().into()
}
/// Where all of it is, for somebody to read.
const ALL: &str = if cfg!(windows) { r"%LOCALAPPDATA%\carTerm" } else { "~/.carterm" };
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
    #[cfg(unix)]
    println!("{}", match boot::how() {
        Some(By::Systemd) => say!("carTerm 在运行，开机后会自己启动（systemd 用户服务）。", "carTerm is running, and starts with the computer (a systemd user service)."),
        Some(By::Cron) => say!("carTerm 在运行，开机后会自己启动（crontab）。", "carTerm is running, and starts with the computer (crontab)."),
        None => say!("carTerm 在运行。这台机器重启后要再运行一次 {}。", "carTerm is running. After a restart of this machine, run {} again.", me()),
    });
    pair(false)
}

/// Its window opens, and is paired already.
fn welcome_to_windows() -> io::Result<()> {
    if !wsl::is_on() {
        match env::var("CARTERM_DESKTOP").as_deref() {
            Ok("no") => println!("{}", say!("carTerm 在运行。", "carTerm is running.")),
            _ => println!("{}", say!("carTerm 在运行，但没能放进 Windows 的开始菜单和启动应用。", "carTerm is running, but could not be put into Windows' Start menu and startup apps.")),
        }
        match cfg!(unix) {
            true => println!("{}", say!("WSL 停下时它也会停。", "When WSL stops, so does it.")),
            false => println!("{}", say!("下次登录 Windows 后要再运行一次 {}。", "After you next log in to Windows, run {} again.", me())),
        }
        return pair(false);
    }
    println!("{}", say!("carTerm 在运行，登录 Windows 后会自己启动。以后从开始菜单打开它。", "carTerm is running, and starts when you log in to Windows. Open it from the Start menu."));
    // Whoever has come by ssh would not see a window there.
    if env::var_os("SSH_CONNECTION").is_some() {
        return pair(false);
    }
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

/// What the entry in Windows' Start menu does. Its terminals find what one finds that Windows opens
/// now. The digits are for a browser that was never here; while others are shown, those hold.
pub fn window() -> io::Result<()> {
    let a = shell::page_with(own::environment(), json!([]))?;
    let port = a["port"].as_u64().filter(|p| *p > 0).ok_or_else(|| io::Error::other(say!("没有能用的端口", "there is no port for it")))?;
    let digits = (a["code"] != true).then(digits);
    if digits.is_some() {
        shell::about("pagecode", json!({ "digits": digits }))?;
    }
    wsl::show(port, digits.as_deref());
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

/// What goes with it, and what stays.
pub fn farewell() -> io::Result<String> {
    let n = sessions()?;
    let mut all = vec![match n {
        0 => say!("会删除 {} 里的程序和配对过的设备。", "This takes away the program in {} and the paired devices.", ALL),
        _ => say!("会结束 {} 个会话，删除 {} 里的程序和配对过的设备。", "This ends {} sessions and takes away the program in {} and the paired devices.", n, ALL),
    }];
    if wsl::is_on() {
        all.push(say!("Windows 开始菜单和启动应用里的 carTerm 也会一并移除。", "carTerm also goes from Windows' Start menu and startup apps."));
    }
    all.push(match cfg!(windows) {
        true => say!("机器列表和设置留在用户文件夹的 .config\\carterm 里。继续？", "The machines and settings stay in .config\\carterm of your user folder. Go on?"),
        false => say!("机器列表和设置留在 ~/.config/carterm。继续？", "The machines and settings stay in ~/.config/carterm. Go on?"),
    });
    Ok(all.join("\n"))
}
fn remove() -> io::Result<()> {
    print!("{} [y/N] ", farewell()?);
    io::stdout().flush()?;
    let mut s = String::new();
    io::stdin().read_line(&mut s)?;
    // PowerShell's pipes begin with a mark that nobody has typed.
    if !["y", "yes"].contains(&s.trim_start_matches('\u{feff}').trim().to_lowercase().as_str()) {
        return Ok(());
    }
    shell::quit()?;
    take_away();
    println!("{}", say!("已移除。", "It is gone."));
    Ok(())
}
pub fn take_away() {
    shell::remove();
    #[cfg(windows)]
    os::later();
}

// Versions.

#[cfg(unix)]
fn link() -> std::path::PathBuf {
    Path::new(&home()).join(".local/bin/carterm")
}
/// `carterm` for the terminals of a server, also where a Mac has put this (§24.8). On a Mac it is
/// in the app, and in the path of its tabs.
#[cfg(unix)]
pub fn is_called_so(yes: bool) {
    let its = os::ours().join("bin/carterm-service");
    if !yes && fs::read_link(link()).is_ok_and(|t| t == its) {
        let _ = fs::remove_file(link());
    }
    // Somebody else's of that name stays.
    if yes && !cfg!(target_os = "macos") && its.exists() && fs::symlink_metadata(link()).is_err() {
        let _ = link().parent().map(fs::create_dir_all);
        let _ = symlink(its, link());
    }
}

/// Puts what stands beside this program where it belongs, in place of what is there; what runs
/// goes on.
fn install() -> io::Result<()> {
    let from = env::current_exe()?.parent().and_then(Path::parent).map(Path::to_path_buf).ok_or(io::ErrorKind::NotFound)?;
    let (new, all) = (fs::read_to_string(from.join("bin/version"))?.trim().to_string(), os::ours());
    if from == all {
        return Err(io::Error::other(say!("已经装好了", "it is installed already")));
    }
    let was = page()?.is_some();
    fs::DirBuilder::new().recursive(true).mode(0o700).create(all.join("bin"))?;
    #[cfg(windows)]
    os::tidy(&all.join("bin"));
    for e in fs::read_dir(from.join("bin"))? {
        let its = e?.path();
        let to = all.join("bin").join(its.file_name().expect("has one"));
        match its.is_dir() {
            // The same as long as it is called so.
            true if to.exists() => {}
            true => whole(&its, &to)?,
            // `carterm`: here by a link of its own.
            false if fs::read_link(&its).is_ok() => {}
            false => os::put(&its, &to)?,
        }
    }
    whole(&from.join("page"), &all.join("page"))?;
    #[cfg(unix)]
    // Somebody else's of that name stays.
    if fs::symlink_metadata(link()).is_err() || fs::read_link(link()).is_ok() {
        fs::create_dir_all(link().parent().expect("has one"))?;
        let _ = fs::remove_file(link());
        symlink(all.join("bin/carterm-service"), link())?;
    }
    // What runs is the new one from here on.
    shell::update(Path::new(&own::program())).map_err(|e| io::Error::other(say!("新版没有换上去，旧版还在运行：{}", "the new version did not take over, and the old one goes on: {}", e)))?;
    // `no`: nothing in the Start menu, the startup apps, the path and the list of installed apps.
    #[cfg(windows)]
    if env::var("CARTERM_DESKTOP").as_deref() != Ok("no") {
        wsl::add(&new);
    }
    // After that: its terminals find `carterm` in the path.
    shell::page_with(own::environment(), json!([]))?;
    if was {
        println!("{}", match sessions()? {
            0 => say!("已更新到 {}。", "Updated to {}.", new),
            n => say!("已更新到 {}，{} 个会话都还在。", "Updated to {}. Sessions that go on: {}", new, n),
        });
        return Ok(());
    }
    println!("{}", say!("carTerm {} 装好了，都在 {} 里。", "carTerm {} is installed, all of it in {}.", new, ALL));
    welcome()
}
/// A folder in place of the one that is there: whole, or not at all.
fn whole(from: &Path, to: &Path) -> io::Result<()> {
    let beside = to.with_extension("new");
    let _ = fs::remove_dir_all(&beside);
    copy(from, &beside)?;
    // On Windows whoever reads a file in it just then has to finish first.
    for _ in 0..40 {
        let _ = fs::remove_dir_all(to);
        if fs::rename(&beside, to).is_ok() {
            return Ok(());
        }
        thread::sleep(Duration::from_millis(50));
    }
    fs::rename(&beside, to)
}
fn copy(from: &Path, to: &Path) -> io::Result<()> {
    fs::DirBuilder::new().recursive(true).mode(0o700).create(to)?;
    for e in fs::read_dir(from)? {
        let e = e?;
        let its = to.join(e.file_name());
        if e.file_type()?.is_dir() { copy(&e.path(), &its)? } else { _ = fs::copy(e.path(), its)? }
    }
    Ok(())
}

/// By what the system has, into a file of that folder: by its name alone, since Windows' programs
/// may not know all letters of a user's name.
fn fetch(name: &str, dir: &Path, to: &str) -> io::Result<()> {
    let from = env::var("CARTERM_FROM").unwrap_or(FROM.into());
    let url = format!("{from}/{name}");
    let shows = io::stderr().is_terminal() && name.ends_with(".gz");
    let mut curl = helper("curl");
    #[cfg(windows)]
    os::proxy().into_iter().for_each(|p| _ = curl.args(["-x", &p]));
    // That there is nobody to ask whether a certificate still holds is no fault: what comes is checked.
    #[cfg(windows)]
    curl.arg("--ssl-no-revoke");
    let curl = curl.current_dir(dir).args(["-fL", "--retry", "2", "--connect-timeout", "15", if shows { "--progress-bar" } else { "-sS" }, "-o", to, &url]).status();
    let done = match curl {
        Ok(s) => s.success(),
        Err(_) => helper("wget").current_dir(dir).args([if shows { "-nv" } else { "-q" }, "-T", "15", "-O", to, &url]).status().map_err(|_| io::Error::other(say!("要有 curl 或者 wget", "curl or wget is needed")))?.success(),
    };
    if done { Ok(()) } else { Err(io::Error::other(say!("下载不了 {}", "{} cannot be downloaded", url))) }
}

struct Pack {
    version: String,
    file: String,
    sum: String,
}
/// Which of them is ours.
const KIND: &str = if cfg!(windows) { "windows-x86_64" } else { env::consts::ARCH };
/// `version <version>`, and for each kind of processor its file and SHA-256.
fn pack(list: &str, kind: &str) -> Option<Pack> {
    let of = |k: &str| list.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix(' ')).map(str::trim);
    let (file, sum) = of(kind)?.split_once(' ')?;
    (!file.contains(['/', '\\'])).then_some(Pack { version: of("version")?.into(), file: file.into(), sum: sum.into() })
}
/// What comes along for Windows, if it is not there: the folder that it is in.
fn parts(list: &str) -> Option<(&str, Pack)> {
    let name = list.lines().find_map(|l| l.split_once(' ').map(|p| p.0).filter(|n| n.strip_prefix("parts-").is_some_and(|k| k.parse::<u32>().is_ok())))?;
    Some((name, pack(list, name)?))
}
fn is_newer(a: &str, b: &str) -> bool {
    let n = |s: &str| s.split('.').map(|p| p.parse::<u32>().unwrap_or(0)).collect::<Vec<_>>();
    n(a) > n(b)
}

fn update(only_looks: bool) -> io::Result<()> {
    let dir = os::ours().join("update");
    let _ = fs::remove_dir_all(&dir);
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    let r = update_in(&dir, only_looks);
    let _ = fs::remove_dir_all(&dir);
    r
}
fn update_in(dir: &Path, only_looks: bool) -> io::Result<()> {
    let at = |n: &str| dir.join(n);
    fetch(LIST, dir, "list")?;
    fetch(&format!("{LIST}.sig"), dir, "sig")?;
    fs::write(at("signers"), format!("{SIGNER}\n"))?;
    let sound = os::ssh("ssh-keygen", &["-Y", "verify", "-I", "carterm", "-n", "carterm", "-f", "signers", "-s", "sig"]).current_dir(dir).stdin(fs::File::open(at("list"))?).stdout(Stdio::null()).stderr(Stdio::piped()).output()?;
    if !sound.status.success() {
        let said = String::from_utf8_lossy(&sound.stderr);
        // Before OpenSSH 8.1 it knows no signatures.
        if said.contains("illegal option") || said.contains("unknown option") || said.contains("usage:") {
            return Err(io::Error::other(say!("这里的 OpenSSH 太旧，核对不了签名。重新安装就能更新：\n  curl -fsSL {}/install.sh | sh", "OpenSSH is too old here to check the signature. Installing it again updates it:\n  curl -fsSL {}/install.sh | sh", FROM)));
        }
        return Err(io::Error::other(say!("签名不对，没有更新", "the signature is wrong; nothing was changed")));
    }
    let list = fs::read_to_string(at("list"))?;
    let p = pack(&list, KIND).ok_or_else(|| io::Error::other(say!("没有给这种处理器的版本", "there is none for this processor")))?;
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
    let out = at("out");
    fs::create_dir(&out)?;
    let more = parts(&list).filter(|(name, _)| cfg!(windows) && !os::ours().join("bin").join(name).exists()).map(|p| p.1);
    for p in [p].into_iter().chain(more) {
        fetch(&p.file, dir, "pack.gz")?;
        if sys::hex(&sys::sha256(&fs::read(at("pack.gz"))?)) != p.sum {
            return Err(io::Error::other(say!("下载的内容不对，没有更新", "what came is not what was announced; nothing was changed")));
        }
        if !helper("tar").current_dir(dir).args(["-xzf", "pack.gz", "-C", "out"]).status()?.success() {
            return Err(io::Error::other(say!("解不开下载的包", "the package cannot be unpacked")));
        }
    }
    let program = out.join("bin").join(format!("carterm-service{}", env::consts::EXE_SUFFIX));
    if os::called(&program, "carterm").arg("install").status()?.success() { Ok(()) } else { Err(io::Error::other(say!("没有更新", "nothing was changed"))) }
}

/// How this program is called decides what it is.
#[cfg(unix)]
pub fn is_called() -> bool {
    env::args_os().next().is_some_and(|a| Path::new(&a).file_stem().is_some_and(|n| n.eq_ignore_ascii_case("carterm")))
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert!(is_newer("0.17.0", "0.16.1") && is_newer("1.0", "0.99.9") && is_newer("0.17.10", "0.17.9") && !is_newer("0.17.0", "0.17.0") && !is_newer("0.9", "0.17.0") && is_newer("0.1", ""));
        let l = "version 0.17.0\nx86_64 a.gz 11\naarch64 b.gz 12\nother b/c 1\nparts-2 d.gz 14\nwindows-x86_64 e.gz 13\n";
        let of = |kind| pack(l, kind).map(|p| format!("{} {} {}", p.version, p.file, p.sum)).unwrap_or_default();
        assert_eq!(["x86_64", "aarch64", "windows-x86_64", "other"].map(of), ["0.17.0 a.gz 11", "0.17.0 b.gz 12", "0.17.0 e.gz 13", ""]);
        assert!(pack("version 1\nx86_64 ../a 1\n", "x86_64").is_none() && pack("version 1\n", "x86_64").is_none());
        assert_eq!(parts(l).map(|(n, p)| (n, p.file)), Some(("parts-2", "d.gz".into())));
        assert!(parts("version 1\nparts-x a 1\n").is_none());
    }
}
