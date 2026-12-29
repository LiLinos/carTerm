//! Terminals, and the clients that look at them. A lock is held for no longer than it takes to
//! note something; when two are needed, a terminal's comes before a client's.
use crate::pty::Pty;
use crate::wire::{self, Ask, Frame, LIMIT, Listed, Size, Tell};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fs::File;
use std::io::{Read, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

const KEEP: usize = 256 << 10;
const PIECE: usize = 16 << 10;

#[derive(Default)]
pub struct Service {
    terms: Mutex<BTreeMap<u32, Arc<Term>>>,
    terms_made: AtomicU32,
    clients_seen: AtomicU64,
}

struct Term {
    id: u32,
    pty: Pty,
    now: Mutex<Now>,
    typed: Mutex<Typed>,
    typing: Condvar,
}

struct Now {
    /// The last of what the program wrote, and how much it was in all.
    kept: VecDeque<u8>,
    end: u64,
    size: Size,
    /// Who typed last.
    hands: Option<u64>,
    viewers: BTreeMap<u64, (Arc<Client>, Size)>,
    /// It has been waited for: its process number may be another's.
    gone: bool,
}

#[derive(Default)]
struct Typed {
    waiting: VecDeque<Vec<u8>>,
    size: usize,
    over: bool,
}

struct Client {
    id: u64,
    socket: UnixStream,
    outbox: Mutex<Outbox>,
    more: Condvar,
}

#[derive(Default)]
struct Outbox {
    queue: VecDeque<Item>,
    /// Bytes of each terminal in the queue, and of messages.
    waiting: BTreeMap<u32, usize>,
    messages: usize,
    /// Terminals of which it gets no more until all else has gone out.
    behind: BTreeSet<u32>,
    closed: bool,
}

enum Item {
    Json(Vec<u8>),
    Bytes(u32, Vec<u8>),
}

impl Outbox {
    fn tell(&mut self, t: &Tell) {
        let j = serde_json::to_vec(t).expect("plain values");
        self.messages += j.len();
        // One that asks and does not listen.
        self.closed |= self.messages > LIMIT;
        self.queue.push_back(Item::Json(j));
    }
    fn bytes(&mut self, term: u32, b: &[u8]) {
        if self.behind.contains(&term) || b.is_empty() {
            return;
        }
        let n = self.waiting.entry(term).or_default();
        if *n + b.len() > LIMIT {
            self.forget(term);
            self.behind.insert(term);
        } else {
            *n += b.len();
            // A terminal gives a line at a time: small pieces go together.
            match self.queue.back_mut() {
                Some(Item::Bytes(t, last)) if *t == term && last.len() + b.len() <= PIECE => last.extend(b),
                _ => self.queue.push_back(Item::Bytes(term, b.into())),
            }
        }
    }
    fn forget(&mut self, term: u32) {
        self.queue.retain(|i| !matches!(i, Item::Bytes(t, _) if *t == term));
        self.waiting.remove(&term);
        self.behind.remove(&term);
    }
}

impl Client {
    fn with(&self, f: impl FnOnce(&mut Outbox)) {
        let mut o = self.outbox.lock().unwrap();
        f(&mut o);
        if o.closed {
            let _ = self.socket.shutdown(Shutdown::Both);
        }
        self.more.notify_one();
    }
    fn tell(&self, t: &Tell) {
        self.with(|o| o.tell(t));
    }
}

impl Now {
    fn from(&self) -> u64 {
        self.end - self.kept.len() as u64
    }
    fn kept(&mut self) -> &[u8] {
        self.kept.make_contiguous()
    }
    /// A client that fell behind goes on with what is kept.
    fn catch_up(&mut self, term: u32, c: &Client) {
        let from = self.from();
        let kept = self.kept();
        c.with(|o| {
            if o.behind.remove(&term) {
                o.tell(&Tell::Skipped { term, from });
                o.bytes(term, kept);
            }
        });
    }
    fn tell_size(&self, term: u32) {
        for (id, (c, _)) in &self.viewers {
            c.tell(&Tell::Size { term, cols: self.size.cols, rows: self.size.rows, mine: self.hands == Some(*id) });
        }
    }
}

impl Term {
    fn resize(&self, now: &mut Now, size: Size) {
        if now.size != size {
            now.size = size;
            self.pty.resize(size);
        }
    }

    /// What the program writes, until it has closed the terminal.
    fn read(self: Arc<Self>, all: Arc<Service>) {
        let mut from = File::from(self.pty.master.try_clone().expect("a descriptor"));
        let mut b = vec![0; 64 << 10];
        while let Ok(n @ 1..) = from.read(&mut b) {
            let mut now = self.now.lock().unwrap();
            let new = &b[..n];
            now.end += n as u64;
            now.kept.extend(new);
            let over = now.kept.len().saturating_sub(KEEP);
            now.kept.drain(..over);
            for (c, _) in now.viewers.values() {
                c.with(|o| o.bytes(self.id, new));
            }
        }
        self.pty.ended();
        all.terms.lock().unwrap().remove(&self.id);
        let mut now = self.now.lock().unwrap();
        now.gone = true;
        let status = self.pty.reap();
        for (c, _) in std::mem::take(&mut now.viewers).values() {
            now.catch_up(self.id, c);
            c.tell(&Tell::Exit { term: self.id, status });
        }
        self.typed.lock().unwrap().over = true;
        self.typing.notify_one();
    }

    /// Gives the program what was typed.
    fn write(self: Arc<Self>) {
        let mut to = File::from(self.pty.master.try_clone().expect("a descriptor"));
        loop {
            let mut t = self.typed.lock().unwrap();
            while t.waiting.is_empty() && !t.over {
                t = self.typing.wait(t).unwrap();
            }
            if t.over {
                return;
            }
            let b = t.waiting.pop_front().unwrap();
            drop(t);
            let _ = to.write_all(&b);
            self.typed.lock().unwrap().size -= b.len();
        }
    }
}

type Said = Result<(), String>;

impl Service {
    fn term(&self, id: u32) -> Result<Arc<Term>, String> {
        self.terms.lock().unwrap().get(&id).cloned().ok_or_else(|| format!("no terminal {id}"))
    }

    /// One client, until it goes.
    pub fn serve(self: Arc<Self>, socket: UnixStream) {
        let Ok(out) = socket.try_clone() else { return };
        let c = Arc::new(Client { id: self.clients_seen.fetch_add(1, Relaxed), socket: out, outbox: Mutex::default(), more: Condvar::new() });
        c.tell(&Tell::Hello { version: 1 });
        let writer = thread::spawn({
            let (all, c) = (self.clone(), c.clone());
            move || all.send(&c)
        });
        let mut from = std::io::BufReader::with_capacity(64 << 10, socket);
        while let Some(f) = wire::read(&mut from) {
            let said = match f {
                Frame::Json(j) => serde_json::from_slice(&j).map_err(|e| e.to_string()).and_then(|a| self.asked(&c, a)),
                Frame::Bytes(term, b) => self.typed(&c, term, b),
            };
            if let Err(why) = said {
                c.tell(&Tell::Error { why });
            }
        }
        let terms: Vec<_> = self.terms.lock().unwrap().values().cloned().collect();
        for t in terms {
            t.now.lock().unwrap().leave(c.id);
        }
        c.with(|o| o.closed = true);
        let _ = writer.join();
    }

    /// Sends what is in the outbox, some at a time.
    fn send(&self, c: &Client) {
        let mut b = Vec::new();
        loop {
            let mut o = c.outbox.lock().unwrap();
            while o.queue.is_empty() && o.behind.is_empty() && !o.closed {
                o = c.more.wait(o).unwrap();
            }
            if o.closed {
                return;
            }
            if o.queue.is_empty() {
                let term = *o.behind.first().unwrap();
                drop(o);
                match self.term(term) {
                    Ok(t) => t.now.lock().unwrap().catch_up(term, c),
                    Err(_) => c.with(|o| o.forget(term)),
                }
                continue;
            }
            b.clear();
            while b.len() < 64 << 10 {
                match o.queue.pop_front() {
                    Some(Item::Json(j)) => {
                        o.messages -= j.len();
                        wire::write(&mut b, 0, None, &j);
                    }
                    Some(Item::Bytes(t, d)) => {
                        *o.waiting.get_mut(&t).unwrap() -= d.len();
                        wire::write(&mut b, 1, Some(t), &d);
                    }
                    None => break,
                }
            }
            drop(o);
            if (&c.socket).write_all(&b).is_err() {
                let _ = c.socket.shutdown(Shutdown::Both);
                return;
            }
        }
    }

    fn asked(self: &Arc<Self>, c: &Arc<Client>, a: Ask) -> Said {
        match a {
            Ask::Open { n, cols, rows, argv, cwd, env } => {
                let size = Size { cols, rows };
                c.tell(&match Pty::start(argv, cwd, env, size) {
                    Ok(pty) => Tell::Opened { n, term: self.start(pty, size) },
                    Err(e) => Tell::Failed { n, why: e.to_string() },
                });
            }
            Ask::Attach { term, cols, rows } => {
                let t = self.term(term)?;
                let mut now = t.now.lock().unwrap();
                if now.gone {
                    return Err(format!("no terminal {term}"));
                }
                now.viewers.insert(c.id, (c.clone(), Size { cols, rows }));
                // S9: the first to look has the terminal in hand, as a Mac window has its tab.
                now.hands.get_or_insert(c.id);
                let attached = Tell::Attached { term, cols: now.size.cols, rows: now.size.rows, mine: now.hands == Some(c.id), from: now.from() };
                c.with(|o| {
                    o.behind.remove(&term);
                    o.tell(&attached);
                    o.bytes(term, now.kept());
                });
            }
            Ask::Want { term, cols, rows } => {
                let t = self.term(term)?;
                let mut now = t.now.lock().unwrap();
                let size = Size { cols, rows };
                now.viewers.get_mut(&c.id).ok_or("not looking at it")?.1 = size;
                if now.hands == Some(c.id) && now.size != size {
                    t.resize(&mut now, size);
                    now.tell_size(term);
                }
            }
            Ask::Detach { term } => {
                let t = self.term(term)?;
                let mut now = t.now.lock().unwrap();
                now.leave(c.id);
                c.with(|o| o.forget(term));
            }
            Ask::Close { term } => {
                let t = self.term(term)?;
                let now = t.now.lock().unwrap();
                if !now.gone {
                    t.pty.hang_up();
                }
            }
            Ask::List => {
                let terms = self.terms.lock().unwrap();
                let one = |t: &Arc<Term>| {
                    let now = t.now.lock().unwrap();
                    Listed { term: t.id, cols: now.size.cols, rows: now.size.rows, clients: now.viewers.len() }
                };
                c.tell(&Tell::List { terms: terms.values().map(one).collect() });
            }
        }
        Ok(())
    }

    fn typed(&self, c: &Client, term: u32, b: Vec<u8>) -> Said {
        let t = self.term(term)?;
        {
            let mut now = t.now.lock().unwrap();
            let size = now.viewers.get(&c.id).ok_or("not looking at it")?.1;
            if now.hands != Some(c.id) || now.size != size {
                now.hands = Some(c.id);
                t.resize(&mut now, size);
                now.tell_size(term);
            }
        }
        let mut typed = t.typed.lock().unwrap();
        if typed.size + b.len() > LIMIT {
            return Err(format!("the program in terminal {term} does not read"));
        }
        typed.size += b.len();
        typed.waiting.push_back(b);
        t.typing.notify_one();
        Ok(())
    }

    fn start(self: &Arc<Self>, pty: Pty, size: Size) -> u32 {
        let id = self.terms_made.fetch_add(1, Relaxed) + 1;
        let now = Now { kept: VecDeque::new(), end: 0, size, hands: None, viewers: BTreeMap::new(), gone: false };
        let t = Arc::new(Term { id, pty, now: Mutex::new(now), typed: Mutex::default(), typing: Condvar::new() });
        self.terms.lock().unwrap().insert(id, t.clone());
        thread::spawn({
            let t = t.clone();
            move || t.write()
        });
        let all = self.clone();
        thread::spawn(move || t.read(all));
        id
    }

    pub fn end_all(&self) {
        for t in self.terms.lock().unwrap().values() {
            let now = t.now.lock().unwrap();
            if !now.gone {
                t.pty.hang_up();
            }
        }
    }
}

impl Now {
    fn leave(&mut self, client: u64) {
        self.viewers.remove(&client);
        if self.hands == Some(client) {
            self.hands = None;
        }
    }
}
