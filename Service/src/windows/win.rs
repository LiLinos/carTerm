//! What the service uses of Windows, as its headers have it.
#![allow(clippy::upper_case_acronyms)]
use std::ffi::{OsStr, OsString, c_void};
use std::os::windows::ffi::{OsStrExt, OsStringExt};

pub type Handle = *mut c_void;
pub const INVALID: Handle = -1isize as Handle;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Coord {
    pub x: i16,
    pub y: i16,
}
#[repr(C)]
pub struct StartupInfo {
    pub cb: u32,
    pub reserved: *mut u16,
    pub desktop: *mut u16,
    pub title: *mut u16,
    pub place: [u32; 7],
    pub flags: u32,
    pub show: u16,
    pub cb2: u16,
    pub reserved2: *mut u8,
    pub ends: [Handle; 3],
    pub list: *mut c_void,
}
#[repr(C)]
pub struct Started {
    pub process: Handle,
    pub thread: Handle,
    pub pid: u32,
    pub tid: u32,
}
#[repr(C)]
pub struct Overlapped {
    pub internal: [usize; 2],
    pub offset: [u32; 2],
    pub event: Handle,
}
#[repr(C)]
pub struct ProcessEntry {
    pub size: u32,
    pub usage: u32,
    pub pid: u32,
    pub heap: usize,
    pub module: u32,
    pub threads: u32,
    pub parent: u32,
    pub priority: i32,
    pub flags: u32,
    pub name: [u16; 260],
}
#[repr(C)]
#[derive(Default)]
pub struct Basic {
    pub status: usize,
    pub peb: usize,
    pub rest: [usize; 4],
}
#[repr(C)]
pub struct Local {
    pub family: u16,
    pub path: [u8; 108],
}

#[repr(C)]
pub struct Poll {
    pub socket: usize,
    pub events: i16,
    pub back: i16,
}

/// What another process makes the same socket of.
#[repr(C, align(4))]
pub struct Socket(pub [u8; 628]);
/// How the user gets to the internet, by what they have set in Windows.
#[repr(C)]
pub struct Proxy {
    pub detects: i32,
    /// Where it is said, by whom, and for which not.
    pub texts: [*mut u16; 3],
}
/// The number that something is known by there, as it lies in memory.
pub type Guid = [u32; 4];

pub const PENDING: u32 = 997;
/// What a user has set (HKEY_CURRENT_USER).
pub const USER: Handle = -0x7fff_ffffisize as Handle;

