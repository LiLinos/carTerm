//! A program on a pseudo-console of its own; `pty.rs` is that for the other systems. A tab on
//! another machine has none: what ssh brings goes to the terminal as it comes (`ssh.rs`).
use crate::os::{self, BorrowedFd};
use crate::ssh::{self, Far};
use crate::win::*;
use crate::wire::Size;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::io;
use std::mem::{size_of, transmute, zeroed};
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicU32, Ordering::SeqCst};
use std::sync::{Mutex, OnceLock};

/// How its terminal takes what is typed.
#[derive(Clone, Copy, PartialEq)]
pub enum Mode {
    /// As lines, or in some way that nobody can tell.
    Shown,
    /// As a line that nobody is to see.
    Hidden,
    /// As it comes, for a program that shows it itself.
    Raw,
}

pub struct Pty {
    pub pid: i32,
    its: Its,
}
enum Its {
    Console(Console),
    Far(Far),
}

/// Only one program is started at a time, and no connection comes in meanwhile: it would have
/// that too.
static STARTING: Mutex<()> = Mutex::new(());
pub fn alone<T>(f: impl FnOnce() -> T) -> T {
    let _one = STARTING.lock().unwrap();
    f()
}
/// Windows has no such limit.
pub fn have_more_files() {}

struct Console {
    out: Mutex<Reading>,
    input: Own,
    typing: Mutex<()>,
    /// Changes of its size go in there; without it the console ends, and tells its programs.
    signal: Mutex<Option<Own>>,
    host: Own,
    program: Own,
}

/// Our end of a pipe, read ahead.
pub struct Reading {
    pipe: Own,
    done: Own,
    to: Box<(Overlapped, [u8; 64 << 10])>,
    waits: bool,
    /// What is there and was not taken yet.
    has: (usize, usize),
    over: bool,
}
// SAFETY: used by one thread at a time.
unsafe impl Send for Reading {}
impl Reading {
    /// `had`: what somebody else has read of it already.
    pub fn new(pipe: Own, had: &[u8]) -> io::Result<Reading> {
        let done = event()?;
        let mut r = Reading { to: Box::new((Overlapped { internal: [0; 2], offset: [0; 2], event: done.0 }, [0; 64 << 10])), pipe, done, waits: false, has: (0, had.len()), over: false };
        r.to.1[..had.len()].copy_from_slice(had);
        Ok(r)
    }
    /// It does not wait any more: what has come and was not taken.
    fn stop(&mut self) -> &[u8] {
        if std::mem::take(&mut self.waits) {
            let mut n = 0;
            // SAFETY: taken back, and waited for: nothing writes there any more.
            unsafe {
                CancelIoEx(self.pipe.0, &mut self.to.0);
                if GetOverlappedResult(self.pipe.0, &mut self.to.0, &mut n, 1) != 0 {
                    self.has = (0, n as usize);
                }
            }
        }
        &self.to.1[self.has.0..self.has.1]
    }
    /// The same without waiting, for the one that still reads when nobody else is to.
    pub fn has_come(&mut self) -> bool {
        if self.has.0 == self.has.1 && !self.waits {
            // SAFETY: as in `ready`.
            unsafe {
                ResetEvent(self.done.0);
                self.waits = ReadFile(self.pipe.0, self.to.1.as_mut_ptr(), self.to.1.len() as u32, null_mut(), &mut self.to.0) != 0 || GetLastError() == PENDING;
            }
        }
        // SAFETY: plain call; it is open.
        self.waits && unsafe { WaitForSingleObject(self.done.0, 0) == 0 } && !self.stop().is_empty()
    }
    /// False: not in time, or nobody is to read.
    pub fn ready(&mut self, ms: i32) -> bool {
        if self.has.0 < self.has.1 || self.over {
            return true;
        }
        if os::is_held() {
            return false;
        }
        // SAFETY: what it reads into stays where it is until it is done (`drop`).
        unsafe {
            if !self.waits {
                ResetEvent(self.done.0);
                if ReadFile(self.pipe.0, self.to.1.as_mut_ptr(), self.to.1.len() as u32, null_mut(), &mut self.to.0) == 0 && GetLastError() != PENDING {
                    self.over = true;
                    return true;
                }
                self.waits = true;
            }
            if WaitForMultipleObjects(2, [self.done.0, os::stops()].as_ptr(), 0, ms as u32) != 0 {
                return false;
            }
            let mut n = 0;
            self.waits = false;
            self.over = GetOverlappedResult(self.pipe.0, &mut self.to.0, &mut n, 0) == 0;
            self.has = (0, n as usize);
        }
        true
    }
    pub fn read(&mut self, b: &mut [u8]) -> usize {
        while self.ready(-1) && !self.over && self.has.0 == self.has.1 {}
        let n = b.len().min(self.has.1 - self.has.0);
        b[..n].copy_from_slice(&self.to.1[self.has.0..self.has.0 + n]);
        self.has.0 += n;
        n
    }
}
impl Drop for Reading {
    fn drop(&mut self) {
        self.stop();
    }
}

