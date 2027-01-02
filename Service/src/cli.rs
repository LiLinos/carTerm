//! `carterm`: what the terminals of all machines can be asked and told from a command line
//! (technical-design.md §24.3). What it prints is for whoever reads it: lined up in a terminal, a
//! line with tabs between in a pipe, `--json` for programs. All else goes to the error output.
use crate::api::{By, Machine, No, Row, Said, no};
use crate::client::{self, Client};
use crate::files::{Disk, Look};
use crate::remote::{self, From, Kept, State, Stop, There, Told};
use crate::setup::say;
use crate::{lua, os};
use serde_json::{Value, json};
use std::collections::{BTreeMap, VecDeque};
use std::io::{self, IsTerminal, Read, Write};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const DONE: i32 = 0;
const USAGE: i32 = 2;
const OVER: i32 = 124;

/// A reason in the user's language.
pub fn why(n: &No) -> String {
    let m = &n.1;
    match n.0 {
        "desk" => say!("没有打开的 carTerm 窗口", "no carTerm window is open"),
        "outside" => say!("agent 要在 carTerm 的标签页里启动才能用", "an agent can use this only when it was started in a tab of carTerm"),
        "tab" if m.is_empty() => say!("这里不在 carTerm 的标签页里，要写是哪一个（carterm tabs）", "this is not in a tab of carTerm: say which one (carterm tabs)"),
        "tab" => say!("没有这个标签页：{}", "no such tab: {}", m),
        "many" => say!("有几个标签页都符合，写编号：\n{}", "several tabs match, give an id:\n{}", m),
        "host" => say!("没有这台机器：{}（carterm hosts）", "no such machine: {} (carterm hosts)", m),
        "declined" => say!("没有得到允许", "not allowed"),
        "nobody" => say!("两分钟内没有人回答", "nobody answered within two minutes"),
        "red" => say!("这台机器标为红色，它的标签页只能看", "this machine is tagged red: its tabs are only to be looked at"),
        "kept" => say!("标为红色的机器只在 Mac 的 carTerm 窗口里打开：{}", "a machine that is tagged red is only opened in carTerm's window on a Mac: {}", m),
        "changed" => say!("这个标签页显示的内容变了，先再读一次", "this tab shows something else than when you read it: read it again"),
        "front" => say!("读过之后，这个标签页里换了程序（{}），先再读一次", "another program has come to the front in this tab since you read it ({}): read it again", m),
        "unread" => say!("先读一次这个标签页（carterm read）", "read this tab first (carterm read)"),
        "ended" => say!("这个标签页里的程序已经结束", "the program of this tab has ended"),
        "own" => say!("这是它自己所在的标签页", "that is the tab it runs in"),
        "connect" => say!("连不上 {}", "cannot connect to {}", m),
        "busy" => say!("里面有程序在运行：{}（要关就加 --force）", "something runs in it: {} (--force closes it anyway)", m),
        "secret" => say!("它在等人输入密码", "it waits for the user to type a password"),
        "text" => say!("不能这样输入：{}", "cannot be typed: {}", m),
        "key" => say!("没有这个键：{}", "no such key: {}", m),
        "start" => say!("没能启动", "it does not start"),
        "off" => say!("用户在 carTerm 的设置里关掉了", "the user has turned this off in carTerm's settings"),
        "file" => say!("没有这个文件：{}", "no such file: {}", m),
        "folder" => say!("没有这个目录：{}", "no such folder: {}", m),
        "isfolder" => say!("这是一个目录：{}", "that is a folder: {}", m),
        "nottext" => say!("不是 UTF-8 文本：{}", "not UTF-8 text: {}", m),
        "large" => say!("文件太大（最多 4 MB）：{}", "the file is too large (4 MB at most): {}", m),
        "files" => say!("取不到那台机器的文件：{}", "cannot get at its files: {}", m),
        "window" => say!("这个标签页不在 Mac 的窗口里", "this tab is in no window"),
        "script" if m.is_empty() => say!("没有这个脚本命令（carterm script）", "no such command of a script (carterm script)"),
        "script" => m.clone(),
        "old" => say!("那边的 carTerm 版本较旧，还没有这个功能", "carTerm is older there and does not know this yet"),
        "away" => say!("那台后台不在线", "that service is not there now"),
        "quit" => say!("后台中断了", "the service has gone"),
        "lost" => say!("和 {} 的连接断了，任务还在那边运行，同样的命令可以接着等", "the connection to {} is lost; the job goes on there, and the same command waits on", m),
        "cancelled" => say!("停止了", "stopped"),
        "usage" => m.clone(),
        _ if m.is_empty() => say!("没有做成", "that did not work"),
        _ => m.clone(),
    }
}
pub fn code(n: &No) -> i32 {
    match n.0 {
        "usage" | "text" | "key" => USAGE,
        "declined" | "nobody" => 3,
        "tab" | "many" | "host" | "file" | "folder" | "script" => 4,
        "connect" | "away" | "lost" | "quit" => 255,
        "cancelled" => 130,
        _ => 1,
    }
}
fn usage(s: String) -> No {
    No("usage", s)
}

