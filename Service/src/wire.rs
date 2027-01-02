//! What goes over the socket (technical-design.md §23.3). Each message: how many bytes follow
//! (4, the highest first), its kind (0: JSON, 1: what a terminal prints, 2: for a device, `Web::bytes`),
//! and the rest.
//! Descriptors travel beside it. Fields that are not known are ignored.
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, VecDeque};
use std::io::{self, Read};
use crate::os::{BorrowedFd, OwnedFd, UnixStream};

pub const VERSION: u32 = 1;
/// Told apart from another service by this (§23.6).
pub const BUILD: &str = match option_env!("SERVICE_BUILD") {
    Some(b) => b,
    None => "dev",
};
const LIMIT: usize = 1 << 30;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default, Deserialize, Serialize)]
pub struct Size {
    pub cols: u16,
    pub rows: u16,
    /// The whole terminal, in pixels.
    #[serde(default)]
    pub width: u32,
    #[serde(default)]
    pub height: u32,
}

/// What a terminal looks like, for programs that ask while nobody looks at it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize, Serialize)]
pub struct Look {
    pub foreground: [u8; 3],
    pub background: [u8; 3],
    pub dark: bool,
    /// The terminal's name and version (XTVERSION).
    pub name: String,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum What {
    /// What was printed since it was left, as it came.
    Rest,
    /// All that it shows, and its history.
    Picture,
    Nothing,
}

/// The first message of a connection says what it is for. Those with a terminal are its line
/// from then on.
#[derive(Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
pub enum Ask {
    Open {
        id: String,
        argv: Vec<String>,
        env: BTreeMap<String, String>,
        cwd: String,
        #[serde(flatten)]
        size: Size,
        /// On the line is an ssh session on this server (`shell.rs`).
        #[serde(default)]
        far: bool,
        /// Its program is an ssh to that machine (§23.11).
        #[serde(default)]
        host: Option<String>,
    },
    /// The terminal of a program that was left. `since`: its output has been shown up to there;
    /// the rest is enough if it is still there.
    Attach {
        id: String,
        want: What,
        #[serde(default)]
        since: Option<u64>,
        /// It is to have that size first.
        #[serde(default)]
        size: Option<Size>,
        #[serde(default)]
        far: bool,
        /// It is to be said what is in front, and where (`Front`).
        #[serde(default)]
        tells: bool,
    },
    /// One that carTerm started itself, with its descriptor. The next message, of bytes, is
    /// what it shows.
    #[cfg(unix)]
    Take {
        id: String,
        #[serde(flatten)]
        size: Size,
        look: Look,
    },
    /// What a program asks (`api.rs`): `n`, `verb`, `by`, and what goes with the verb.
    Api(serde_json::Map<String, serde_json::Value>),
    /// carTerm stays on this line, and answers what only it knows; `said`: of itself.
    Desk {
        #[serde(default)]
        said: serde_json::Value,
    },
    /// … to one of those questions.
    Answer { n: u64, v: serde_json::Value },
    /// … what its user says to a question of a program, or to stop one of their commands; from
    /// another service of the network as well.
    Answered { id: String, n: i64 },
    StopWork { id: String },
    /// … what its user says about the scripts, and what two services say of them (`scripts.rs`).
    Script(serde_json::Map<String, serde_json::Value>),
    /// Whoever is on this line talks to that service of the network from now on. `Backs`: it has
    /// come here itself for that, since nobody connects from here (`mesh::through`).
    Through { to: String },
    Backs { ticket: String },
    /// From another machine (`at.rs`): a terminal here or on `host`, as those that a page opens.
    New {
        id: String,
        #[serde(default)]
        host: Option<String>,
        /// In place of the shell; and the folder that it begins in.
        #[serde(default)]
        command: Option<String>,
        #[serde(default)]
        cwd: Option<String>,
        #[serde(flatten)]
        size: Size,
    },
    /// … one of our commands, on this line; a program that listens at `at`, on this line.
    Run { words: Vec<String> },
    Reach { at: String },
    /// … what a device has asked the Mac about a terminal here (`Away::passed`).
    Passed { said: String },
    /// `Listed`, now and whenever it is another list. More may be asked meanwhile.
    Watch,
    /// The terminals that nobody looks at.
    Left,
    /// End those.
    End { ids: Vec<String> },
    /// Gives a terminal a user name; empty clears it back to automatic.
    Rename { id: String, name: String },
    /// Somebody looked at it: clears bell and finished notices.
    Seen { id: String },
    /// Mac explicitly detached from this tab: clear Mac-exclusive size lock so devices can resize it (§25.1).
    Loosen { id: String },
    /// Go on as another version of this program. `far`: also when it is in use: ssh sessions
    /// come back by themselves.
    Update {
        path: String,
        #[serde(default)]
        far: bool,
    },
    /// What runs here, for the list in carTerm.
    List,
    /// End all, and yourself.
    Quit,
    /// The page for other devices, which carTerm answers on this line.
    Web(crate::web::Config),
    /// On a server: the page for the user's devices, which it answers itself (§23.11).
    Page {
        /// Where the page's files are.
        page: String,
        tailscale: Option<String>,
        /// Of the programs that are started from it.
        env: std::collections::BTreeMap<String, String>,
        shell: Box<crate::away::Launch>,
        /// Others with a service of their own, that devices reach by themselves: the user's Macs.
        #[serde(default)]
        machines: Vec<serde_json::Map<String, serde_json::Value>>,
    },
    PageOff,
    /// How devices get there, and which there are.
    PageState,
    /// The digits that carTerm shows; None: no longer.
    PageCode { digits: Option<String> },
    /// That one may not come any more.
    PageDrop { device: String },
    /// That Mac does not use this service any more.
    PageLeave { mac: String },

