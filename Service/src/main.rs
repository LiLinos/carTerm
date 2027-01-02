//! carterm-service (technical-design.md §23): has the programs of carTerm's terminals, so that
//! they go on without it. carTerm starts it with a listening Unix socket as descriptor 3.
#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
mod afar;
mod api;
#[cfg(unix)]
mod at;
mod away;
#[cfg_attr(windows, path = "windows/boot.rs")]
mod boot;
mod cli;
mod client;
mod colour;
mod consent;
mod core;
mod devices;
mod doors;
mod downlink;
mod events;
mod files;
mod git;
mod here;
mod http;
mod input;
mod jsonc;
mod link;
mod links;
mod list;
mod lua;
mod machines;
mod macs;
mod mcp;
mod marks;
mod mesh;
#[cfg_attr(target_os = "macos", path = "mac.rs")]
#[cfg_attr(target_os = "linux", path = "linux.rs")]
#[cfg_attr(windows, path = "windows/os.rs")]
mod os;
mod own;
#[cfg_attr(windows, path = "windows/pdf.rs")]
mod pdf;
mod peer;
mod pictures;
#[cfg(not(target_os = "macos"))]
mod plain;
mod procs;
#[cfg_attr(windows, path = "windows/console.rs")]
mod pty;
mod qr;
mod remote;
#[cfg_attr(windows, path = "windows/resume.rs")]
mod resume;
mod said;
mod scripts;
#[cfg_attr(windows, path = "windows/session.rs")]
mod session;
mod settings;
mod setup;
mod sftp;
mod sftpd;
mod shell;
mod status;
mod sys;
mod tailscale;
mod term;
#[cfg(unix)]
mod unix;
mod web;
mod wire;
mod works;
#[cfg_attr(windows, path = "windows/desktop.rs")]
mod wsl;
#[cfg(windows)]
#[path = "windows/keys.rs"]
mod keys;
#[cfg(windows)]
#[path = "windows/mux.rs"]
mod mux;
#[cfg(windows)]
#[path = "windows/ssh.rs"]
mod ssh;
#[cfg(windows)]
#[path = "windows/win.rs"]
mod win;

use crate::core::Core;
use os::{UnixStream, is_ours, log};
use pty::Pty;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, OnceLock};
use std::thread;
use std::time::Duration;
use term::{Line, Now, Service, Term};
use wire::{Ask, Frame, Incoming, Tell};

static ALL: OnceLock<Arc<Service>> = OnceLock::new();
/// Connections, whatever they are for.
static LINES: AtomicUsize = AtomicUsize::new(0);
/// The file of our socket.
static PLACE: OnceLock<PathBuf> = OnceLock::new();

/// On a system where carTerm, or our own command, has given us the socket and everybody can be
/// told by a signal to end.
#[cfg(unix)]
mod start {
    use super::*;
    use std::ffi::c_int;
    use std::os::fd::FromRawFd;
    use std::os::unix::net::UnixListener;
    use std::sync::atomic::AtomicI32;

    pub const LISTENER: c_int = 3;
    /// Where `note` writes which signal came.
    static TOLD: AtomicI32 = AtomicI32::new(-1);
    extern "C" fn note(n: c_int) {
        // SAFETY: one byte, and nothing that a signal handler may not do.
        unsafe { libc::write(TOLD.load(SeqCst), [n as u8].as_ptr().cast(), 1) };
    }

