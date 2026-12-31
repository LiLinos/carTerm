//! carTerm as Windows shows it (technical-design.md §23.13): in the Start menu, among the startup
//! apps and the installed ones, and in the path of terminals. `wsl.rs` has the same names, for a
//! carTerm in the Linux of a Windows computer.
use crate::os;
use crate::win::*;
use crate::{own, setup, shell};
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use std::{env, fs, io};

pub fn is() -> bool {
    true
}
/// There since all of it was put there: once, and what the user takes away stays away.
fn mark() -> PathBuf {
    shell::folder().join("windows")
}
/// Whether something of it is there now.
pub fn is_on() -> bool {
    shortcuts().any(|s| is_ours(&s.0))
}
/// The installer does it, and nobody else (`add`).
pub fn on() {}

// Shortcuts.

const PROGRAMS: Guid = [0xa77f_5d77, 0x44c3_2e2b, 0xa6ab_a2a6, 0x514a_0501];
const STARTUP: Guid = [0xb97d_20bb, 0x4c97_f46a, 0x365e_10ba, 0x5408_4308];
/// Where Windows has those of this user, and what each of ours does.
fn shortcuts() -> impl Iterator<Item = (PathBuf, &'static str)> {
    let at = |which: &Guid| {
        let mut p = null_mut();
        // SAFETY: it ends with a zero, and is given back after its last use. 0x8000: made if it is missing.
        unsafe {
            SHGetKnownFolderPath(which, 0x8000, null_mut(), &mut p);
            let s = told(p).map(PathBuf::from);
            CoTaskMemFree(p.cast());
            s
        }
    };
    [(at(&PROGRAMS), "window"), (at(&STARTUP), "again")].into_iter().filter_map(|(d, what)| Some((d?.join("carTerm.lnk"), what)))
}
/// One of the system's objects; what it does stands in a table.
struct Object(*mut c_void);
impl Object {
    /// SAFETY: that function of it has to be of that kind.
    unsafe fn at<F: Copy>(&self, n: usize) -> F {
        unsafe { std::mem::transmute_copy(&*(*self.0.cast::<*const *const c_void>()).add(n)) }
    }
}
impl Drop for Object {
    fn drop(&mut self) {
        // SAFETY: the third of every object: nobody uses it after this.
        unsafe { self.at::<unsafe extern "system" fn(*mut c_void) -> u32>(2)(self.0) };
    }
}
fn shortcut(at: &Path, to: &Path, what: &str) -> io::Result<()> {
    type Text = unsafe extern "system" fn(*mut c_void, *const u16) -> i32;
    type Query = unsafe extern "system" fn(*mut c_void, *const Guid, *mut *mut c_void) -> i32;
    let of = |n| [n, 0, 0xc0, 0x4600_0000];
    let ok = |r: i32| if r < 0 { Err(io::Error::from_raw_os_error(r)) } else { Ok(()) };
    // SAFETY: the places are those of IShellLinkW and IPersistFile; every text ends with a zero and
    // is there until the call returns.
    unsafe {
        CoInitializeEx(null(), 2);
        let (mut link, mut file) = (null_mut(), null_mut());
        ok(CoCreateInstance(&of(0x21401), null_mut(), 1, &of(0x214f9), &mut link))?;
        let link = Object(link);
        for (n, s) in [(20, wide(to)), (11, wide(what)), (7, wide("carTerm")), (9, wide(to.parent().unwrap_or(to)))] {
            ok(link.at::<Text>(n)(link.0, s.as_ptr()))?;
        }
        ok(link.at::<Query>(0)(link.0, &of(0x10b), &mut file))?;
        let file = Object(file);
        ok(file.at::<unsafe extern "system" fn(*mut c_void, *const u16, i32) -> i32>(6)(file.0, wide(at).as_ptr(), 1))
    }
}
/// Another carTerm may stand there, that of a Linux here.
fn is_ours(at: &Path) -> bool {
    let (b, name) = (fs::read(at).unwrap_or_default(), "carterm-service.exe");
    let w: Vec<u8> = name.encode_utf16().flat_map(u16::to_le_bytes).collect();
    [name.as_bytes(), &w].iter().any(|n| b.windows(n.len()).any(|x| x == *n))
}

// What Windows keeps in its registry; `at`: which part of it (`USER`).

