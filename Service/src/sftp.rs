//! Files of another machine, over the ssh that this one has to it (technical-design.md §23.11):
//! as much of SFTP 3 as `files` needs, one question after the other. `SFTPKit` is carTerm's own.
use crate::files::Look;
use crate::{os, sys};
use std::collections::HashMap;
use std::io::{self, BufReader, ErrorKind, Read, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

const PIECE: usize = 32 << 10;
/// Pieces asked for at once.
const AHEAD: usize = 32;
const READ: u32 = 1;
const WRITE: u32 = 2;
const CREATE: u32 = 8;
const TRUNCATE: u32 = 16;
const EXCLUSIVE: u32 = 32;

pub struct Sftp {
    child: Child,
    to: ChildStdin,
    from: BufReader<ChildStdout>,
    last: u32,
    /// It can put a file in the place of another.
    replaces: bool,
}
impl Drop for Sftp {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// What is said of a file, as far as it is.
#[derive(Default)]
pub struct Set {
    pub size: Option<u64>,
    pub owner: Option<(u32, u32)>,
    pub mode: Option<u32>,
    /// When it was read and changed last, in seconds since 1970.
    pub times: Option<(u32, u32)>,
    pub hidden: bool,
}

/// What a message says, bit by bit.
pub struct Said<'a>(pub &'a [u8]);
impl<'a> Said<'a> {
    fn some(&mut self, n: usize) -> io::Result<&'a [u8]> {
        let (a, b) = self.0.split_at_checked(n).ok_or(ErrorKind::InvalidData)?;
        self.0 = b;
        Ok(a)
    }
    pub fn int(&mut self) -> io::Result<u32> {
        Ok(u32::from_be_bytes(self.some(4)?.try_into().expect("four")))
    }
    pub fn long(&mut self) -> io::Result<u64> {
        Ok((self.int()? as u64) << 32 | self.int()? as u64)
    }
    pub fn bytes(&mut self) -> io::Result<&'a [u8]> {
        let n = self.int()? as usize;
        self.some(n)
    }
    pub fn set(&mut self) -> io::Result<Set> {
        let has = self.int()?;
        let mut s = Set::default();
        if has & 1 != 0 {
            s.size = Some(self.long()?);
        }
        if has & 2 != 0 {
            s.owner = Some((self.int()?, self.int()?));
        }
        if has & 4 != 0 {
            s.mode = Some(self.int()?);
        }
        if has & 8 != 0 {
            s.times = Some((self.int()?, self.int()?));
        }
        if has & 0x8000_0000 != 0 {
            for _ in 0..self.int()? {
                let (name, _) = (self.bytes()?, self.bytes()?);
                s.hidden |= name == crate::sftpd::HIDDEN.as_bytes();
            }
        }
        Ok(s)
    }
    pub fn look(&mut self) -> io::Result<Look> {
        let s = self.set()?;
        Ok(Look { size: s.size.unwrap_or(0), owner: s.owner.unwrap_or_default(), mode: s.mode.unwrap_or(0), modified: s.times.map_or(0, |t| t.1 as i64), nanos: None, hidden: s.hidden })
    }
}
pub fn bytes(b: &[u8]) -> Vec<u8> {
    [&(b.len() as u32).to_be_bytes()[..], b].concat()
}
fn mode(m: u32) -> Vec<u8> {
    [4u32.to_be_bytes(), (m & 0o7777).to_be_bytes()].concat()
}
fn gone(_: io::Error) -> io::Error {
    ErrorKind::NotConnected.into()
}

