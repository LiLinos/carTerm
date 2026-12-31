//! The files of this machine by SFTP 3 (technical-design.md §23.13), for a Mac that does not come
//! by ssh: `carterm-service files`. Paths are those of the page: on Windows `/C:/Users/me`, and in
//! `/` are the drives (`os::own`). `sftp.rs` is the other side.
use crate::links::plain;
use crate::os::{self, FileExt, MetadataExt, OpenOptionsExt, own};
use crate::sftp::{Said, Set, bytes};
use crate::tailscale::home;
use std::collections::HashMap;
use std::fs::{self, File, FileTimes, Metadata};
use std::io::{self, ErrorKind, Read, Write};
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// As OpenSSH has it: how long a message may be, and what is read or written by one.
const MESSAGE: usize = 256 << 10;
const PIECE: usize = MESSAGE - 1024;
/// Names in one answer.
const NAMES: usize = 100;

/// Says that a file is hidden, where that is no matter of its name.
pub const HIDDEN: &str = "hidden@carterm";

enum Open {
    /// Whether it is only written at its end, wherever a piece is said to go.
    File(File, bool),
    Folder(Box<dyn Iterator<Item = Vec<u8>>>),
}
/// The kind of an answer, and what is in it.
type Answer = (u8, Vec<u8>);

fn status(code: u32, why: &str) -> Answer {
    (101, [&code.to_be_bytes()[..], &bytes(why.as_bytes()), &bytes(b"")].concat())
}
fn done(_: ()) -> Answer {
    status(0, "")
}
fn failed(e: &io::Error) -> Answer {
    let code = match e.kind() {
        ErrorKind::NotFound => 2,
        ErrorKind::PermissionDenied | ErrorKind::ReadOnlyFilesystem => 3,
        ErrorKind::InvalidData => 5,
        ErrorKind::Unsupported => 8,
        _ => 4,
    };
    // Without the number behind it.
    status(code, e.to_string().split(" (os error").next().unwrap_or(""))
}

fn seconds(t: io::Result<SystemTime>) -> u32 {
    t.ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as u32)
}
fn told(m: &Metadata, hidden: bool) -> Vec<u8> {
    let has: u32 = 0xf | if hidden { 0x8000_0000 } else { 0 };
    let numbers = [m.uid(), m.gid(), m.mode(), seconds(m.accessed()), seconds(m.modified())];
    let mut b = [&has.to_be_bytes()[..], &m.len().to_be_bytes()].concat();
    b.extend(numbers.iter().flat_map(|n| n.to_be_bytes()));
    if hidden {
        b.extend([&1u32.to_be_bytes()[..], &bytes(HIDDEN.as_bytes()), &bytes(b"1")].concat());
    }
    b
}
/// Of something that is there and is no file: the drives, and what they are in.
fn a_folder() -> Vec<u8> {
    [4u32, 0o040_755].iter().flat_map(|n| n.to_be_bytes()).collect()
}
fn named(name: &str, look: &[u8]) -> Vec<u8> {
    let n = bytes(name.as_bytes());
    [&n, &n, look].concat()
}
fn one(name: &str) -> Answer {
    (104, [&1u32.to_be_bytes()[..], &named(name, &[0; 4])].concat())
}
fn is_top(p: &str) -> bool {
    cfg!(windows) && plain(p) == "/"
}

#[derive(Default)]
struct Files {
    open: HashMap<u32, Open>,
    last: u32,
}
impl Files {
    fn keep(&mut self, o: Open) -> Answer {
        self.last += 1;
        self.open.insert(self.last, o);
        (102, bytes(&self.last.to_be_bytes()))
    }
    fn number(a: &mut Said) -> io::Result<u32> {
        Ok(u32::from_be_bytes(a.bytes()?.try_into().map_err(|_| ErrorKind::InvalidData)?))
    }
    fn file(&self, a: &mut Said) -> io::Result<(&File, bool)> {
        match self.open.get(&Files::number(a)?) {
            Some(Open::File(f, end)) => Ok((f, *end)),
            _ => Err(ErrorKind::InvalidData.into()),
        }
    }