/// name, what goes with it, what it does (Chinese, English), its options.
type Command = (&'static str, &'static str, [&'static str; 2], &'static [(&'static str, [&'static str; 2])]);
const JSON: (&str, [&str; 2]) = ("--json", ["给程序读的格式", "for programs"]);
const WAITS: (&str, [&str; 2]) = ("--timeout <s>", ["最多等多久，到时退出码 124", "wait no longer; then the exit code is 124"]);
const GROUPS: [([&str; 2], &[Command]); 5] = [
    (["看", "Look"], &[
        ("tabs", "", ["所有后台的标签页", "The tabs of all services"], &[("--here", ["只看本机后台的", "only those of this machine's service"]), JSON]),
        ("hosts", "", ["所有机器", "All machines"], &[JSON]),
        ("read", "[tab]", ["标签页的屏幕和历史", "A tab's screen and history"], &[("-n <lines>", ["最后多少行（默认一屏）", "how many of the last lines (default: the screen)"]), ("--all", ["全部历史", "all there is"]), ("--last", ["上一条命令的输出（要有 shell 集成）", "what the last command printed (needs the shell integration)"]), ("--ansi", ["带颜色", "with colours"]), ("--wait prompt|quiet", ["先等命令结束，或没有新输出", "first wait for the command to end, or for quiet"]), WAITS, JSON]),
        ("wait", "[tab]", ["等命令结束", "Wait until the command has ended"], &[("--quiet [s]", ["等到这么久没有新输出（默认 3 秒）", "until nothing was printed for so long (default 3 s)"]), ("--text <text>", ["等到出现这段文字", "until this text shows"]), WAITS]),
        ("where", "", ["我在哪台机器、哪个标签页", "Which machine and which tab this is"], &[JSON]),
        ("watch", "[event…]", ["发生什么就打印什么", "Print what happens"], &[("opened, closed", ["标签页开了、关了", "a tab was opened, closed"]), ("connected, disconnected", ["一台机器连上了、断了", "a machine was connected, disconnected"]), ("finished", ["一条命令结束了（要有 shell 集成）", "a command has ended (needs the shell integration)"]), ("waiting, done", ["agent 在等人、做完了", "an agent waits for its user, is done"]), ("bell", ["响铃", "the bell"]), ("directory", ["换了目录", "another folder"]), JSON]),
    ]),
    (["标签页", "Tabs"], &[
        ("open", "[machine] [-- command…]", ["新开标签页，打印编号", "Open a tab and print its id"], &[("--cwd <folder>", ["从哪个目录开始", "where it begins"]), ("--name <name>", ["标签页名称", "what it is called"]), ("--split right|down", ["分屏，在自己所在的标签页旁边", "split, beside the tab this runs in"]), ("--focus", ["切过去（默认留在后台）", "switch to it (default: it stays in the background)"]), ("--wait", ["等它结束，退出码就是它的；标签页随之关闭", "wait for its end and pass on its exit code; the tab closes with it"]), ("--on <service>", ["由哪台后台保管（默认本机的）", "which service keeps it (default: this machine's)"])]),
        ("select", "<tab>", ["切到这个标签页", "Switch to a tab"], &[]),
        ("rename", "[tab] <name>", ["改名，名称留空就恢复", "Give it a name; an empty one takes it back"], &[]),
        ("close", "<tab>", ["关闭", "Close a tab"], &[("--force", ["有程序在运行也关", "also when something runs in it"])]),
        ("send", "<tab> <text>|-", ["打字；- 是从标准输入读", "Type into a tab; - reads the input"], &[("--enter", ["最后按回车", "press Return after it"]), ("--key <key>", ["再按一个键，可以多次：esc、tab、up、ctrl+c…", "then press a key, several times if need be: esc, tab, up, ctrl+c…"])]),
    ]),
    (["机器", "Machines"], &[
        ("run", "<machine> -- <command…>", ["在那台机器上执行，输出和退出码照原样", "Run a command there; output and exit code are as they are"], &[("--cwd <folder>", ["在哪个目录", "in which folder"]), ("-i", ["把标准输入送过去", "pass the input on to it"]), ("--job <name>", ["断开后继续运行，同样的命令可以接着等", "goes on when the connection is lost; the same command waits on"]), ("--stop", ["停止那个任务", "stop that job"]), WAITS]),
        ("jobs", "[machine]", ["那里有哪些任务", "Which jobs there are"], &[JSON]),
        ("ls", "[machine:]<folder>", ["列目录", "List a folder"], &[("-l", ["大小和时间", "with size and time"]), ("-a", ["隐藏的也列", "hidden ones too"]), JSON]),
        ("cat", "[machine:]<file>…", ["文件内容", "What is in a file"], &[]),
        ("put", "[machine:]<file>", ["把标准输入写进文件", "Write the input to a file"], &[("--force", ["已有的文件也覆盖", "also over one that is there"])]),
        ("cp", "<from> <to>", ["复制一个文件，两边都可以是 机器:路径", "Copy a file; both may be machine:path"], &[("--force", ["已有的文件也覆盖", "also over one that is there"])]),
        ("edit", "[machine:]<file> <old> <new>", ["替换文件里的一段文字，它必须只出现一次", "Replace a text in a file that occurs once"], &[("--all", ["每一处都替换", "wherever it occurs"])]),
        ("show", "[machine:]<path>", ["在 carTerm 的窗口里打开给人看", "Show a file or folder in carTerm's window"], &[("--edit", ["可以编辑", "to be edited"])]),
    ]),
    (["告诉人", "Tell the user"], &[
        ("notify", "<text>", ["发通知", "A notification"], &[("--title <text>", ["标题", "its title"])]),
        ("status", "[text]", ["在自己的标签页上写一句，不写就清掉", "Say something on one's own tab; nothing takes it back"], &[("--state working|waiting|done|error", ["记号", "the sign"]), ("--progress <0-100>", ["进度", "how far it is"])]),
        ("ask", "<question> [answer…]", ["弹出一个问题，打印选中的答案", "Ask the user, and print the answer that they choose"], &[("", ["没有写答案就是“是 / 否”，退出码 0 / 3；两分钟没有人回答也是 3", "without answers it is yes or no: exit code 0 / 3; 3 as well when nobody answers for two minutes"])]),
    ]),
    (["其他", "More"], &[
        ("script", "[run <name> [text]|check <file>|log]", ["脚本和它们的命令", "Scripts and their commands"], &[("run", ["执行脚本加的一条命令，等它做完", "do a command of a script, and wait for its end"]), ("check", ["只看写得对不对，不运行", "only whether it can be read, without running it"]), ("log", ["脚本打印的和出的错", "what they have printed, and what went wrong"]), ("-f", ["log：有新的接着打印", "log: go on with what is new"]), JSON]),
        ("mcp", "", ["给 Claude Code 等的 MCP 服务端", "The MCP server for Claude Code and others"], &[]),
        ("skill", "", ["给 Pi 等读的用法说明", "How to use this, for Pi and others"], &[("--install pi|agents|claude", ["放到它读的地方", "put it where that one reads it"])]),
        ("completion", "zsh|bash|fish|powershell", ["命令补全", "Completion for a shell"], &[]),
    ]),
];
fn command(name: &str) -> Option<&'static Command> {
    GROUPS.iter().flat_map(|g| g.1).find(|c| c.0 == name)
}
/// What goes with a command, in the user's language.
fn given(s: &str) -> String {
    const ZH: [(&str, &str); 24] = [("tab", "标签页"), ("machine", "机器"), ("command", "命令"), ("folder", "目录"), ("file", "文件"), ("name", "名称"), ("text", "文字"), ("path", "路径"), ("event", "事件"), ("question", "问题"), ("answer", "答案"), ("lines", "行数"), ("s", "秒"), ("old", "原文"), ("new", "新文"), ("from", "来源"), ("to", "目标"), ("key", "键"), ("service", "后台"), ("right", "right"), ("down", "down"), ("run", "run"), ("check", "check"), ("log", "log")];
    if !crate::setup::zh() {
        return s.into();
    }
    // Only what stands for something else, not what is written as it is.
    let (mut out, mut word, mut inside) = (String::new(), String::new(), 0);
    for c in s.chars().chain([' ']) {
        if c.is_ascii_alphabetic() {
            word.push(c);
            continue;
        }
        let is_option = out.ends_with('-');
        out += ZH.iter().find(|w| w.0 == word && inside > 0 && !is_option).map_or(&word[..], |w| w.1);
        word.clear();
        match c { '<' | '[' => inside += 1, '>' | ']' => inside -= 1, _ => {} }
        out.push(c);
    }
    out.trim_end().into()
}
/// In a column of that width.
fn padded(s: &str, n: usize) -> String {
    format!("{s}{}", " ".repeat(n.saturating_sub(wide(s))))
}
/// All of it, or one.
pub fn help(name: Option<&str>) {
    let en = !crate::setup::zh() as usize;
    if let Some(c) = name.and_then(command) {
        println!("carterm {} {}\n\n{}", c.0, given(c.1), c.2[en]);
        let n = c.3.iter().map(|o| wide(&given(o.0))).max().unwrap_or(0);
        if n > 0 {
            println!();
        }
        c.3.iter().for_each(|(o, what)| println!("  {}   {}", padded(&given(o), n), what[en]));
        return;
    }
    for (title, all) in GROUPS {
        println!("\n{}", title[en]);
        all.iter().for_each(|c| println!("  {} {}", padded(&format!("{} {}", c.0, given(c.1)), 38), c.2[en]));
    }
    println!("\n{}", say!("标签页可以写编号的前几位，或名称的一部分；不写就是自己所在的。\n一个命令的全部选项：carterm help <命令>", "A tab is the beginning of its id or part of its name; without one it is the one this runs in.\nAll options of a command: carterm help <command>"));
}

/// The words of a command line.
struct Args {
    plain: VecDeque<String>,
    flags: BTreeMap<String, Vec<String>>,
    /// Behind `--`.
    rest: Option<Vec<String>>,
}
impl Args {
    fn of(c: &'static Command, args: &[&str]) -> Result<Args, No> {
        let (mut a, mut i) = (Args { plain: VecDeque::new(), flags: BTreeMap::new(), rest: None }, 0);
        while i < args.len() {
            let w = args[i];
            i += 1;
            if w == "--" {
                let rest = args[i..].iter().map(|s| s.to_string());
                // A command line; else text that may begin with `-`.
                if ["run", "open"].contains(&c.0) { a.rest = Some(rest.collect()) } else { a.plain.extend(rest) }
                break;
            }
            // `-` alone is the input.
            if !w.starts_with('-') || w.len() == 1 {
                a.plain.push_back(w.into());
                continue;
            }
            let (name, its) = w.split_once('=').map_or((w, None), |(n, v)| (n, Some(v.to_string())));
            let Some((o, _)) = c.3.iter().find(|o| o.0.split(' ').next() == Some(name)) else {
                return Err(usage(say!("没有这个选项：{}（carterm help {}）", "no such option: {} (carterm help {})", name, c.0)));
            };
            let v = match (its, o.split_once(' ')) {
                (Some(v), _) => v,
                (None, None) => String::new(),
                // It may be left out.
                (None, Some((_, t))) if t.starts_with('[') => match args.get(i).filter(|n| n.parse::<f64>().is_ok()) { Some(v) => { i += 1; v.to_string() } None => String::new() },
                (None, Some((_, t))) => {
                    i += 1;
                    args.get(i - 1).ok_or_else(|| usage(say!("{} 后面要写 {}", "{} needs {}", name, given(t))))?.to_string()
                }
            };
            a.flags.entry(name.trim_start_matches('-').into()).or_default().push(v);
        }
        Ok(a)
    }
    fn has(&self, f: &str) -> bool {
        self.flags.contains_key(f)
    }
    fn get(&self, f: &str) -> Option<&str> {
        self.flags.get(f)?.last().map(String::as_str)
    }
    fn number(&self, f: &str) -> Result<Option<f64>, No> {
        self.get(f).filter(|v| !v.is_empty()).map(|v| v.parse::<f64>().map_err(|_| usage(say!("--{} 要写数字", "--{} needs a number", f)))).transpose()
    }
    fn next(&mut self) -> Option<String> {
        self.plain.pop_front()
    }
    fn need(&mut self, c: &str) -> Result<String, No> {
        self.next().ok_or_else(|| usage(how(c)))
    }
}
fn how(c: &str) -> String {
    let c = command(c).expect("one of ours");
    say!("用法：carterm {} {}", "usage: carterm {} {}", c.0, given(c.1))
}

