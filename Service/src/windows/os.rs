//! What only Windows does so (technical-design.md §23.13); `linux.rs`, `mac.rs` and `unix.rs`
//! have the same for the others.
use crate::win::*;
use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::fs::{DirBuilder, File, Metadata, OpenOptions};
use std::io::{self, Read, Write};
use std::mem::{size_of, zeroed};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, Shutdown, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::ops::Deref;
use std::os::windows::ffi::OsStringExt;
use std::os::windows::fs::{FileExt as _, MetadataExt as _, OpenOptionsExt as _};
use std::os::windows::io::{AsHandle, AsRawHandle, AsRawSocket, FromRawSocket, RawSocket};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdout, Command, Stdio};
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub use crate::plain::{Regex, sha1, sha256};
pub use std::os::windows::io::{BorrowedHandle as BorrowedFd, OwnedHandle as OwnedFd};

/// The service has nobody that would read what it says.
static LOG: OnceLock<File> = OnceLock::new();
/// It goes on from one to the next: why the last one broke stands there.
pub fn log_to(file: &Path) {
    let is_long = std::fs::metadata(file).is_ok_and(|m| m.len() > 256 << 10);
    if let Ok(f) = OpenOptions::new().create(true).write(true).append(!is_long).truncate(is_long).open(file) {
        let _ = LOG.set(f);
    }
}
pub fn log(s: &str, bad: bool) {
    let l = format!("{} {}{s}\n", crate::term::milliseconds() / 1000, if bad { "! " } else { "" });
    let _ = match LOG.get() { Some(mut f) => f.write_all(l.as_bytes()), None => io::stderr().write_all(l.as_bytes()) };
}
pub fn random(b: &mut [u8]) {
    // SAFETY: room for as much; 2: by what the system itself uses.
    let r = unsafe { BCryptGenRandom(null_mut(), b.as_mut_ptr(), b.len() as u32, 2) };
    assert_eq!(r, 0, "random numbers");
}
/// With `/`, as ssh wants it too.
pub fn home() -> String {
    std::env::var("USERPROFILE").unwrap_or("C:/".into()).replace('\\', "/")
}
/// Where all of ours is.
pub fn ours() -> PathBuf {
    std::env::var_os("LOCALAPPDATA").map_or_else(|| PathBuf::from(home()).join("AppData/Local"), PathBuf::from).join("carTerm")
}
pub fn hostname() -> String {
    std::env::var("COMPUTERNAME").unwrap_or_default().to_lowercase()
}
/// Not for our sake.
pub fn is_plugged_in() -> bool {
    false
}
pub fn stay_awake(_: bool) {}

// Files. The page has paths as every other system has them, and as Windows' own SFTP server
// does: `/C:/Users/me`; `/` has the drives in it.