impl Sftp {
    /// `argv`: what has an SFTP server at its other end.
    pub fn start(argv: &[String]) -> io::Result<Sftp> {
        let (program, rest) = argv.split_first().ok_or(ErrorKind::NotConnected)?;
        let mut child = os::quietly(Command::new(program).args(rest)).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
        let (to, from) = (child.stdin.take().expect("piped"), BufReader::new(child.stdout.take().expect("piped")));
        let mut s = Sftp { child, to, from, last: 0, replaces: false };
        s.put(1, &3u32.to_be_bytes())?;
        let (kind, b) = s.next()?;
        let mut a = Said(&b);
        if kind != 2 || a.int()? < 3 {
            return Err(ErrorKind::NotConnected.into());
        }
        while let (Ok(name), Ok(_)) = (a.bytes(), a.bytes()) {
            s.replaces |= name == b"posix-rename@openssh.com";
        }
        Ok(s)
    }

    fn put(&mut self, kind: u8, b: &[u8]) -> io::Result<()> {
        let m = [&(b.len() as u32 + 1).to_be_bytes()[..], &[kind], b].concat();
        self.to.write_all(&m).and_then(|()| self.to.flush()).map_err(gone)
    }
    fn next(&mut self) -> io::Result<(u8, Vec<u8>)> {
        let mut n = [0; 4];
        self.from.read_exact(&mut n).map_err(gone)?;
        let n = u32::from_be_bytes(n) as usize;
        // Something else speaks there: a greeting of the login shell, say.
        if n == 0 || n > 1 << 20 {
            return Err(ErrorKind::NotConnected.into());
        }
        let mut b = vec![0; n];
        self.from.read_exact(&mut b).map_err(gone)?;
        let rest = b.split_off(1);
        Ok((b[0], rest))
    }
    fn send(&mut self, kind: u8, parts: &[&[u8]]) -> io::Result<u32> {
        self.last += 1;
        let b = [&self.last.to_be_bytes()[..], &parts.concat()].concat();
        self.put(kind, &b).map(|()| self.last)
    }
    /// The answer to one of them, whose number comes first; Err: it says no. An end is no error.
    fn answer(&mut self) -> io::Result<(u32, io::Result<(u8, Vec<u8>)>)> {
        let (kind, mut b) = self.next()?;
        let rest = b.split_off(4.min(b.len()));
        let id = Said(&b).int()?;
        if kind != 101 {
            return Ok((id, Ok((kind, rest))));
        }
        let mut a = Said(&rest);
        let (code, said) = (a.int()?, String::from_utf8_lossy(a.bytes().unwrap_or_default()).into_owned());
        Ok((id, match code {
            0 | 1 => Ok((kind, vec![])),
            2 => Err(ErrorKind::NotFound.into()),
            3 => Err(ErrorKind::PermissionDenied.into()),
            _ => Err(io::Error::other(said)),
        }))
    }
    fn ask(&mut self, kind: u8, parts: &[&[u8]]) -> io::Result<(u8, Vec<u8>)> {
        self.send(kind, parts)?;
        self.answer()?.1
    }

    fn open(&mut self, path: &str, how: u32, m: Option<u32>) -> io::Result<Vec<u8>> {
        let a = m.map_or(vec![0; 4], mode);
        let (_, b) = self.ask(3, &[&bytes(path.as_bytes()), &how.to_be_bytes(), &a])?;
        Ok(bytes(Said(&b).bytes()?))
    }
    fn close(&mut self, handle: &[u8]) -> io::Result<()> {
        self.ask(4, &[handle]).map(|_| ())
    }