fn event() -> io::Result<Own> {
    // SAFETY: plain call.
    Own::new(unsafe { CreateEventW(null(), 1, 0, null()) }).ok_or_else(io::Error::last_os_error)
}
/// All of it within so many milliseconds; false: there was no room.
pub fn write(to: &Own, b: &[u8], ms: u32) -> bool {
    let Ok(done) = event() else { return false };
    let (mut o, mut n) = (Overlapped { internal: [0; 2], offset: [0; 2], event: done.0 }, 0);
    // SAFETY: both stay until it is done, or was taken back and is done with that.
    unsafe {
        if WriteFile(to.0, b.as_ptr(), b.len() as u32, null_mut(), &mut o) == 0 && GetLastError() != PENDING {
            return false;
        }
        if WaitForSingleObject(done.0, ms) != 0 {
            CancelIoEx(to.0, &mut o);
        }
        GetOverlappedResult(to.0, &mut o, &mut n, 1) != 0 && n as usize == b.len()
    }
}

/// Our end, which does not wait, and the console's.
fn pipe(reads: bool) -> io::Result<(Own, Own)> {
    static N: AtomicU32 = AtomicU32::new(0);
    let name = wide(&format!(r"\\.\pipe\carterm-{}-{}-{}", std::process::id(), N.fetch_add(1, SeqCst), crate::sys::hex(&crate::sys::random::<8>())));
    let end = |h| Own::new(h).ok_or_else(io::Error::last_os_error);
    // SAFETY: the name ends with a zero. It is the first of that name, and the only one; nobody
    // from another computer gets there.
    unsafe {
        let ours = end(CreateNamedPipeW(name.as_ptr(), if reads { 1 } else { 2 } | 0x4000_0000 | 0x0008_0000, 8, 1, 64 << 10, 64 << 10, 0, null()))?;
        let its = end(CreateFileW(name.as_ptr(), if reads { 0x4000_0000 } else { 0x8000_0000 }, 0, null(), 3, 0, null_mut()))?;
        Ok((ours, its))
    }
}

type Create = unsafe extern "system" fn(Coord, Handle, Handle, u32, *mut Handle) -> i32;
/// Microsoft's newer one, which comes along: it is several times as fast as that of the system,
/// and the same on every Windows.
fn create() -> Create {
    static F: OnceLock<Create> = OnceLock::new();
    *F.get_or_init(|| {
        let p = Some(ssh::part("conpty.dll")).filter(|p| p.is_file());
        // SAFETY: the names end with a zero, and the function is what its header says.
        let f = p.map(|p| unsafe {
            let m = LoadLibraryW(wide(p).as_ptr());
            if m.is_null() { null_mut() } else { GetProcAddress(m, c"ConptyCreatePseudoConsole".as_ptr().cast()) }
        });
        match f.filter(|f| !f.is_null()) {
            // SAFETY: as above.
            Some(f) => unsafe { transmute::<*mut c_void, Create>(f) },
            None => CreatePseudoConsole,
        }
    })
}

fn place(size: Size) -> (i16, i16) {
    let n = |n: u16| n.clamp(1, 9999) as i16;
    (n(size.cols), n(size.rows))
}