    /// Before there are other threads.
    pub fn listener(all: &'static Arc<Service>) -> UnixListener {
        // SAFETY: before there are other threads; the lists are filled in here.
        let told = unsafe {
            // Not to keep a volume from being ejected.
            libc::chdir(c"/".as_ptr());
            libc::fcntl(LISTENER, libc::F_SETFD, libc::FD_CLOEXEC);
            let mut ends = [-1; 2];
            libc::pipe(ends.as_mut_ptr());
            ends.iter().for_each(|e| _ = libc::fcntl(*e, libc::F_SETFD, libc::FD_CLOEXEC));
            TOLD.store(ends[1], SeqCst);
            // Handled, not blocked: whatever we start inherits what is blocked, and then cannot be
            // told to end (the way to the page was lost that way, §21.5).
            let mut a: libc::sigaction = std::mem::zeroed();
            a.sa_sigaction = note as extern "C" fn(c_int) as usize;
            a.sa_flags = libc::SA_RESTART;
            for n in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
                libc::sigaction(n, &a, std::ptr::null_mut());
            }
            let mut none = std::mem::zeroed();
            libc::sigemptyset(&mut none);
            libc::pthread_sigmask(libc::SIG_SETMASK, &none, std::ptr::null_mut());
            ends[0]
        };
        thread::spawn(move || {
            let mut n = 0u8;
            // SAFETY: room for one byte.
            while unsafe { libc::read(told, (&raw mut n).cast(), 1) } != 1 {}
            log(&format!("told to end by signal {n}"), false);
            all.all().iter().for_each(|t| _ = t.close());
            end();
        });
        // SAFETY: given to us, and to nobody else.
        let l = unsafe { UnixListener::from_raw_fd(LISTENER) };
        if let Some(p) = l.local_addr().ok().as_ref().and_then(|a| a.as_pathname()) {
            let _ = PLACE.set(p.into());
        }
        l
    }
    pub fn next(l: &UnixListener) -> std::io::Result<UnixStream> {
        os::readable(LISTENER, -1);
        // No program starts meanwhile: it would have the connection too.
        pty::alone(|| l.accept()).map(|s| s.0)
    }
}
/// On Windows it makes its own; only one of a user can.
#[cfg(windows)]
mod start {
    use super::*;
    use os::UnixListener;

    pub fn listener(_: &'static Arc<Service>) -> UnixListener {
        let p = PLACE.get_or_init(|| shell::folder().join("service"));
        let _ = std::fs::create_dir_all(p.parent().expect("has one"));
        // Not to keep a folder from being removed.
        let _ = std::env::set_current_dir(tailscale::home());
        os::heeds_ctrl_c();
        static ONE: OnceLock<std::fs::File> = OnceLock::new();
        let one = std::fs::File::create(p.with_extension("lock")).expect("a file of ours");
        let follows = std::env::args().skip_while(|a| a != "--resume").nth(1);
        match &follows {
            // The version before goes as soon as we have what it had.
            Some(n) => {
                if resume::take(n).and_then(|()| one.lock()).is_err() {
                    std::process::exit(1);
                }
            }
            None => {
                if one.try_lock().is_err() {
                    std::process::exit(0);
                }
            }
        }
        let _ = ONE.set(one);
        os::log_to(&p.with_extension("log"));
        let _ = std::fs::remove_file(p);
        UnixListener::bind(p).expect("a socket")
    }
    pub fn next(l: &UnixListener) -> std::io::Result<UnixStream> {
        l.comes();
        pty::alone(|| l.accept())
    }
}

fn main() {
    // What ssh asks (`ssh.rs`).
    #[cfg(windows)]
    if let Ok(token) = std::env::var(ssh::ASKS) {
        session::asks(&token);
    }
    let args: Vec<String> = std::env::args().collect();
    let args: Vec<&str> = args.iter().skip(1).map(String::as_str).collect();
    // Where it is installed by itself (§23.12).
    #[cfg(unix)]
    if setup::is_called() {
        setup::run(&args);
    }
    #[cfg(windows)]
    if let ["carterm", rest @ ..] = &args[..] {
        os::to_terminal();
        setup::run(rest);
    }
    if args == ["--build"] {
        return println!("{}", wire::BUILD);
    }
    // On a server: what carTerm and its ssh sessions run (§23.7).
    if args.first().is_some_and(|a| !a.starts_with('-')) {
        shell::run(&args);
    }
    std::panic::set_hook(Box::new(|p| log(&format!("broken: {p}"), true)));
    let all = ALL.get_or_init(Default::default);
    let listener = start::listener(all);
    pty::have_more_files();
    #[cfg(unix)]
    if let ["--resume", fd, size] = args[..] {
        resume::restore(fd.parse().expect("a number"), size.parse().expect("a number"), all);
    }
    #[cfg(windows)]
    {
        resume::restore(all);
        keys::listen();
    }
    if let Some(p) = PLACE.get() {
        link::link().begin(p.clone());
        web::web().begin(p.with_extension("json"));
        scripts::begin();
    }
    #[cfg(unix)]
    setup::is_called_so(true);
    log(&format!("build {} runs, {} terminals", wire::BUILD, all.all().len()), false);
    // carTerm connects right after it started us; if it does not, it is gone.
    thread::spawn(|| {
        thread::sleep(Duration::from_secs(10));
        done();
    });
    loop {
        match start::next(&listener) {
            Ok(s) if is_ours(&s) => {
                LINES.fetch_add(1, SeqCst);
                thread::spawn(move || {
                    serve(s, all, None);
                    LINES.fetch_sub(1, SeqCst);
                    done();
                });
            }
            Ok(_) => {}
            // No descriptor left, perhaps.
            Err(_) => thread::sleep(Duration::from_millis(100)),
        }
    }
}

