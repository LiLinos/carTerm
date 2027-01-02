//! What a server knows by itself (technical-design.md §23.12): which machines there are and how
//! all looks. From the two files of settings, which a person may edit too (§16.4), from the
//! user's own ~/.ssh/config, which is only read, and from what carTerm has built in
//! (`kit.json`: `make service-kit`).
use crate::away::{Host, Kit, Launch};
use crate::colour::Rules;
use crate::shell::folder;
use crate::tailscale::home;
use crate::wire::Look;
use crate::os::{self, DirBuilderExt, OpenOptionsExt};
use crate::{jsonc, sys};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime};
use std::{fs, net};

#[derive(Deserialize)]
pub struct Built {
    pub themes: Vec<Theme>,
    /// `id`, which stands for one by day and one by night.
    automatic: BTreeMap<String, String>,
    rules: Rules,
    /// In a tab's terminal on another machine (`ServiceKit` in the app): what is in front, and
    /// where; what was there before its screen; its tmux client ended.
    pub probe: String,
    pub past: String,
    pub leave: String,
    /// For machines whose logins get no files.
    pub sftp: String,
    tmux: String,
    /// Puts a key there: its line, and its middle part.
    pub key: String,
    /// Answers the page about a repository (`git.rs`), and about the ports that programs listen on.
    pub git: String,
    pub ports: String,
}
#[derive(Deserialize)]
pub struct Theme {
    pub id: String,
    pub name: String,
    colors: Value,
    look: Look,
    marks: Vec<String>,
    tags: BTreeMap<String, String>,
}

pub fn built() -> &'static Built {
    static B: OnceLock<Built> = OnceLock::new();
    B.get_or_init(|| serde_json::from_str(include_str!("kit.json")).expect("the app's own"))
}
impl Built {
    fn theme(&self, id: &str) -> Option<&Theme> {
        self.themes.iter().find(|t| t.id == id)
    }
    /// Ours, by night and by day.
    fn pair(&self) -> [&Theme; 2] {
        ["dark", "light"].map(|k| self.theme(&self.automatic[k]).expect("there"))
    }
    /// What a terminal says of its colours to the programs in it: those of the device that
    /// opened it (§23.14). A page of before says only whether it is day there.
    pub fn look(&self, theme: Option<&str>, day: bool) -> Look {
        theme.and_then(|t| self.theme(t)).unwrap_or(self.pair()[day as usize]).look.clone()
    }
    /// All of them, for a page to choose from and to go by: each device has its own (§23.14).
    pub fn palettes(&self) -> Value {
        json!({ "automatic": self.automatic, "themes": self.themes.iter().map(|t| json!({ "id": t.id, "name": t.name, "colors": t.colors, "marks": t.marks, "tags": t.tags })).collect::<Vec<_>>() })
    }
}

/// One of the user's machines.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Machine {
    pub name: String,
    /// None: it is of the user's own ~/.ssh/config here.
    pub host: Option<String>,
    pub user: Option<String>,
    pub port: Option<u16>,
    jump: Option<String>,
    /// Its own keys, by their files.
    keys: Vec<String>,
    /// Other addresses of the same machine.
    alternates: Vec<(String, Option<u16>)>,
    pub color: Option<String>,
    /// Run in place of the login shell.
    command: Option<String>,
    /// Of its sessions; ssh sends that of its own environment (`to`).
    pub lang: Option<String>,
    /// Only a command of the user's own ssh gets there.
    by_command: bool,
    /// A small program of ours there has the terminals of its tabs, which go on when the
    /// connection to it is cut, or the service that keeps them is gone (§23.14).
    pub keeps: bool,
    /// The service of the network that keeps its tabs, by its id (§23.14); None: whichever opens one.
    pub keeper: Option<String>,
    /// The service of the network that runs on it, by its id.
    pub service: Option<String>,
    /// As it is shown: `user@address:port`.
    pub detail: String,
}

#[derive(Default)]
pub struct Own {
    /// This one, as the user calls it; its colour and what it starts with are those of its entry.
    pub name: String,
    pub(crate) me: Machine,
    pub machines: Vec<Machine>,
    /// What is wrong with the files, in Chinese and in English.
    pub problems: Vec<[String; 2]>,
}

fn alnum(s: &str, more: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || more.contains(c))
}
pub fn is_name(s: &str) -> bool {
    alnum(s, "._-@:%+") && !s.starts_with('-')
}
/// `host`, `host:port`, `[v6]:port` or a bare IPv6 address.
fn address(s: &str) -> Option<(String, Option<u16>)> {
    let port = |p: &str| p.parse().ok().filter(|p| *p > 0);
    let (h, p) = match s.strip_prefix('[').and_then(|r| r.split_once(']')) {
        Some((h, "")) => (h, None),
        Some((h, r)) => (h, Some(port(r.strip_prefix(':')?)?)),
        None if s.matches(':').count() == 1 => s.split_once(':').and_then(|(h, p)| Some((h, Some(port(p)?))))?,
        None => (s, None),
    };
    (alnum(h, ".-_:%") && !h.starts_with('-')).then(|| (h.into(), p))
}
/// As ssh's config has it: `a@b` is a user and a host to ssh, whatever is there.
fn label(name: &str) -> String {
    name.replace('@', "_at_")
}
pub fn with_port(host: &str, port: Option<u16>) -> String {
    match port.filter(|p| *p != 22) {
        Some(p) if host.contains(':') => format!("[{host}]:{p}"),
        Some(p) => format!("{host}:{p}"),
        None => host.into(),
    }
}