impl Console {
    fn start(argv: &[String], cwd: &str, env: &BTreeMap<String, String>, size: Size) -> io::Result<(i32, Console)> {
        let (out, its_out) = pipe(true)?;
        let (input, its_input) = pipe(false)?;
        let (x, y) = place(size);
        // The environment is `env` alone, in the order that Windows wants.
        let mut all: Vec<_> = env.iter().filter(|(k, v)| !k.is_empty() && !k.contains(['=', '\0']) && !v.contains('\0')).collect();
        all.sort_by_key(|(k, _)| k.to_uppercase());
        let env: Vec<u16> = all.iter().flat_map(|(k, v)| wide(&format!("{k}={v}"))).chain([0]).collect();
        let (mut line, cwd) = (wide(&os::joined(argv)), wide(os::own(cwd)));
        let _one = STARTING.lock().unwrap();
        // SAFETY: what is pointed to lives until the call returns; all handles are ours.
        unsafe {
            let mut pc = null_mut();
            let r = create()(Coord { x, y }, its_input.0, its_out.0, 0, &mut pc);
            if r != 0 {
                return Err(io::Error::other(format!("no pseudo-console: {r:#x}")));
            }
            // What it is made of has been the same since there is one, and Windows itself counts on
            // that: where changes of its size go, what keeps it without a program, and its process.
            let [signal, keeps, host] = pc.cast::<[Handle; 3]>().read().map(Own);
            let (mut n, mut pi): (usize, Started) = (0, zeroed());
            InitializeProcThreadAttributeList(null_mut(), 1, 0, &mut n);
            let mut list = vec![0usize; n.div_ceil(8)];
            let l = list.as_mut_ptr().cast();
            let ok = InitializeProcThreadAttributeList(l, 1, 0, &mut n) != 0 && {
                let mut si: StartupInfo = zeroed();
                (si.cb, si.list) = (size_of::<StartupInfo>() as u32, l);
                // Its three ends are the console's, not those of whoever started us.
                si.flags = 0x100;
                UpdateProcThreadAttribute(l, 0, 0x20016, pc, 8, null_mut(), null_mut()) != 0
                    && CreateProcessW(null(), line.as_mut_ptr(), null(), null(), 0, 0x80000 | 0x400, env.as_ptr(), cwd.as_ptr(), &si, &mut pi) != 0
            };
            let e = io::Error::last_os_error();
            if !l.is_null() {
                DeleteProcThreadAttributeList(l);
            }
            HeapFree(GetProcessHeap(), 0, pc);
            if !ok {
                return Err(e);
            }
            drop(Own(pi.thread));
            // From now on it goes with the last program that has it.
            drop(keeps);
            Ok((pi.pid as i32, Console { out: Reading::new(out, &[])?.into(), input, typing: Mutex::default(), signal: Some(signal).into(), host, program: Own(pi.process) }))
        }
    }
    fn resize(&self, size: Size) {
        let ((x, y), mut n) = (place(size), 0);
        let b: Vec<u8> = [8, x as u16, y as u16].into_iter().flat_map(u16::to_le_bytes).collect();
        if let Some(s) = &*self.signal.lock().unwrap() {
            // SAFETY: as much is there.
            unsafe { WriteFile(s.0, b.as_ptr(), b.len() as u32, &mut n, null_mut()) };
        }
    }
}