    // The network of services (§23.14, `link.rs`). Answered with `members`, or `failed`.
    /// Which one this service is: a Mac's is told by carTerm. `mark`: its shape and colours.
    /// `version`: which carTerm it is of.
    Me {
        id: String,
        name: String,
        #[serde(default)]
        mark: String,
        #[serde(default)]
        version: String,
    },
    /// Who is in, and this service's own key. `watch`: again on this line whenever something
    /// of it is another, with what the others keep and what they have taken over (`mesh.rs`).
    /// `records`: with all records, which carTerm takes to a service that has no line to here.
    Members {
        #[serde(default)]
        watch: bool,
        #[serde(default)]
        records: bool,
    },
    /// On a Mac: the tabs that carTerm keeps, for the others of the network.
    Keeps { tabs: serde_json::Value },
    /// Cached member pass for reaching another member service at `url` via `at <url>` (§25.3).
    Pass {
        url: String,
        #[serde(default)]
        fresh: bool,
    },
    /// Another service takes that tab over: what is known of it only here, and a message of
    /// bytes with its picture if `length` is not 0.
    Give { id: String },
    /// This service takes a tab over from `from`, which keeps it or kept it (`Away::take_over`),
    /// as a page asks it to with `take`.
    Adopt {
        tab: String,
        #[serde(default)]
        from: String,
        #[serde(default)]
        its: serde_json::Map<String, serde_json::Value>,
        #[serde(default)]
        cols: Option<i64>,
        #[serde(default)]
        rows: Option<i64>,
        #[serde(default)]
        light: bool,
        #[serde(default)]
        text: String,
    },
    /// Lets that one in. The answer has all records, for a service that begins with them.
    /// `again`: the user says so. A service that was taken away does not come back because
    /// somebody connects to it.
    Admit {
        key: String,
        #[serde(default)]
        service: bool,
        id: String,
        name: String,
        #[serde(default)]
        again: bool,
    },
    /// Another service has let this one in: its records, which count here from now on.
    Join { records: Vec<crate::link::Entry> },
    /// Takes that member away, for good. `keep`: of those it has let in, the ones that stay.
    Expel {
        key: String,
        #[serde(default)]
        keep: Vec<String>,
    },
    /// What another member knows; the answer is what this one knows. More may follow.
    Meet(Box<crate::mesh::Heard>),
    /// On a Mac: carTerm's list of machines, as the others are to have it; the answer says what
    /// it is to be. And what one service has of the network's machines, which carTerm carries
    /// to another that has no line to it (`machines.rs`).
    Machines(crate::machines::Asked),
    /// From another machine: who is on this line, as the page's port has made sure (`afar.rs`).
    From { id: String },