/// An entry of hosts.json; Err: it cannot be used so.
pub fn machine(name: &str, v: &Value) -> Result<Machine, [&'static str; 2]> {
    let text = |k: &str| v[k].as_str().map(str::trim).filter(|s| !s.is_empty()).map(String::from);
    if !is_name(name) {
        return Err(["名称只能包含字母、数字和 . _ - @ : % +，且不能以 - 开头", "a name has only letters, digits and . _ - @ : % +, and does not begin with -"]);
    }
    let mut m = Machine { name: name.into(), user: text("user"), jump: text("proxyJump"), keys: text("identityFile").into_iter().collect(), color: text("color"), ..Default::default() };
    if let Some(h) = text("hostName") {
        let h = h.trim_matches(['[', ']']).to_string();
        if !alnum(&h, ".-:%_") || h.starts_with('-') {
            return Err(["地址只能包含字母、数字和 . - : [ ] %", "an address has only letters, digits and . - : [ ] %"]);
        }
        m.host = Some(h);
    }
    if m.user.as_ref().is_some_and(|u| !alnum(u, ".-_$") || u.starts_with('-')) {
        return Err(["用户名不能包含空白、引号等特殊符号", "a user name has no blanks, quotes or other signs"]);
    }
    if !v["port"].is_null() {
        m.port = v["port"].as_u64().and_then(|p| u16::try_from(p).ok()).filter(|p| *p > 0);
        if m.port.is_none() {
            return Err(["端口应为 1–65535", "a port is from 1 to 65535"]);
        }
    }
    let is_hop = |h: &str| { let a = h.rsplit_once('@').map_or(h, |(u, a)| if alnum(u, ".-_$") && !u.starts_with('-') { a } else { "" }); address(a).is_some() };
    if m.jump.as_ref().is_some_and(|j| !j.split(',').all(|h| is_name(h) || is_hop(h))) {
        return Err(["跳板机格式应为 [user@]host[:port]，多个用逗号分隔", "jump hosts are [user@]host[:port], with commas between them"]);
    }
    if m.keys.iter().any(|i| i.contains(['"', '\n', '\r'])) {
        return Err(["私钥路径不能包含换行或双引号", "the path of a key has no double quote and no line feed"]);
    }
    if !v["proxy"].is_null() {
        return Err(["经代理的连接只能在 Mac 上用", "a connection through a proxy can only be used on the Mac"]);
    }
    m.alternates = v["alternates"].as_array().into_iter().flatten().filter_map(|a| address(a.as_str()?)).collect();
    m.command = match text("tmuxSession").filter(|s| alnum(s, "_-")) {
        Some(s) => Some(built().tmux.replace("SESSION", &s)),
        None => text("remoteCommand").map(|c| if c.contains("tmux") { c.replace(" -CC", "") } else { c }),
    };
    m.lang = match v["remoteLang"].as_str() { Some("") => None, Some(l) if alnum(l, "._-@") => Some(l.into()), _ => Some("C.UTF-8".into()) };
    m.keeps = v["keepsPrograms"] == true;
    m.keeper = text("keeper").filter(|k| crate::link::is_id(k));
    m.service = text("serviceId").filter(|k| crate::link::is_id(k));
    m.detail = m.says().unwrap_or_default();
    Ok(m)
}

// The files.

pub fn place() -> PathBuf {
    PathBuf::from(home()).join(".config/carterm")
}
fn text_of(file: &str) -> Option<String> {
    fs::read(place().join(file)).ok().map(|b| String::from_utf8_lossy(&b).into_owned())
}
/// Which service this is, whatever its address, its name and its version come to be (§23.14).
/// None: a Mac's own, which carTerm knows by its own.
pub fn id() -> Option<String> {
    crate::web::web().is_a_server().then(id_here)
}
/// The one in this service's folder, made when it is first asked for.
pub fn id_here() -> String {
    static ID: OnceLock<String> = OnceLock::new();
    let its = || {
        let file = folder().join("id");
        fs::read_to_string(&file).ok().map(|s| s.trim().to_string()).filter(|s| s.len() == 36).unwrap_or_else(|| {
            let new = sys::uuid();
            let _ = fs::write(&file, &new);
            new
        })
    };
    ID.get_or_init(its).clone()
}
/// Which version of a file that is; nobody writes over another one than they have seen.
pub fn mark(text: &str) -> String {
    sys::hex(&sys::sha256(text.as_bytes())[..8])
}
/// When any of them has changed.
pub fn stamp() -> Vec<Option<SystemTime>> {
    let of = |p: PathBuf| fs::metadata(p).and_then(|m| m.modified()).ok();
    [place().join("hosts.json"), place().join("settings.json"), PathBuf::from(home()).join(".ssh/config")].into_iter().map(of).collect()
}

/// Our program, whichever version is there now: the file that this process is from may be gone. An
/// installation starts the service from a folder that it takes away.
pub fn program() -> String {
    let p = os::ours().join("bin").join(format!("carterm-service{}", std::env::consts::EXE_SUFFIX));
    let p = if p.exists() { p } else { std::env::current_exe().unwrap_or(p) };
    p.to_string_lossy().trim_end_matches(" (deleted)").into()
}