const APP: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\carTerm";
/// Texts that Windows is to fill in are of another kind than the rest; as they stand there.
fn text(at: Handle, key: &str, name: &str) -> Option<(u32, String)> {
    let (key, name) = (wide(key), wide(name));
    let (mut kind, mut n) = (0, 0);
    // SAFETY: room for as much as was said before. Both kinds, and nothing filled in.
    unsafe {
        let get = |to, kind: &mut u32, n: &mut u32| RegGetValueW(at, key.as_ptr(), name.as_ptr(), 0x1000_0006, kind, to, n);
        if get(null_mut(), &mut kind, &mut n) != 0 {
            return None;
        }
        let mut b = vec![0u16; n as usize / 2 + 1];
        (get(b.as_mut_ptr(), &mut kind, &mut n) == 0).then(|| (kind, narrow(&b)))
    }
}
/// The Linuxes that WSL has for this user, but for those that a program has for itself.
pub fn linuxes() -> Vec<String> {
    const KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Lxss";
    let (mut key, mut all) = (null_mut(), vec![]);
    // SAFETY: closed after its last use. 9: to be read, and what is below it.
    unsafe {
        if RegOpenKeyExW(USER, wide(KEY).as_ptr(), 0, 9, &mut key) != 0 {
            return all;
        }
        for i in 0.. {
            let (mut name, mut n) = ([0u16; 256], 256);
            if RegEnumKeyExW(key, i, name.as_mut_ptr(), &mut n, null(), null_mut(), null_mut(), null_mut()) != 0 {
                break;
            }
            all.extend(text(USER, &format!(r"{KEY}\{}", narrow(&name)), "DistributionName").map(|t| t.1));
        }
        RegCloseKey(key);
    }
    all.retain(|n: &String| !["docker-desktop", "rancher-desktop"].iter().any(|p| n.starts_with(p)));
    all
}
fn set(at: Handle, key: &str, name: &str, kind: u32, v: &[u8]) -> bool {
    // SAFETY: as long as is said.
    unsafe { RegSetKeyValueW(at, wide(key).as_ptr(), wide(name).as_ptr(), kind, v.as_ptr().cast(), v.len() as u32) == 0 }
}
fn set_text(at: Handle, key: &str, name: &str, kind: u32, v: &str) -> bool {
    set(at, key, name, kind, &wide(v).into_iter().flat_map(u16::to_le_bytes).collect::<Vec<_>>())
}
/// The user's part of the path: with that folder in it, or without, and then to the letter as it
/// was before. None: it is so.
fn path_with(path: &str, dir: &str, on: bool) -> Option<String> {
    let is = |p: &&str| p.trim_end_matches('\\').eq_ignore_ascii_case(dir);
    let has = path.split(';').any(|p| is(&p));
    match on {
        true => (!has).then(|| match path {
            "" => dir.into(),
            p if p.ends_with(';') => format!("{p}{dir};"),
            p => format!("{p};{dir}"),
        }),
        false => has.then(|| path.split(';').filter(|p| !is(p)).collect::<Vec<_>>().join(";")),
    }
}
/// Terminals that are opened from now on find `carterm`, or do not any more.
fn in_path(at: Handle, on: bool) {
    // 2: a text to be filled in, as Windows has it itself.
    let (kind, path) = text(at, "Environment", "Path").unwrap_or((2, String::new()));
    if let Some(new) = path_with(&path, &os::ours().join("bin").to_string_lossy(), on) {
        set_text(at, "Environment", "Path", kind, &new);
    }
}
fn installed(at: Handle, version: &str) {
    let (all, program) = (os::ours(), own::program());
    fn size(p: &Path) -> u64 {
        fs::read_dir(p).into_iter().flatten().flatten().map(|e| e.metadata().map_or(0, |m| if m.is_dir() { size(&e.path()) } else { m.len() })).sum()
    }
    for (name, v) in [("DisplayName", "carTerm"), ("DisplayVersion", version), ("DisplayIcon", &program), ("InstallLocation", &all.to_string_lossy()), ("URLInfoAbout", "https://github.com/LiLinos/carTerm"), ("UninstallString", &format!("\"{program}\" uninstall"))] {
        set_text(at, APP, name, 1, v);
    }
    for (name, v) in [("EstimatedSize", (size(&all.join("bin")) + size(&all.join("page"))) as u32 >> 10), ("NoModify", 1), ("NoRepair", 1)] {
        set(at, APP, name, 4, &v.to_le_bytes());
    }
}
/// The user's part of the path has changed.
fn tell() {
    // SAFETY: to all windows, which have a second each; the name ends with a zero.
    unsafe { SendMessageTimeoutW(0xffff as Handle, 0x1a, 0, wide("Environment").as_ptr(), 2, 1000, null_mut()) };
}

/// All that Windows has of it from now on. Every version says which it is; the rest is done once.
pub fn add(version: &str) {
    // Nothing has run yet that has made the folder for it.
    let _ = fs::create_dir_all(shell::folder());
    let is_new = !mark().exists();
    if is_new && fs::write(mark(), "").is_err() {
        return;
    }
    installed(USER, version);
    if is_new {
        in_path(USER, true);
        tell();
        let program = own::program();
        shortcuts().for_each(|(at, what)| _ = shortcut(&at, Path::new(&program), what));
    }
}
pub fn off() {
    if fs::remove_file(mark()).is_ok() {
        shortcuts().filter(|s| is_ours(&s.0)).for_each(|(at, _)| _ = fs::remove_file(at));
        in_path(USER, false);
        tell();
        // SAFETY: the name ends with a zero.
        unsafe { RegDeleteTreeW(USER, wide(APP).as_ptr()) };
    }
}

// Windows.