    /// What a link leads to.
    pub fn look(&mut self, path: &str) -> io::Result<Look> {
        let (_, b) = self.ask(17, &[&bytes(path.as_bytes())])?;
        Said(&b).look()
    }
    /// The whole of it, without links; of "." the user's folder.
    pub fn real(&mut self, path: &str) -> io::Result<String> {
        let (_, b) = self.ask(16, &[&bytes(path.as_bytes())])?;
        let mut a = Said(&b);
        a.int()?;
        Ok(String::from_utf8_lossy(a.bytes()?).into_owned())
    }
    pub fn list(&mut self, path: &str) -> io::Result<Vec<(String, Look)>> {
        let (_, b) = self.ask(11, &[&bytes(path.as_bytes())])?;
        let handle = bytes(Said(&b).bytes()?);
        let mut all = vec![];
        loop {
            let (kind, b) = self.ask(12, &[&handle])?;
            if kind != 104 {
                break;
            }
            let mut a = Said(&b);
            for _ in 0..a.int()? {
                let name = String::from_utf8_lossy(a.bytes()?).into_owned();
                a.bytes()?;
                let l = a.look()?;
                if name != "." && name != ".." {
                    all.push((name, l));
                }
            }
        }
        self.close(&handle)?;
        // What links lead to; one after the other, it would take long.
        let links: Vec<usize> = (0..all.len()).filter(|i| all[*i].1.mode & 0o170_000 == 0o120_000).take(200).collect();
        for some in links.chunks(AHEAD) {
            let mut which = HashMap::new();
            for i in some {
                which.insert(self.send(17, &[&bytes(Path::new(path).join(&all[*i].0).to_string_lossy().as_bytes())])?, *i);
            }
            for _ in some {
                if let (id, Ok((_, b))) = self.answer()? && let Some(i) = which.get(&id) {
                    all[*i].1 = Said(&b).look()?;
                }
            }
        }
        Ok(all)
    }

    pub fn read(&mut self, path: &str, from: u64, count: usize) -> io::Result<Vec<u8>> {
        let handle = self.open(path, READ, None)?;
        let mut out: Vec<u8> = vec![];
        let mut is_end = false;
        while out.len() < count && !is_end {
            let mut asked = vec![];
            for i in 0..AHEAD {
                let (at, n) = (out.len() + i * PIECE, PIECE.min(count.saturating_sub(out.len() + i * PIECE)));
                if n > 0 {
                    asked.push((self.send(5, &[&handle, &(from + at as u64).to_be_bytes(), &(n as u32).to_be_bytes()])?, n));
                }
            }
            let mut got = HashMap::new();
            for _ in &asked {
                let (id, r) = self.answer()?;
                got.insert(id, r);
            }
            for (id, n) in asked {
                let (_, b) = got.remove(&id).ok_or(ErrorKind::InvalidData)??;
                let d = if b.is_empty() { &[][..] } else { Said(&b).bytes()? };
                out.extend(d);
                is_end = d.is_empty();
                // Less than was asked for: what comes behind it does not fit any more.
                if d.len() < n {
                    break;
                }
            }
        }
        self.close(&handle)?;
        Ok(out)
    }

    pub fn may_write(&mut self, path: &str) -> bool {
        self.open(path, WRITE, None).and_then(|h| self.close(&h)).is_ok()
    }