/// What programs find in their environment, as when somebody logs in: not what happens to be set
/// in the terminal that this is run in. The login shell does the rest.
#[cfg(windows)]
pub fn environment() -> Map<String, Value> {
    os::login().into_iter().map(|(k, v)| (k, v.into())).collect()
}
#[cfg(unix)]
pub fn environment() -> Map<String, Value> {
    const KEPT: [&str; 12] = ["HOME", "USER", "LOGNAME", "SHELL", "LANG", "LC_ALL", "LC_CTYPE", "TZ", "MAIL", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS", "WSL_DISTRO_NAME"];
    // What WSL tells those that Windows starts: where its programs are, and its windows.
    const WINDOWS: [&str; 4] = ["DISPLAY", "WAYLAND_DISPLAY", "PULSE_SERVER", "WSL2_GUI_APPS_ENABLED"];
    let has = Command::new("locale").arg("-a").stdin(Stdio::null()).stderr(Stdio::null()).output().ok().filter(|o| o.status.success());
    let has = has.map(|o| String::from_utf8_lossy(&o.stdout).into_owned());
    let is_wsl = crate::wsl::is();
    let own = KEPT.into_iter().chain(WINDOWS.into_iter().filter(|_| is_wsl)).filter_map(|k| {
        let v = std::env::var(k).ok().filter(|v| !v.is_empty())?;
        Some((k.to_string(), if k.starts_with('L') && k != "LOGNAME" { spoken(k, v, has.as_deref())? } else { v }.into()))
    });
    let path = std::env::var("PATH").unwrap_or_default();
    let path: Vec<_> = [PATH].into_iter().chain(crate::wsl::added(&path).filter(|_| is_wsl)).collect();
    own.chain([("PATH".to_string(), path.join(":").into())]).collect()
}
/// The service itself has none.
#[cfg(unix)]
pub const PATH: &str = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";

/// A language as this computer has it: ssh brings that of the other end along, and where it is
/// not installed bash complains about it in every terminal. `has`: what `locale -a` says.
#[cfg(any(unix, test))]
fn spoken(name: &str, v: String, has: Option<&str>) -> Option<String> {
    let plain = |l: &str| l.replace('-', "").to_lowercase();
    let is_there = |l: &str| has.is_none_or(|h| h.lines().any(|x| plain(x) == plain(l)));
    if is_there(&v) {
        return Some(v);
    }
    Some("C.UTF-8".to_string()).filter(|c| name == "LANG" && is_there(c))
}

pub fn hostname() -> String {
    Some(os::hostname()).filter(|h| is_name(h)).unwrap_or("server".into())
}

pub fn load() -> Own {
    let mut o = Own::default();
    let mut read = |f: &str| {
        text_of(f).map_or(json!({}), |t| jsonc::read(&t).unwrap_or_else(|p| {
            o.problems.push([format!("{f} 第 {} 行：{}", p.line, p.what[0]), format!("{f}, line {}: {}", p.line, p.what[1])]);
            json!({})
        }))
    };
    let (hosts, settings) = (read("hosts.json"), read("settings.json"));
    o.name = settings["name"].as_str().filter(|n| is_name(n)).map_or_else(hostname, String::from);
    let mut colours = BTreeMap::new();
    for (name, v) in hosts.as_object().into_iter().flatten().filter(|(n, _)| !n.contains(' ') && !n.starts_with("docker:")) {
        match machine(name, v) {
            Err(why) => o.problems.push([format!("hosts.json：“{name}”：{}", why[0]), format!("hosts.json: “{name}”: {}", why[1])]),
            Ok(m) if *name == o.name => o.me = m,
            Ok(m) if m.host.is_some() => o.machines.push(m),
            Ok(m) => _ = colours.insert(name.clone(), m),
        }
    }
    for (name, its) in aliases() {
        if name != o.name && !o.machines.iter().any(|m| m.name == name) {
            o.machines.push(Machine { host: None, detail: its.detail, keys: its.keys, name: name.clone(), ..colours.remove(&name).unwrap_or(Machine { lang: Some("C.UTF-8".into()), ..Default::default() }) });
        }
    }
    o.machines.sort_by_key(|m| m.name.to_lowercase());
    o
}

/// hosts.json as it is. Ok(None): there is none. Err: it cannot be read as it is.
pub fn hosts() -> Result<Option<Map<String, Value>>, ()> {
    match text_of("hosts.json") {
        None => Ok(None),
        Some(t) => jsonc::read(&t).ok().and_then(|v| v.as_object().cloned()).map(Some).ok_or(()),
    }
}
/// The machines of the user's own ssh config here where others get there too, each with where
/// it leads; and those of which ssh does not say just now where they lead.
pub fn far(o: &Own) -> (Map<String, Value>, std::collections::BTreeSet<String>) {
    let is_listed = |n: &str| o.machines.iter().any(|m| m.host.is_none() && m.name == n);
    let is_far = |m: &Machine| !m.by_command && m.host.as_ref().is_some_and(|h| h != "localhost" && h != "::1" && !h.starts_with("127."));
    let all = aliases();
    let unknown = all.iter().filter(|(n, m)| m.host.is_none() && is_listed(n)).map(|(n, _)| n.clone()).collect();
    let far = all.into_iter().filter(|(n, m)| is_far(m) && is_listed(n)).map(|(n, m)| {
        let its = [("hostName", m.host.map(Value::from)), ("user", m.user.map(Value::from)), ("port", m.port.filter(|p| *p != 22).map(Value::from)), ("proxyJump", m.jump.map(Value::from))];
        (n, its.into_iter().filter_map(|(k, v)| Some((k.to_string(), v?))).collect::<Map<_, _>>().into())
    }).collect();
    (far, unknown)
}

/// The way to one of them, without a look at the others.
pub fn one(name: &str) -> Option<Machine> {
    let all = jsonc::read(&text_of("hosts.json")?).ok()?;
    machine(name, all.get(name)?).ok()
}

/// What is wrong, in Chinese and in English.
pub type Wrong = [String; 2];

/// Changes a file, but for what `change` finds wrong.
pub fn edit(file: &str, change: impl FnOnce(&mut Map<String, Value>) -> Result<(), Wrong>) -> Result<(), Wrong> {
    let mut wrong = None;
    let done = over(file, None, |had| {
        let old = match had {
            Some(t) => jsonc::read(t).map_err(|p| {
                wrong = Some([format!("{file} 第 {} 行：{}", p.line, p.what[0]), format!("{file}, line {}: {}", p.line, p.what[1])]);
                String::new()
            })?,
            None => json!({}),
        };
        let mut new = old.as_object().cloned().unwrap_or_default();
        change(&mut new).map_err(|w| { wrong = Some(w); String::new() })?;
        let new = Value::Object(new);
        Ok((new != old).then(|| had.and_then(|t| jsonc::change(t, &old, &new).ok()).unwrap_or_else(|| jsonc::new(&new))))
    });
    done.map_err(|e| wrong.unwrap_or_else(|| { let e = e.unwrap_or_default(); [e.clone(), e] }))
}

/// What a page may set of a machine. The rest is of the Mac that made it, and stays.
const SET: [&str; 11] = ["hostName", "user", "port", "proxyJump", "alternates", "color", "tmuxSession", "remoteCommand", "remoteLang", "keepsPrograms", "keeper"];
/// Of those, what it takes to get there and to go on with what runs there: for another service
/// of the network that takes a tab over (§23.14).
const WAY: [&str; 9] = ["hostName", "user", "port", "proxyJump", "alternates", "tmuxSession", "remoteCommand", "remoteLang", "keepsPrograms"];
/// … of one entry of hosts.json; nothing for a machine that only the user's own ssh config here
/// knows.
fn way(entry: Option<&Value>) -> Map<String, Value> {
    entry.and_then(Value::as_object).into_iter().flatten().filter(|(k, _)| WAY.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect()
}

/// A machine as hosts.json has it.
pub fn entry(name: &str) -> Map<String, Value> {
    let all = text_of("hosts.json").and_then(|t| jsonc::read(&t).ok()).unwrap_or_default();
    all.get(name).and_then(Value::as_object).cloned().unwrap_or_default()
}
/// Changes some of what a machine has, or makes one; `was`: its name until now.
pub fn keep(was: Option<&str>, name: &str, set: Map<String, Value>) -> Result<(), Wrong> {
    let now = load();
    let (is_here, is_alias) = (was == Some(&now.name), was.is_some_and(|w| now.machines.iter().any(|m| m.name == w && m.host.is_none())));
    let is_taken = name != was.unwrap_or("") && (name == now.name || now.machines.iter().any(|m| m.name == name));
    // Asked twice, when the answer to the first was lost.
    if is_taken && was.is_some_and(|w| !now.machines.iter().any(|m| m.name == w) && entry(name).contains_key("hostName")) {
        return Ok(());
    }
    let wrong = |w: [&str; 2]| Err(w.map(String::from));
    if is_taken || is_alias && was != Some(name) {
        return wrong(["已经有叫这个名字的机器了", "there is a machine of that name already"]);
    }
    // One of the ssh config of another machine (§23.14): its name is the one it has there.
    if was.is_some_and(|w| w != name && entry(w).contains_key("from")) {
        return wrong(["它的名称在另一台机器的 ~/.ssh/config 里", "its name is in the ~/.ssh/config of another machine"]);
    }
    edit("hosts.json", |all| change(all, was, name, set, is_here, is_alias))?;
    if is_here && name != now.name {
        edit("settings.json", |s| { s.insert("name".into(), name.into()); Ok(()) })?;
    }
    Ok(())
}

/// The entry with that done to it, if ssh can use it so. One of the user's own ssh config says
/// there where it is, one of another machine's (`from`, §23.14) says it there, and this machine
/// is where it is.
fn change(all: &mut Map<String, Value>, was: Option<&str>, name: &str, set: Map<String, Value>, is_here: bool, is_alias: bool) -> Result<(), Wrong> {
    let wrong = |w: [&str; 2]| Err(w.map(String::from));
    let mut m = was.and_then(|w| all.remove(w)).and_then(|v| v.as_object().cloned()).unwrap_or_default();
    let elsewhere = is_alias || m.contains_key("from");
    for (k, v) in set.into_iter().filter(|(k, _)| SET.contains(&k.as_str()) && !(elsewhere && SET[..4].contains(&k.as_str()))) {
        if v.is_null() || v == false || v == "" && k != "remoteLang" || k == "keeper" && !v.as_str().is_some_and(crate::link::is_id) || v.as_array().is_some_and(Vec::is_empty) { m.remove(&k); } else { m.insert(k, v); }
    }
    if !is_here && !is_alias && !m.contains_key("hostName") {
        return wrong(["还没有写地址", "it has no address yet"]);
    }
    let v = Value::Object(m);
    // Only the Mac gets there through a proxy; that it has one is no mistake.
    let mut plain = v.clone();
    plain.as_object_mut().expect("made so").remove("proxy");
    machine(name, &plain).map_err(|w| w.map(String::from))?;
    if let Some(a) = v["alternates"].as_array().into_iter().flatten().find(|a| a.as_str().is_none_or(|a| address(a).is_none())) {
        let a = a.as_str().unwrap_or("");
        return Err([format!("备用地址不对：{a}"), format!("this is no address: {a}")]);
    }
    if v["tmuxSession"].as_str().is_some_and(|s| !alnum(s, "_-")) {
        return wrong(["tmux 会话名只能用字母、数字、- 和 _", "the name of a tmux session has only letters, digits, - and _"]);
    }
    if v["proxyJump"].as_str().is_some_and(|j| j.split(',').any(|h| h == name)) {
        return wrong(["它不能经过它自己", "it cannot be reached through itself"]);
    }
    if let Some(was) = was.filter(|w| *w != name) {
        for o in all.values_mut() {
            if let Some(j) = o["proxyJump"].as_str().map(|j| j.split(',').map(|h| if h == was { name } else { h }).collect::<Vec<_>>().join(",")) {
                o["proxyJump"] = j.into();
            }
        }
    }
    if v.as_object().is_some_and(|m| !m.is_empty()) {
        all.insert(name.into(), v);
    }
    Ok(())
}

/// Our key on a machine, over the connection that there is. The next login is by it, or else it
/// says why not.
pub fn put_key(name: &str) -> Result<(), Wrong> {
    let failed = |e: io::Error| [e.to_string(), e.to_string()];
    let key = fs::read_to_string(ssh_folder(&load()).map_err(failed)?.join("key.pub")).map_err(failed)?;
    let (line, part) = (key.trim(), key.split(' ').nth(1).unwrap_or(""));
    let run = |rest: &[&str]| { let mut c = Command::new(program()); c.args(["to", name]).args(rest); c };
    let said = crate::procs::output(&mut run(&["exec", &format!("{} sh '{line}' '{part}'", built().key)]), Duration::from_secs(20)).unwrap_or_default();
    // What its shell says at every login comes first.
    if !matches!(String::from_utf8_lossy(&said).lines().last().map(str::trim), Some("added" | "present")) {
        return Err([format!("没能把公钥放到 {name} 上，先连上它再试"), format!("the key could not be put on {name}; connect to it first")]);
    }
    let works = run(&["try"]).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success());
    if works { Ok(()) } else { Err([format!("公钥已经放到 {name} 上，但用它登录没有成功，可能是那台机器不允许公钥登录"), format!("the key is on {name}, but a login by it did not work; that machine may not allow keys")]) }
}
/// The whole of it.
pub fn put(file: &str, seen: Option<&str>, text: &str) -> Result<(), Option<String>> {
    over(file, seen, |had| match jsonc::read(text) {
        Ok(_) => Ok((had != Some(text)).then(|| text.into())),
        Err(p) => Err(format!("{file}:{}: {}", p.line, p.what[1])),
    })
}
fn over(file: &str, seen: Option<&str>, new: impl FnOnce(Option<&str>) -> Result<Option<String>, String>) -> Result<(), Option<String>> {
    let no = |e: io::Error| Some(e.to_string());
    fs::create_dir_all(place()).map_err(no)?;
    let lock = fs::OpenOptions::new().create(true).read(true).append(true).mode(0o600).open(place().join(".lock")).map_err(no)?;
    lock.lock().map_err(no)?;
    let had = text_of(file);
    if seen.is_some_and(|s| s != mark(had.as_deref().unwrap_or(""))) {
        return Err(None);
    }
    let Some(text) = new(had.as_deref()).map_err(Some)? else { return Ok(()) };
    // Where it really is: a repository's, linked here.
    let real = fs::canonicalize(place().join(file)).unwrap_or_else(|_| place().join(file));
    write(&real, &text).map_err(no)
}

/// All that another carTerm goes by: the files with the marks of what they are now; the machines
/// of the user's own config here, where others get there too; who logs in where an entry names
/// nobody; and what opens the machines.
pub fn told() -> io::Result<Value> {
    let o = load();
    let dir = ssh_folder(&o)?;
    let file = |f: &str| { let t = text_of(f).unwrap_or_default(); json!({ "mark": mark(&t), "text": t }) };
    let own = far(&o).0;
    Ok(json!({ "name": o.name, "user": std::env::var("USER").unwrap_or_default(), "hosts": file("hosts.json"), "settings": file("settings.json"), "aliases": own, "problems": o.problems, "key": fs::read_to_string(dir.join("key.pub"))?.trim() }))
}
/// Keys of machines that somebody knows, beside those that were accepted here.
pub fn know(lines: &[String]) -> io::Result<()> {
    let file = ssh_folder(&load())?.join("known_hosts");
    let mut known = fs::read_to_string(&file).unwrap_or_default();
    let new: Vec<_> = lines.iter().filter(|l| !l.contains('\n') && !known.lines().any(|k| k == *l)).map(|l| format!("{l}\n")).collect();
    if new.is_empty() { return Ok(()) }
    known.extend(new);
    write(&file, &known)
}

/// Whole or not at all, and for nobody else to read.
pub fn write(file: &Path, s: &str) -> io::Result<()> {
    let new = file.with_extension("new");
    fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?.write_all(s.as_bytes())?;
    fs::rename(new, file)
}

// The user's own ~/.ssh/config.

/// The names in it that stand for one machine, with where each leads and its keys, as ssh says:
/// `host` is not theirs to have here.
type Alias = (String, Machine);
fn aliases() -> Vec<Alias> {
    static KNOWN: Mutex<(Option<SystemTime>, Vec<Alias>)> = Mutex::new((None, vec![]));
    let file = PathBuf::from(home()).join(".ssh/config");
    let at = fs::metadata(&file).and_then(|m| m.modified()).ok();
    let mut known = KNOWN.lock().unwrap();
    if at.is_none() || known.0 != at {
        let (mut names, mut seen) = (vec![], vec![]);
        if at.is_some() {
            walk(&file, &mut seen, &mut names);
        }
        *known = (at, names.into_iter().map(|n| { let m = leads_to(&n).unwrap_or_default(); (n, m) }).collect());
    }
    known.1.clone()
}
fn walk(file: &Path, seen: &mut Vec<PathBuf>, names: &mut Vec<String>) {
    let Some(text) = fs::read(file).ok().filter(|_| !seen.iter().any(|s| s == file) && seen.len() < 64) else { return };
    seen.push(file.into());
    for l in String::from_utf8_lossy(&text).lines() {
        let l = l.trim();
        let Some((k, rest)) = l.split_once([' ', '\t', '=']) else { continue };
        let words = rest.trim_start_matches([' ', '\t', '=']).split(" #").next().unwrap_or("").split_whitespace().map(|w| w.trim_matches('"'));
        match k.to_lowercase().as_str() {
            "host" => names.extend(words.filter(|w| is_name(w)).map(String::from).filter(|w| !names.contains(w)).collect::<Vec<_>>()),
            "include" => words.flat_map(included).for_each(|f| walk(&f, seen, names)),
            _ => {}
        }
    }
}
/// Relative ones are beside the config.
fn included(p: &str) -> Vec<PathBuf> {
    os::fitting(&match p.strip_prefix("~/") { Some(r) => format!("{}/{r}", home()), None if Path::new(p).is_absolute() => p.into(), None => format!("{}/.ssh/{p}", home()) })
}
fn leads_to(name: &str) -> Option<Machine> {
    let b = crate::procs::output(os::ssh("ssh", &["-G", "--", name]).stdin(Stdio::null()).stderr(Stdio::null()), Duration::from_secs(5))?;
    let out = String::from_utf8_lossy(&b).into_owned();
    let of = |k: &str| out.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix(' ')).filter(|v| *v != "none");
    // Those that there are by default are named as well.
    let keys = out.lines().filter_map(|l| l.strip_prefix("identityfile ")).map(|k| k.strip_prefix("~/").map_or(k.into(), |r| format!("{}/{r}", home()))).filter(|k| Path::new(k).exists() && !k.contains('"')).collect();
    let own = |k: &str| of(k).map(String::from);
    let mut m = Machine { host: own("hostname"), user: own("user"), port: of("port").and_then(|p| p.parse().ok()), jump: own("proxyjump"), keys, by_command: of("proxycommand").is_some(), ..Default::default() };
    m.detail = m.says()?;
    Some(m)
}