    /// ssh wants to know something for that login; and a program of ours wants a machine's
    /// connection.
    #[cfg(windows)]
    Question { login: String, text: String },
    #[cfg(windows)]
    Lead { machine: String, n: usize },

    // On a terminal's line.
    Size(Size),
    /// carTerm goes; the program goes on. `seen`: bytes of its output that carTerm has shown,
    /// besides those that `Attached` counts.
    Leave { seen: u64, look: Look },
    /// Hang up.
    Close,
    /// It ends with this line.
    Bound,
}

#[derive(Serialize)]
pub struct Listed<'a> {
    pub id: &'a str,
    pub title: String,
    /// What runs in front, and where.
    pub program: String,
    pub directory: String,
    /// Seconds since 1970.
    pub started: u64,
    /// A session shows it.
    pub shown: bool,
    pub ended: bool,
    /// The machine it is on; None: this one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub host: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub state: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub words: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<i8>,
    #[serde(rename = "waitingSince", skip_serializing_if = "Option::is_none")]
    pub waiting_since: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub named: Option<bool>,
    #[serde(rename = "readOnly", skip_serializing_if = "Option::is_none")]
    pub read_only: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hangs: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub times: Option<u64>,
}

#[derive(Serialize)]
#[serde(tag = "t", rename_all = "lowercase")]
pub enum Tell<'a> {
    Hello {
        version: u32,
        build: &'a str,
        /// Which service it is (`own::id`), and what it runs on: `linux`, `macos`, `windows`.
        #[serde(skip_serializing_if = "Option::is_none")]
        id: Option<String>,
        system: &'a str,
    },
    /// With the terminal's descriptor.
    Opened { pid: i32 },
    /// Another session shows it from now on.
    Taken,
    /// `Process::said`.
    Front { said: String },
    Attached {
        pid: i32,
        #[serde(flatten)]
        size: Size,
        what: What,
        /// So many bytes of the past come first.
        length: usize,
        /// Its output is that long with them.
        end: u64,
        /// Rows its history has grown by since it was left, and when they were written: [first
        /// row, counted from the end, how many, seconds since 1970].
        added: i64,
        times: Vec<[i64; 3]>,
        /// What is in front on the machine without ssh that it shows (`Marks`).
        front: Option<String>,
    },
    Left {
        ids: Vec<String>,
        /// What devices did meanwhile.
        away: crate::away::Changes,
    },
    Done,
    /// `state`, and what goes with it.
    Page {
        #[serde(flatten)]
        state: crate::tailscale::State,
        /// As the user's Mac knows them, which they may see too.
        devices: Vec<crate::devices::Device>,
        /// Those that are connected.
        here: Vec<String>,
        /// The digits can still be used.
        code: bool,
        /// On this machine itself it is here.
        port: u16,
    },
    Failed { why: String },
    Passed { said: Option<String> },
    #[cfg(windows)]
    Answer { text: Option<String> },
    #[cfg(windows)]
    Led { control: String, new: bool },
    /// After all of its output.
    Exit { status: i32, ms: u64 },
}

pub enum Frame {
    Json(Vec<u8>),
    Bytes(Vec<u8>),
    Web(Vec<u8>),
}

/// Descriptors go beside the bytes.
#[cfg(unix)]
mod line {
    use super::*;
    use std::ffi::{c_int, c_void};
    use std::os::fd::{AsRawFd, FromRawFd};