pub fn run(args: &[&str]) -> i32 {
    let r = match args {
        [] | ["help" | "--help" | "-h"] => {
            help(None);
            return DONE;
        }
        ["help", c, ..] | [c, "--help" | "-h"] if command(c).is_some() => {
            help(Some(c));
            return DONE;
        }
        // For the completion of a shell: what may stand there.
        ["complete", words @ ..] => {
            complete(words);
            return DONE;
        }
        [c, rest @ ..] => match command(c) {
            Some(x) => Args::of(x, rest).and_then(|a| does(x.0, a)),
            None => Err(usage(say!("没有这个命令：{}（carterm help）", "no such command: {} (carterm help)", c))),
        },
    };
    r.unwrap_or_else(|n| {
        eprintln!("carterm: {}", why(&n));
        code(&n)
    })
}

type Did = Result<i32, No>;

fn does(c: &str, mut a: Args) -> Did {
    // Each that is given too many words is told.
    let by = client::who();
    let most = match c { "tabs" | "hosts" | "where" | "mcp" | "skill" => 0, "read" | "wait" | "select" | "close" | "run" | "jobs" | "ls" | "put" | "show" | "completion" | "open" => 1, "rename" | "cp" | "send" | "status" | "notify" => 2, "edit" | "script" => 3, _ => usize::MAX };
    if a.plain.len() > most {
        return Err(usage(how(c)));
    }
    match c {
        "tabs" => tabs(&by, &a),
        "hosts" => hosts(&by, &a),
        "read" => read(&by, a),
        "wait" => {
            let t = a.next();
            let mut f = client::tab(&by, t.as_deref())?;
            let until = match () {
                _ if a.has("text") => Until::Text(a.get("text").unwrap_or("").into()),
                _ if a.has("quiet") => Until::Quiet(a.number("quiet")?.unwrap_or(crate::api::QUIET)),
                _ => Until::Prompt,
            };
            wait(&mut f.client, &f.id, &until, limit(&a)?, &Stop::default())
        }
        "where" => here(&by, &a),
        "watch" => watch(&by, &a),
        "open" => open(&by, a),
        "select" | "close" => {
            let t = a.need(c)?;
            let mut f = client::tab(&by, Some(&t))?;
            f.client.ask(c, json!({ "tab": f.id, "force": a.has("force") })).map(|_| DONE)
        }
        "rename" => {
            let first = a.need(c)?;
            let (t, name) = match a.next() { Some(n) => (Some(first), n), None => (None, first) };
            let mut f = client::tab(&by, t.as_deref())?;
            f.client.ask(c, json!({ "tab": f.id, "name": name })).map(|_| DONE)
        }
        "send" => send(&by, a),
        "run" => command_there(&by, a),
        "jobs" => jobs(&by, a),
        "ls" => ls(&by, a),
        "cat" => cat(&by, a),
        "put" => {
            let to = a.need(c)?;
            let mut d = vec![];
            io::stdin().lock().read_to_end(&mut d).map_err(failed)?;
            put(&by, &to, &d, a.has("force"))
        }
        "cp" => cp(&by, a),
        "edit" => edit(&by, a),
        "show" => show(&by, a),
        "notify" | "status" => {
            let text = a.next();
            if c == "notify" && text.is_none() {
                return Err(usage(how(c)));
            }
            // Its tab may be one of another service: a shell on a server, say.
            let (mut s, tab) = match client::tab(&by, None) { Ok(f) => (f.client, Some(f.id)), Err(n) if c == "status" => return Err(n), Err(_) => (Client::here(&by)?, None) };
            s.ask(c, json!({ "tab": tab, "text": text, "title": a.get("title"), "state": a.get("state"), "progress": a.number("progress")?.map(|p| p as i64) })).map(|_| DONE)
        }
        "ask" => {
            let q = a.need(c)?;
            let options: Vec<String> = a.plain.into();
            let n = Client::here(&by)?.ask("ask", json!({ "title": q, "options": options }))?["n"].as_u64().unwrap_or(0) as usize;
            options.get(n).iter().for_each(|o| println!("{o}"));
            Ok(DONE)
        }
        "script" => scripts(&by, a),
        "mcp" => Ok(crate::mcp::run(by)),
        "skill" => skill(&a),
        "completion" => completion(&a.need(c)?),
        _ => Err(usage(how(c))),
    }
}
fn failed(e: io::Error) -> No {
    No("none", e.to_string())
}
fn limit(a: &Args) -> Result<Option<Duration>, No> {
    Ok(a.number("timeout")?.filter(|s| *s >= 0.0 && *s < 1e9).map(Duration::from_secs_f64))
}

// What it prints.

/// Chinese letters are two columns wide.
fn wide(s: &str) -> usize {
    s.chars().map(|c| if matches!(c as u32, 0x1100..=0x115f | 0x2e80..=0xa4cf | 0xac00..=0xd7a3 | 0xf900..=0xfaff | 0xfe30..=0xfe6f | 0xff00..=0xff60 | 0x1f300..=0x1faff | 0x20000..=0x3fffd) { 2 } else { 1 }).sum()
}
fn cut(s: &str, most: usize) -> String {
    if wide(s) <= most {
        return s.into();
    }
    let (mut out, mut n) = (String::new(), 1);
    for c in s.chars() {
        n += wide(c.encode_utf8(&mut [0; 4]));
        if n > most {
            break;
        }
        out.push(c);
    }
    out + "…"
}
/// Of a folder the end counts.
fn cut_path(s: &str, most: usize) -> String {
    if wide(s) <= most || !s.starts_with(['/', '~']) {
        return cut(s, most);
    }
    let mut from = 0;
    while wide(&s[from..]) + 1 > most {
        from = s.ceil_char_boundary(from + 1);
    }
    format!("…{}", &s[from..])
}
/// Lined up under their heads in a terminal; else a line for each, with tabs between.
fn table(heads: &[String], rows: &[Vec<String>]) {
    if !io::stdout().is_terminal() {
        rows.iter().for_each(|r| println!("{}", r.iter().map(|c| c.replace(['\t', '\n'], " ")).collect::<Vec<_>>().join("\t")));
        return;
    }
    let room = os::columns().unwrap_or(100);
    let mut w: Vec<usize> = (0..heads.len()).map(|i| rows.iter().map(|r| wide(&r[i])).chain([wide(&heads[i])]).max().unwrap_or(0)).collect();
    // The widest give way.
    while w.iter().sum::<usize>() + 2 * w.len() > room && w.iter().any(|n| *n > 12) {
        let i = (0..w.len()).max_by_key(|i| w[*i]).expect("some");
        w[i] -= 1;
    }
    let dim = std::env::var_os("NO_COLOR").is_none_or(|v| v.is_empty());
    let line = |r: &[String]| {
        let l: String = r.iter().zip(&w).map(|(c, n)| { let c = cut_path(c, *n); let pad = n - wide(&c); format!("{c}{}  ", " ".repeat(pad)) }).collect();
        l.trim_end().to_string()
    };
    println!("{}", if dim { format!("\x1b[2m{}\x1b[0m", line(heads)) } else { line(heads) });
    rows.iter().for_each(|r| println!("{}", line(r)));
}
pub fn span(s: f64) -> String {
    match s.max(0.0) as u64 {
        s @ 0..60 => say!("{} 秒", "{} s", s),
        s @ 60..3600 => say!("{} 分钟", "{} min", s / 60),
        s @ 3600..86400 => say!("{} 小时", "{} h", s / 3600),
        s => say!("{} 天", "{} d", s / 86400),
    }
}