#[link(name = "kernel32")]
unsafe extern "system" {
    /// CONSOLE_SCREEN_BUFFER_INFO: the window's left, top, right and bottom are at 5.
    pub fn GetConsoleScreenBufferInfo(h: Handle, i: *mut [i16; 11]) -> i32;
    /// TIME_ZONE_INFORMATION: minutes at 0, those more in winter at 21, in summer at 42. 2: summer.
    pub fn GetTimeZoneInformation(i: *mut [i32; 43]) -> u32;
    pub fn CloseHandle(h: Handle) -> i32;
    pub fn GetLastError() -> u32;
    pub fn GetCurrentProcess() -> Handle;
    pub fn DuplicateHandle(sp: Handle, s: Handle, tp: Handle, t: *mut Handle, access: u32, inherit: i32, options: u32) -> i32;
    pub fn WaitForSingleObject(h: Handle, ms: u32) -> u32;
    pub fn WaitForMultipleObjects(n: u32, h: *const Handle, all: i32, ms: u32) -> u32;
    pub fn CreateEventW(sa: *const c_void, manual: i32, set: i32, name: *const u16) -> Handle;
    pub fn SetEvent(h: Handle) -> i32;
    pub fn ResetEvent(h: Handle) -> i32;

    pub fn CreatePseudoConsole(size: Coord, input: Handle, output: Handle, flags: u32, pc: *mut Handle) -> i32;
    pub fn CreateNamedPipeW(name: *const u16, open: u32, mode: u32, most: u32, out: u32, input: u32, timeout: u32, sa: *const c_void) -> Handle;
    pub fn CreateFileW(name: *const u16, access: u32, share: u32, sa: *const c_void, how: u32, flags: u32, template: Handle) -> Handle;
    pub fn ReadFile(h: Handle, b: *mut u8, n: u32, got: *mut u32, o: *mut Overlapped) -> i32;
    pub fn WriteFile(h: Handle, b: *const u8, n: u32, got: *mut u32, o: *mut Overlapped) -> i32;
    pub fn GetOverlappedResult(h: Handle, o: *mut Overlapped, n: *mut u32, wait: i32) -> i32;
    pub fn CancelIoEx(h: Handle, o: *mut Overlapped) -> i32;

    pub fn InitializeProcThreadAttributeList(l: *mut c_void, n: u32, flags: u32, size: *mut usize) -> i32;
    pub fn UpdateProcThreadAttribute(l: *mut c_void, flags: u32, what: usize, v: *mut c_void, size: usize, before: *mut c_void, back: *mut usize) -> i32;
    pub fn DeleteProcThreadAttributeList(l: *mut c_void);
    pub fn CreateProcessW(app: *const u16, line: *mut u16, pa: *const c_void, ta: *const c_void, inherit: i32, flags: u32, env: *const u16, cwd: *const u16, si: *const StartupInfo, pi: *mut Started) -> i32;
    pub fn OpenProcess(access: u32, inherit: i32, pid: u32) -> Handle;
    pub fn TerminateProcess(h: Handle, code: u32) -> i32;
    pub fn GetExitCodeProcess(h: Handle, code: *mut u32) -> i32;
    pub fn GetProcessTimes(h: Handle, made: *mut u64, ended: *mut u64, kernel: *mut u64, user: *mut u64) -> i32;
    pub fn QueryFullProcessImageNameW(h: Handle, flags: u32, name: *mut u16, n: *mut u32) -> i32;
    pub fn ReadProcessMemory(h: Handle, at: usize, to: *mut c_void, n: usize, got: *mut usize) -> i32;
    pub fn CreateToolhelp32Snapshot(flags: u32, pid: u32) -> Handle;
    pub fn Process32FirstW(h: Handle, e: *mut ProcessEntry) -> i32;
    pub fn Process32NextW(h: Handle, e: *mut ProcessEntry) -> i32;

    pub fn CreateJobObjectW(sa: *const c_void, name: *const u16) -> Handle;
    pub fn SetInformationJobObject(j: Handle, what: u32, v: *const c_void, n: u32) -> i32;
    pub fn AssignProcessToJobObject(j: Handle, p: Handle) -> i32;
    pub fn GetProcessHeap() -> Handle;
    pub fn HeapFree(h: Handle, flags: u32, p: *mut c_void) -> i32;
    pub fn LoadLibraryW(name: *const u16) -> Handle;
    pub fn GetProcAddress(m: Handle, name: *const u8) -> *mut c_void;
    pub fn GetLogicalDrives() -> u32;
    pub fn GetDiskFreeSpaceExW(dir: *const u16, own: *mut u64, all: *mut u64, free: *mut u64) -> i32;
    pub fn GetSystemTimes(idle: *mut u64, kernel: *mut u64, user: *mut u64) -> i32;
    pub fn GlobalMemoryStatusEx(to: *mut [u64; 8]) -> i32;
    pub fn SetHandleInformation(h: Handle, mask: u32, flags: u32) -> i32;
    pub fn ReplaceFileW(old: *const u16, new: *const u16, copy: *const u16, flags: u32, a: *mut c_void, b: *mut c_void) -> i32;
    pub fn AttachConsole(pid: u32) -> i32;
    pub fn GetConsoleCP() -> u32;
    pub fn SetConsoleCtrlHandler(handler: *const c_void, add: i32) -> i32;
    pub fn GetUserDefaultUILanguage() -> u16;
    pub fn GlobalFree(p: *mut c_void) -> *mut c_void;
}
#[link(name = "ntdll")]
unsafe extern "system" {
    pub fn NtQueryInformationProcess(h: Handle, what: u32, to: *mut c_void, n: u32, got: *mut u32) -> i32;
}
#[link(name = "bcrypt")]
unsafe extern "system" {
    pub fn BCryptGenRandom(by: Handle, b: *mut u8, n: u32, flags: u32) -> i32;
}
#[link(name = "ws2_32")]
unsafe extern "system" {
    pub fn socket(family: i32, kind: i32, protocol: i32) -> usize;
    pub fn bind(s: usize, a: *const Local, n: i32) -> i32;
    pub fn listen(s: usize, n: i32) -> i32;
    pub fn connect(s: usize, a: *const Local, n: i32) -> i32;
    pub fn accept(s: usize, a: *mut c_void, n: *mut i32) -> usize;
    pub fn WSAGetLastError() -> i32;
    pub fn WSAPoll(p: *mut Poll, n: u32, ms: i32) -> i32;
    pub fn WSAIoctl(s: usize, what: u32, a: *const c_void, na: u32, b: *mut c_void, nb: u32, got: *mut u32, o: *mut c_void, done: *mut c_void) -> i32;
    pub fn WSADuplicateSocketW(s: usize, pid: u32, to: *mut Socket) -> i32;
    pub fn WSASocketW(family: i32, kind: i32, protocol: i32, from: *const Socket, group: u32, flags: u32) -> usize;
}
#[link(name = "advapi32")]
unsafe extern "system" {
    pub fn OpenProcessToken(h: Handle, access: u32, t: *mut Handle) -> i32;
    pub fn RegGetValueW(key: Handle, of: *const u16, name: *const u16, flags: u32, kind: *mut u32, to: *mut u16, n: *mut u32) -> i32;
    pub fn RegSetKeyValueW(key: Handle, of: *const u16, name: *const u16, kind: u32, v: *const c_void, n: u32) -> i32;
    pub fn RegDeleteTreeW(key: Handle, of: *const u16) -> i32;
    pub fn RegOpenKeyExW(key: Handle, of: *const u16, zero: u32, access: u32, to: *mut Handle) -> i32;
    pub fn RegEnumKeyExW(key: Handle, i: u32, name: *mut u16, n: *mut u32, zero: *const c_void, class: *mut u16, nc: *mut u32, when: *mut c_void) -> i32;
    pub fn RegCloseKey(key: Handle) -> i32;
    #[cfg(test)]
    pub fn RegLoadAppKeyW(file: *const u16, key: *mut Handle, access: u32, how: u32, zero: u32) -> i32;
}
#[link(name = "ole32")]
unsafe extern "system" {
    pub fn CoInitializeEx(zero: *const c_void, how: u32) -> i32;
    pub fn CoCreateInstance(class: *const Guid, outer: *mut c_void, how: u32, what: *const Guid, to: *mut *mut c_void) -> i32;
    pub fn CoTaskMemFree(p: *mut c_void);
}
#[link(name = "shell32")]
unsafe extern "system" {
    pub fn SHGetKnownFolderPath(which: *const Guid, flags: u32, token: Handle, to: *mut *mut u16) -> i32;
    pub fn ShellExecuteW(window: Handle, verb: *const u16, file: *const u16, words: *const u16, cwd: *const u16, show: i32) -> Handle;
}
#[link(name = "user32")]
unsafe extern "system" {
    pub fn MessageBoxW(window: Handle, text: *const u16, title: *const u16, kind: u32) -> i32;
    pub fn SendMessageTimeoutW(window: Handle, message: u32, a: usize, b: *const u16, how: u32, ms: u32, back: *mut usize) -> isize;
}
#[link(name = "winhttp")]
unsafe extern "system" {
    pub fn WinHttpGetIEProxyConfigForCurrentUser(to: *mut Proxy) -> i32;
}
#[link(name = "iphlpapi")]
unsafe extern "system" {
    pub fn GetExtendedTcpTable(to: *mut u8, n: *mut u32, sorted: i32, family: u32, what: u32, zero: u32) -> u32;
    pub fn NotifyAddrChange(h: *mut Handle, o: *mut Overlapped) -> u32;
    pub fn CancelIPChangeNotify(o: *mut Overlapped) -> i32;
    pub fn GetBestInterface(to: u32, i: *mut u32) -> u32;
    pub fn GetIfEntry2(to: *mut [u64; 169]) -> u32;
}
#[link(name = "userenv")]
unsafe extern "system" {
    pub fn CreateEnvironmentBlock(to: *mut *mut u16, token: Handle, inherit: i32) -> i32;
    pub fn DestroyEnvironmentBlock(b: *mut u16) -> i32;
}

/// For Windows: UTF-16, with a zero behind it.
pub fn wide(s: impl AsRef<OsStr>) -> Vec<u16> {
    s.as_ref().encode_wide().chain([0]).collect()
}
/// Up to the zero.
pub fn narrow(w: &[u16]) -> String {
    String::from_utf16_lossy(&w[..w.iter().position(|c| *c == 0).unwrap_or(w.len())])
}
/// SAFETY: null, or it ends with a zero.
pub unsafe fn told(p: *const u16) -> Option<OsString> {
    // SAFETY: up to there, as is said.
    (!p.is_null()).then(|| unsafe { OsString::from_wide(std::slice::from_raw_parts(p, (0..).take_while(|i| *p.add(*i) != 0).count())) })
}

/// One that is closed with its owner.
pub struct Own(pub Handle);
// SAFETY: a handle is of the whole process.
unsafe impl Send for Own {}
unsafe impl Sync for Own {}
impl Own {
    /// None: there is none.
    pub fn new(h: Handle) -> Option<Own> {
        (!h.is_null() && h != INVALID).then_some(Own(h))
    }
}
impl Drop for Own {
    fn drop(&mut self) {
        // SAFETY: ours, and nobody has it after this.
        unsafe { CloseHandle(self.0) };
    }
}