pub fn own(path: &str) -> PathBuf {
    let p = path.trim_start_matches('/');
    let (first, rest) = p.split_once('/').unwrap_or((p, ""));
    // Of a drive the folder it begins with, not where somebody was last.
    let b = if is_drive(first) { format!("{first}\\{rest}") } else { format!(r"\\{first}\{rest}") };
    b.replace('/', "\\").into()
}
pub fn said(path: &Path) -> String {
    let p = path.to_string_lossy();
    // Asked for the real one, Windows gives it with that before it.
    let p = p.strip_prefix(r"\\?\UNC\").or(p.strip_prefix(r"\\?\")).or(p.strip_prefix(r"\\")).unwrap_or(&p);
    format!("/{}", p.replace('\\', "/").trim_end_matches('/'))
}
fn is_drive(s: &str) -> bool {
    matches!(s.as_bytes(), [d, b':'] if d.is_ascii_alphabetic())
}
/// What is in `/`.
pub fn drives() -> Vec<String> {
    // SAFETY: plain call.
    let has = unsafe { GetLogicalDrives() };
    (0..26u8).filter(|i| has >> i & 1 == 1).map(|i| format!("{}:", (b'A' + i) as char)).collect()
}
/// Opened to be written, and left as it is: only that tells.
pub fn may_write(path: &str) -> bool {
    OpenOptions::new().write(true).open(own(path)).is_ok()
}
pub fn rights(m: &Metadata) -> (u32, u32, u32) {
    // Read-only, hidden, of the system.
    (m.file_attributes() & 7, 0, 0)
}
/// Itself, not what it leads to.
pub fn is_hidden(e: &std::fs::DirEntry) -> bool {
    e.metadata().is_ok_and(|m| m.file_attributes() & 2 != 0)
}
pub fn names(_: &Path, _: &Metadata) -> u64 {
    1
}
/// `rename` sees to that.
pub fn inherit(_: &str, _: &Path) -> bool {
    true
}
pub fn rename(new: &Path, old: &str) -> io::Result<()> {
    // SAFETY: both end with a zero. 2: who may do what is the old one's, if that can be.
    let done = unsafe { ReplaceFileW(wide(own(old)).as_ptr(), wide(new).as_ptr(), null(), 2, null_mut(), null_mut()) };
    if done != 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}
pub fn permit(_: &Path, _: u32) -> io::Result<()> {
    Err(io::Error::new(io::ErrorKind::Unsupported, "Windows has no such rights"))
}
/// Open as far as it takes to say when it was changed: that much of a folder too.
pub fn touched(p: &Path) -> io::Result<File> {
    OpenOptions::new().access_mode(0x100).custom_flags(0x0200_0000).open(p)
}
pub fn leads(to: &str, at: &Path) -> io::Result<()> {
    let to = if to.starts_with('/') { own(to) } else { to.replace('/', "\\").into() };
    let is_dir = at.parent().is_some_and(|d| d.join(&to).is_dir());
    if is_dir { std::os::windows::fs::symlink_dir(to, at) } else { std::os::windows::fs::symlink_file(to, at) }
}
/// A file goes, or a folder with all in it. What still runs can only go out of the way: `later`.
pub fn remove(p: &Path) {
    if p.is_dir() {
        std::fs::read_dir(p).into_iter().flatten().flatten().for_each(|e| remove(&e.path()));
        let _ = std::fs::remove_dir(p);
    } else if std::fs::remove_file(p).is_err() && p.exists() {
        // On the same drive, or it could not be moved there.
        let _ = std::fs::create_dir_all(away());
        let _ = std::fs::rename(p, away().join(crate::sys::hex(&crate::sys::random::<8>())));
    }
}
fn away() -> PathBuf {
    ours().with_file_name("Temp").join(format!("carterm-{}", std::process::id()))
}
/// What went out of the way goes once it runs no more, for which nobody waits.
pub fn later() {
    if away().exists() {
        let d = away().to_string_lossy().into_owned();
        let _ = helper("cmd").raw_arg(format!(r#"/d /c "for /l %i in (1,1,60) do @(ping -n 2 127.0.0.1 >nul & rd /s /q "{d}" 2>nul & if not exist "{d}" exit)""#)).current_dir(home()).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
    }
}
/// In place of what is there. That may be running, and is called otherwise from then on.
pub fn put(from: &Path, to: &Path) -> io::Result<()> {
    let new = std::fs::read(from)?;
    if std::fs::read(to).is_ok_and(|old| old == new) {
        return Ok(());
    }
    let beside = |end: &str| to.with_file_name(format!("{}.{end}", to.file_name().unwrap_or_default().to_string_lossy()));
    std::fs::write(beside("new"), new)?;
    if std::fs::remove_file(to).is_err() && to.exists() {
        std::fs::rename(to, beside(&format!("{}.old", crate::sys::hex(&crate::sys::random::<4>()))))?;
    }
    std::fs::rename(beside("new"), to)
}
/// What earlier versions have left there while it ran (`put`), and nobody uses any more.
pub fn tidy(bin: &Path) {
    for e in std::fs::read_dir(bin).into_iter().flatten().flatten() {
        let (p, n) = (e.path(), e.file_name().to_string_lossy().into_owned());
        if n.ends_with(".old") {
            let _ = if p.is_dir() { std::fs::remove_dir_all(p) } else { std::fs::remove_file(p) };
        } else if n.strip_prefix("parts-").and_then(|k| k.parse::<u32>().ok()).is_some_and(|k| k < crate::ssh::PARTS) {
            // Whole or not at all: it does not work while anything in it runs.
            let old = bin.join(format!("{n}.old"));
            if std::fs::rename(p, &old).is_ok() {
                let _ = std::fs::remove_dir_all(old);
            }
        }
    }
}
/// In the user's own folder all is theirs alone already.
pub trait DirBuilderExt {
    fn mode(&mut self, _: u32) -> &mut Self {
        self
    }
}
impl DirBuilderExt for DirBuilder {}
pub trait OpenOptionsExt {
    fn mode(&mut self, _: u32) -> &mut Self {
        self
    }
}
impl OpenOptionsExt for OpenOptions {}
pub trait FileExt {
    fn read_at(&self, b: &mut [u8], at: u64) -> io::Result<usize>;
    fn write_all_at(&self, b: &[u8], at: u64) -> io::Result<()>;
}
impl FileExt for File {
    fn read_at(&self, b: &mut [u8], at: u64) -> io::Result<usize> {
        // Behind its end is an error here.
        self.seek_read(b, at).or_else(|e| if e.raw_os_error() == Some(38) { Ok(0) } else { Err(e) })
    }
    fn write_all_at(&self, mut b: &[u8], mut at: u64) -> io::Result<()> {
        while !b.is_empty() {
            let n = self.seek_write(b, at)?;
            (b, at) = (&b[n..], at + n as u64);
        }
        Ok(())
    }
}
pub trait MetadataExt {
    fn mode(&self) -> u32;
    fn uid(&self) -> u32 {
        0
    }
    fn gid(&self) -> u32 {
        0
    }
    fn mtime(&self) -> i64;
    fn mtime_nsec(&self) -> i64;
}
/// From 1601 on, in 100 ns, to 1970.
const SINCE: i64 = 116_444_736_000_000_000;
impl MetadataExt for Metadata {
    fn mode(&self) -> u32 {
        // What leads to a folder is no folder: whoever takes one away as a whole does not look into it.
        match () {
            _ if self.is_symlink() => 0o120_777,
            _ if self.is_dir() => 0o040_755,
            _ if self.is_file() => if self.permissions().readonly() { 0o100_444 } else { 0o100_644 },
            _ => 0,
        }
    }
    fn mtime(&self) -> i64 {
        (self.last_write_time() as i64 - SINCE).div_euclid(10_000_000)
    }
    fn mtime_nsec(&self) -> i64 {
        (self.last_write_time() as i64 - SINCE).rem_euclid(10_000_000) * 100
    }
}

// Sockets by a file's name: Windows has them since 2018, and Rust not yet.

pub struct UnixStream(TcpStream);
pub struct UnixListener(TcpStream);

fn socket_at(path: &Path, f: unsafe extern "system" fn(usize, *const Local, i32) -> i32) -> io::Result<TcpStream> {
    let s = path.to_str().filter(|s| s.len() < 108).ok_or_else(|| io::Error::other("too long for a socket"))?;
    let mut a = Local { family: 1, path: [0; 108] };
    a.path[..s.len()].copy_from_slice(s.as_bytes());
    // The system's part has to be awake.
    let _ = std::net::UdpSocket::bind("127.0.0.1:0");
    // SAFETY: the address is as large as is said, and the socket is ours from here on.
    unsafe {
        let s = socket(1, 1, 0);
        if s == usize::MAX {
            return Err(io::Error::from_raw_os_error(WSAGetLastError()));
        }
        let t = TcpStream::from_raw_socket(s as _);
        alone(&t);
        if f(s, &a, size_of::<Local>() as i32) != 0 { Err(io::Error::from_raw_os_error(WSAGetLastError())) } else { Ok(t) }
    }
}
/// No program that we start has it too.
fn alone(s: &TcpStream) {
    // SAFETY: plain call; it is open.
    unsafe { SetHandleInformation(s.as_raw_socket() as Handle, 1, 0) };
}
impl UnixStream {
    pub fn connect(path: impl AsRef<Path>) -> io::Result<UnixStream> {
        socket_at(path.as_ref(), connect).map(UnixStream)
    }
    pub fn try_clone(&self) -> io::Result<UnixStream> {
        self.0.try_clone().map(UnixStream)
    }
}
impl Deref for UnixStream {
    type Target = TcpStream;
    fn deref(&self) -> &TcpStream {
        &self.0
    }
}
impl Write for &UnixStream {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        (&self.0).write(b)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
impl UnixListener {
    pub fn bind(path: impl AsRef<Path>) -> io::Result<UnixListener> {
        let s = socket_at(path.as_ref(), bind)?;
        // SAFETY: plain call; it is open.
        if unsafe { listen(s.as_raw_socket() as usize, 64) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(UnixListener(s))
    }
    pub fn accept(&self) -> io::Result<UnixStream> {
        // SAFETY: nothing is wanted of who it is; the socket is ours from here on.
        unsafe {
            let s = accept(self.0.as_raw_socket() as usize, null_mut(), null_mut());
            if s == usize::MAX {
                return Err(io::Error::from_raw_os_error(WSAGetLastError()));
            }
            let t = TcpStream::from_raw_socket(s as _);
            alone(&t);
            Ok(UnixStream(t))
        }
    }
    /// Until somebody connects.
    pub fn comes(&self) {
        readable(self.0.as_raw_socket(), -1);
    }
}
/// To a program on this machine, if one listens there. Windows would ask again for two seconds
/// before it says that none does.
pub fn near(a: &SocketAddr) -> io::Result<TcpStream> {
    let mut to = Local { family: if a.is_ipv4() { 2 } else { 23 }, path: [0; 108] };
    to.path[..2].copy_from_slice(&a.port().to_be_bytes());
    let long = match a.ip() {
        IpAddr::V4(i) => { to.path[2..6].copy_from_slice(&i.octets()); 16 }
        IpAddr::V6(i) => { to.path[6..22].copy_from_slice(&i.octets()); 28 }
    };
    let _ = std::net::UdpSocket::bind("127.0.0.1:0");
    let failed = || Err(io::Error::from_raw_os_error(unsafe { WSAGetLastError() }));
    // SIO_TCP_INITIAL_RTO: after 254 ms, and not once more.
    let (once, mut n) = ([0xfeu8, 0, 0xfe, 0], 0);
    // SAFETY: all lengths are as is said, and the socket is ours from here on.
    unsafe {
        let s = socket(to.family as i32, 1, 6);
        if s == usize::MAX {
            return failed();
        }
        let t = TcpStream::from_raw_socket(s as _);
        alone(&t);
        WSAIoctl(s, 0x9800_0011, once.as_ptr().cast(), 4, null_mut(), 0, &mut n, null_mut(), null_mut());
        if connect(s, &to, long) != 0 { failed() } else { Ok(t) }
    }
}
/// Something to read, or the end: within so many milliseconds (-1: however long).
pub fn readable(s: RawSocket, ms: i32) -> bool {
    let mut p = Poll { socket: s as usize, events: 0x300, back: 0 };
    // SAFETY: one entry.
    unsafe { WSAPoll(&mut p, 1, ms) > 0 }
}

// While another version takes over (`resume.rs`), nobody here reads what is to be its own.

static HELD: AtomicBool = AtomicBool::new(false);
/// For those that wait for a socket: something comes to this one.
fn bell() -> &'static UdpSocket {
    static B: OnceLock<UdpSocket> = OnceLock::new();
    B.get_or_init(|| {
        let s = UdpSocket::bind("127.0.0.1:0").expect("a socket");
        s.connect(s.local_addr().expect("it has one")).expect("its own");
        s
    })
}
/// For those that wait for something else.
pub fn stops() -> Handle {
    static E: OnceLock<Own> = OnceLock::new();
    // SAFETY: plain call.
    E.get_or_init(|| Own::new(unsafe { CreateEventW(null(), 1, 0, null()) }).expect("an event")).0
}
pub fn hold(on: bool) {
    HELD.store(on, SeqCst);
    // SAFETY: plain calls; it stays.
    unsafe { if on { SetEvent(stops()) } else { ResetEvent(stops()) } };
    let _ = if on { bell().send(&[0]) } else { bell().recv(&mut [0]) };
}
pub fn is_held() -> bool {
    HELD.load(SeqCst)
}
/// Only when that has not worked does it go on.
pub fn while_held() {
    while is_held() {
        thread::sleep(Duration::from_millis(20));
    }
}
/// `readable`, and false when nobody is to read.
pub fn readable_unless_held(s: RawSocket, ms: i32) -> bool {
    let mut p = [s as usize, bell().as_raw_socket() as usize].map(|socket| Poll { socket, events: 0x300, back: 0 });
    // SAFETY: two entries.
    unsafe { WSAPoll(p.as_mut_ptr(), 2, ms) > 0 && p[1].back == 0 && p[0].back != 0 }
}

/// Until somebody connects.
pub fn comes(l: &TcpListener) {
    readable(l.as_raw_socket(), -1);
}
/// The process at the other end.
pub fn peer(s: &UnixStream) -> Option<Own> {
    let (mut pid, mut n) = (0u32, 0);
    // SAFETY: room for as much as is said. The number is SIO_AF_UNIX_GETPEERPID.
    unsafe { WSAIoctl(s.as_raw_socket() as usize, 0x5800_0100, null(), 0, (&raw mut pid).cast(), 4, &mut n, null_mut(), null_mut()) };
    open(pid as i32, 0x10_0000)
}
/// Only this user gets to its file.
pub fn is_ours(_: &UnixStream) -> bool {
    true
}

/// One end of a talk between a browser and a program (`doors.rs`).
pub struct End(TcpStream);
impl End {
    pub fn said(&self) {
        let _ = self.0.shutdown(Shutdown::Write);
    }
    pub fn over(&self) {
        let _ = self.0.shutdown(Shutdown::Both);
    }
}
impl From<TcpStream> for End {
    fn from(s: TcpStream) -> End {
        End(s)
    }
}
impl From<UnixStream> for End {
    fn from(s: UnixStream) -> End {
        End(s.0)
    }
}
impl Read for &End {
    fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
        (&self.0).read(b)
    }
}
impl Write for &End {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        (&self.0).write(b)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

// Programs.

/// One that is run for what it says: no window comes up for it.
pub fn quietly(c: &mut Command) -> &mut Command {
    c.creation_flags(0x0800_0000)
}
pub fn command(program: impl AsRef<OsStr>) -> Command {
    let mut c = Command::new(program);
    quietly(&mut c);
    c
}
/// Where a shell is by its own word (`session::TELLS`): to Windows PowerShell stays where it began.
pub fn place(told: &[u8]) -> Option<String> {
    let t = String::from_utf8_lossy(told.strip_prefix(b"file:///")?).into_owned();
    Some(format!("/{}", t.trim_end_matches('/').replace("%25", "%")))
}
/// One of ssh's programs: those that come along.
pub fn ssh(name: &str, words: &[&str]) -> Command {
    crate::ssh::command(name, words)
}
/// Ours as another of its names, which decides what it does.
pub fn called(program: &Path, name: &str) -> Command {
    let mut c = command(program);
    c.arg(name);
    c
}
/// One of the system's own, for somebody who may be looking: seen in the terminal that there is.
/// Without one Windows would open a window for it.
pub fn helper(name: &str) -> Command {
    let mut c = Command::new(PathBuf::from(std::env::var_os("SystemRoot").unwrap_or(r"C:\Windows".into())).join("System32").join(format!("{name}.exe")));
    // SAFETY: plain call.
    if unsafe { GetConsoleCP() } == 0 {
        quietly(&mut c);
    }
    c
}
/// By whom the user gets to the internet, if they have set that for all of Windows and nothing in
/// their terminal: curl looks only there.
pub fn proxy() -> Option<String> {
    if ["HTTPS_PROXY", "ALL_PROXY"].iter().any(|k| std::env::var_os(k).is_some()) {
        return None;
    }
    let mut p = Proxy { detects: 0, texts: [null_mut(); 3] };
    // SAFETY: filled in by the call; the texts end with a zero, and are given back after their last use.
    let s = unsafe {
        WinHttpGetIEProxyConfigForCurrentUser(&mut p);
        let s = told(p.texts[1]);
        p.texts.iter().for_each(|t| _ = GlobalFree(t.cast()));
        s
    };
    for_https(&s?.to_string_lossy())
}
/// One for all, or `http=…;https=…;socks=…`.
fn for_https(s: &str) -> Option<String> {
    let of = |k| s.split([';', ' ']).find_map(|p| p.strip_prefix(k));
    if s.contains('=') { of("https=").or(of("http=")).map(String::from).or(of("socks=").map(|p| format!("socks5h://{p}"))) } else { Some(s.trim().into()).filter(|s: &String| !s.is_empty()) }
}
/// Ours has no terminal of its own: that of whoever has started it (`launcher.rs`).
pub fn to_terminal() {
    // SAFETY: plain call. -1: the one that has started us.
    unsafe { AttachConsole(u32::MAX) };
    // What we start and leave behind does not hold them: whoever reads what we print would wait
    // for its end too. Those that are to have them are given a copy.
    for h in [io::stdin().as_raw_handle(), io::stdout().as_raw_handle(), io::stderr().as_raw_handle()] {
        // SAFETY: plain call; one that is none is refused.
        unsafe { SetHandleInformation(h.cast(), 1, 0) };
    }
}
/// What is stopped here goes at once, with what it has started.
pub fn heeds(_: impl Fn() + Send + 'static) {}
/// How wide the terminal is that our output goes to.
pub fn columns() -> Option<usize> {
    let mut i = [0; 11];
    // SAFETY: room for it.
    (unsafe { GetConsoleScreenBufferInfo(io::stdout().as_raw_handle().cast(), &mut i) } != 0).then(|| (i[7] - i[5] + 1).max(1) as usize)
}
/// How many seconds the clock here is ahead of UTC, now.
pub fn from_utc(_: i64) -> i64 {
    let mut z = [0; 43];
    // SAFETY: room for it.
    let more = match unsafe { GetTimeZoneInformation(&mut z) } { 1 => z[21], 2 => z[42], _ => 0 };
    -60 * (z[0] + more) as i64
}
/// Somebody may be at it.
pub fn has_terminal() -> bool {
    use std::io::IsTerminal;
    io::stdin().is_terminal() || io::stdout().is_terminal() || io::stderr().is_terminal()
}
/// Whether Windows speaks Chinese.
pub fn is_chinese() -> bool {
    // SAFETY: plain call.
    unsafe { GetUserDefaultUILanguage() & 0x3ff == 4 }
}
/// A shell that Git for Windows brings along, also when that has come since we were started.
pub fn of_git(name: &str) -> Option<String> {
    let find = |env: BTreeMap<String, String>| {
        let var = |k: &str| env.iter().find(|v| v.0.eq_ignore_ascii_case(k)).map(|v| PathBuf::from(v.1));
        let usual = ["ProgramFiles", "LOCALAPPDATA", "ProgramFiles(x86)"].into_iter().filter_map(var).flat_map(|p| [p.join("Git"), p.join(r"Programs\Git")]);
        // scoop says where it is; whoever else has it says so by the PATH.
        let path = var("PATH").unwrap_or_default();
        let by_path = std::env::split_paths(&path).filter_map(|p| Some(p.parent()?.to_path_buf()));
        let p = usual.chain(var("GIT_INSTALL_ROOT")).chain(by_path).map(|g| g.join("bin").join(name)).find(|p| p.is_file())?;
        Some(p.to_string_lossy().into_owned())
    };
    find(std::env::vars_os().map(|(k, v)| (k.to_string_lossy().into_owned(), v.to_string_lossy().into_owned())).collect()).or_else(|| find(login()))
}
/// The first of that name in the user's PATH, also when it has come since we were started. What the
/// Store puts there is an alias, which can be started but not opened.
pub fn in_path(name: &str) -> Option<String> {
    let has = |p: &PathBuf| p.is_absolute() && std::fs::symlink_metadata(p).is_ok_and(|m| !m.is_dir());
    let find = |path: String| std::env::split_paths(&path).map(|p| p.join(name)).find(has).map(|p| p.to_string_lossy().into_owned());
    std::env::var("PATH").ok().and_then(find).or_else(|| find(login().into_iter().find(|v| v.0.eq_ignore_ascii_case("PATH"))?.1))
}
/// The output, as it is: `io::stdout` looks for lines.
pub fn out() -> io::Result<File> {
    Ok(io::stdout().as_handle().try_clone_to_owned()?.into())
}
/// A command line from another machine, and what it is to find in its environment: for a shell as
/// every other system has one, by the one that comes with Git. Without that it says so.
pub fn line(command: &str, _: Option<&str>) -> (Vec<String>, Option<(String, String)>) {
    let Some(sh) = of_git("sh.exe") else {
        return (["cmd.exe", "/d", "/c", "echo Git for Windows is not installed>&2& exit 127"].map(String::from).into(), None);
    };
    // What it is started with it takes apart once more, and a long word it cuts short: 5000 signs
    // came through, 9000 did not. So it goes another way.
    let own = r#"c=$CARTERM_LINE; unset CARTERM_LINE; eval "$c""#;
    (vec![sh, "-c".into(), own.into()], Some(("CARTERM_LINE".into(), theirs(command))))
}
/// `/C:/Users` is `C:/Users` to those programs, wherever a word can begin; a drive alone is the
/// folder that it begins with.
fn theirs(command: &str) -> String {
    let (mut out, mut rest) = (String::with_capacity(command.len()), command);
    while let Some(i) = rest.find('/') {
        out.push_str(&rest[..i]);
        let (at, begins) = (&rest[i..], out.chars().next_back().is_none_or(|c| " '\"=(\n\t".contains(c)));
        match at.as_bytes() {
            [_, d, b':', more @ ..] if begins && d.is_ascii_alphabetic() && more.first().is_none_or(|n| b"/'\" ;)\n\t".contains(n)) => {
                out.push_str(&at[1..3]);
                if more.first() != Some(&b'/') {
                    out.push('/');
                }
                rest = &at[3..];
            }
            _ => {
                out.push('/');
                rest = &at[1..];
            }
        }
    }
    out + rest
}
/// How our script for Git is run here (`git.rs`): by that, which has the folder in its own way.
/// Without it there is no Git either: status 127.
pub fn script(mut argv: Vec<String>) -> Vec<String> {
    match of_git("sh.exe") {
        Some(s) => {
            argv[0] = s;
            argv.iter_mut().skip(5).take(1).for_each(|folder| *folder = own(folder).to_string_lossy().replace('\\', "/"));
            argv
        }
        None => ["cmd.exe", "/d", "/c", "exit 127"].map(String::from).into(),
    }
}
/// Those that a pattern fits: here only the last part of it is one.
pub fn fitting(pattern: &str) -> Vec<PathBuf> {
    let p = Path::new(pattern);
    let (Some(dir), Some(name)) = (p.parent(), p.file_name().map(|n| n.to_string_lossy().to_lowercase())) else { return vec![] };
    if !name.contains(['*', '?']) {
        return Some(p.into()).filter(|p: &PathBuf| p.is_file()).into_iter().collect();
    }
    fn fits(p: &[char], s: &[char]) -> bool {
        match (p.first(), s.first()) {
            (None, None) => true,
            (Some('*'), _) => fits(&p[1..], s) || !s.is_empty() && fits(p, &s[1..]),
            (Some('?'), Some(_)) => fits(&p[1..], &s[1..]),
            (Some(a), Some(b)) => a == b && fits(&p[1..], &s[1..]),
            _ => false,
        }
    }
    let of = |s: &str| s.chars().collect::<Vec<_>>();
    let mut all: Vec<_> = std::fs::read_dir(dir).into_iter().flatten().flatten().filter(|e| { let n = e.file_name().to_string_lossy().to_lowercase(); !n.starts_with('.') && fits(&of(&name), &of(&n)) }).map(|e| e.path()).collect();
    all.sort();
    all
}
/// It goes when we go, however that happens.
pub fn tie(c: &Child) {
    static JOB: OnceLock<Option<Own>> = OnceLock::new();
    let job = JOB.get_or_init(|| {
        // SAFETY: as large as is said. 9: what holds for all in it; 0x2000: they end with it.
        unsafe {
            let j = Own::new(CreateJobObjectW(null(), null()))?;
            let mut limits = [0u32; 36];
            limits[4] = 0x2000;
            (SetInformationJobObject(j.0, 9, limits.as_ptr().cast(), size_of_val(&limits) as u32) != 0).then_some(j)
        }
    });
    if let Some(j) = job {
        // SAFETY: plain call; both are open.
        unsafe { AssignProcessToJobObject(j.0, c.as_raw_handle()) };
    }
}

/// Starts one that goes on without us, and has nothing of ours: neither a console, nor what we
/// were given to write to, whose reader would wait for its end as well, nor our folder, which
/// could not be removed as long as it runs.
pub fn set_free(program: &Path, words: &[String]) -> io::Result<(Own, u32)> {
    let mut line = wide(&joined(&[&[program.to_string_lossy().into_owned()], words].concat()));
    let at = Some(home()).filter(|h| Path::new(h).is_dir()).map(wide);
    let at = at.as_ref().map_or(null(), |a| a.as_ptr());
    // Out of the job of whoever has started us, if that lets it go.
    for flags in [0x0100_0008, 0x8] {
        // SAFETY: what is pointed to lives until the call returns; both handles are ours.
        unsafe {
            let (mut si, mut pi): (StartupInfo, Started) = (zeroed(), zeroed());
            si.cb = size_of::<StartupInfo>() as u32 - 8;
            if CreateProcessW(null(), line.as_mut_ptr(), null(), null(), 0, flags, null(), at, &si, &mut pi) != 0 {
                drop(Own(pi.thread));
                return Ok((Own(pi.process), pi.pid));
            }
        }
    }
    Err(io::Error::last_os_error())
}
/// Who is started by one that Ctrl+C does not end is like that too, and so would be all that runs
/// in our terminals.
pub fn heeds_ctrl_c() {
    // SAFETY: plain call.
    unsafe { SetConsoleCtrlHandler(null(), 0) };
}
pub fn has_ended(p: &Own) -> bool {
    // SAFETY: plain call; it is open.
    unsafe { WaitForSingleObject(p.0, 0) == 0 }
}
/// What it ends with, once it does.
pub fn ends(p: &Own) -> u32 {
    let mut n = 0;
    // SAFETY: it is open; room for the number.
    unsafe {
        WaitForSingleObject(p.0, u32::MAX);
        GetExitCodeProcess(p.0, &mut n);
    }
    n
}

fn open(pid: i32, more: u32) -> Option<Own> {
    // SAFETY: plain call. 0x1000: only what everybody may know.
    Own::new(unsafe { OpenProcess(0x1000 | more, 0, pid as u32) })
}
/// All there are, with the one that started each; a moment old.
fn all() -> Vec<(i32, i32, String)> {
    static LAST: Mutex<(Option<Instant>, Vec<(i32, i32, String)>)> = Mutex::new((None, vec![]));
    let mut last = LAST.lock().unwrap();
    if last.0.is_none_or(|t| t.elapsed() > Duration::from_millis(200)) {
        let mut v = vec![];
        // SAFETY: the entry says how large it is.
        unsafe {
            if let Some(s) = Own::new(CreateToolhelp32Snapshot(2, 0)) {
                let mut e: ProcessEntry = zeroed();
                e.size = size_of::<ProcessEntry>() as u32;
                let mut more = Process32FirstW(s.0, &mut e);
                while more != 0 {
                    v.push((e.pid as i32, e.parent as i32, narrow(&e.name)));
                    more = Process32NextW(s.0, &mut e);
                }
            }
        }
        *last = (Some(Instant::now()), v);
    }
    last.1.clone()
}
/// When it began; 0: nobody knows.
fn began(pid: i32) -> u64 {
    let Some(h) = open(pid, 0) else { return 0 };
    let mut t = [0; 4];
    let [made, ended, kernel, user] = &mut t;
    // SAFETY: room for each.
    unsafe { GetProcessTimes(h.0, made, ended, kernel, user) };
    t[0]
}
pub fn since(pid: i32) -> Option<SystemTime> {
    // In tenths of a microsecond since 1601.
    let t = began(pid).checked_sub(116_444_736_000_000_000)?;
    Some(UNIX_EPOCH + Duration::from_micros(t / 10))
}
pub fn name(pid: i32) -> Option<String> {
    let n = all().into_iter().find(|p| p.0 == pid)?.2;
    let n = n.strip_suffix(".exe").or(n.strip_suffix(".EXE")).unwrap_or(&n);
    // The old ones are called `PING.EXE`.
    Some(if n.contains(char::is_lowercase) { n.into() } else { n.to_lowercase() })
}
pub fn path(pid: i32) -> Option<String> {
    let (h, mut b, mut n) = (open(pid, 0)?, vec![0u16; 32 << 10], 32 << 10);
    // SAFETY: room for as many as is said.
    (unsafe { QueryFullProcessImageNameW(h.0, 0, b.as_mut_ptr(), &mut n) } != 0).then(|| said(Path::new(&OsString::from_wide(&b[..n as usize]))))
}
/// Who has started it, if that is still there.
pub fn parent(pid: i32) -> Option<i32> {
    let p = all().into_iter().find(|p| p.0 == pid)?.1;
    let (its, mine) = (began(p), began(pid));
    (p > 0 && p != pid && (its == 0 || mine == 0 || its <= mine)).then_some(p)
}
/// A number is used again: what was there before its parent is no child.
pub fn children(pid: i32) -> Vec<i32> {
    let since = began(pid);
    all().into_iter().filter(|p| p.1 == pid && p.0 != pid && p.0 != 0).map(|p| p.0).filter(|p| { let b = began(*p); b == 0 || b >= since }).collect()
}

/// What a process has at an address, `n` bytes; whatever of it is there.
fn memory(h: &Own, at: usize, n: usize) -> Vec<u8> {
    let (mut b, mut got) = (vec![0u8; n], 0);
    // SAFETY: room for as much.
    unsafe { ReadProcessMemory(h.0, at, b.as_mut_ptr().cast(), n, &mut got) };
    b.truncate(got);
    b
}
fn number(h: &Own, at: usize) -> Option<usize> {
    Some(usize::from_le_bytes(memory(h, at, 8).try_into().ok()?))
}
fn words(b: &[u8]) -> Vec<u16> {
    b.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect()
}
/// Where it has what it was started with (`RTL_USER_PROCESS_PARAMETERS`), and what it is.
fn block(pid: i32) -> Option<(Own, usize)> {
    let h = open(pid, 0x410)?;
    let mut b = Basic::default();
    // SAFETY: as large as is said.
    unsafe { NtQueryInformationProcess(h.0, 0, (&raw mut b).cast(), size_of::<Basic>() as u32, null_mut()) };
    (b.peb != 0).then_some((h, b.peb))
}
/// A text there: how long it is, and where.
fn text(h: &Own, at: usize) -> Option<String> {
    let n = u16::from_le_bytes(memory(h, at, 2).try_into().ok()?) as usize;
    Some(String::from_utf16_lossy(&words(&memory(h, number(h, at + 8)?, n))))
}
pub fn directory(pid: i32) -> Option<String> {
    let (h, peb) = block(pid)?;
    let d = text(&h, number(&h, peb + 0x20)? + 0x38)?;
    Some(said(Path::new(&d))).filter(|_| !d.is_empty())
}
pub fn arguments(pid: i32) -> Vec<String> {
    let line = block(pid).and_then(|(h, peb)| text(&h, number(&h, peb + 0x20)? + 0x70)).unwrap_or_default();
    split(&line)
}
pub fn environment(pid: i32, name: &str) -> Option<String> {
    let (h, peb) = block(pid)?;
    let p = number(&h, peb + 0x20)?;
    let b = words(&memory(&h, number(&h, p + 0x80)?, number(&h, p + 0x3f0)?.min(1 << 20)));
    b.split(|c| *c == 0).map(String::from_utf16_lossy).find_map(|l| l.split_once('=').filter(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.to_string()))
}
/// It has a console, and not windows of its own.
fn is_for_console(pid: i32) -> bool {
    block(pid).is_none_or(|(h, peb)| memory(&h, peb + 0x128, 4) == [3, 0, 0, 0])
}
/// What is in front in a terminal that began with that one: there is nobody to ask, so the one
/// that came last, of those that it has started, and they.
pub fn front(first: i32) -> i32 {
    let mut pid = first;
    for _ in 0..32 {
        let last = children(pid).into_iter().filter(|p| is_for_console(*p) && name(*p).is_some_and(|n| !["conhost", "OpenConsole"].contains(&n.as_str()))).max_by_key(|p| began(*p));
        match last {
            Some(p) => pid = p,
            None => break,
        }
    }
    pid
}
pub fn tty(_: i32) -> Option<String> {
    None
}

/// A command line in its words, as programs do it themselves.
fn split(line: &str) -> Vec<String> {
    let (mut all, mut c) = (vec![], line.trim_start().chars().peekable());
    // The first is a path, and has no signs of its own.
    if line.trim_start().starts_with('"') {
        c.next();
        all.push(c.by_ref().take_while(|c| *c != '"').collect());
    } else {
        all.push(c.by_ref().take_while(|c| !c.is_whitespace()).collect::<String>());
    }
    loop {
        while c.next_if(|c| c.is_whitespace()).is_some() {}
        if c.peek().is_none() {
            break;
        }
        let (mut w, mut quoted) = (String::new(), false);
        while let Some(x) = c.next_if(|c| quoted || !c.is_whitespace()) {
            match x {
                '\\' => {
                    let mut n = 1;
                    while c.next_if_eq(&'\\').is_some() {
                        n += 1;
                    }
                    let before = c.peek() == Some(&'"');
                    w.extend(std::iter::repeat_n('\\', if before { n / 2 } else { n }));
                    if before && n % 2 == 1 {
                        w.extend(c.next());
                    }
                }
                '"' if quoted && c.peek() == Some(&'"') => w.extend(c.next()),
                '"' => quoted = !quoted,
                x => w.push(x),
            }
        }
        all.push(w);
    }
    all.retain(|w| !w.is_empty());
    all
}
/// And the other way round.
pub fn joined(argv: &[String]) -> String {
    let one = |w: &String| {
        if !w.is_empty() && !w.contains([' ', '\t', '\n', '"']) {
            return w.clone();
        }
        let (mut s, mut n) = (String::from('"'), 0);
        for c in w.chars() {
            match c {
                '\\' => n += 1,
                '"' => {
                    s.extend(std::iter::repeat_n('\\', 2 * n + 1));
                    n = 0;
                }
                _ => {
                    s.extend(std::iter::repeat_n('\\', n));
                    n = 0;
                }
            }
            if c != '\\' {
                s.push(c);
            }
        }
        s.extend(std::iter::repeat_n('\\', 2 * n));
        s + "\""
    };
    argv.iter().map(one).collect::<Vec<_>>().join(" ")
}

/// What listens, as `ss` on Linux says it: that is what the page reads.
pub fn listeners() -> Option<String> {
    let mut out = String::new();
    // 2, 23: the two kinds of addresses; so long is an entry, and there is its number of the program.
    for (family, long, pid) in [(2, 24, 20), (23, 56, 52)] {
        let (mut b, mut n) = (vec![0u8; 64 << 10], 64 << 10);
        // SAFETY: room for as much as is said. 3: those that listen, with their programs.
        unsafe {
            while GetExtendedTcpTable(b.as_mut_ptr(), &mut n, 0, family, 3, 0) == 122 {
                b.resize(n as usize, 0);
            }
        }
        let of = |b: &[u8], at: usize| u32::from_le_bytes(b[at..at + 4].try_into().expect("four"));
        for e in b[4..].chunks_exact(long).take(of(&b, 0) as usize) {
            let (at, port) = match family {
                2 => (Ipv4Addr::new(e[4], e[5], e[6], e[7]).to_string(), &e[8..10]),
                _ => (format!("[{}]", Ipv6Addr::from(<[u8; 16]>::try_from(&e[..16]).expect("sixteen"))), &e[20..22]),
            };
            let (pid, port) = (of(e, pid) as i32, u16::from_be_bytes([port[0], port[1]]));
            // The system itself: it listens for others, and does not say for whom.
            let who = name(pid).filter(|_| pid != 4);
            // Its services talk with each other at numbers that they are given by chance.
            if port >= 49152 && who.as_ref().is_some_and(|n| ["svchost", "lsass", "wininit", "services", "spoolsv"].contains(&n.as_str())) {
                continue;
            }
            let who = who.map_or(String::new(), |n| format!("users:((\"{n}\",pid={pid},fd=0))"));
            out += &format!("LISTEN 0 0 {at}:{port} *:* {who}\n");
        }
    }
    Some(out)
}

/// How busy this machine is, and how full the disk that `dir` is on, as a script tells it on
/// Linux (`ServerSample`). There is no such average here as others have.
pub fn load(dir: &Path) -> String {
    let (mut idle, mut kernel, mut user, mut mine, mut all, mut free, mut card) = (0, 0, 0, 0, 0, 0, 0);
    // One says how long it is, the other which card is meant.
    let (mut memory, mut net) = ([64, 0, 0, 0, 0, 0, 0, 0], [0u64; 169]);
    // SAFETY: room for what each says.
    unsafe {
        GetSystemTimes(&mut idle, &mut kernel, &mut user);
        GlobalMemoryStatusEx(&mut memory);
        GetDiskFreeSpaceExW(wide(dir).as_ptr(), &mut mine, &mut all, &mut free);
        // The card by which the rest of the world is reached.
        GetBestInterface(0x0808_0808, &mut card);
        net[1] = card.into();
        GetIfEntry2(&mut net);
    }
    // Its name begins at the 28th byte.
    let name: Vec<u16> = net[3..68].iter().flat_map(|w| (0..4).map(move |i| (w >> (16 * i)) as u16)).skip(2).collect();
    let used = all - free;
    format!(
        "@mem\nMemTotal: {} kB\nMemAvailable: {} kB\n@cpu\ncpu {user} 0 {} {idle} 0\n@if\n{} {} {}\n@df\n- {} {} {} {}% {}\n",
        memory[1] >> 10, memory[2] >> 10, kernel - idle, narrow(&name), net[151], net[160],
        all >> 10, used >> 10, mine >> 10, (used * 100).div_ceil((used + mine).max(1)), dir.components().next().map_or("-".into(), |c| c.as_os_str().to_string_lossy())
    )
}

/// What a program finds in its environment that is started now, whatever has changed since we
/// were.
pub fn login() -> BTreeMap<String, String> {
    let (mut token, mut b) = (null_mut(), null_mut());
    // SAFETY: the block ends with two zeros, and is given back after its last use.
    unsafe {
        if OpenProcessToken(GetCurrentProcess(), 0xa, &mut token) == 0 {
            return std::env::vars().collect();
        }
        let token = Own(token);
        if CreateEnvironmentBlock(&mut b, token.0, 0) == 0 {
            return std::env::vars().collect();
        }
        let (mut all, mut at) = (BTreeMap::new(), b);
        while *at != 0 {
            let n = (0..).find(|i| *at.add(*i) == 0).unwrap_or(0);
            let l = String::from_utf16_lossy(std::slice::from_raw_parts(at, n));
            // Some begin with it: where each drive was last.
            if let Some((k, v)) = l.split_once('=').filter(|p| !p.0.is_empty()) {
                all.insert(k.into(), v.into());
            }
            at = at.add(n + 1);
        }
        DestroyEnvironmentBlock(b);
        all
    }
}

/// What a program that goes on says, and what else may happen meanwhile.
pub struct Output {
    out: ChildStdout,
    read: Box<(Overlapped, [u8; 4096])>,
    done: Own,
    waits: bool,
}
// SAFETY: used by one thread at a time.
unsafe impl Send for Output {}
impl Output {
    pub fn new(out: ChildStdout) -> io::Result<Output> {
        // SAFETY: plain call.
        let done = Own::new(unsafe { CreateEventW(null(), 1, 0, null()) }).ok_or_else(io::Error::last_os_error)?;
        Ok(Output { out, read: Box::new((Overlapped { internal: [0; 2], offset: [0; 2], event: done.0 }, [0; 4096])), done, waits: false })
    }
    /// Whether there is something of it, and whether the network has changed: within so many
    /// milliseconds (-1: however long).
    pub fn wait(&mut self, net: Option<&Network>, ms: i32) -> (bool, bool) {
        let h = self.out.as_raw_handle();
        // SAFETY: what it reads into stays where it is until it is done (`drop`).
        unsafe {
            if !self.waits {
                ResetEvent(self.done.0);
                if ReadFile(h, self.read.1.as_mut_ptr(), 4096, null_mut(), &mut self.read.0) == 0 && GetLastError() != PENDING {
                    return (true, false);
                }
                self.waits = true;
            }
            let all = [self.done.0, net.map_or(null_mut(), |n| n.changed.0)];
            match WaitForMultipleObjects(1 + net.is_some() as u32, all.as_ptr(), 0, ms as u32) {
                0 => (true, false),
                1 => (false, true),
                _ => (false, false),
            }
        }
    }
    /// 0: the end.
    pub fn read(&mut self, b: &mut [u8]) -> usize {
        if !std::mem::take(&mut self.waits) {
            return 0;
        }
        let mut n = 0;
        // SAFETY: as above; it is done.
        unsafe { GetOverlappedResult(self.out.as_raw_handle(), &mut self.read.0, &mut n, 1) };
        let n = (n as usize).min(b.len());
        b[..n].copy_from_slice(&self.read.1[..n]);
        n
    }
}
impl Drop for Output {
    fn drop(&mut self) {
        if self.waits {
            let mut n = 0;
            // SAFETY: taken back, and waited for: nothing writes there any more.
            unsafe {
                CancelIoEx(self.out.as_raw_handle(), &mut self.read.0);
                GetOverlappedResult(self.out.as_raw_handle(), &mut self.read.0, &mut n, 1);
            }
        }
    }
}

/// Set after every change of the network: an address that comes or goes.
pub struct Network {
    changed: Own,
    asked: Box<Overlapped>,
}
// SAFETY: used by one thread at a time.
unsafe impl Send for Network {}
impl Network {
    pub fn watch() -> Option<Network> {
        // SAFETY: plain call.
        let changed = Own::new(unsafe { CreateEventW(null(), 1, 0, null()) })?;
        let mut n = Network { asked: Box::new(Overlapped { internal: [0; 2], offset: [0; 2], event: changed.0 }), changed };
        n.again().then_some(n)
    }
    fn again(&mut self) -> bool {
        let mut h = null_mut();
        // SAFETY: it stays where it is until the system is done with it (`drop`).
        unsafe {
            ResetEvent(self.changed.0);
            NotifyAddrChange(&mut h, &mut *self.asked) == PENDING
        }
    }
    pub fn seen(&mut self) {
        self.again();
    }
}
impl Drop for Network {
    fn drop(&mut self) {
        // SAFETY: as above.
        unsafe { CancelIPChangeNotify(&mut *self.asked) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths() {
        for (page, here) in [("/C:/Users/me/a b.txt", r"C:\Users\me\a b.txt"), ("/C:", r"C:\"), ("/server/share/x", r"\\server\share\x")] {
            assert_eq!((own(page), said(Path::new(here))), (PathBuf::from(here), page.to_string()));
        }
        assert_eq!(said(Path::new(r"\\?\C:\Users\me")), "/C:/Users/me");
        assert_eq!([&b"file:///C:/a 100%25/"[..], b"file:///D:/", b""].map(place), [Some("/C:/a 100%".into()), Some("/D:".into()), None]);
    }
    #[test]
    fn command_lines() {
        for all in [vec![r"C:\a b\c.exe", "x", "", r"d\", r#"e"f"#, r#"g h\"#, r#"\\"i"#], vec!["a", "b c"]] {
            let all: Vec<String> = all.into_iter().map(String::from).collect();
            let back: Vec<_> = all.iter().filter(|w| !w.is_empty()).cloned().collect();
            assert_eq!(split(&joined(&all)), back);
        }
    }
    #[test]
    fn for_another_shell() {
        for (said, meant) in [
            ("cd '/C:/Users/me/a b' && ls /D:", "cd 'C:/Users/me/a b' && ls D:/"),
            ("cat \"/c:/x\" --in=/E:/é (/C:)", "cat \"c:/x\" --in=E:/é (C:/)"),
            ("a/C:/b /usr/bin:/x /CD:/ /C:x http://c:/", "a/C:/b /usr/bin:/x /CD:/ /C:x http://c:/"),
        ] {
            assert_eq!(theirs(said), meant);
        }
    }
    #[test]
    fn how_busy() {
        let s = load(&std::env::temp_dir());
        let of = |k: &str| s.lines().skip_while(|l| *l != k).nth(1).unwrap().split(' ').map(String::from).collect::<Vec<_>>();
        let n = |s: &String| s.trim_end_matches('%').parse::<u64>().unwrap();
        assert!(n(&of("@mem")[1]) > 1 << 20 && of("@cpu")[1..].iter().map(n).sum::<u64>() > 0, "{s}");
        assert!((1..=100).contains(&n(&of("@df")[4])) && of("@df")[5].ends_with(':'), "{s}");
        assert!(of("@if").len() >= 3 && of("@if").iter().rev().take(2).all(|x| n(x) > 0), "{s}");
    }
    #[test]
    fn a_proxy() {
        let of = |s| for_https(s).unwrap_or_default();
        assert_eq!(["127.0.0.1:7890", "http=a:1;https=b:2", "http=a:1", "socks=c:3", "ftp=d:4", ""].map(of), ["127.0.0.1:7890", "b:2", "a:1", "socks5h://c:3", "", ""]);
    }
    #[test]
    fn put_and_taken_away() {
        let dir = std::env::temp_dir().join(format!("carterm-put-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("bin/parts-0/usr")).unwrap();
        let system = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32");
        let (from, to, bin) = (dir.join("x.exe"), dir.join("bin/x.exe"), dir.join("bin"));
        std::fs::copy(system.join("ping.exe"), &from).unwrap();
        put(&from, &to).unwrap();
        // While it runs another one takes its place, and it goes on.
        let run = |p: &Path| command(p).args(["-n", "30", "127.0.0.1"]).stdout(Stdio::null()).spawn().unwrap();
        let mut c = run(&to);
        std::fs::write(&from, "another").unwrap();
        put(&from, &to).unwrap();
        let there = || { let mut l: Vec<_> = std::fs::read_dir(&bin).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect(); l.sort(); l };
        assert!(std::fs::read(&to).unwrap() == b"another" && c.try_wait().unwrap().is_none() && there().len() == 3);
        // Older parts go, those of this version stay, and what runs is left for later.
        std::fs::create_dir(bin.join(format!("parts-{}", crate::ssh::PARTS))).unwrap();
        tidy(&bin);
        assert_eq!(there().iter().map(|n| n.split('.').next_back().unwrap()).collect::<Vec<_>>(), [&format!("parts-{}", crate::ssh::PARTS), "exe", "old"]);
        c.kill().unwrap();
        c.wait().unwrap();
        tidy(&bin);
        assert_eq!(there().len(), 2);
        // One that runs goes out of the way, and all the rest at once.
        std::fs::copy(system.join("ping.exe"), bin.join("y.exe")).unwrap();
        let mut c = run(&bin.join("y.exe"));
        remove(&bin);
        assert_eq!((bin.exists().then(there), away().exists(), c.try_wait().unwrap()), (None, true, None));
        c.kill().unwrap();
        c.wait().unwrap();
        std::fs::remove_dir_all(away()).unwrap();
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn a_socket_by_name() {
        let p = std::env::temp_dir().join(format!("carterm-{}.socket", std::process::id()));
        let l = UnixListener::bind(&p).unwrap();
        let c = UnixStream::connect(&p).unwrap();
        let mut b = [0; 9];
        c.set_read_timeout(Some(Duration::from_millis(50))).unwrap();
        // Nobody has taken it yet.
        assert_eq!((&*c).read(&mut b).unwrap_err().kind(), io::ErrorKind::TimedOut);
        c.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        l.comes();
        let s = l.accept().unwrap();
        let later = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            (&*s).write_all(b"hello").unwrap();
            s
        });
        assert_eq!((&*c).read(&mut b).unwrap(), 5);
        let s = later.join().unwrap();
        assert!(!readable(c.as_raw_socket(), 0));
        (&*s).write_all(b"x").unwrap();
        assert!(readable(c.as_raw_socket(), 500));
        let _ = std::fs::remove_file(p);
    }
    #[test]
    fn who_listens() {
        for a in [IpAddr::from(Ipv4Addr::LOCALHOST), Ipv6Addr::LOCALHOST.into()] {
            let l = TcpListener::bind((a, 0)).unwrap();
            let at = l.local_addr().unwrap();
            (&near(&at).unwrap()).write_all(b"x").unwrap();
            assert_eq!(l.accept().unwrap().0.read(&mut [0; 2]).unwrap(), 1);
            let its = format!("{at} *:* users:((\"{}\",pid={},fd=0))", name(std::process::id() as i32).unwrap(), std::process::id());
            assert!(listeners().unwrap().lines().any(|l| l.ends_with(&its)), "{its}");
            // And then nobody does.
            drop(l);
            let began = Instant::now();
            assert!(near(&at).is_err() && began.elapsed() < Duration::from_secs(1), "{:?}", began.elapsed());
        }
    }
    #[test]
    fn what_a_process_is() {
        let me = std::process::id() as i32;
        assert!(path(me).is_some_and(|p| p.starts_with("/C:/")) && !arguments(me).is_empty() && directory(me).is_some());
        assert!(environment(me, "systemroot").is_some_and(|s| s.to_lowercase().contains("windows")));
        assert!(login().contains_key("SystemRoot"));
    }
}