// How it gets to them (§23.11): by an ssh config of ours, which has the user's own in it.

fn quoted(s: &str) -> String {
    if s.contains([' ', '\'']) { format!("\"{s}\"") } else { s.into() }
}
impl Own {
    /// The machines on the way without those up to this one itself, which is there already:
    /// the list is the same on every service of the network (§23.14). None: it is the last.
    pub(crate) fn past_here(&self, jump: &str) -> Option<String> {
        let Some(mine) = &self.me.host else { return Some(jump.into()) };
        let is_here = |h: &&str| {
            let Some((host, port)) = address(h.rsplit_once('@').map_or(h, |(_, a)| a)) else { return false };
            let port = port.unwrap_or(22);
            host == *mine && port == self.me.port.unwrap_or(22) || self.me.alternates.iter().any(|(h, p)| *h == host && p.or(self.me.port).unwrap_or(22) == port)
        };
        let hops: Vec<&str> = jump.split(',').collect();
        let from = hops.iter().rposition(|h| *h == self.name || is_here(h)).map_or(0, |i| i + 1);
        (from < hops.len()).then(|| hops[from..].join(","))
    }
    pub fn config(&self, dir: &str) -> String {
        let theirs: Vec<_> = ["id_ed25519", "id_ecdsa", "id_rsa"].map(|k| format!("{}/.ssh/{k}", home())).into_iter().filter(|k| Path::new(k).exists()).collect();
        // Ours before those of the user: it asks for no passphrase.
        let ours = [format!("{dir}/key")];
        let keys = |all: &[&[String]]| all.concat().iter().map(|k| format!("  IdentityFile \"{k}\"\n")).collect::<String>();
        // Only a key that was chosen keeps those of ssh's agent out.
        let only = |own: &[String]| keys(&[own, &ours, &theirs]) + if own.is_empty() { "" } else { "  IdentitiesOnly yes\n" };
        let mut out = "# Written by carTerm; changes here are lost.\n".to_string();
        for m in &self.machines {
            let mut l = vec![];
            if let Some(h) = &m.host {
                l.extend([format!("HostName {h}"), format!("Port {}", m.port.unwrap_or(22))]);
                // The name that its key is known by, whichever address is used.
                l.push(format!("HostKeyAlias {}", match m.port { Some(p) if p != 22 => format!("[{h}]:{p}"), _ => h.clone() }));
                l.extend(m.user.iter().map(|u| format!("User {u}")));
                // One of the others, by its name, or an address.
                let hop = |h: &str| if self.machines.iter().any(|m| m.name == h) { label(h) } else { h.into() };
                l.extend(m.jump.iter().filter_map(|j| self.past_here(j)).map(|j| format!("ProxyJump {}", j.split(',').map(hop).collect::<Vec<_>>().join(","))));
            }
            // Another address, another connection.
            let id = format!("{}\n{}", m.name, l.join("\n")).bytes().fold(2_166_136_261u32, |h, b| (h ^ b as u32).wrapping_mul(16_777_619));
            // On Windows nobody but us can use that (`ssh.rs`).
            l.push(format!("{}ControlPath \"{dir}/m-{id:x}\"", if cfg!(windows) { "# " } else { "" }));
            out += &format!("\nHost {}\n{}{}", label(&m.name), l.iter().map(|l| format!("  {l}\n")).collect::<String>(), if m.host.is_some() { only(&m.keys) } else { keys(&[&ours, &m.keys]) });
        }
        // Those on the way that have no entry of their own.
        let hop = |h: &str| address(h.rsplit_once('@').map_or(h, |(_, a)| a)).map(|(h, _)| h);
        let past: Vec<_> = self.machines.iter().filter_map(|m| m.jump.as_ref()).filter_map(|j| self.past_here(j)).collect();
        let mut hops: Vec<_> = past.iter().flat_map(|j| j.split(',')).filter(|h| !self.machines.iter().any(|m| m.name == *h)).filter_map(hop).collect();
        hops.sort();
        hops.dedup();
        hops.retain(|h| !self.machines.iter().any(|m| m.name == *h));
        if !hops.is_empty() {
            out += &format!("\nHost {}\n{}", hops.join(" "), only(&[]));
        }
        out += &format!("\nHost *\n  UserKnownHostsFile {} {}\n", quoted(&format!("{dir}/known_hosts")), quoted(&format!("{}/.ssh/known_hosts", home())));
        out += if cfg!(windows) { "" } else { "  ControlMaster auto\n  ControlPersist 60\n" };
        out += "  ServerAliveInterval 15\n  ServerAliveCountMax 3\n  SendEnv LANG LC_CARTERM_SESSION COLORTERM\n";
        if Path::new(&home()).join(".ssh/config").exists() {
            out += "\nHost *\n  Include ~/.ssh/config\n";
        }
        out
    }
}