// Looking.

/// The tabs of every service that is there, each with the name of its service; which services are
/// not, and which are of a version that cannot say. Of a tab that two have, the one of this
/// machine's counts.
pub fn all_tabs(by: &By, only_here: bool) -> Result<(Vec<(String, Row)>, Vec<String>, Vec<String>), No> {
    let mut c = Client::here(by)?;
    let s = c.ask("state", Value::Null)?;
    let me = s["name"].as_str().unwrap_or("").to_string();
    let here = match c.ask("tabs", json!({ "deep": true })) { Ok(v) => v, Err(No("desk", _)) => json!([]), Err(e) => return Err(e) };
    let of = |v: Value, name: &str| -> Vec<(String, Row)> { serde_json::from_value::<Vec<Row>>(v).unwrap_or_default().into_iter().map(|r| (name.to_string(), r)).collect() };
    let (mut all, mut away, mut old) = (of(here, &me), vec![], vec![]);
    if only_here {
        return Ok((all, away, old));
    }
    let others: Vec<(String, String, bool)> = s["services"].as_array().into_iter().flatten().map(|o| (o["id"].as_str().unwrap_or("").into(), o["name"].as_str().unwrap_or("").into(), o["here"] == true)).collect();
    thread::scope(|t| {
        let asked: Vec<_> = others.iter().filter(|o| o.2).map(|(id, name, _)| (name, t.spawn(move || Client::here(by).and_then(|c| c.through(id)).and_then(|mut c| c.ask("tabs", json!({ "deep": true })))))).collect();
        for (name, h) in asked {
            match h.join() {
                Ok(Ok(v)) => for (n, r) in of(v, name) {
                    if !all.iter().any(|a| a.1.id.eq_ignore_ascii_case(&r.id)) {
                        all.push((n, r));
                    }
                },
                Ok(Err(No("old", _))) => old.push(name.clone()),
                _ => away.push(name.clone()),
            }
        }
    });
    away.extend(others.into_iter().filter(|o| !o.2).map(|o| o.1));
    Ok((all, away, old))
}
/// What goes on in it, in a word or two.
fn goes_on(r: &Row) -> String {
    let word = match r.state.as_deref() {
        Some("lost") => say!("连接断了", "connection lost"),
        Some("ended") => say!("已结束", "ended"),
        Some("connecting") => say!("正在连接", "connecting"),
        Some("transfer") => say!("正在传文件", "a file goes through it"),
        Some("waiting") => say!("在等人", "waiting for you"),
        Some("done") => say!("做完了", "done"),
        Some("error") => say!("出错了", "error"),
        Some("attention") => say!("有提醒", "has rung"),
        _ => String::new(),
    };
    let runs = if r.at_prompt == Some(true) { String::new() } else { r.command.clone().unwrap_or_default() };
    [word, r.message.clone().unwrap_or_default(), runs].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · ")
}
fn tabs(by: &By, a: &Args) -> Did {
    let (all, away, old) = all_tabs(by, a.has("here"))?;
    if a.has("json") {
        let l: Vec<Value> = all.iter().map(|(s, r)| { let mut v = json!(r); v["service"] = s.clone().into(); v }).collect();
        println!("{}", json!(l));
    } else {
        let heads = [say!("编号", "ID"), say!("名称", "NAME"), say!("在运行", "RUNNING"), say!("目录", "FOLDER"), say!("上次输出", "LAST OUTPUT"), say!("后台", "SERVICE")];
        let rows: Vec<Vec<String>> = all.iter().map(|(s, r)| {
            let mine = by.tab.as_ref().is_some_and(|t| t.eq_ignore_ascii_case(&r.id));
            vec![r.id.chars().take(8).collect::<String>().to_lowercase(), if mine { format!("{} *", r.name) } else { r.name.clone() }, goes_on(r), r.folder.clone().unwrap_or_default(), r.idle.map(span).unwrap_or_default(), s.clone()]
        }).collect();
        table(&heads, &rows);
    }
    if !a.has("here") && !away.is_empty() {
        eprintln!("{}", say!("不在线：{}", "Not there now: {}", away.join(&say!("、", ", "))));
    }
    if !old.is_empty() {
        eprintln!("{}", say!("carTerm 版本较旧，要先更新：{}", "To be updated first, their carTerm is older: {}", old.join(&say!("、", ", "))));
    }
    Ok(DONE)
}
fn hosts(by: &By, a: &Args) -> Did {
    let mut c = Client::here(by)?;
    let v = c.ask("hosts", Value::Null)?;
    if a.has("json") {
        println!("{v}");
        return Ok(DONE);
    }
    let all: Vec<Machine> = serde_json::from_value(v["machines"].clone()).unwrap_or_default();
    let s = c.ask("state", Value::Null)?;
    let services: Vec<(&str, bool)> = s["services"].as_array().into_iter().flatten().filter_map(|o| Some((o["id"].as_str()?, o["here"] == true))).collect();
    let heads = [say!("名称", "NAME"), say!("地址", "ADDRESS"), say!("状态", "STATE"), say!("标记", "TAG")];
    let here = vec![v["here"]["name"].as_str().unwrap_or("").to_string(), say!("这台机器", "this machine"), say!("有后台", "has a service"), String::new()];
    let rows: Vec<Vec<String>> = [here].into_iter().chain(all.iter().map(|m| {
        let service = services.iter().find(|x| Some(x.0) == m.service.as_deref()).map(|x| if x.1 { say!("有后台", "has a service") } else { say!("后台不在线", "its service is not there") });
        let connected = match m.connected { Some(true) => Some(say!("已连接", "connected")), _ => None };
        vec![m.name.clone(), m.detail.clone(), connected.into_iter().chain(service).collect::<Vec<_>>().join(&say!("，", ", ")), if m.red { say!("红色", "red") } else { String::new() }]
    })).collect();
    table(&heads, &rows);
    Ok(DONE)
}

pub enum Until {
    Prompt,
    Quiet(f64),
    Text(String),
}
/// 0, or 124 when the time is over. A tab on another machine that makes no marks is asked there,
/// less often the longer it takes.
pub fn wait(c: &mut Client, tab: &str, until: &Until, within: Option<Duration>, stop: &Stop) -> Did {
    let (since, mut deep, mut misses, mut began) = (Instant::now(), true, 0, false);
    let mut asked = Instant::now();
    loop {
        let r: Row = serde_json::from_value(c.ask("tab", json!({ "tab": tab, "deep": deep }))?).unwrap_or_default();
        if ["ended", "lost"].contains(&r.state.as_deref().unwrap_or("")) {
            return Err(no("ended"));
        }
        let waited = since.elapsed();
        let yes = match until {
            Until::Prompt => {
                if r.at_prompt.is_none() && deep {
                    misses += 1;
                    if misses > 3 {
                        return Err(No("none", say!("看不出这个标签页里在跑什么，改用 --quiet", "it cannot be told what runs in this tab: use --quiet")));
                    }
                }
                began |= r.at_prompt == Some(false);
                // What has just been typed may not run yet: the prompt is the one of before.
                let soon = if r.host.is_some() { 1.5 } else { 0.5 };
                r.at_prompt == Some(true) && (began || r.typed.is_none_or(|t| t >= soon))
            }
            // Counted from when it was asked: what has just been typed is not answered yet.
            Until::Quiet(s) => r.idle.is_none_or(|i| i >= *s) && waited.as_secs_f64() >= s.min(1.0),
            Until::Text(t) => c.ask("look", json!({ "tab": tab, "lines": 2000, "deep": false }))?["text"].as_str().is_some_and(|s| s.contains(t.as_str())),
        };
        if yes {
            return Ok(DONE);
        }
        if within.is_some_and(|w| waited >= w) {
            return Ok(OVER);
        }
        if stop.is() {
            return Err(no("cancelled"));
        }
        let pause = match waited.as_secs() { 0..5 => 100, 5..60 => 250, _ => 1000 };
        thread::sleep(Duration::from_millis(within.map_or(pause, |w| pause.min(w.saturating_sub(waited).as_millis() as u64 + 1))));
        // By marks, or here, each time; by asking there, now and then.
        let often = if r.host.is_none() { 0 } else { (waited.as_secs() / 60).clamp(1, 15) };
        deep = asked.elapsed() >= Duration::from_secs(often);
        if deep {
            asked = Instant::now();
        }
    }
}