/// For another version of us.
#[derive(Default, Serialize, Deserialize)]
pub struct Saved {
    pid: i32,
    /// Those of a console, as they are called there: what it prints, what is typed, where changes
    /// of its size go, itself, its program.
    console: Option<[usize; 5]>,
    /// What was read of it already.
    read: Vec<u8>,
    far: Option<ssh::Saved>,
}
impl Pty {
    /// Whoever was reading has stopped, and what somebody has typed is there. Behind `os::hold`.
    pub fn stops(&self) {
        match &self.its {
            Its::Console(c) => {
                c.out.lock().unwrap().stop();
                drop(c.typing.lock().unwrap());
            }
            Its::Far(f) => f.stops(),
        }
    }
    /// Behind `stops`. `to`: that process, and its number.
    pub fn given(&self, to: Handle, pid: u32) -> io::Result<Saved> {
        let mut r = Saved { pid: self.pid, ..Saved::default() };
        match &self.its {
            Its::Far(f) => r.far = f.given(pid)?,
            Its::Console(c) => {
                let mut out = c.out.lock().unwrap();
                r.read = out.stop().into();
                let signal = c.signal.lock().unwrap();
                let all = [out.pipe.0, c.input.0, signal.as_ref().map_or(null_mut(), |s| s.0), c.host.0, c.program.0];
                let mut there = [0; 5];
                for (h, t) in all.into_iter().zip(&mut there) {
                    let mut n = null_mut();
                    // SAFETY: ours are open, and room for the other. 2: for the same as ours.
                    if !h.is_null() && unsafe { DuplicateHandle(GetCurrentProcess(), h, to, &mut n, 0, 0, 2) } == 0 {
                        return Err(io::Error::last_os_error());
                    }
                    *t = n as usize;
                }
                r.console = Some(there);
            }
        }
        Ok(r)
    }
    pub fn taken(s: Saved) -> io::Result<Pty> {
        let its = match s.console {
            None => Its::Far(Far::taken(s.far)),
            Some(all) => {
                // Made for this process, which has them alone from here on.
                let [out, input, signal, host, program] = all.map(|h| Own::new(h as Handle));
                let no = || io::Error::from(io::ErrorKind::InvalidData);
                Its::Console(Console { out: Reading::new(out.ok_or_else(no)?, &s.read)?.into(), input: input.ok_or_else(no)?, typing: Mutex::default(), signal: signal.into(), host: host.ok_or_else(no)?, program: program.ok_or_else(no)? })
            }
        };
        Ok(Pty { pid: s.pid, its })
    }
    pub fn start(argv: Vec<String>, cwd: String, env: BTreeMap<String, String>, size: Size) -> io::Result<Pty> {
        if let Some(f) = Far::start(&argv, &env, size) {
            return Ok(Pty { pid: 0, its: Its::Far(f) });
        }
        if argv.is_empty() || argv.iter().any(|a| a.contains('\0')) {
            return Err(io::Error::other("no program"));
        }
        Console::start(&argv, &cwd, &env, size).map(|(pid, c)| Pty { pid, its: Its::Console(c) })
    }
    /// Nothing of it can be given to another process so.
    pub fn fd(&self) -> Option<BorrowedFd<'_>> {
        None
    }
    pub fn resize(&self, size: Size) {
        match &self.its {
            Its::Console(c) => c.resize(size),
            Its::Far(f) => f.resize(size),
        }
    }
    /// It has printed something, or nothing will follow: within so many milliseconds (-1: however long).
    pub fn prints(&self, ms: i32) -> bool {
        match &self.its {
            Its::Console(c) => loop {
                if c.out.lock().unwrap().ready(ms) {
                    return true;
                }
                if ms >= 0 {
                    return false;
                }
                os::while_held();
            },
            Its::Far(f) => f.prints(ms),
        }
    }
    /// 0 at the end of the output, when all who had the terminal open have closed it.
    pub fn read(&self, b: &mut [u8]) -> usize {
        match &self.its {
            Its::Console(c) => c.out.lock().unwrap().read(b),
            Its::Far(f) => f.read(b),
        }
    }
    /// An answer of the terminal. One that the program does not make room for is lost.
    pub fn answer(&self, b: &[u8]) {
        match &self.its {
            _ if b.is_empty() => {}
            Its::Console(c) => _ = write(&c.input, b, 0),
            Its::Far(f) => f.answer(b),
        }
    }
    /// What somebody types: all of it, if the program makes room within two seconds.
    pub fn typed(&self, b: &[u8]) -> bool {
        match &self.its {
            Its::Console(c) => {
                let _one = c.typing.lock().unwrap();
                b.is_empty() || write(&c.input, b, 2000)
            }
            Its::Far(f) => f.typed(b),
        }
    }
    pub fn line(&self) -> Mode {
        match &self.its {
            Its::Console(_) => Mode::Shown,
            Its::Far(f) => f.line(),
        }
    }
    pub fn front(&self) -> Option<i32> {
        (self.pid > 0).then(|| os::front(self.pid))
    }
    pub fn hang_up(&self) {
        match &self.its {
            Its::Console(c) => _ = c.signal.lock().unwrap().take(),
            Its::Far(f) => f.close(),
        }
    }
    pub fn kill(&self) {
        match &self.its {
            // SAFETY: plain calls; both are open.
            Its::Console(c) => unsafe {
                TerminateProcess(c.program.0, 1);
                TerminateProcess(c.host.0, 1);
            },
            Its::Far(f) => f.close(),
        }
    }
    pub fn ended(&self) {
        if let Its::Console(c) = &self.its {
            // SAFETY: plain call; it is open.
            unsafe { WaitForSingleObject(c.program.0, u32::MAX) };
        }
    }
    pub fn reap(&self) -> i32 {
        match &self.its {
            Its::Console(c) => {
                let mut n = 0;
                // SAFETY: room for it.
                unsafe { GetExitCodeProcess(c.program.0, &mut n) };
                n as i32
            }
            Its::Far(f) => f.status(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn ctrl_c_ends_what_runs() {
        // SAFETY: plain call. As when one has started us that heeds it no more.
        unsafe { SetConsoleCtrlHandler(null(), 1) };
        os::heeds_ctrl_c();
        let p = Pty::start(["ping", "-t", "127.0.0.1"].map(str::to_string).into(), os::home(), std::env::vars().collect(), Size { cols: 80, rows: 24, ..Size::default() }).unwrap();
        let (mut said, mut b, began) = (vec![], [0; 4096], Instant::now());
        let has = |s: &[u8], what: &[u8]| s.windows(what.len()).filter(|w| *w == what).count();
        while has(&said, b"127.0.0.1") < 3 && began.elapsed() < Duration::from_secs(10) {
            if p.prints(100) {
                let n = p.read(&mut b);
                said.extend_from_slice(&b[..n]);
            }
        }
        assert!(p.typed(b"\x03"));
        let Its::Console(c) = &p.its else { panic!() };
        // SAFETY: plain call; it is open.
        let ended = unsafe { WaitForSingleObject(c.program.0, 5000) == 0 };
        p.kill();
        assert!(ended, "{}", String::from_utf8_lossy(&said));
    }
}