    fn fill(&mut self, handle: &[u8], d: &[u8]) -> io::Result<()> {
        self.write(handle, 0, d)?;
        self.close(handle)
    }
    /// Several pieces are on their way at once.
    fn write(&mut self, handle: &[u8], from: u64, d: &[u8]) -> io::Result<()> {
        let pieces: Vec<_> = d.chunks(PIECE).enumerate().collect();
        for some in pieces.chunks(AHEAD) {
            for (i, p) in some {
                self.send(6, &[handle, &(from + (i * PIECE) as u64).to_be_bytes(), &bytes(p)])?;
            }
            let mut all = Ok(());
            for _ in some {
                let r = self.answer()?.1;
                all = all.and(r.map(|_| ()));
            }
            all?;
        }
        Ok(())
    }
    /// A file of any size, piece by piece; an empty one is the end. In place of one that is there
    /// only when all of it has come.
    pub fn takes(&mut self, path: &str, m: u32, next: &mut dyn FnMut() -> io::Result<Vec<u8>>) -> io::Result<()> {
        let is_there = self.look(path).is_ok();
        let p = Path::new(path);
        let to = if is_there { p.with_file_name(format!(".{}.carterm-tmp", sys::hex(&sys::random::<6>()))).to_string_lossy().into_owned() } else { path.into() };
        let h = self.open(&to, WRITE | CREATE | EXCLUSIVE, Some(m))?;
        let mut at = 0;
        let mut all = || loop {
            let d = next()?;
            if d.is_empty() {
                return self.close(&h);
            }
            self.write(&h, at, &d)?;
            at += d.len() as u64;
        };
        let mut done = all();
        if done.is_ok() && is_there {
            done = if self.replaces {
                self.ask(200, &[&bytes(b"posix-rename@openssh.com"), &bytes(to.as_bytes()), &bytes(path.as_bytes())]).map(|_| ())
            } else {
                self.ask(13, &[&bytes(path.as_bytes())]).and_then(|_| self.ask(18, &[&bytes(to.as_bytes()), &bytes(path.as_bytes())])).map(|_| ())
            };
        }
        if done.is_err() {
            let _ = self.ask(13, &[&bytes(to.as_bytes())]);
        }
        done
    }
    /// Another file in its place, with the owner and the mode of the old one; or into the old one,
    /// where that cannot be.
    pub fn replace(&mut self, path: &str, d: &[u8]) -> io::Result<()> {
        let old = match self.look(path) {
            Ok(l) => l,
            Err(e) if e.kind() == ErrorKind::NotFound => {
                let h = self.open(path, WRITE | CREATE | EXCLUSIVE, Some(0o644))?;
                return self.fill(&h, d);
            }
            Err(e) => return Err(e),
        };
        if !self.may_write(path) {
            return Err(ErrorKind::PermissionDenied.into());
        }
        let p = Path::new(path);
        let name: String = p.file_name().unwrap_or_default().to_string_lossy().chars().take(40).collect();
        let new = p.with_file_name(format!(".{name}.{}.carterm-tmp", sys::hex(&sys::random::<4>()))).to_string_lossy().into_owned();
        if self.replaces && let Ok(h) = self.open(&new, WRITE | CREATE | EXCLUSIVE, Some(0o600)) {
            let mut done = self.fill(&h, d);
            let same = done.is_ok() && self.look(&new).is_ok_and(|l| l.owner == old.owner);
            if same {
                done = self.ask(9, &[&bytes(new.as_bytes()), &mode(old.mode)]).and_then(|_| self.ask(200, &[&bytes(b"posix-rename@openssh.com"), &bytes(new.as_bytes()), &bytes(path.as_bytes())])).map(|_| ());
            }
            if same && done.is_ok() {
                return Ok(());
            }
            let _ = self.ask(13, &[&bytes(new.as_bytes())]);
            // Full, say: the old one stays as it is.
            done?;
        }
        let h = self.open(path, WRITE | TRUNCATE, None)?;
        self.fill(&h, d)
    }
}