fn read(by: &By, mut a: Args) -> Did {
    let t = a.next();
    let mut f = client::tab(by, t.as_deref())?;
    let over = match a.get("wait") {
        None => DONE,
        Some("prompt") => wait(&mut f.client, &f.id, &Until::Prompt, limit(&a)?, &Stop::default())?,
        Some("quiet") => wait(&mut f.client, &f.id, &Until::Quiet(crate::api::QUIET), limit(&a)?, &Stop::default())?,
        Some(_) => return Err(usage(how("read"))),
    };
    let lines = if a.has("all") { 10_000_000 } else { a.number("n")?.map_or(0, |n| n as u64) };
    let v = f.client.ask("look", json!({ "tab": f.id, "lines": lines, "last": a.has("last"), "coloured": a.has("ansi") })).map_err(|e| match e {
        No("none", m) if a.has("last") && m.is_empty() => No("none", say!("这个标签页里没有 shell 集成的记号，读不出上一条命令", "the shell in this tab makes no marks, so its last command cannot be told apart")),
        e => e,
    })?;
    if a.has("json") { println!("{v}") } else { println!("{}", trimmed(v["text"].as_str().unwrap_or(""))) }
    Ok(over)
}
/// Without what is empty at its end.
pub fn trimmed(s: &str) -> String {
    s.lines().map(str::trim_end).collect::<Vec<_>>().join("\n").trim_end().trim_start_matches('\n').into()
}

/// Where this runs.
fn here(by: &By, a: &Args) -> Did {
    let mut c = Client::here(by)?;
    let s = c.ask("state", Value::Null)?;
    let f = if by.tab.is_some() { client::tab(by, None).ok() } else { None };
    let tab = f.and_then(|mut f| f.client.ask("tab", json!({ "tab": f.id, "deep": false })).ok()).and_then(|v| serde_json::from_value::<Row>(v).ok());
    if a.has("json") {
        println!("{}", json!({ "machine": s["name"], "service": s["id"], "version": s["version"], "window": s["desk"], "tab": tab, "program": if by.who == "agent" { Some(&by.name) } else { None } }));
        return Ok(DONE);
    }
    let tab = tab.map_or_else(|| say!("不在 carTerm 的标签页里", "not in a tab of carTerm"), |r| format!("{}  {}", r.id.chars().take(8).collect::<String>().to_lowercase(), r.name));
    for (what, is) in [(say!("机器", "Machine"), s["name"].as_str().unwrap_or("?")), (say!("标签页", "Tab"), &tab), ("carTerm".into(), s["version"].as_str().unwrap_or("?"))] {
        println!("{}  {is}", padded(&what, 7));
    }
    Ok(DONE)
}

fn watch(by: &By, a: &Args) -> Did {
    let which: Vec<String> = a.plain.iter().cloned().collect();
    if let Some(w) = which.iter().find(|w| !crate::events::ALL_OF_THEM.contains(&w.as_str())) {
        return Err(usage(say!("没有这个事件：{}", "no such event: {}", w)));
    }
    let mut c = Client::here(by)?;
    let s = c.ask("state", Value::Null)?;
    let (tell, told) = std::sync::mpsc::channel::<Option<Value>>();
    let mut lines = vec![];
    let mut from = |mut c: Client| -> Result<(), No> {
        c.ask("watch", json!({ "events": which }))?;
        let t = tell.clone();
        lines.push(client::listen(c, move |v| _ = t.send((!v.is_null()).then_some(v))));
        Ok(())
    };
    from(c)?;
    for o in s["services"].as_array().into_iter().flatten().filter(|o| o["here"] == true) {
        if let Ok(c) = Client::here(by).and_then(|c| c.through(o["id"].as_str().unwrap_or(""))) {
            let _ = from(c);
        }
    }
    for v in told {
        // One that goes takes nothing with it but its own.
        let Some(mut v) = v.filter(|v| v["t"] == "event") else { continue };
        v.as_object_mut().into_iter().for_each(|o| _ = o.remove("t"));
        if a.has("json") {
            println!("{v}");
        } else {
            let t = &v["tab"];
            let more = ["command", "code", "seconds", "folder", "machine"].iter().filter(|k| !v[**k].is_null()).map(|k| v[*k].as_str().map_or_else(|| v[*k].to_string(), String::from)).collect::<Vec<_>>().join("\t");
            println!("{}\t{}\t{}\t{more}", v["event"].as_str().unwrap_or(""), t["id"].as_str().unwrap_or("").chars().take(8).collect::<String>().to_lowercase(), t["name"].as_str().unwrap_or(""));
        }
    }
    Ok(DONE)
}

// Tabs.