fn is_idle() -> bool {
    // The scripts end with the service, not the other way round.
    LINES.load(SeqCst) == scripts::is_served() as usize && !web::web().stays() && ALL.get().is_some_and(|a| a.terms.lock().unwrap().is_empty())
}

/// Something is over: with no terminal and no connection for a second, all is.
pub fn done() {
    if is_idle() {
        thread::spawn(|| {
            thread::sleep(Duration::from_secs(1));
            if is_idle() {
                end();
            }
        });
    }
}

/// Ends all there is; `removes`: and takes away what is ours on this computer.
pub fn quit(removes: bool) -> ! {
    let all = ALL.get_or_init(Default::default);
    web::web().quit();
    all.all().iter().for_each(|t| _ = t.close());
    // Those that do not go are ended after a second.
    for _ in 0..30 {
        if all.all().iter().all(|t| t.now.lock().unwrap().ended.is_some()) {
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }
    if removes {
        setup::take_away();
    }
    end()
}
fn end() -> ! {
    #[cfg(windows)]
    ssh::over();
    if let Some(p) = PLACE.get() {
        let _ = std::fs::remove_file(p);
    }
    std::process::exit(0)
}

/// One connection, until it goes.
/// `from_id`: who is on it, if it comes from another machine.
fn serve(socket: UnixStream, all: &'static Arc<Service>, mut from_id: Option<String>) {
    let Ok(copy) = socket.try_clone() else { return };
    let mut from = Incoming::new(copy);
    let line = Line::new(socket);
    let s = &line.socket;
    let _ = wire::tell(s, &Tell::Hello { version: wire::VERSION, build: wire::BUILD, id: own::id(), system: std::env::consts::OS }, None);
    let mut mine: Option<Arc<Term>> = None;
    // It only asks what programs ask.
    let mut is_api = false;
    // Connections that whoever has asked uses for as long as this lasts.
    #[cfg(windows)]
    let mut leads = vec![];
    while let Some(f) = from.frame() {
        let j = match (f, &mine) {
            (Frame::Json(j), _) => j,
            // From another machine (`at.rs`), where nobody has its descriptor.
            (Frame::Bytes(b), Some(t)) => {
                t.now.lock().unwrap().core.news().bell = false;
                t.pty.typed(&b);
                continue;
            }
            _ => break,
        };
        let failed = |why: String| _ = wire::tell(s, &Tell::Failed { why }, None);
        let ask = match serde_json::from_slice(&j) {
            Ok(a) => a,
            // Of a carTerm that is newer.
            Err(e) => {
                failed(e.to_string());
                continue;
            }
        };
        match (ask, &mine) {
            (Ask::Api(a), None) => {
                if !std::mem::replace(&mut is_api, true) {
                    api::LINES.fetch_add(1, SeqCst);
                }
                api::asked(&line, a);
            }
            // carTerm on this Mac; what it was asked; what its user has said.
            (Ask::Desk { said }, None) if from_id.is_none() => api::desk(&line, said),
            (Ask::Answer { n, v }, None) => api::answered(n, v),
            (Ask::Answered { id, n }, None) => consent::answer(&id, n),
            (Ask::StopWork { id }, None) => _ = works::stop(&id),
            (Ask::Script(v), None) => match &from_id {
                Some(id) => scripts::comes(id, &v.into()),
                None => { let l = line.clone(); scripts::ui(&v.into(), move |a| _ = l.json(&a)) }
            },
            // To another service of the network, which whoever is on this line talks to from now on.
            (Ask::Through { to }, None) if from_id.is_none() => {
                if let Err(e) = mesh::through(&to, &line, &mut from) {
                    failed(e.to_string());
                    continue;
                }
                break;
            }
            // One that cannot be reached from here has come by itself, for that.
            (Ask::Backs { ticket }, None) => {
                mesh::backs(&ticket, &line, &mut from);
                break;
            }
            (Ask::Open { id, argv, mut env, cwd, size, far, host }, None) => match { api::environment(&id, &mut env); Pty::start(argv, cwd, env, size) } {
                Ok(pty) => {
                    let t = Term::new(id, host, pty, term::milliseconds(), Now::new(Core::new(size), size));
                    all.add(&t);
                    if far {
                        line.is_far();
                    }
                    t.open(&line, all);
                    mine = Some(t);
                }
                Err(e) => failed(e.to_string()),
            },
            (Ask::Attach { id, want, since, size, far, tells }, None) => {
                if far {
                    line.is_far();
                }
                let t = all.term(&id);
                if let (Some(t), Some(z)) = (&t, size) {
                    t.resize(z);
                }
                match t {
                    Some(t) if t.attach(&line, want, since, far, all) => {
                        if tells {
                            t.tells(&line);
                        }
                        mine = Some(t);
                    }
                    _ => failed("no such terminal".into()),
                }
            }
            (Ask::New { id, host, command, cwd, size }, None) => {
                let started = web::web().away.starts(&id, host.as_deref(), command.as_deref(), cwd, size);
                let _ = wire::tell(s, &if started { Tell::Done } else { Tell::Failed { why: "it does not start".into() } }, None);
            }
            (Ask::Run { words }, None) => {
                if let Err(e) = afar::here(&words, &line, &mut from) {
                    failed(e.to_string());
                }
                break;
            }
            (Ask::Reach { at }, None) => {
                if let Err(e) = afar::reach(&at, &line, &mut from) {
                    failed(e.to_string());
                }
                break;
            }
            (Ask::Passed { said }, None) => _ = line.json(&Tell::Passed { said: web::web().away.passed(&said) }),
            (Ask::Watch, None) => afar::watches(&line, all),
            (Ask::List, None) => _ = line.json(&all.listed()),
            #[cfg(unix)]
            (Ask::Take { id, size, look }, None) => {
                let (Some(master), Some(Frame::Bytes(shown))) = (from.fds.pop_front(), from.frame()) else { break };
                let mut core = Core::new(size);
                core.write(&shown);
                core.answers();
                let mut now = Now::new(core, size);
                now.leave(0, look);
                let t = Term::new(id, None, Pty::taken(master), term::milliseconds(), now);
                all.add(&t);
                t.begin(all);
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Left, None) => {
                let ids = all.all().iter().filter(|t| { let n = t.now.lock().unwrap(); n.line.is_none() && !n.closed }).map(|t| t.id.clone()).collect();
                let _ = wire::tell(s, &Tell::Left { ids, away: web::web().away.changes() }, None);
            }
            (Ask::End { ids }, None) => {
                let mut changed = false;
                for i in &ids {
                    if web::web().away.shuts(i, true) {
                        changed = true;
                    } else if let Some(t) = all.term(i) {
                        let host = t.host.clone();
                        if !t.close() {
                            all.forget(&t);
                        }
                        if let Some(h) = host {
                            away::Away::end_on_host(&h, i);
                        }
                    }
                }
                if changed {
                    web::web().tabs_changed();
                }
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Rename { id, name }, None) => {
                let mut changed = web::web().away.names(&id, &name);
                if let Some(t) = all.term(&id) {
                    t.rename(&name);
                    changed = true;
                }
                if changed {
                    web::web().tabs_changed();
                }
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Seen { id }, None) => {
                if let Some(t) = all.term(&id) {
                    t.seen();
                    web::web().tabs_changed();
                }
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Loosen { id }, None) => {
                let mut changed = web::web().away.loosen(&id);
                if let Some(t) = all.term(&id) {
                    t.loosen();
                    changed = true;
                }
                if changed {
                    web::web().tabs_changed();
                }
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Quit, None) => {
                let _ = wire::tell(s, &Tell::Done, None);
                thread::spawn(|| quit(false));
            }
            (Ask::Update { path, far }, None) => {
                // Not under the hands of another carTerm.
                if !far && LINES.load(SeqCst).saturating_sub(api::LINES.load(SeqCst)) > 1 {
                    failed("in use".into());
                    continue;
                }
                let e = resume::become_version(&path, all);
                log(&format!("no other version: {e}"), true);
                failed(e.to_string());
            }
            (Ask::Web(config), None) => {
                web::web().app(&line, config, &mut from);
                break;
            }
            (Ask::Page { page, tailscale, env, shell, machines }, None) => {
                web::web().serve(page, tailscale, env, *shell, machines);
                let _ = wire::tell(s, &web::web().stands(), None);
            }
            (Ask::PageOff, None) => {
                web::web().quit();
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::PageState, None) => _ = wire::tell(s, &web::web().stands(), None),
            (Ask::PageCode { digits }, None) => {
                web::web().show(digits);
                let _ = wire::tell(s, &web::web().stands(), None);
            }
            (Ask::PageDrop { device }, None) => {
                web::web().part_with(&device);
                let _ = wire::tell(s, &web::web().stands(), None);
            }
            (Ask::PageLeave { mac }, None) => {
                web::web().without(&mac);
                let _ = wire::tell(s, &Tell::Done, None);
            }
            (Ask::Me { id, name, mark, version }, None) => {
                mesh::is_version(version);
                link::link().me(&id, &name, &mark);
                let _ = line.json(&link::link().told(false));
            }
            (Ask::Members { watch: true, .. }, None) => mesh::watch(&line),
            (Ask::Members { records, .. }, None) => _ = line.json(&mesh::told(records)),
            (Ask::Keeps { tabs }, None) => {
                mesh::keeps(tabs);
                let _ = line.json(&Tell::Done);
            }
            #[cfg(unix)]
            (Ask::Pass { url, fresh }, None) if from_id.is_none() => match mesh::member_pass(&url, fresh) {
                Ok(pass) => _ = line.json(&serde_json::json!({ "t": "pass", "pass": pass })),
                Err(e) => failed(e.to_string()),
            },
            (Ask::Adopt { tab, from, its, cols, rows, light, text }, None) => match web::web().away.take_over(Some(tab), &from, its, cols.zip(rows), own::built().look(None, light), &text) {
                Ok(()) => _ = line.json(&Tell::Done),
                Err(why) => _ = line.json(&Tell::Failed { why: why.into() }),
            },
            // Only for a service of the network.
            (Ask::Give { id }, None) => match from_id.as_ref().filter(|f| link::link().members().iter().any(|m| m.service && m.id == **f)).and_then(|_| web::web().away.given(&id)) {
                Some((mut said, picture)) => {
                    said["length"] = picture.len().into();
                    let _ = line.json(&said);
                    if !picture.is_empty() {
                        line.bytes(&picture);
                    }
                }
                None => _ = line.json(&Tell::Failed { why: "no such tab".into() }),
            },
            (Ask::Admit { key, service, id, again, .. }, None) if service && !again && link::link().was_taken_out(&id, &key) => failed("taken out".into()),
            (Ask::Admit { key, service, id, name, .. }, None) => match link::link().admit(&key, service, &id, &name) {
                Ok(()) => _ = line.json(&link::link().told(true)),
                Err(e) => failed(e.to_string()),
            },
            (Ask::Join { records }, None) => match link::link().join(records) {
                // With all that is known here: whoever brought those takes these back, where the
                // two have no line yet and so do not know each other's addresses (§23.14).
                Ok(()) => _ = line.json(&link::link().told(true)),
                Err(why) => failed(why.into()),
            },
            (Ask::Expel { key, keep }, None) => match link::link().remove(&key, keep) {
                Ok(()) => _ = line.json(&link::link().told(false)),
                Err(e) => failed(e.to_string()),
            },
            (Ask::Meet(h), None) => mesh::met(&line, from_id.as_deref(), *h),
            (Ask::Machines(a), None) => _ = line.json(&machines::asked(a)),
            (Ask::From { id }, None) => from_id = Some(id),
            #[cfg(windows)]
            (Ask::Question { login, text }, None) => _ = wire::tell(s, &Tell::Answer { text: ssh::asked(&login, &text) }, None),
            #[cfg(windows)]
            (Ask::Lead { machine, n }, None) => match ssh::lead(&machine, n, None) {
                Ok((l, new)) => {
                    let _ = wire::tell(s, &Tell::Led { control: l.control.to_string_lossy().into_owned(), new }, None);
                    leads.push(l);
                }
                Err(e) => failed(e.to_string()),
            },
            (Ask::Size(z), Some(t)) => t.resize(z),
            (Ask::Leave { seen, look }, Some(t)) => {
                t.now.lock().unwrap().leave(seen, look);
                t.left_by(&line);
                // Whoever still sends to it goes on.
                let _ = s.shutdown(std::net::Shutdown::Both);
            }
            (Ask::Close, Some(t)) => _ = t.close(),
            (Ask::Bound, Some(t)) => t.now.lock().unwrap().bound = true,
            _ => failed("not here".into()),
        }
    }
    api::over(&line);
    if is_api {
        api::LINES.fetch_sub(1, SeqCst);
    }
    if let Some(t) = mine {
        t.left_by(&line);
    }
}