    unsafe extern "C" {
        fn carterm_line_send(socket: c_int, bytes: *const c_void, size: usize, fds: *const c_int, nfds: c_int) -> c_int;
        fn carterm_line_receive(socket: c_int, bytes: *mut c_void, size: usize, fds: *mut c_int, nfds: *mut c_int) -> isize;
    }
    pub fn send(to: &UnixStream, b: &[u8], fd: Option<BorrowedFd>) -> io::Result<()> {
        let fds = [fd.map_or(-1, |f| f.as_raw_fd())];
        // SAFETY: both live until it returns.
        let r = unsafe { carterm_line_send(to.as_raw_fd(), b.as_ptr().cast(), b.len(), fds.as_ptr(), fd.is_some() as c_int) };
        if r == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
    }
    pub fn receive(from: &UnixStream, b: &mut [u8], more: &mut VecDeque<OwnedFd>) -> io::Result<usize> {
        let (mut fds, mut nfds) = ([-1; 2], 0);
        // SAFETY: room for as much as is said.
        let n = unsafe { carterm_line_receive(from.as_raw_fd(), b.as_mut_ptr().cast(), b.len(), fds.as_mut_ptr(), &mut nfds) };
        // SAFETY: ours from here on.
        more.extend(fds[..nfds as usize].iter().map(|f| unsafe { OwnedFd::from_raw_fd(*f) }));
        if n < 0 { Err(io::Error::last_os_error()) } else { Ok(n as usize) }
    }
}
#[cfg(windows)]
mod line {
    use super::*;
    use std::io::Write;

    pub fn send(to: &UnixStream, b: &[u8], _: Option<BorrowedFd>) -> io::Result<()> {
        (&**to).write_all(b)
    }
    pub fn receive(from: &UnixStream, b: &mut [u8], _: &mut VecDeque<OwnedFd>) -> io::Result<usize> {
        (&**from).read(b)
    }
}

pub fn send(to: &UnixStream, kind: u8, body: &[u8], fd: Option<BorrowedFd>) -> io::Result<()> {
    let mut b = Vec::with_capacity(5 + body.len());
    b.extend((body.len() as u32 + 1).to_be_bytes());
    b.push(kind);
    b.extend(body);
    line::send(to, &b, fd)
}

pub fn tell(to: &UnixStream, t: &Tell, fd: Option<BorrowedFd>) -> io::Result<()> {
    send(to, 0, &serde_json::to_vec(t).expect("plain values"), fd)
}

/// The receiving end: a plain read would lose the descriptors.
pub struct Incoming {
    socket: UnixStream,
    buf: Vec<u8>,
    at: usize,
    pub fds: VecDeque<OwnedFd>,
}

impl Incoming {
    pub fn new(socket: UnixStream) -> Incoming {
        Incoming { socket, buf: vec![], at: 0, fds: VecDeque::new() }
    }
    /// None: the other side has gone, or does not keep to the rules.
    pub fn frame(&mut self) -> Option<Frame> {
        let mut head = [0; 5];
        self.read_exact(&mut head).ok()?;
        let n = u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as usize;
        if n == 0 || n > LIMIT {
            return None;
        }
        let mut body = vec![0; n - 1];
        self.read_exact(&mut body).ok()?;
        match head[4] {
            0 => Some(Frame::Json(body)),
            1 => Some(Frame::Bytes(body)),
            2 => Some(Frame::Web(body)),
            _ => None,
        }
    }
}

impl Read for Incoming {
    fn read(&mut self, to: &mut [u8]) -> io::Result<usize> {
        if self.at == self.buf.len() {
            self.buf.resize(64 << 10, 0);
            let n = line::receive(&self.socket, &mut self.buf, &mut self.fds);
            self.buf.truncate(*n.as_ref().unwrap_or(&0));
            self.at = 0;
            if self.buf.is_empty() {
                return n;
            }
        }
        let n = to.len().min(self.buf.len() - self.at);
        to[..n].copy_from_slice(&self.buf[self.at..self.at + n]);
        self.at += n;
        Ok(n)
    }
}