/// One word is a line for the shell; several are a program and what it is given, each as it is.
pub fn line(words: &[String]) -> Option<String> {
    match words {
        [] => None,
        [one] => Some(one.clone()).filter(|l| !l.trim().is_empty()),
        all => Some(all.iter().map(|w| if !w.is_empty() && w.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_./:=@%+,".contains(&b)) { w.clone() } else { crate::api::quoted(w) }).collect::<Vec<_>>().join(" ")),
    }
}
fn open(by: &By, mut a: Args) -> Did {
    let (host, command) = (a.next(), a.rest.as_deref().and_then(line));
    if a.get("split").is_some_and(|s| !["right", "down"].contains(&s)) {
        return Err(usage(how("open")));
    }
    if a.has("wait") {
        os::heeds(|| std::process::exit(130));
    }
    // From where this runs, as for any other program.
    let cwd = match a.get("cwd") {
        Some(d) if host.is_none() && a.get("on").is_none() && !d.starts_with(['/', '~']) && remote::of_drive(d).is_none() => Some(remote::whole(&Disk::Here, d, &crate::tailscale::home())?),
        d => d.map(String::from),
    };
    let v = opens(by, a.get("on"), host.as_deref(), json!({ "command": command, "cwd": cwd, "name": a.get("name"), "split": a.get("split"), "focus": a.has("focus"), "wait": a.has("wait") }))?;
    match v["status"].as_i64() {
        Some(s) => Ok(s as i32),
        None => {
            println!("{}", v["id"].as_str().unwrap_or("").chars().take(8).collect::<String>().to_lowercase());
            Ok(DONE)
        }
    }
}
/// Of a machine that only its own service leads to, that one opens it.
pub fn opens(by: &By, on: Option<&str>, host: Option<&str>, mut a: Value) -> Said {
    let c = Client::here(by)?;
    let mut c = match on { Some(s) => service(c, s)?, None => c };
    a["host"] = host.into();
    match c.ask("open", a.clone()) {
        Err(No("service", id)) => {
            a["host"] = Value::Null;
            Client::here(by)?.through(&id)?.ask("open", a)
        }
        r => r,
    }
}
/// The service of that name.
pub fn service(mut c: Client, name: &str) -> Result<Client, No> {
    let s = c.ask("state", Value::Null)?;
    if s["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name)) || s["id"] == name {
        return Ok(c);
    }
    let id = s["services"].as_array().into_iter().flatten().find(|o| o["id"] == name || o["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name))).and_then(|o| o["id"].as_str());
    c.through(id.ok_or_else(|| No("host", name.into()))?)
}
fn send(by: &By, mut a: Args) -> Did {
    let t = a.need("send")?;
    let mut text = a.next().unwrap_or_default();
    if text == "-" {
        text.clear();
        io::stdin().lock().read_to_string(&mut text).map_err(failed)?;
    }
    let mut keys = a.flags.remove("key").unwrap_or_default();
    if a.has("enter") {
        keys.insert(0, "enter".into());
    }
    if text.is_empty() && keys.is_empty() {
        return Err(usage(how("send")));
    }
    let mut f = client::tab(by, Some(&t))?;
    f.client.ask("type", json!({ "tab": f.id, "text": text, "keys": keys })).map(|_| DONE)
}

// Machines.

fn command_there(by: &By, mut a: Args) -> Did {
    let host = a.need("run")?;
    let command = a.rest.as_deref().and_then(line);
    let (cwd, job) = (a.get("cwd"), a.get("job"));
    if job.is_some_and(|j| !remote::is_job(j)) {
        return Err(usage(say!("任务名只能有字母、数字和 . _ -", "a job's name is made of letters, digits, . _ -")));
    }
    if command.is_none() && job.is_none() || a.has("stop") && job.is_none() {
        return Err(usage(how("run")));
    }
    let mut c = Client::here(by)?;
    if let (Some(j), true) = (job, a.has("stop")) {
        let t = There::find(&mut c, &host)?;
        let (s, o) = remote::says(&t, &remote::stop_job(j), Duration::from_secs(30)).ok_or_else(|| No("connect", t.name.clone()))?;
        return if s == 0 { Ok(DONE) } else { Err(No("none", o)) };
    }
    if let Some(cmd) = &command {
        allow(by, &host, if job.is_some() { "job" } else { "run" }, job.unwrap_or(""), &cwd.map_or(cmd.clone(), |d| format!("cd {d}\n{cmd}")), job)?;
    }
    let t = There::find(&mut c, &host)?;
    // Until here ⌃C is the end at once, also while its user is asked.
    let stop = Stop::default();
    let s = stop.clone();
    os::heeds(move || s.now());
    let work = json!({ "kind": "run", "machine": t.name, "what": command.as_deref().or(job), "cwd": cwd, "job": job });
    let told = Told::begins(Client::here(by).ok(), work, &stop);
    if let Some(j) = job {
        let asked = Instant::now();
        let r = remote::wait_for(&mut c, &t, j, command.as_deref(), cwd, limit(&a)?.unwrap_or(Duration::from_secs(86_400)), &stop);
        let r = match r { Ok(r) => r, Err(e) => { told.leaves(""); return Err(e) } };
        told.stands(&r, asked);
        if !matches!(r.state, State::Running) {
            print!("{}", r.output);
        }
        return match &r.state {
            State::Ended(s) => Ok(*s),
            State::Running => {
                eprintln!("{}", say!("任务 {} 还在运行（{}），输出在 {}/log", "job {} still runs ({}); its output is in {}/log", j, span(r.seconds as f64), r.folder));
                Ok(OVER)
            }
            State::Stopped => Err(No("none", say!("任务被停止了", "the job was stopped"))),
            State::Gone => Err(No("none", say!("任务没有留下退出码就结束了：被强行结束，或者机器重启过", "the job ended without an exit code: it was killed, or the machine restarted"))),
            State::Other(c) => Err(No("none", say!("那里已经有一个叫 {} 的任务，命令不同：{}", "there is a job {} already, with another command: {}", j, c))),
            State::None => Err(No("script", say!("没有这个任务：{}", "no such job: {}", j))),
        };
    }
    let kept = Arc::new(Mutex::new(Kept::default()));
    told.shows(&kept, &stop);
    let k = kept.clone();
    let fed = a.has("i");
    let (out, gone) = (Mutex::new(os::out().map_err(failed)?), stop.clone());
    let r = remote::run(&t, &remote::line(&command.unwrap_or_default(), cwd, fed), fed, limit(&a)?, &stop, Arc::new(move |which, b| {
        k.lock().unwrap().tail(b);
        let ok = if which == From::Out { out.lock().unwrap().write_all(b) } else { io::stderr().write_all(b) };
        // `| head` has what it wants.
        if ok.is_err() {
            gone.now();
        }
    })).map_err(failed)?;
    let by_user = stop.was_user();
    let last = kept.lock().unwrap().last();
    stop.now();
    told.ends(r.status, &last);
    if by_user {
        return Err(No("none", say!("用户在 carTerm 里停止了它", "the user stopped it in carTerm")));
    }
    Ok(if r.timed_out { OVER } else { r.status })
}
/// Whether its user has to say a word first.
pub fn allow(by: &By, host: &str, kind: &str, what: &str, detail: &str, job: Option<&str>) -> Said {
    if by.who == "person" {
        return Ok(Value::Null);
    }
    Client::here(by)?.ask("allow", json!({ "host": host, "job": job, "ask": { "kind": kind, "what": what, "detail": detail } }))
}

fn jobs(by: &By, mut a: Args) -> Did {
    let mut c = Client::here(by)?;
    let t = There::find(&mut c, &a.next().unwrap_or_default())?;
    let (s, o) = remote::says(&t, &remote::jobs(), Duration::from_secs(30)).ok_or_else(|| No("connect", t.name.clone()))?;
    if s == 255 {
        return Err(No("connect", t.name));
    }
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64());
    let all: Vec<Vec<&str>> = o.lines().map(|l| l.splitn(4, '\t').collect::<Vec<_>>()).filter(|f| f.len() == 4).collect();
    if a.has("json") {
        println!("{}", json!(all.iter().map(|f| json!({ "name": f[0], "state": if f[1].parse::<i32>().is_ok() { "ended" } else { f[1] }, "code": f[1].parse::<i32>().ok(), "started": f[2].parse::<u64>().ok(), "command": f[3] })).collect::<Vec<_>>()));
        return Ok(DONE);
    }
    let rows: Vec<Vec<String>> = all.iter().map(|f| {
        let state = match f[1] { "running" => say!("在运行", "running"), "stopped" => say!("被停止", "stopped"), "gone" => say!("中断", "gone"), n => say!("结束，退出码 {}", "ended, exit code {}", n) };
        vec![f[0].into(), state, say!("{}前", "{} ago", span(now - f[2].parse().unwrap_or(now))), f[3].into()]
    }).collect();
    if !rows.is_empty() {
        table(&[say!("任务", "JOB"), say!("状态", "STATE"), say!("开始", "STARTED"), say!("命令", "COMMAND")], &rows);
    }
    Ok(DONE)
}

// Files.

/// `machine:path`; before the first `/` there is no machine in a path.
pub fn split(s: &str) -> (&str, &str) {
    match s.split_once(':') {
        Some((h, p)) if !h.is_empty() && !h.contains(['/', '\\']) && !(cfg!(windows) && h.len() == 1) => (h, p),
        _ => ("", s),
    }
}
pub struct Files {
    pub name: String,
    pub disk: Disk,
    pub home: String,
    pub is_here: bool,
}
pub fn files(by: &By, host: &str) -> Result<Files, No> {
    // For those of this machine nobody needs to be there.
    let t = if host.is_empty() { There::here() } else { There::find_for(&mut Client::here(by)?, host, true)? };
    let (disk, home) = t.disk()?;
    Ok(Files { name: t.name.clone(), disk, home, is_here: t.is_here })
}
pub fn at(by: &By, s: &str) -> Result<(Files, String), No> {
    let (h, p) = split(s);
    let f = files(by, h)?;
    let whole = remote::whole(&f.disk, if p.is_empty() { "~" } else { p }, &f.home)?;
    Ok((f, whole))
}
fn ls(by: &By, mut a: Args) -> Did {
    let (f, path) = at(by, &a.next().unwrap_or_else(|| ".".into()))?;
    let l = f.disk.look(&path).map_err(|_| No("file", path.clone()))?;
    let name = path.rsplit('/').next().unwrap_or("").to_string();
    let mut all: Vec<(String, Look)> = if l.is_dir() { f.disk.list(&path).map_err(|e| No("none", format!("{path}: {e}")))? } else { vec![(name, l)] };
    all.retain(|(n, l)| n != "." && n != ".." && (a.has("a") || !n.starts_with('.') && !l.hidden));
    all.sort_by_key(|e| (!e.1.is_dir(), e.0.to_lowercase()));
    if a.has("json") {
        println!("{}", json!(all.iter().map(|(n, l)| json!({ "name": n, "folder": l.is_dir(), "size": l.size, "modified": l.modified, "mode": format!("{:o}", l.mode & 0o7777) })).collect::<Vec<_>>()));
    } else if a.has("l") {
        let rows: Vec<Vec<String>> = all.iter().map(|(n, l)| vec![if l.is_dir() { format!("{n}/") } else { n.clone() }, if l.is_dir() { String::new() } else { bytes(l.size) }, when(l.modified)]).collect();
        table(&[say!("名称", "NAME"), say!("大小", "SIZE"), say!("修改时间", "MODIFIED")], &rows);
    } else {
        all.iter().for_each(|(n, l)| println!("{n}{}", if l.is_dir() { "/" } else { "" }));
    }
    Ok(DONE)
}
fn bytes(n: u64) -> String {
    match n {
        0..1024 => format!("{n} B"),
        n if n < 1 << 20 => format!("{:.1} KB", n as f64 / 1024.0),
        n if n < 1 << 30 => format!("{:.1} MB", n as f64 / 1_048_576.0),
        n => format!("{:.2} GB", n as f64 / 1_073_741_824.0),
    }
}
/// As a date here; the days since 1970 by the civil calendar.
fn when(s: i64) -> String {
    let s = s + os::from_utc(s);
    let (d, t) = (s.div_euclid(86400) + 719_468, s.rem_euclid(86400));
    let (era, doe) = (d.div_euclid(146_097), d.rem_euclid(146_097));
    let y = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let doy = doe - (365 * y + y / 4 - y / 100);
    let m = (5 * doy + 2) / 153;
    let (day, month) = (doy - (153 * m + 2) / 5 + 1, if m < 10 { m + 3 } else { m - 9 });
    format!("{}-{month:02}-{day:02} {:02}:{:02}", y + era * 400 + (month <= 2) as i64, t / 3600, t / 60 % 60)
}
const PIECE: usize = 1 << 20;
fn cat(by: &By, mut a: Args) -> Did {
    if a.plain.is_empty() {
        return Err(usage(how("cat")));
    }
    let mut out = os::out().map_err(failed)?;
    while let Some(s) = a.next() {
        let (f, path) = at(by, &s)?;
        let l = f.disk.look(&path).map_err(|_| No("file", path.clone()))?;
        if l.is_dir() {
            return Err(No("isfolder", path));
        }
        let mut n = 0;
        loop {
            let b = f.disk.read(&path, n, PIECE).map_err(|e| No("none", format!("{path}: {e}")))?;
            if b.is_empty() || out.write_all(&b).is_err() {
                break;
            }
            n += b.len() as u64;
        }
    }
    Ok(DONE)
}
/// Whether it may be written there; true: one is there already.
fn may_write(by: &By, f: &Files, path: &str, force: bool, detail: &str) -> Result<bool, No> {
    let there = f.disk.look(path).ok();
    if there.as_ref().is_some_and(Look::is_dir) {
        return Err(No("isfolder", path.into()));
    }
    if there.is_some() && !force {
        return Err(No("none", say!("已经有这个文件：{}（要覆盖就加 --force）", "the file is there already: {} (--force writes over it)", path)));
    }
    if !f.is_here {
        allow(by, &f.name, if there.is_some() { "write" } else { "new" }, path, detail, None)?;
    }
    Ok(there.is_some())
}
/// The user sees in carTerm what was written where.
pub fn tells(by: &By, kind: &str, f: &Files, path: &str, detail: &str) {
    if !f.is_here {
        Told::begins(Client::here(by).ok(), json!({ "kind": kind, "machine": f.name, "what": path }), &Stop::default()).ends(0, detail);
    }
}
pub fn writes(by: &By, f: &Files, path: &str, d: &[u8], force: bool) -> Result<(), No> {
    may_write(by, f, path, force, &remote::capped(d, 2000))?;
    let one = client::alone(by, &f.name, path);
    f.disk.replace(path, d).map_err(|e| No("none", format!("{path}: {e}")))?;
    one.wrote();
    tells(by, "write", f, path, &bytes(d.len() as u64));
    Ok(())
}
fn put(by: &By, to: &str, d: &[u8], force: bool) -> Did {
    let (f, path) = at(by, to)?;
    writes(by, &f, &path, d, force).map(|()| DONE)
}
fn cp(by: &By, mut a: Args) -> Did {
    let (from, to) = (a.need("cp")?, a.need("cp")?);
    let (f, path) = at(by, &from)?;
    let l = f.disk.look(&path).map_err(|_| No("file", path.clone()))?;
    if l.is_dir() {
        return Err(No("isfolder", path));
    }
    let name = path.rsplit('/').next().unwrap_or("").to_string();
    let (t, mut its) = at(by, &to)?;
    if t.disk.look(&its).is_ok_and(|l| l.is_dir()) {
        its = format!("{}/{name}", its.trim_end_matches('/'));
    }
    may_write(by, &t, &its, a.has("force"), &format!("{}:{path}\n{}", if f.is_here { say!("本机", "this machine") } else { f.name.clone() }, bytes(l.size)))?;
    let one = client::alone(by, &t.name, &its);
    let (mut n, shows) = (0u64, io::stderr().is_terminal() && l.size > 8 << 20);
    let mut next = || {
        let b = f.disk.read(&path, n, PIECE)?;
        n += b.len() as u64;
        if shows {
            eprint!("\r{} / {} ", bytes(n), bytes(l.size));
        }
        Ok(b)
    };
    t.disk.takes(&its, l.mode & 0o777, &mut next).map_err(|e| No("none", format!("{its}: {e}")))?;
    one.wrote();
    if shows {
        eprintln!();
    }
    tells(by, "write", &t, &its, &bytes(n));
    Ok(DONE)
}
fn edit(by: &By, mut a: Args) -> Did {
    let (what, old, new) = (a.need("edit")?, a.need("edit")?, a.need("edit")?);
    let (f, path) = at(by, &what)?;
    let change = |f: &Files| remote::edited(&remote::text(&f.disk, &path)?, &old, &new, a.has("all")).map_err(|e| No("none", e));
    // Nobody is asked about a change that cannot be made.
    change(&f)?;
    let detail = remote::snippet(&old, &new);
    if !f.is_here {
        allow(by, &f.name, "edit", &path, &detail, None)?;
    }
    let one = client::alone(by, &f.name, &path);
    let (s, n) = change(&f)?;
    f.disk.replace(&path, s.as_bytes()).map_err(|e| No("none", format!("{path}: {e}")))?;
    one.wrote();
    tells(by, "edit", &f, &path, &detail);
    println!("{}", say!("替换了 {} 处", "{} replaced", n));
    Ok(DONE)
}
/// In the window of a carTerm: of this machine, or of another one of the network.
pub fn show_there(by: &By, host: &str, path: &str, mut a: Value) -> Said {
    let mut c = Client::here(by)?;
    let s = c.ask("state", Value::Null)?;
    let mut to = host.to_string();
    if s["desk"] != true {
        let id = s["services"].as_array().into_iter().flatten().find(|o| o["desk"] == true).and_then(|o| o["id"].as_str()).ok_or(no("desk"))?;
        // What is this machine here, is another one there.
        if to.is_empty() {
            to = s["id"].as_str().unwrap_or("").into();
        }
        c = c.through(id)?;
    }
    (a["host"], a["path"]) = (to.into(), path.into());
    c.ask("show", a)
}
fn show(by: &By, mut a: Args) -> Did {
    let what = a.need("show")?;
    let (h, p) = split(&what);
    // From where this runs; there carTerm finds it by itself.
    let p = if h.is_empty() { remote::whole(&Disk::Here, p, &crate::tailscale::home())? } else { p.to_string() };
    show_there(by, h, &p, json!({ "edit": a.has("edit") })).map(|_| DONE)
}

// Scripts (§24.6).

fn scripts(by: &By, mut a: Args) -> Did {
    match (a.next().as_deref().unwrap_or("list"), a.next(), a.next()) {
        ("list", None, _) => {
            let v = Client::here(by)?.ask("scripts", Value::Null)?;
            let all = v["list"].as_array().cloned().unwrap_or_default();
            if a.has("json") {
                println!("{}", v["list"]);
                return Ok(DONE);
            }
            if all.is_empty() {
                println!("{}", say!("没有脚本。写好的 .lua 文件放进 {}", "There are no scripts. Put .lua files into {}", v["folder"].as_str().unwrap_or("")));
                return Ok(DONE);
            }
            let rows: Vec<Vec<String>> = all.iter().map(|s| {
                let state = match s["state"].as_str() { Some("new") => say!("等用户在设置里允许", "waits for its user to allow it in the settings"), Some("off") => say!("停用", "off"), _ => say!("在运行", "runs") };
                let commands = s["commands"].as_array().into_iter().flatten().filter_map(Value::as_str).collect::<Vec<_>>().join(&say!("、", ", "));
                vec![s["file"].as_str().unwrap_or("").into(), state, commands, s["error"].as_str().unwrap_or("").into()]
            }).collect();
            table(&[say!("脚本", "SCRIPT"), say!("状态", "STATE"), say!("命令", "COMMANDS"), say!("最近的错误", "LAST ERROR")], &rows);
            Ok(DONE)
        }
        ("run", Some(name), text) => Client::here(by)?.ask("script", json!({ "do": "run", "command": name, "tab": by.tab, "text": text })).map(|_| DONE),
        ("check", Some(file), None) => {
            let whole = remote::whole(&Disk::Here, &file, &crate::tailscale::home())?;
            let text = std::fs::read_to_string(os::own(&whole)).map_err(|e| No("file", format!("{file}（{e}）")))?;
            lua::check(file.rsplit(['/', '\\']).next().unwrap_or(""), &text).map(|()| DONE).map_err(|e| No("none", e))
        }
        ("log", None, _) => {
            let (mut c, mut from) = (Client::here(by)?, 0);
            loop {
                let v = c.ask("script", json!({ "do": "log", "from": from }))?;
                for l in v["list"].as_array().into_iter().flatten() {
                    println!("{}  {}  {}", when(l["at"].as_i64().unwrap_or(0)), l["file"].as_str().unwrap_or(""), l["text"].as_str().unwrap_or(""));
                }
                from = v["next"].as_u64().unwrap_or(0);
                if !a.has("f") {
                    return Ok(DONE);
                }
                thread::sleep(Duration::from_millis(500));
            }
        }
        _ => Err(usage(how("script"))),
    }
}

// For other programs.

const SKILL: &str = include_str!("skill.md");
fn skill(a: &Args) -> Did {
    let Some(to) = a.get("install") else {
        print!("{SKILL}");
        return Ok(DONE);
    };
    let home = crate::tailscale::home();
    let dir = match to {
        "pi" => format!("{home}/.pi/agent/skills/carterm"),
        "agents" => format!("{home}/.agents/skills/carterm"),
        "claude" => format!("{home}/.claude/skills/carterm"),
        _ => return Err(usage(how("skill"))),
    };
    std::fs::create_dir_all(os::own(&dir)).and_then(|()| std::fs::write(os::own(&format!("{dir}/SKILL.md")), SKILL)).map_err(failed)?;
    println!("{dir}/SKILL.md");
    Ok(DONE)
}
fn completion(shell: &str) -> Did {
    println!("{}", match shell {
        "zsh" => "#compdef carterm\n_carterm() { local -a l; l=(\"${(@f)$(carterm complete \"${(@)words[2,CURRENT]}\" 2>/dev/null)}\"); [[ -n $l ]] && compadd -Q -S '' -- $l || _files }\ncompdef _carterm carterm",
        "bash" => "_carterm() { local IFS=$'\\n'; COMPREPLY=($(carterm complete \"${COMP_WORDS[@]:1:COMP_CWORD}\" 2>/dev/null)); }\ncomplete -o default -F _carterm carterm",
        "fish" => "complete -c carterm -a '(carterm complete (commandline -opc)[2..-1] (commandline -ct) 2>/dev/null)'",
        "powershell" => "Register-ArgumentCompleter -Native -CommandName carterm -ScriptBlock { param($w, $ast, $at) $l = @($ast.CommandElements | Select-Object -Skip 1 | ForEach-Object { \"$_\" }); if ($w -eq '') { $l += '\"\"' }; carterm complete @l 2>$null | ForEach-Object { [System.Management.Automation.CompletionResult]::new($_) } }",
        _ => return Err(usage(how("completion"))),
    });
    Ok(DONE)
}
/// What may stand in place of the last of them.
fn complete(words: &[&str]) {
    let (last, before) = words.split_last().map_or(("", &[][..]), |(l, b)| (l.trim_matches('"'), b));
    let fits = |l: Vec<String>| l.iter().filter(|w| w.to_lowercase().starts_with(&last.to_lowercase())).for_each(|w| println!("{w}"));
    if before.contains(&"--") {
        return;
    }
    let Some(c) = before.first() else {
        let more = if cfg!(target_os = "macos") { &[][..] } else { &["pair", "update", "remove"][..] };
        return fits(GROUPS.iter().flat_map(|g| g.1).map(|c| c.0).chain(more.iter().copied()).map(String::from).collect());
    };
    let Some(c) = command(c) else { return };
    if last.starts_with('-') {
        return fits(c.3.iter().filter_map(|o| o.0.split(' ').next()).map(String::from).collect());
    }
    let by = By { who: "person".into(), ..By::default() };
    let machines = || -> Vec<String> {
        let v = Client::here(&by).and_then(|mut c| c.ask("hosts", Value::Null)).unwrap_or_default();
        v["machines"].as_array().into_iter().flatten().filter_map(|m| m["name"].as_str()).map(String::from).collect()
    };
    match c.0 {
        "watch" => fits(crate::events::ALL_OF_THEM.map(String::from).into()),
        "open" | "run" | "jobs" if before.len() == 1 => fits(machines()),
        "ls" | "cat" | "put" | "cp" | "edit" | "show" if !last.contains(['/', ':', '.', '~']) => fits(machines().into_iter().map(|m| m + ":").collect()),
        "read" | "wait" | "select" | "rename" | "close" | "send" if before.len() == 1 => {
            let v = Client::here(&by).and_then(|mut c| c.ask("tabs", Value::Null)).unwrap_or_default();
            fits(v.as_array().into_iter().flatten().filter_map(|r| r["id"].as_str()).map(|i| i.chars().take(8).collect::<String>().to_lowercase()).collect());
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(c: &str, l: &[&str]) -> Result<Args, No> {
        Args::of(command(c).unwrap(), l)
    }

    #[test]
    fn command_lines() {
        let a = args("open", &["pc", "--cwd", "~/a b", "--wait", "--", "make", "-j", "8", "a b"]).unwrap();
        assert_eq!((a.plain.len(), a.get("cwd"), a.has("wait"), line(a.rest.as_deref().unwrap()).unwrap()), (1, Some("~/a b"), true, "make -j 8 'a b'".into()));
        assert_eq!(line(&["a | b".into()]).unwrap(), "a | b");
        let a = args("wait", &["--quiet", "x"]).unwrap();
        assert_eq!((a.plain.len(), a.number("quiet").unwrap()), (1, None));
        assert_eq!(args("wait", &["--quiet", "5", "x"]).unwrap().number("quiet").unwrap(), Some(5.0));
        assert_eq!(args("read", &["--timeout=9", "-n", "3"]).unwrap().number("n").unwrap(), Some(3.0));
        assert!(args("read", &["--nothing"]).is_err() && args("read", &["-n"]).is_err());
        let mut a = args("send", &["t", "--enter", "--key", "esc", "--key", "up"]).unwrap();
        assert_eq!((a.next().unwrap(), a.flags["key"].len(), a.has("enter")), ("t".into(), 2, true));
        assert_eq!(args("send", &["t", "--", "-la"]).unwrap().plain, ["t", "-la"]);
    }
    #[test]
    fn places() {
        assert_eq!((split("pc:~/a"), split("./a:b"), split("/a:b"), split("a")), (("pc", "~/a"), ("", "./a:b"), ("", "/a:b"), ("", "a")));
        assert_eq!((when(-os::from_utc(0)), when(1_767_312_000 - os::from_utc(1_767_312_000))), ("1970-01-01 00:00".into(), "2026-01-02 00:00".into()));
        assert_eq!((wide("中a"), cut("中文字", 5), cut("abc", 5)), (3, "中文…".into(), "abc".into()));
    }
}