/// The folder of our ssh, with its config as things are now, and a key.
pub fn ssh_folder(own: &Own) -> io::Result<PathBuf> {
    let dir = folder().join("ssh");
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    let (file, text) = (dir.join("config"), own.config(&dir.to_string_lossy().replace(std::path::MAIN_SEPARATOR, "/")));
    if fs::read_to_string(&file).ok().as_ref() != Some(&text) {
        write(&file, &text)?;
    }
    if !dir.join("key").exists() {
        let made = os::ssh("ssh-keygen", &["-q", "-t", "ed25519", "-N", "", "-C", &format!("carTerm on {}", own.name), "-f", &dir.join("key").to_string_lossy()]).stdin(Stdio::null()).stdout(Stdio::null()).status()?;
        if !made.success() {
            return Err(io::Error::other("ssh-keygen does not work"));
        }
    }
    Ok(dir)
}

impl Machine {
    /// `user@address:port`, and what it goes through.
    fn says(&self) -> Option<String> {
        Some(format!("{}{}{}", self.user.as_ref().map_or(String::new(), |u| format!("{u}@")), with_port(self.host.as_ref()?, self.port), self.jump.as_ref().map_or(String::new(), |j| format!(" via {j}"))))
    }
    pub fn named(name: &str) -> Machine {
        Machine { name: name.into(), ..Default::default() }
    }
    pub fn label(&self) -> String {
        label(&self.name)
    }
    /// What the program of a tab there hangs on, when the service that keeps the tab is gone:
    /// our small program there, tmux there, or the ssh connection, which ends it (§23.14).
    pub fn hangs(&self) -> &'static str {
        match &self.command {
            _ if self.keeps => "kept",
            Some(c) if c.contains("tmux") => "tmux",
            _ => "ssh",
        }
    }
    /// What ssh runs there for a tab: nothing of its own, the user's command, or our program
    /// there with the terminal of the tab; where that is missing, as if it were not asked for.
    fn runs(&self) -> Option<String> {
        if !self.keeps {
            return self.command.clone();
        }
        let q = |s: &str| format!("'{}'", s.replace('\'', r"'\''"));
        let (run, plain) = match &self.command {
            Some(c) => (format!(" run {}", q(c)), format!(r#"exec "${{SHELL:-/bin/sh}}" -c {}"#, q(c))),
            None => (String::new(), r#"[ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "${SHELL:-/bin/sh}" -l"#.into()),
        };
        // Whatever the login shell there is, it is `sh` that reads this.
        Some(format!("exec /bin/sh -c {}", crate::git::quoted(&format!(r#"P="$HOME/.carterm/bin/carterm-service"; if "$P" --build >/dev/null 2>&1; then exec "$P" shell {}{run}; fi; {plain}"#, crate::away::SAMPLE))))
    }
    /// Where ssh is to go when it has several addresses: the first that answers, the one that did
    /// last before the others. None: as its entry says.
    pub fn at(&self, dir: &Path) -> Option<Vec<String>> {
        let own = (self.host.clone()?, self.port);
        if self.alternates.is_empty() || self.jump.is_some() {
            return None;
        }
        let (all, file) = ([&own].into_iter().chain(&self.alternates).collect::<Vec<_>>(), dir.join(format!("at-{}", label(&self.name))));
        let last = fs::read_to_string(&file).ok().and_then(|n| n.trim().parse::<usize>().ok()).filter(|n| *n < all.len());
        let answers = |i: &usize| {
            let a = (all[*i].0.as_str(), all[*i].1.or(self.port).unwrap_or(22));
            net::ToSocketAddrs::to_socket_addrs(&a).into_iter().flatten().any(|a| net::TcpStream::connect_timeout(&a, Duration::from_millis(2500)).is_ok())
        };
        let i = last.into_iter().chain((0..all.len()).filter(|i| Some(*i) != last)).find(answers)?;
        if last != Some(i) {
            let _ = write(&file, &i.to_string());
        }
        (i > 0).then(|| ["HostName=".to_string() + &all[i].0, format!("Port={}", all[i].1.or(self.port).unwrap_or(22)), format!("ControlPath={}/a-{i}-{}", dir.display(), mark(&self.name))].into())
    }
}

// What the page goes by.

impl Own {
    /// The sign of a machine: its shape by its name, its colour by its tag or its name. The
    /// colour is said in ours, by night and by day: a page finds its own by that (§23.14).
    pub fn sign(&self, name: &str, tag: Option<&String>) -> Map<String, Value> {
        let h = name.bytes().fold(2_166_136_261u32, |h, b| (h ^ b as u32).wrapping_mul(16_777_619));
        let [dark, light] = built().pair();
        let of = |t: &Theme| tag.and_then(|c| t.tags.get(c)).unwrap_or(&t.marks[(h >> 16) as usize % t.marks.len()]).clone();
        let mut m = Map::from_iter([("shape".to_string(), Value::from(["circle", "square", "diamond", "triangle"][(h >> 8) as usize % 4])), ("color".into(), of(dark).into()), ("light".into(), of(light).into())]);
        if tag.is_some_and(|c| c == "red") {
            m.insert("readOnly".into(), true.into());
        }
        m
    }
    /// All of it but the tabs, the environment, and what others have told of themselves.
    pub fn fill(&self, k: &mut Kit) {
        let (b, program) = (built(), program());
        k.mac = self.name.clone();
        let mut its = self.sign(&self.name, self.me.color.as_ref());
        // Whoever is on the page is on this machine.
        its.remove("readOnly");
        // In a network its shape is its own, whatever it is called (§23.14).
        if let Some(s) = crate::link::link().shape() {
            its.insert("shape".into(), s.into());
        }
        k.server = Some(its);
        // For the pages of before (0.20.0), which had their colours from here: ours, and in
        // `light` those by day.
        let [dark, light] = b.pair();
        k.colors = dark.colors.clone();
        k.colors["light"] = light.colors.clone();
        k.words = BTreeMap::from([("here".into(), self.name.clone())]);
        k.rules = Some(b.rules.clone());
        let entries = text_of("hosts.json").and_then(|t| jsonc::read(&t).ok()).unwrap_or_default();
        k.hosts = self.machines.iter().map(|m| {
            let to = |more: &[&str]| [program.as_str(), "to", &m.name].iter().chain(more).map(|s| s.to_string()).collect::<Vec<_>>();
            let mut web = self.sign(&m.name, m.color.as_ref());
            web.extend([("name".into(), m.name.clone().into()), ("detail".into(), m.detail.clone().into()), ("hangs".into(), m.hangs().into())]);
            // For a page to know where a tab on it is opened, and that it is one of the services (§23.14).
            for (k, id) in [("keeper", &m.keeper), ("serviceId", &m.service)] {
                if let Some(id) = id {
                    web.insert(k.into(), id.clone().into());
                }
            }
            // Written here, and nowhere else: then it can be deleted here (§23.15).
            if entries.get(&m.name).is_some_and(|e| e["hostName"].is_string() && e["from"].is_null()) {
                web.insert("own".into(), true.into());
            }
            let runs = m.runs();
            let run = to(&runs.as_ref().map_or(vec![], |c| vec!["run", c]));
            let launch = |argv| (!web.contains_key("readOnly")).then(|| Launch { argv, env: BTreeMap::from([("LC_CARTERM_SESSION".into(), crate::away::SAMPLE.into()), ("COLORTERM".into(), "truecolor".into()), ("TERM".into(), "xterm-256color".into())]), cwd: os::said(Path::new(&home())), status: None });
            Host {
                name: m.name.clone(), reach: to(&["exec", crate::away::COMMAND]), sftp: to(&["files"]), lead: to(&[crate::away::COMMAND, crate::doors::WAY]), own: vec![],
                launch: launch(run), see: launch(to(&["run", crate::away::COMMAND])),
                web, way: way(entries.get(&m.name)),
            }
        }).collect();
        let own = self.me.command.as_ref();
        k.shell = Launch { argv: crate::session::argv(None, own.map(String::as_str)), env: BTreeMap::from([("TERM".into(), "xterm-256color".into()), ("COLORTERM".into(), "truecolor".into()), ("LC_CARTERM_SESSION".into(), crate::away::SAMPLE.into())]), cwd: os::said(Path::new(&home())), status: None };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages_that_are_there() {
        let has = Some("C\nC.utf8\nPOSIX\nde_DE.utf8\n");
        let said = |n: &str, l: &str| spoken(n, l.into(), has);
        assert_eq!(said("LANG", "de_DE.UTF-8").as_deref(), Some("de_DE.UTF-8"));
        assert_eq!(said("LANG", "zh_CN.UTF-8").as_deref(), Some("C.UTF-8"));
        assert_eq!(said("LC_ALL", "zh_CN.UTF-8"), None);
        assert_eq!(spoken("LANG", "zh_CN.UTF-8".into(), Some("C\nPOSIX")), None);
        assert_eq!(spoken("LANG", "zh_CN.UTF-8".into(), None).as_deref(), Some("zh_CN.UTF-8"));
    }

    #[test]
    fn machines() {
        let m = machine("web-01", &json!({ "hostName": "[fd00::1]", "user": "deploy", "port": 2222, "proxyJump": "gate,me@10.0.0.9:2200", "alternates": ["web.lan", "10.1.1.1:23", "x y"], "color": "red", "tmuxSession": "main" })).unwrap();
        assert_eq!((m.host.as_deref(), m.detail.as_str()), (Some("fd00::1"), "deploy@[fd00::1]:2222 via gate,me@10.0.0.9:2200"));
        assert_eq!(m.alternates, [("web.lan".into(), None), ("10.1.1.1".into(), Some(23))]);
        assert!(m.command.unwrap().contains("-s main"));
        // Nothing that would be a line or an option of ssh's own.
        for bad in [json!({ "hostName": "a\nProxyCommand x" }), json!({ "hostName": "-oProxyCommand=x" }), json!({ "hostName": "a b" }), json!({ "hostName": "a", "user": "x y" }), json!({ "hostName": "a", "port": 0 }), json!({ "hostName": "a", "port": 70000 }),
            json!({ "hostName": "a", "proxyJump": "b c" }), json!({ "hostName": "a", "proxyJump": "b,-x" }), json!({ "hostName": "a", "identityFile": "k\"\n" }), json!({ "hostName": "a", "proxy": { "kind": "command", "value": "sh" } })] {
            assert!(machine("x", &bad).is_err(), "{bad}");
        }
        assert!(machine("-x", &json!({ "hostName": "a" })).is_err() && machine("a*", &json!({ "hostName": "a" })).is_err());
        assert_eq!(machine("x", &json!({ "hostName": "a", "remoteLang": "x\ny" })).unwrap().lang.as_deref(), Some("C.UTF-8"));
        assert_eq!((address("[::1]:22"), address("a:x"), address("-a"), address("fe80::1%eth0")), (Some(("::1".into(), Some(22))), None, None, Some(("fe80::1%eth0".into(), None))));
    }

    #[test]
    fn set_on_the_page() {
        let mut all = json!({ "web": { "hostName": "10.0.0.1", "identityFile": "~/k", "color": "red" }, "db": { "hostName": "10.0.0.2", "proxyJump": "a@web:23,web" }, "nas": {} }).as_object().unwrap().clone();
        let mut on = |was: Option<&str>, name: &str, set: Value, here: bool, alias: bool| change(&mut all, was, name, set.as_object().unwrap().clone(), here, alias).map(|_| Value::Object(all.clone())).map_err(|w| w[1].clone());
        // Only what was changed; what the page does not know stays.
        let now = on(Some("web"), "web-01", json!({ "user": "me", "port": 2222, "color": null, "identityFile": "/etc/passwd", "proxy": {} }), false, false).unwrap();
        assert_eq!(now, json!({ "web-01": { "hostName": "10.0.0.1", "identityFile": "~/k", "user": "me", "port": 2222 }, "db": { "hostName": "10.0.0.2", "proxyJump": "a@web:23,web-01" }, "nas": {} }));
        // One of the ssh config is told how it looks, and not where it is.
        assert_eq!(on(None, "alias", json!({ "hostName": "x", "color": "blue" }), false, true).unwrap()["alias"], json!({ "color": "blue" }));
        assert!(on(Some("alias"), "alias", json!({ "color": null }), false, true).unwrap().get("alias").is_none());
        // Its colours are each device's own (§23.14): a page of before that still says them is not heard.
        assert_eq!(on(Some("db"), "db", json!({ "theme": "dracula" }), false, false).unwrap()["db"], json!({ "hostName": "10.0.0.2", "proxyJump": "a@web:23,web-01" }));

        assert_eq!(on(Some("nas"), "home", json!({ "remoteCommand": "tmux new" }), true, false).unwrap()["home"], json!({ "remoteCommand": "tmux new" }));
        for (set, why) in [(json!({}), "no address"), (json!({ "hostName": "a b" }), "letters"), (json!({ "hostName": "a", "alternates": ["b", "x y"] }), "x y"), (json!({ "hostName": "a", "tmuxSession": "a b" }), "tmux"), (json!({ "hostName": "a", "proxyJump": "db,new" }), "itself"), (json!({ "hostName": "a", "port": 0 }), "port")] {
            assert!(on(None, "new", set.clone(), false, false).unwrap_err().contains(why), "{set}");
        }
        assert!(on(None, "a b", json!({ "hostName": "a" }), false, false).is_err());
        // Nothing of those that were wrong has stayed.
        assert_eq!(all.keys().collect::<Vec<_>>(), ["db", "home", "web-01"]);
        // Where one of another machine's ssh config is, is changed there (§23.14); the rest here.
        all.insert("far".into(), json!({ "hostName": "10.9.9.9", "from": "nas" }));
        change(&mut all, Some("far"), "far", json!({ "hostName": "10.1.1.1", "user": "x", "color": "green" }).as_object().unwrap().clone(), false, false).unwrap();
        assert_eq!(all["far"], json!({ "hostName": "10.9.9.9", "from": "nas", "color": "green" }));
        // Who keeps its tabs is an id of a service (§23.15), or nobody's.
        let id = "0A0B0C0D-1111-2222-3333-444455556666";
        for (k, its) in [(json!(id), json!({ "hostName": "10.9.9.9", "from": "nas", "color": "green", "keeper": id })), (json!("nas"), all["far"].clone()), (Value::Null, all["far"].clone())] {
            change(&mut all, Some("far"), "far", json!({ "keeper": k }).as_object().unwrap().clone(), false, false).unwrap();
            assert_eq!(all["far"], its);
        }
    }

    #[test]
    fn the_config_of_ssh() {
        let of = |n: &str, v: Value| machine(n, &v).unwrap();
        let o = Own { name: "nas".into(), machines: vec![of("web", json!({ "hostName": "10.0.0.1", "proxyJump": "gate,me@10.0.0.9" })), of("gate", json!({ "hostName": "gate.example", "port": 2222, "identityFile": "/h/k" })), of("alias", json!({}))], ..Default::default() };
        let c = o.config("/h/.carterm/nas/ssh");
        let entry = |n: &str| c.split(&format!("\nHost {n}\n")).nth(1).unwrap().split("\nHost").next().unwrap().to_string();
        assert!(c.contains("\nHost web\n  HostName 10.0.0.1\n  Port 22\n  HostKeyAlias 10.0.0.1\n  ProxyJump gate,me@10.0.0.9\n") && c.contains("HostKeyAlias [gate.example]:2222\n"), "{c}");
        // The one on the way gets our key as well; the user's own alias keeps its keys beside it.
        assert!(c.contains("\nHost 10.0.0.9\n  IdentityFile \"/h/.carterm/nas/ssh/key\"\n"));
        assert!(entry("alias").lines().filter(|l| l.contains("Identity")).eq(["  IdentityFile \"/h/.carterm/nas/ssh/key\""]));
        // Those of ssh's agent are tried as well, unless one was chosen.
        assert!(entry("gate").contains("  IdentityFile \"/h/k\"\n") && entry("gate").contains("IdentitiesOnly yes") && !entry("web").contains("IdentitiesOnly"));
    }

    #[test]
    fn looks() {
        let b = built();
        assert_eq!(b.pair().map(|t| t.id.as_str()), ["carterm-dark", "carterm-light"]);
        // A terminal is as the device that opens it: in its theme; a page of before says the time of day.
        assert!(b.look(Some("dracula"), true).dark && b.look(Some("dracula"), true).background == [40, 42, 54]);
        assert!(!b.look(Some("solarized-light"), false).dark && b.look(None, false).dark && !b.look(None, true).dark && !b.look(Some("none"), true).dark);
        // What a page chooses from: all of each, and which two are ours.
        let p = b.palettes();
        assert!(p["automatic"]["id"] == "carterm" && p["themes"].as_array().unwrap().len() == b.themes.len());
        let dracula = p["themes"].as_array().unwrap().iter().find(|t| t["id"] == "dracula").unwrap();
        assert!(dracula["name"] == "Dracula" && dracula["colors"]["terminal"]["background"] == "#282a36" && dracula["colors"]["ui"]["panel"].is_string() && dracula["marks"].as_array().unwrap().len() == 4 && dracula["tags"]["red"].is_string());
        // The kit of before left the colours to us as well, and said how a terminal looks.
        let mut k: Kit = serde_json::from_value(json!({ "mac": "", "tabs": [], "hosts": [], "shell": { "argv": [], "cwd": "/" }, "env": {}, "colors": null, "look": { "foreground": [0, 0, 0], "background": [0, 0, 0], "dark": true, "name": "" }, "words": {} })).unwrap();
        // A theme in a file of before is nobody's any more.
        let o = Own { name: "nas".into(), machines: vec![machine("web-01", &json!({ "hostName": "10.0.0.1", "theme": "dracula" })).unwrap(), machine("db", &json!({ "hostName": "10.0.0.2", "color": "red" })).unwrap()], ..Default::default() };
        o.fill(&mut k);
        assert!(k.colors["light"]["ui"].is_object() && k.colors["terminal"]["background"] == "#0a0a09" && k.hosts[0].web["detail"] == "10.0.0.1" && k.hosts[0].web["light"].is_string());
        assert!(k.hosts[1].launch.is_none());
        // A page is told which services of the network keep a machine's tabs and run on it (§23.14), by their ids.
        let (keeper, on) = ("0A0B0C0D-1111-2222-3333-444455556666", "0A0B0C0D-1111-2222-3333-444455557777");
        let o = Own { name: "nas".into(), machines: vec![machine("desk", &json!({ "hostName": "10.0.0.3", "keeper": keeper, "serviceId": on })).unwrap(), machine("old", &json!({ "hostName": "10.0.0.4", "keeper": "somebody", "serviceId": 7 })).unwrap()], ..Default::default() };
        o.fill(&mut k);
        assert!(!k.hosts[0].web.contains_key("own"));
        assert!(k.hosts[0].web["keeper"] == keeper && k.hosts[0].web["serviceId"] == on && !k.hosts[1].web.contains_key("keeper") && !k.hosts[1].web.contains_key("serviceId"));
        // As `HostMark` in the app has them.
        assert_eq!(o.sign("web-01", None)["shape"], o.sign("web-01", Some(&"red".into()))["shape"]);
        assert_eq!(o.sign("web-01", Some(&"red".into()))["readOnly"], true);
    }
}