/// Something to say, and nobody at a terminal; whether the answer is yes. `kind`: which buttons, and which picture.
fn say(text: &str, kind: u32) -> bool {
    // SAFETY: both end with a zero. In front of what is there.
    unsafe { MessageBoxW(null_mut(), wide(text).as_ptr(), wide("carTerm").as_ptr(), kind | 0x1_0000) == 6 }
}
/// What the entry in the Start menu does.
pub fn window() -> io::Result<()> {
    setup::window().inspect_err(|e| _ = say(&e.to_string(), 0x30))
}
/// What the list of installed apps does; it was asked there already whether to.
pub fn uninstall() -> io::Result<()> {
    if !say(&setup::farewell()?, 0x124) {
        return Ok(());
    }
    shell::quit().map(|()| setup::take_away()).inspect_err(|e| _ = say(&e.to_string(), 0x30))
}
/// For a Linux here: Windows itself does not stop.
pub fn hold() -> io::Result<()> {
    Err(io::ErrorKind::Unsupported.into())
}

fn chrome() -> Option<PathBuf> {
    // The last: installed for one user only.
    ["ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA"].iter().filter_map(|k| Some(PathBuf::from(env::var_os(k)?).join(r"Google\Chrome\Application\chrome.exe"))).find(|p| p.is_file())
}
/// A window of its own by Chrome; where there is none, the browser that the user has.
pub fn show(port: u64, digits: Option<&str>) {
    let url = format!("http://localhost:{port}/{}", digits.map_or(String::new(), |d| format!("#{d}")));
    if chrome().is_none_or(|c| os::set_free(&c, &[format!("--app={url}")]).is_err()) {
        // SAFETY: both end with a zero. 1: seen.
        unsafe { ShellExecuteW(null_mut(), wide("open").as_ptr(), wide(&url).as_ptr(), null(), null(), 1) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_shortcut() {
        let at = env::temp_dir().join(format!("carterm 快捷-{}.lnk", std::process::id()));
        let to = PathBuf::from(env::var_os("SystemRoot").unwrap()).join(r"System32\carterm-service.exe");
        shortcut(&at, &to, "window").unwrap();
        assert!(is_ours(&at));
        let b = fs::read(&at).unwrap();
        assert!(b.windows(12).any(|w| w == "window".encode_utf16().flat_map(u16::to_le_bytes).collect::<Vec<_>>()));
        shortcut(&at, &to.with_file_name("conhost.exe"), "window").unwrap();
        assert!(!is_ours(&at));
        fs::remove_file(at).unwrap();
        assert_eq!(shortcuts().map(|s| (s.0.parent().unwrap().file_name().unwrap().to_owned(), s.1)).collect::<Vec<_>>(), [("Programs".into(), "window"), ("Startup".into(), "again")]);
    }
    #[test]
    fn a_folder_in_the_path() {
        let d = r"C:\Users\a b\AppData\Local\carTerm\bin";
        for (p, with) in [("", d.to_string()), (r"%USERPROFILE%\x;", format!(r"%USERPROFILE%\x;{d};")), (r"C:\y", format!(r"C:\y;{d}"))] {
            assert_eq!(path_with(p, d, true).unwrap(), with);
            assert_eq!(path_with(&with, d, true), None);
            assert_eq!(path_with(&with, d, false).unwrap(), p);
        }
        assert_eq!(path_with(&format!(r"a;{}\;b", d.to_uppercase()), d, false).unwrap(), "a;b");
        assert_eq!(path_with("a;;b", d, false), None);
        // What is there is read as it stands.
        assert!(text(USER, "Environment", "TEMP").is_some_and(|(k, t)| k != 2 || t.contains('%')));
    }
    #[test]
    fn what_windows_keeps() {
        // One of our own, in a file.
        let file = env::temp_dir().join(format!("carterm-{}.hive", std::process::id()));
        let mut at = null_mut();
        // SAFETY: room for it; everything may be done with it, by this process alone.
        assert_eq!(unsafe { RegLoadAppKeyW(wide(&file).as_ptr(), &mut at, 0xf003f, 1, 0) }, 0);
        in_path(at, true);
        let bin = os::ours().join("bin").to_string_lossy().into_owned();
        assert_eq!(text(at, "Environment", "Path"), Some((2, bin.clone())));
        set_text(at, "Environment", "Path", 2, r"%USERPROFILE%\bin;");
        in_path(at, true);
        in_path(at, true);
        assert_eq!(text(at, "Environment", "Path"), Some((2, format!(r"%USERPROFILE%\bin;{bin};"))));
        in_path(at, false);
        assert_eq!(text(at, "Environment", "Path"), Some((2, r"%USERPROFILE%\bin;".into())));
        installed(at, "1.2.3");
        assert_eq!(text(at, APP, "DisplayVersion"), Some((1, "1.2.3".into())));
        assert!(text(at, APP, "UninstallString").unwrap().1.ends_with(".exe\" uninstall"));
        drop(Own::new(at));
        // Windows writes two more beside it.
        for end in ["", ".LOG1", ".LOG2"] {
            fs::remove_file(format!("{}{end}", file.display())).unwrap();
        }
    }
}