    fn answer(&mut self, kind: u8, a: &mut Said) -> io::Result<Answer> {
        // A path without a beginning is in the user's folder.
        let path = |a: &mut Said| -> io::Result<String> {
            let p = String::from_utf8_lossy(a.bytes()?).into_owned();
            Ok(if p.starts_with('/') { p } else { format!("{}/{p}", os::said(Path::new(&home()))) })
        };
        Ok(match kind {
            3 => {
                let (p, how, set) = (path(a)?, a.int()?, a.set()?);
                self.keep(Open::File(open(&p, how, &set)?, how & 4 != 0))
            }
            4 => {
                self.open.remove(&Files::number(a)?);
                done(())
            }
            5 => {
                let ((f, _), at, n) = (self.file(a)?, a.long()?, (a.int()? as usize).min(PIECE));
                let mut b = vec![0; n];
                let got = read(f, &mut b, at)?;
                if got == 0 { status(1, "") } else { (103, bytes(&b[..got])) }
            }
            6 => {
                let ((mut f, end), at, d) = (self.file(a)?, a.long()?, a.bytes()?);
                done(if end { f.write_all(d)? } else { f.write_all_at(d, at)? })
            }
            8 => (105, told(&self.file(a)?.0.metadata()?, false)),
            7 | 17 => {
                let p = path(a)?;
                if is_top(&p) {
                    return Ok((105, a_folder()));
                }
                (105, told(&if kind == 7 { fs::symlink_metadata(own(&p)) } else { fs::metadata(own(&p)) }?, false))
            }
            9 => done(change(&own(&path(a)?), &a.set()?)?),
            10 => {
                let ((f, _), set) = (self.file(a)?, a.set()?);
                if let Some(n) = set.size {
                    f.set_len(n)?;
                }
                if let Some(t) = set.times {
                    f.set_times(times(t))?;
                }
                // What it may be used for, where that can be said of one that is open.
                #[cfg(unix)]
                if let Some(m) = set.mode {
                    use std::os::unix::fs::PermissionsExt;
                    f.set_permissions(fs::Permissions::from_mode(m & 0o7777))?;
                }
                done(())
            }
            11 => {
                let p = path(a)?;
                self.keep(Open::Folder(folder(&p)?))
            }
            12 => {
                let Some(Open::Folder(all)) = self.open.get_mut(&Files::number(a)?) else { return Err(ErrorKind::InvalidData.into()) };
                let some: Vec<_> = all.take(NAMES).collect();
                if some.is_empty() { status(1, "") } else { (104, [&(some.len() as u32).to_be_bytes()[..], &some.concat()].concat()) }
            }
            13 => {
                let p = own(&path(a)?);
                // What leads to a folder is one on Windows, and only goes as such: the folder stays.
                done(fs::remove_file(&p).or_else(|e| if cfg!(windows) && fs::symlink_metadata(&p).is_ok_and(|m| m.is_symlink()) { fs::remove_dir(&p) } else { Err(e) })?)
            }
            14 => {
                let (p, _set) = (own(&path(a)?), a.set()?);
                #[allow(unused_mut)]
                let mut b = fs::DirBuilder::new();
                #[cfg(unix)]
                std::os::unix::fs::DirBuilderExt::mode(&mut b, _set.mode.unwrap_or(0o777) & 0o7777);
                done(b.create(p)?)
            }
            15 => done(fs::remove_dir(own(&path(a)?))?),
            16 => one(&real(&path(a)?)),
            18 => {
                let (old, new) = (own(&path(a)?), own(&path(a)?));
                // Not over something else; another case of the same name is itself, on most disks.
                if fs::symlink_metadata(&new).is_ok() && !(fs::canonicalize(&old).ok() == fs::canonicalize(&new).ok() && old.to_string_lossy().to_lowercase() == new.to_string_lossy().to_lowercase()) {
                    return Err(ErrorKind::AlreadyExists.into());
                }
                done(fs::rename(old, new)?)
            }
            19 => {
                let to = fs::read_link(own(&path(a)?))?;
                one(&if to.is_absolute() { os::said(&to) } else { to.to_string_lossy().replace(std::path::MAIN_SEPARATOR, "/") })
            }
            // OpenSSH has these two the other way round than the text that says how it is to be.
            20 => {
                let to = String::from_utf8_lossy(a.bytes()?).into_owned();
                done(os::leads(&to, &own(&path(a)?))?)
            }
            200 => match a.bytes()? {
                b"posix-rename@openssh.com" => {
                    let (from, to) = (own(&path(a)?), path(a)?);
                    // With all that belongs to the old one, if the system can do that.
                    let there = fs::metadata(own(&to)).is_ok_and(|m| m.is_file());
                    done(if there { os::rename(&from, &to).or_else(|_| fs::rename(&from, own(&to))) } else { fs::rename(&from, own(&to)) }?)
                }
                b"limits@openssh.com" => (201, [MESSAGE, PIECE, PIECE, 0].iter().flat_map(|n| (*n as u64).to_be_bytes()).collect()),
                _ => return Err(ErrorKind::Unsupported.into()),
            },
            _ => return Err(ErrorKind::Unsupported.into()),
        })
    }
}