/// Against the SFTP server that macOS has, without an ssh between.
#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use crate::files::{Disk, Files, Part};
    use std::fs;
    use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};

    struct Dir(String);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn new() -> (Dir, Sftp) {
        let d = std::env::temp_dir().join(format!("sftp-{}", sys::uuid()));
        fs::create_dir_all(&d).unwrap();
        (Dir(fs::canonicalize(d).unwrap().to_string_lossy().into_owned()), Sftp::start(&["/usr/libexec/sftp-server".into()]).unwrap())
    }

    #[test]
    fn reads_and_lists() {
        let (d, mut s) = new();
        let all: Vec<u8> = (0..3_000_000u32).map(|i| (i * 7 % 251) as u8).collect();
        fs::write(format!("{}/big", d.0), &all).unwrap();
        fs::create_dir(format!("{}/sub", d.0)).unwrap();
        symlink("sub", format!("{}/link", d.0)).unwrap();
        (0..300).for_each(|i| fs::write(format!("{}/f{i}", d.0), "x").unwrap());
        assert!(s.read(&format!("{}/big", d.0), 0, 5_000_000).unwrap() == all);
        assert!(s.read(&format!("{}/big", d.0), 1_000_001, 100_000).unwrap() == all[1_000_001..1_100_001]);
        assert!(s.read(&format!("{}/big", d.0), 9_000_000, 10).unwrap().is_empty());
        let l: HashMap<_, _> = s.list(&d.0).unwrap().into_iter().collect();
        assert_eq!((l.len(), l["big"].size, l["link"].mode & 0o170_000), (303, 3_000_000, 0o040_000));
        assert_eq!(s.real(&format!("{}/link/..", d.0)).unwrap(), d.0);
        assert!([s.look("/no/such").err(), s.list("/no/such").err()].iter().all(|e| e.as_ref().unwrap().kind() == ErrorKind::NotFound));
        // Nobody there, or somebody else.
        assert!([vec!["/usr/bin/false".to_string()], vec!["/bin/echo".into(), "hello there".into()], vec![]].iter().all(|a| Sftp::start(a).is_err_and(|e| e.kind() == ErrorKind::NotConnected)));
    }

    #[test]
    fn saves_as_on_this_computer() {
        let (d, s) = new();
        let p = |n: &str| format!("{}/{n}", d.0);
        let f = Files { disk: Disk::There(s.into()), host: Some("gpu".into()), red: false, home: d.0.clone(), drafts: p("drafts").into() };
        fs::write(p("a.sh"), "eins\n").unwrap();
        fs::set_permissions(p("a.sh"), fs::Permissions::from_mode(0o750)).unwrap();
        symlink(p("a.sh"), p("link")).unwrap();
        let a = f.file("~/link", None, Part::default(), "").0;
        assert_eq!((&a["text"], &a["host"], a.get("fixed")), (&"eins\n".into(), &"gpu".into(), None));
        f.keep("~/link", Some("zwei\n"), a["tag"].as_str().unwrap());
        assert_eq!(f.folder(None, None, false, None)["drafts"][0]["host"], "gpu");
        let b = f.save("~/link", "zwei\n", a["tag"].as_str().unwrap(), false, false);
        assert_eq!((&b["ok"], fs::read_to_string(p("a.sh")).unwrap()), (&true.into(), "zwei\n".to_string()));
        assert!(fs::metadata(p("a.sh")).unwrap().mode() & 0o7777 == 0o750 && fs::symlink_metadata(p("link")).unwrap().is_symlink());
        fs::write(p("a.sh"), "drei\n").unwrap();
        assert!(f.save("a.sh", "vier\n", b["tag"].as_str().unwrap(), false, false)["changed"].as_i64().unwrap() > 0);
        assert_eq!(f.save("a.sh", "vier\n", "", false, true)["ok"], true);
        assert_eq!(f.save("new", "neu\n", "", false, true)["ok"], true);
        // Its folder may not be written: into the file itself.
        fs::create_dir(p("shut")).unwrap();
        fs::write(p("shut/f"), "a").unwrap();
        fs::set_permissions(p("shut"), fs::Permissions::from_mode(0o555)).unwrap();
        assert_eq!(f.save("shut/f", "b", "", false, true)["ok"], true);
        fs::set_permissions(p("shut"), fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!([p("new"), p("shut/f"), p("a.sh")].map(|p| fs::read_to_string(p).unwrap()), ["neu\n", "b", "vier\n"]);
        fs::set_permissions(p("new"), fs::Permissions::from_mode(0o444)).unwrap();
        assert_eq!(f.file("new", None, Part::default(), "").0["fixed"], "denied");
        assert_eq!(f.save("new", "x", "", false, true)["why"], "denied");
        assert!(fs::read_dir(&d.0).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().contains("carterm-tmp")));
        // Only to be looked at.
        let f = Files { red: true, ..f };
        assert_eq!([&f.file("a.sh", None, Part::default(), "").0["fixed"], &f.save("a.sh", "x", "", false, true)["why"]], ["red", "red"]);
    }
}