/// As much as there is of what was asked for.
fn read(f: &File, b: &mut [u8], at: u64) -> io::Result<usize> {
    let mut n = 0;
    while n < b.len() {
        match f.read_at(&mut b[n..], at + n as u64) {
            Ok(0) => break,
            Ok(m) => n += m,
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(n)
}
fn open(p: &str, how: u32, set: &Set) -> io::Result<File> {
    let has = |f: u32| how & f != 0;
    let (writes, ends) = (has(2), has(4));
    let mut o = File::options();
    o.read(has(1)).write(writes && !ends).append(ends).mode(set.mode.unwrap_or(0o666) & 0o7777);
    if writes || ends {
        o.create(has(8) && !has(32)).create_new(has(8) && has(32)).truncate(has(16) && !ends);
    }
    // Not to wait for whoever is at the other end of a pipe.
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::custom_flags(&mut o, libc::O_NONBLOCK);
    o.open(own(p))
}
fn times((seen, changed): (u32, u32)) -> FileTimes {
    let at = |s: u32| UNIX_EPOCH + Duration::from_secs(s.into());
    FileTimes::new().set_accessed(at(seen)).set_modified(at(changed))
}
fn change(p: &Path, set: &Set) -> io::Result<()> {
    if let Some(n) = set.size {
        File::options().write(true).open(p)?.set_len(n)?;
    }
    if let Some(t) = set.times {
        os::touched(p)?.set_times(times(t))?;
    }
    #[cfg(unix)]
    if let Some((u, g)) = set.owner {
        std::os::unix::fs::chown(p, Some(u), Some(g))?;
    }
    set.mode.map_or(Ok(()), |m| os::permit(p, m))
}
fn folder(p: &str) -> io::Result<Box<dyn Iterator<Item = Vec<u8>>>> {
    #[cfg(windows)]
    if is_top(p) {
        return Ok(Box::new(os::drives().into_iter().map(|d| named(&d, &a_folder()))));
    }
    // One that has gone meanwhile has a name still.
    Ok(Box::new(fs::read_dir(own(p))?.flatten().map(|e| named(&e.file_name().to_string_lossy(), &e.metadata().map_or(vec![0; 4], |m| told(&m, os::is_hidden(&e)))))))
}
/// The whole of it, without links; the last part may not be there yet.
fn real(p: &str) -> String {
    let p = plain(p);
    if is_top(&p) {
        return p;
    }
    let of = |p: &str| fs::canonicalize(own(p)).map(|r| os::said(&r)).ok();
    of(&p).unwrap_or_else(|| match p.rsplit_once('/') {
        Some((dir, name)) if !dir.is_empty() => of(dir).map_or(p.clone(), |d| format!("{}/{name}", d.trim_end_matches('/'))),
        _ => p.clone(),
    })
}

/// Until nobody asks any more.
pub fn serve(mut from: impl Read, mut to: impl Write) -> io::Result<()> {
    let mut all = Files::default();
    let (mut b, mut piece) = (vec![], vec![0; 64 << 10]);
    loop {
        let (mut at, mut out) = (0, vec![]);
        while let Some(n) = b.get(at..at + 4).map(|n: &[u8]| u32::from_be_bytes(n.try_into().expect("four")) as usize) {
            // Somebody else speaks there.
            if n == 0 || n > 4 * MESSAGE {
                return Err(ErrorKind::InvalidData.into());
            }
            let Some(m) = b.get(at + 4..at + 4 + n) else { break };
            at += 4 + n;
            let mut a = Said(&m[1..]);
            if m[0] == 1 {
                let can = [("posix-rename@openssh.com", "1"), ("limits@openssh.com", "1"), ("system@carterm", std::env::consts::OS)];
                let can = can.iter().flat_map(|(k, v)| [bytes(k.as_bytes()), bytes(v.as_bytes())].concat()).collect::<Vec<_>>();
                out.extend([&(5 + can.len() as u32).to_be_bytes()[..], &[2], &3u32.to_be_bytes(), &can].concat());
                continue;
            }
            let id = a.int()?;
            let (kind, said) = all.answer(m[0], &mut a).unwrap_or_else(|e| failed(&e));
            out.extend([&(5 + said.len() as u32).to_be_bytes()[..], &[kind], &id.to_be_bytes(), &said].concat());
            if out.len() > 4 * MESSAGE {
                to.write_all(&out)?;
                out.clear();
            }
        }
        to.write_all(&out)?;
        to.flush()?;
        b.drain(..at);
        match from.read(&mut piece)? {
            0 => return Ok(()),
            n => b.extend(&piece[..n]),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One question after the other, as `sftp.rs` and `SFTPKit` ask them.
    #[derive(Default)]
    struct Asks(Vec<u8>, u32);
    impl Asks {
        fn ask(&mut self, kind: u8, parts: &[&[u8]]) -> &mut Asks {
            self.1 += 1;
            let b = parts.concat();
            self.0.extend([&(5 + b.len() as u32).to_be_bytes()[..], &[kind], &self.1.to_be_bytes(), &b].concat());
            self
        }
        fn answers(&self) -> Vec<(u8, Vec<u8>)> {
            let hello = [&5u32.to_be_bytes()[..], &[1], &3u32.to_be_bytes()].concat();
            let mut out = vec![];
            serve(&[hello, self.0.clone()].concat()[..], &mut out).unwrap();
            let (mut at, mut all) = (0, vec![]);
            while at < out.len() {
                let n = u32::from_be_bytes(out[at..at + 4].try_into().unwrap()) as usize;
                all.push((out[at + 4], out[at + 5..at + 4 + n].to_vec()));
                at += 4 + n;
            }
            assert_eq!((all[0].0, &all[0].1[..4]), (2, &3u32.to_be_bytes()[..]));
            // In their order, each with its number.
            let all: Vec<_> = all[1..].iter().map(|(k, b)| (*k, b.split_at(4))).collect();
            assert!(all.iter().zip(1u32..).all(|((_, (id, _)), n)| *id == n.to_be_bytes()));
            all.into_iter().map(|(k, (_, b))| (k, b.to_vec())).collect()
        }
    }
    struct Dir(std::path::PathBuf);
    impl Dir {
        fn new() -> Dir {
            let d = std::env::temp_dir().join(format!("sftpd-{}", crate::sys::uuid()));
            fs::create_dir_all(&d).unwrap();
            Dir(fs::canonicalize(d).unwrap())
        }
        fn at(&self, n: &str) -> Vec<u8> {
            bytes(format!("{}/{n}", os::said(&self.0)).as_bytes())
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn code(a: &(u8, Vec<u8>)) -> u32 {
        assert_eq!(a.0, 101, "{}", String::from_utf8_lossy(&a.1));
        Said(&a.1).int().unwrap()
    }
    const NONE: [u8; 4] = [0; 4];
    fn handle(n: u32) -> Vec<u8> {
        bytes(&n.to_be_bytes())
    }
    fn long(n: u64) -> [u8; 8] {
        n.to_be_bytes()
    }

    #[test]
    fn written_and_read() {
        let d = Dir::new();
        let (new, all) = (d.at("neu ü.txt"), (0..700_000u32).map(|i| (i % 251) as u8).collect::<Vec<_>>());
        let mut a = Asks::default();
        // To write (2), new (8, 32); once more: it is there. The second half comes first.
        a.ask(3, &[&new, &42u32.to_be_bytes(), &NONE]).ask(3, &[&new, &42u32.to_be_bytes(), &NONE]);
        a.ask(6, &[&handle(1), &long(200_000), &bytes(&all[200_000..450_000])]).ask(6, &[&handle(1), &long(0), &bytes(&all[..200_000])]).ask(6, &[&handle(1), &long(450_000), &bytes(&all[450_000..])]);
        // When it was changed; how large it is; closed.
        a.ask(10, &[&handle(1), &8u32.to_be_bytes(), &1_000_000_000u32.to_be_bytes(), &1_200_000_000u32.to_be_bytes()]).ask(8, &[&handle(1)]).ask(4, &[&handle(1)]).ask(8, &[&handle(1)]);
        // Read, more than one answer holds, and behind its end.
        a.ask(3, &[&new, &1u32.to_be_bytes(), &NONE]).ask(5, &[&handle(2), &long(100_000), &400_000u32.to_be_bytes()]).ask(5, &[&handle(2), &long(700_000), &10u32.to_be_bytes()]);
        let r = a.answers();
        assert_eq!((r[0].0, code(&r[1])), (102, 4));
        assert!(r[2..6].iter().all(|r| code(r) == 0));
        let l = Said(&r[6].1).look().unwrap();
        assert_eq!((r[6].0, l.size, l.modified, l.mode & 0o170_000, code(&r[7]), code(&r[8])), (105, 700_000, 1_200_000_000, 0o100_000, 0, 5));
        assert_eq!((r[9].0, r[10].0, code(&r[11])), (102, 103, 1));
        assert!(Said(&r[10].1).bytes().unwrap() == &all[100_000..100_000 + PIECE]);
        assert!(fs::read(d.0.join("neu ü.txt")).unwrap() == all);
    }

    #[test]
    fn moved_and_taken_away() {
        let d = Dir::new();
        fs::write(d.0.join("a"), "a").unwrap();
        fs::write(d.0.join("b"), "b").unwrap();
        let (put, no): (&[u8], _) = (&bytes(b"posix-rename@openssh.com"), d.at("no/such"));
        let mut a = Asks::default();
        a.ask(18, &[&d.at("a"), &d.at("b")]).ask(200, &[put, &d.at("a"), &d.at("b")]).ask(18, &[&d.at("b"), &d.at("c")]).ask(18, &[&d.at("c"), &d.at("C")]);
        a.ask(14, &[&d.at("dir"), &NONE]).ask(14, &[&d.at("dir"), &NONE]).ask(15, &[&d.at("dir")]).ask(13, &[&d.at("C")]).ask(13, &[&d.at("C")]);
        a.ask(17, &[&no]).ask(3, &[&no, &1u32.to_be_bytes(), &NONE]).ask(11, &[&no]).ask(200, &[&bytes(b"statvfs@openssh.com"), &no]).ask(99, &[]);
        let r: Vec<u32> = a.answers().iter().map(code).collect();
        assert_eq!(r, [4, 0, 0, 0, 0, 4, 0, 0, 2, 2, 2, 2, 8, 8]);
        assert_eq!(fs::read_dir(&d.0).unwrap().count(), 0);
        // What it can take at once.
        let mut a = Asks::default();
        let r = a.ask(200, &[&bytes(b"limits@openssh.com")]).answers();
        assert_eq!((r[0].0, r[0].1.len(), Said(&r[0].1[8..]).long().unwrap()), (201, 32, PIECE as u64));
    }

    #[test]
    fn folders() {
        let d = Dir::new();
        (0..250).for_each(|i| fs::write(d.0.join(format!("f{i}")), "xy").unwrap());
        let mut a = Asks::default();
        a.ask(11, &[&bytes(os::said(&d.0).as_bytes())]);
        (0..4).for_each(|_| _ = a.ask(12, &[&handle(1)]));
        a.ask(16, &[&d.at("new")]).ask(16, &[&d.at("./f1/../f2")]).ask(16, &[&bytes(b".")]).ask(16, &[&bytes(b"")]);
        let r = a.answers();
        let mut names = vec![];
        for (k, b) in &r[1..4] {
            assert_eq!(*k, 104);
            let mut s = Said(b);
            for _ in 0..s.int().unwrap() {
                let n = String::from_utf8_lossy(s.bytes().unwrap()).into_owned();
                s.bytes().unwrap();
                assert_eq!(s.look().unwrap().size, 2);
                names.push(n);
            }
        }
        names.sort();
        names.dedup();
        assert_eq!((names.len(), code(&r[4])), (250, 1));
        let path = |i: usize| String::from_utf8_lossy(Said(&r[i].1[4..]).bytes().unwrap()).into_owned();
        let dir = os::said(&d.0);
        assert_eq!([path(5), path(6)], [format!("{dir}/new"), format!("{dir}/f2")]);
        let home = os::said(&fs::canonicalize(home()).unwrap());
        assert_eq!([path(7), path(8)], [home.clone(), home]);
        // Nobody speaks like that.
        assert!(serve(&b"GET / HTTP/1.1\r\n"[..], &mut vec![]).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn rights_and_links() {
        use std::os::unix::fs::PermissionsExt;
        let d = Dir::new();
        fs::create_dir(d.0.join("sub")).unwrap();
        let mut a = Asks::default();
        a.ask(3, &[&d.at("own"), &10u32.to_be_bytes(), &4u32.to_be_bytes(), &0o600u32.to_be_bytes()]);
        a.ask(9, &[&d.at("sub"), &4u32.to_be_bytes(), &0o700u32.to_be_bytes()]).ask(20, &[&bytes(b"sub"), &d.at("link")]).ask(19, &[&d.at("link")]).ask(7, &[&d.at("link")]).ask(17, &[&d.at("link")]);
        a.ask(9, &[&d.at("own"), &1u32.to_be_bytes(), &long(5)]).ask(13, &[&d.at("link")]);
        let r = a.answers();
        let mode = |i: usize| Said(&r[i].1).look().unwrap().mode;
        assert_eq!((code(&r[1]), code(&r[2]), Said(&r[3].1[4..]).bytes().unwrap()), (0, 0, &b"sub"[..]));
        assert_eq!((mode(4) & 0o170_000, mode(5), code(&r[6]), code(&r[7])), (0o120_000, 0o040_700, 0, 0));
        let m = fs::metadata(d.0.join("own")).unwrap();
        assert_eq!((m.permissions().mode() & 0o777, m.len(), d.0.join("sub").is_dir()), (0o600, 5, true));
    }

    #[cfg(windows)]
    #[test]
    fn drives_and_hidden_ones() {
        let d = Dir::new();
        fs::write(d.0.join("secret"), "").unwrap();
        fs::create_dir(d.0.join("sub")).unwrap();
        fs::write(d.0.join(r"sub\stays"), "").unwrap();
        for w in [["attrib", "+h", "secret"], ["cmd", "/c", "mklink /j leads sub"]] {
            let dir = os::said(&d.0)[1..].replace('/', "\\");
            assert!(os::command(w[0]).args(&w[1..]).current_dir(dir).output().unwrap().status.success());
        }
        let mut a = Asks::default();
        a.ask(17, &[&bytes(b"/")]).ask(16, &[&bytes(b"/")]).ask(11, &[&bytes(b"/")]).ask(12, &[&handle(1)]).ask(11, &[&bytes(os::said(&d.0).as_bytes())]).ask(12, &[&handle(2)]);
        // What leads there goes, and what it leads to stays.
        a.ask(7, &[&d.at("leads")]).ask(17, &[&d.at("leads")]).ask(13, &[&d.at("leads")]);
        // Rights as other systems have them are not to be had.
        a.ask(9, &[&d.at("secret"), &4u32.to_be_bytes(), &0o600u32.to_be_bytes()]).ask(9, &[&d.at("sub"), &8u32.to_be_bytes(), &1u32.to_be_bytes(), &1_200_000_000u32.to_be_bytes()]);
        let r = a.answers();
        let names = |i: usize| {
            let mut s = Said(&r[i].1);
            (0..s.int().unwrap()).map(|_| { let n = String::from_utf8_lossy(s.bytes().unwrap()).into_owned(); s.bytes().unwrap(); (n, s.look().unwrap().hidden) }).collect::<Vec<_>>()
        };
        assert_eq!((Said(&r[0].1).look().unwrap().mode, names_of(&r[1])), (0o040_755, "/".to_string()));
        assert!(names(3).contains(&("C:".into(), false)));
        assert!(names(5).contains(&("secret".into(), true)) && names(5).contains(&("sub".into(), false)));
        let mode = |i: usize| Said(&r[i].1).look().unwrap().mode & 0o170_000;
        assert_eq!((mode(6), mode(7), code(&r[8]), code(&r[9]), code(&r[10])), (0o120_000, 0o040_000, 0, 8, 0));
        assert!(d.0.join(r"sub\stays").exists() && !d.0.join("leads").exists());
        assert_eq!(seconds(fs::metadata(d.0.join("sub")).unwrap().modified()), 1_200_000_000);
    }
    #[cfg(windows)]
    fn names_of(a: &(u8, Vec<u8>)) -> String {
        String::from_utf8_lossy(Said(&a.1[4..]).bytes().unwrap()).into_owned()
    }
}
